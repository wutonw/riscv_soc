"""Short XSim test of the board Square animation image, top, PLL and physical UART."""
from pathlib import Path
import json
import re
import subprocess
import sys

from xsim_runner import XSimProject

ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    baud = 1000000
    subprocess.run([sys.executable, str(ROOT / "firmware/square_anim/build.py"),
                    "--smoke", "--uart-baud", str(baud),
                    "--frame-cycles", "100000", "--width", "32", "--height", "12"], check=True)
    image = ROOT / "firmware/square_anim/build/smoke"
    manifest = json.loads((image / "manifest.json").read_text())
    project = XSimProject(ROOT / "tb/build/square_anim")
    wrapper = project.build / "configured_tb.sv"
    wrapper.write_text(
        f'`define TB_ROM_FILE "{(image / "square_anim.hex").as_posix()}"\n'
        f"`define TB_FAIL_PC 32'h{manifest['symbols']['square_fail_park']:08x}\n"
        f"`define TB_UART_BAUD {baud}\n"
        "`define TB_WIDTH 32\n"
        "`define TB_HEIGHT 12\n"
        f'`include "{(ROOT / "tb/square_anim_top_tb.sv").as_posix()}"\n', encoding="ascii")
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
    project.command("xelab", ["--relax", *libraries, "-s", "square_anim_top_tb_snapshot",
                    "work.square_anim_top_tb", "work.glbl"], "square_anim_elaborate.log")
    project.elaborated.add("square_anim_top_tb")
    output = project.simulate("square_anim_top_tb", [],
                              "PASS: Square frame, UART and LED at 100MHz", stream=True)
    print("PASS: Square animation top-level UART frame verified")


if __name__ == "__main__":
    main()

