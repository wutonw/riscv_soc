"""Short RTL verification using the actual top, MMIO, UART and multiplier IP."""
from pathlib import Path
from decimal import Decimal
import argparse
import json
import re
import subprocess
import sys

from xsim_runner import XSimProject

ROOT = Path(__file__).resolve().parent.parent


def check_score(output: str, clock_hz: int) -> None:
    cycles_match = re.search(r"Measured cycles\s*:\s*(\d+)", output)
    if cycles_match is None: raise RuntimeError("Missing measured cycles")
    cycles = int(cycles_match[1])
    if not cycles: raise RuntimeError("Zero measured cycles")
    expected = {"Measured seconds": cycles * 1000000 // clock_hz,
                "Estimated CoreMark": clock_hz * 1000000 // cycles,
                "CoreMark/MHz": 1000000000000 // cycles}
    for label, value in expected.items():
        match = re.search(re.escape(label) + r"\s*:\s*(\d+\.\d{6})", output)
        if match is None or int(Decimal(match[1]) * 1000000) != value:
            raise RuntimeError(f"Incorrect {label}; expected {value / 1000000:.6f}")
    if f"Clock Hz: {clock_hz}" not in output:
        raise RuntimeError("Firmware reports a different clock")
    print(f"PASS: {clock_hz / 1000000:g}MHz elapsed time and both score calculations match measured cycles", flush=True)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--full-uart", action="store_true", help="Use board's 115200 baud (slower simulation)")
    args = parser.parse_args()
    baud = 115200 if args.full_uart else 1000000
    subprocess.run([sys.executable, str(ROOT / "firmware/board_coremark/build.py"),
                    "--smoke", "--uart-baud", str(baud)], check=True)
    image = ROOT / "firmware/board_coremark/build/smoke"
    manifest = json.loads((image / "manifest.json").read_text())
    symbols = manifest["symbols"]
    project = XSimProject(ROOT / "tb/build/board_coremark")
    print(f"[board test] CPU=100MHz, simulation UART={baud} baud; production UART remains 115200", flush=True)
    wrapper = project.build / "configured_tb.sv"
    # First case is add(0,0); corrupt its ADD into LI t2,1.
    asm = (image / "board_coremark.asm").read_text()
    start = symbols["board_alu_selftest"]
    match = re.search(r"^\s*([0-9a-f]+):\s+[0-9a-f]+\s+add\s+t2,t0,t1", asm, re.MULTILINE)
    if match is None: raise RuntimeError("Cannot find first ADD golden test")
    pc = int(match[1], 16)
    wrapper.write_text(
        f'`define TB_ROM_FILE "{(image / "board_coremark.hex").as_posix()}"\n'
        f"`define TB_FAIL_PC 32'h{symbols['board_fail_park']:08x}\n"
        f"`define TB_TRAP_PC 32'h{symbols['board_trap_park']:08x}\n"
        f"`define TB_ALU_PC 32'h{start:08x}\n"
        f"`define TB_ALU_CORRUPT_PC 32'h{pc:08x}\n"
        f"`define TB_UART_BAUD {baud}\n"
        f'`include "{(ROOT / "tb/board_coremark_top_tb.sv").as_posix()}"\n', encoding="ascii")
    peripherals = [ROOT / "src/top.v", ROOT / "src/periph/debounce.v"]
    pll = ROOT / "proj_xilinx/riscv_soc/riscv_soc.gen/sources_1/ip/clk_wiz_0"
    config = ROOT / "proj_xilinx/riscv_soc/riscv_soc.srcs/sources_1/ip/clk_wiz_0/clk_wiz_0.xci"
    params = json.loads(config.read_text())["ip_inst"]["parameters"]["component_parameters"]
    if (float(params["PRIM_IN_FREQ"][0]["value"]) != 50 or
        float(params["CLKOUT1_REQUESTED_OUT_FREQ"][0]["value"]) * 1000000 != manifest["clock_hz"] or
        params["RESET_TYPE"][0]["value"] != "ACTIVE_HIGH"):
        raise RuntimeError("Board test expects a 50MHz input, active-high reset and matching PLL/firmware clock")
    peripherals += [pll / "clk_wiz_0.v", pll / "clk_wiz_0_clk_wiz.v",
                    project.bin.parent / "data/verilog/src/glbl.v"]
    peripherals += sorted((ROOT / "src/periph").glob("mmio*.sv"))
    peripherals += sorted((ROOT / "src/periph/uart").glob("*.v"))
    peripherals += sorted((ROOT / "src/periph/uart").glob("*.sv"))
    project.compile([*peripherals, wrapper])
    project.libraries += ["unisims_ver"]
    libraries = [item for lib in project.libraries for item in ("-L", lib)]
    project.command("xelab", ["--relax", *libraries, "-s", "board_coremark_top_tb_snapshot",
                    "work.board_coremark_top_tb", "work.glbl"], "board_coremark_top_tb_elaborate.log")
    project.elaborated.add("board_coremark_top_tb")
    output = project.simulate("board_coremark_top_tb", [],
        "PASS: board CoreMark top self-test, CRC, UART, score and LED", stream=True)
    check_score(output, manifest["clock_hz"])
    # Expected firmware FAIL is intentionally accepted by this negative test.
    project.command("xsim", ["board_coremark_top_tb_snapshot", "-onerror", "quit", "-tclbatch",
        (project.build / "run.tcl").as_posix(), "-testplusarg", "inject"], "injected_error.log", stream=True)
    log = (project.build / "injected_error.log").read_text()
    if "PASS: board CoreMark injected error reached UART, signature and LED" not in log:
        raise RuntimeError("Injected-error path did not pass")


if __name__ == "__main__":
    main()
