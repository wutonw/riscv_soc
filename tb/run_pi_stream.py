"""Short XSim test of the board pi-stream image, top, PLL and physical UART."""
from pathlib import Path
import json
import re
import subprocess
import sys

from xsim_runner import XSimProject

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    baud = 1000000
    subprocess.run([sys.executable, str(ROOT / "firmware/pi_stream/build.py"),
                    "--smoke", "--uart-baud", str(baud),
                    "--report-cycles", "200000"], check=True)
    image = ROOT / "firmware/pi_stream/build/smoke"
    manifest = json.loads((image / "manifest.json").read_text())
    project = XSimProject(ROOT / "tb/build/pi_stream")
    wrapper = project.build / "configured_tb.sv"
    wrapper.write_text(
        f'`define TB_ROM_FILE "{(image / "pi_stream.hex").as_posix()}"\n'
        f"`define TB_FAIL_PC 32'h{manifest['symbols']['pi_fail_park']:08x}\n"
        f"`define TB_UART_BAUD {baud}\n"
        f'`include "{(ROOT / "tb/pi_stream_top_tb.sv").as_posix()}"\n', encoding="ascii")
    pll = ROOT / "proj_xilinx/riscv_soc/riscv_soc.gen/sources_1/ip/clk_wiz_0"
    config = ROOT / "proj_xilinx/riscv_soc/riscv_soc.srcs/sources_1/ip/clk_wiz_0/clk_wiz_0.xci"
    params = json.loads(config.read_text())["ip_inst"]["parameters"]["component_parameters"]
    if (float(params["PRIM_IN_FREQ"][0]["value"]) != 50 or
        float(params["CLKOUT1_REQUESTED_OUT_FREQ"][0]["value"]) != 100 or
        params["RESET_TYPE"][0]["value"] != "ACTIVE_HIGH"):
        raise RuntimeError("PLL configuration does not match firmware timing")
    sources = [ROOT / "src/top.v", ROOT / "src/periph/debounce.v",
               pll / "clk_wiz_0.v", pll / "clk_wiz_0_clk_wiz.v",
               project.bin.parent / "data/verilog/src/glbl.v"]
    sources += sorted((ROOT / "src/periph").glob("mmio*.sv"))
    sources += sorted((ROOT / "src/periph/uart").glob("*.v"))
    sources += sorted((ROOT / "src/periph/uart").glob("*.sv"))
    project.compile([*sources, wrapper])
    project.libraries += ["unisims_ver"]
    libraries = [arg for library in project.libraries for arg in ("-L", library)]
    project.command("xelab", ["--relax", *libraries, "-s", "pi_stream_top_tb_snapshot",
                    "work.pi_stream_top_tb", "work.glbl"], "pi_stream_elaborate.log")
    project.elaborated.add("pi_stream_top_tb")
    output = project.simulate("pi_stream_top_tb", [],
                              "PASS: pi stream produced two UART reports", stream=True)
    rows = re.findall(r"UART: window_samples=(\d+) inside=(\d+) pi=(\d+)\.(\d{6})", output)
    if len(rows) != 2:
        raise RuntimeError(f"Expected exactly two complete pi reports, got {len(rows)}")
    for sample, hit, whole, fraction in rows:
        count, inside = int(sample), int(hit)
        estimate = int(whole) * 1000000 + int(fraction)
        if count < 1000 or not 0 <= inside <= count:
            raise RuntimeError("Invalid per-window sample/hit counters")
        expected = 4000000 * inside // count
        if estimate != expected or not 2500000 < estimate < 3800000:
            raise RuntimeError(f"Pi calculation wrong: got {estimate}, expected {expected}")
    print("PASS: both pi values match their per-window integer hit/sample ratios")


if __name__ == "__main__":
    main()
