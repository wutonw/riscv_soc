"""Run the actual AXI interface RTL with Vivado XSim; never rewrite RTL."""
from pathlib import Path
import argparse
import os
import re
import shutil
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vivado-bin", type=Path)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    build = root / "tb/build/axi_uart_boundary"
    build.mkdir(parents=True, exist_ok=True)
    (build / "tb").mkdir(exist_ok=True)
    candidates = [args.vivado_bin]
    if os.environ.get("XILINX_VIVADO"):
        candidates.append(Path(os.environ["XILINX_VIVADO"]) / "bin")
    found = shutil.which("xvlog.bat")
    if found:
        candidates.append(Path(found).parent)
    candidates.append(Path("E:/AMDDesignTools/2026.1/Vivado/bin"))
    binaries = next((p for p in candidates if p and (p / "xvlog.bat").is_file()), None)
    if binaries is None:
        raise RuntimeError("Set XILINX_VIVADO or pass --vivado-bin to locate Vivado")

    def run(tool, arguments):
        print(f"[XSim] {tool}", flush=True)
        result = subprocess.run([str(binaries / (tool + ".bat")), *arguments], cwd=build,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, encoding="utf-8", errors="replace", timeout=180)
        (build / (tool + ".log")).write_text(result.stdout, encoding="utf-8")
        print(result.stdout, end="", flush=True)
        if result.returncode:
            raise RuntimeError(f"{tool} failed; see {build / (tool + '.log')}")
        return result.stdout

    sources = ["src/bus/axi/axi_lite_if.sv", "src/bus/axi/axi_lite_master.sv",
               "src/periph/uart/uart_axi_slave.sv", "src/periph/uart/uart_top.sv",
               "src/periph/uart/sync_fifo.v", "src/periph/uart/uart_tx.v",
               "src/periph/uart/uart_rx.v", "tb/axi_master_boundary_cases.sv", "tb/axi_uart_boundary_tb.sv"]
    # --relax downgrades existing use-before-declaration diagnostics to warnings.
    run("xvlog", ["--relax", "--sv", "--work", "work", *[(root / s).as_posix() for s in sources]])
    run("xelab", ["--relax", "work.axi_uart_boundary_tb", "-debug", "typical",
                  "-s", "axi_uart_boundary_tb_sim"])
    output = run("xsim", ["axi_uart_boundary_tb_sim", "-onerror", "quit", "-wdb", "axi_uart_boundary.wdb",
                          "-tclbatch", (root / "tb/run_axi_uart_boundary_xsim.tcl").as_posix()])
    if "PASS: AXI-Lite UART boundary test" not in output or re.search(r"FAIL|TIMEOUT|Fatal:|ERROR:", output):
        raise RuntimeError(f"Simulation did not pass: {build / 'xsim.log'}")
    print(f"Waveform: {build / 'axi_uart_boundary.wdb'}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        raise SystemExit(str(error))
