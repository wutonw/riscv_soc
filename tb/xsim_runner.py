"""Compile the current core with its generated Vivado multiplier model."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent


class XSimProject:
    def __init__(self, build: Path, vivado_bin: str | None = None):
        vivado = Path(os.environ.get("XILINX_VIVADO", "E:/AMDDesignTools/2026.1/Vivado"))
        self.bin = Path(vivado_bin) if vivado_bin else (vivado if vivado.name.lower() == "bin" else vivado / "bin")
        for name in ("xvhdl", "xvlog", "xelab", "xsim"):
            if not (self.bin / (name + ".bat")).is_file():
                raise RuntimeError(f"Missing {name}; set XILINX_VIVADO or --vivado-bin")
        self.build = build.resolve()
        self.build.mkdir(parents=True, exist_ok=True)
        self.model = ROOT / "proj_xilinx/riscv_soc/riscv_soc.gen/sources_1/ip/mult_gen_0/sim/mult_gen_0.vhd"
        config = ROOT / "proj_xilinx/riscv_soc/riscv_soc.srcs/sources_1/ip/mult_gen_0/mult_gen_0.xci"
        params = json.loads(config.read_text(encoding="utf-8"))["ip_inst"]["parameters"]["component_parameters"]
        self.latency = int(params["PipeStages"][0]["value"])
        model_text = self.model.read_text(encoding="utf-8")
        core = (ROOT / "src/core/cpu_core.v").read_text(encoding="utf-8")
        stages = re.search(r"\.PIPELINE_STAGE\(\s*(\d+)\s*\)", core)
        model_stages = re.search(r"C_LATENCY\s*=>\s*(\d+)", model_text)
        if not stages or not model_stages or int(stages[1]) != self.latency or int(model_stages[1]) != self.latency:
            raise RuntimeError("Core/IP/generated model latency mismatch; regenerate IP output products")
        if any(int(params[key][0]["value"]) != 33 for key in ("PortAWidth", "PortBWidth")) or any(
            params[key][0]["value"] != "Signed" for key in ("PortAType", "PortBType")):
            raise RuntimeError("Current m_ext requires a signed 33x33 multiplier")
        if self.latency < 1:
            raise RuntimeError("This regression expects a pipelined multiplier")
        if any(params[key][0]["value"].lower() != "false" for key in ("ClockEnable", "SyncClear")):
            raise RuntimeError("Current m_ext does not connect IP CE/SCLR; disable these ports or update the RTL")
        self.libraries = list(dict.fromkeys(re.findall(r"^\s*LIBRARY\s+(mult_gen_\w+);", model_text, re.MULTILINE | re.IGNORECASE)))
        if not self.libraries:
            raise RuntimeError("Cannot identify multiplier simulation library in generated model")
        self.libraries.append("secureip")
        self.elaborated = set()
        print(f"[xsim] Actual multiplier IP, latency={self.latency}, library={self.libraries[0]}", flush=True)

    def command(self, tool: str, arguments: list[str], log: str, stream: bool = False) -> str:
        output = []
        if tool == "xvlog":
            # Windows batch wrappers split unquoted NAME=value arguments.
            response = self.build / (log + ".args")
            response.write_text("\n".join(f'"{arg}"' for arg in arguments) + "\n", encoding="ascii")
            arguments = ["-f", response.as_posix()]
        with (self.build / log).open("w", encoding="utf-8") as logfile:
            process = subprocess.Popen([str(self.bin / (tool + ".bat")), *arguments],
                cwd=self.build, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                text=True, encoding="utf-8", errors="replace")
            try:
                assert process.stdout is not None
                for line in process.stdout:
                    output.append(line)
                    logfile.write(line)
                    if stream:
                        print(line, end="", flush=True)
                status = process.wait()
            except BaseException:
                if process.poll() is None:
                    subprocess.run(["taskkill", "/PID", str(process.pid), "/T", "/F"],
                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False)
                    process.wait()
                raise
            finally:
                process.stdout.close()
        text = "".join(output)
        if status:
            raise RuntimeError(f"{tool} failed: {self.build / log}\n{text[-5000:]}")
        return text

    def compile(self, benches: list[Path]) -> None:
        self.command("xvhdl", ["--work", "work", self.model.as_posix()], "ip_compile.log")
        verilog = sorted((ROOT / "src/core").glob("*.v")) + [ROOT / "src/memory/ram.v"]
        systemverilog = sorted((ROOT / "src/core").glob("*.sv")) + [ROOT / "src/bus/mmio/mmio_decode.sv"]
        # Testbenches use zero-argument functions accepted by SystemVerilog.
        systemverilog += benches
        for name, sources, switches in (("rtl", verilog, []), ("sv", systemverilog, ["--sv"])):
            if sources:
                self.command("xvlog", ["--relax", *switches, "--work", "work", "-d", f"MUL_IP_LATENCY={self.latency}",
                    "-i", (ROOT / "src").as_posix(),
                    *(p.as_posix() for p in sources)], name + "_compile.log")

    def simulate(self, top: str, plusargs: list[str], marker: str, stream: bool = False) -> str:
        snapshot = top + "_snapshot"
        if top not in self.elaborated:
            libraries = [item for library in self.libraries for item in ("-L", library)]
            self.command("xelab", ["--relax", *libraries, "-s", snapshot, "work." + top], top + "_elaborate.log")
            self.elaborated.add(top)
        # HDL relative paths use the simulator process cwd, not Tcl's cwd.
        (self.build / "tb").mkdir(exist_ok=True)
        for relative in ("firmware/build/firmware.hex", "benchmark/coremark/build/coremark_text.hex",
                         "benchmark/coremark/build/coremark_data.hex"):
            source = ROOT / relative
            if source.is_file():
                target = self.build / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(source, target)
        tcl = self.build / "run.tcl"
        tcl.write_text("run all\nquit\n", encoding="ascii")
        options = self.build / "xsim_args.txt"
        options.write_text("".join(f'-testplusarg "{arg}"\n' for arg in plusargs), encoding="ascii")
        output = self.command("xsim", [snapshot, "-onerror", "quit", "-tclbatch", tcl.as_posix(), "-f", options.as_posix()],
            top + ".log", stream=stream)
        if marker not in output or re.search(r"FAIL|TIMEOUT|Fatal:|ERROR:|Error:", output):
            raise RuntimeError(f"{top} did not pass: {self.build / (top + '.log')}\n{output[-5000:]}")
        return output


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", type=Path, required=True)
    parser.add_argument("--top", required=True)
    parser.add_argument("--testbench", type=Path, required=True)
    parser.add_argument("--marker", required=True)
    parser.add_argument("--plusarg", action="append", default=[])
    parser.add_argument("--vivado-bin")
    args = parser.parse_args()
    project = XSimProject(args.build, args.vivado_bin)
    project.compile([args.testbench.resolve()])
    project.simulate(args.top, args.plusarg, args.marker, stream=True)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, RuntimeError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
