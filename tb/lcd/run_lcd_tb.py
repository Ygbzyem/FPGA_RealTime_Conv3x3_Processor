"""Run tb_ili9488_spi_ctrl.v with Vivado xsim (default) and report PASS/FAIL.

Usage (from any folder):
    python tb/lcd/run_lcd_tb.py
    python tb/lcd/run_lcd_tb.py --vivado-bin "C:/Xilinx/Vivado/2020.2/bin"
The simulator runs in build/sim/lcd_ili9488/ (xsim.dir and logs stay there).
"""
import argparse
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
from sim_tools import BUILD, add_sim_args, check_simulator, simulate  # noqa: E402

SOURCES = [
    ROOT / "tb" / "lcd" / "tb_ili9488_spi_ctrl.v",
    ROOT / "RTL" / "lcd" / "ili9488_spi_ctrl.v",
    ROOT / "RTL" / "axi_wrapper" / "sync_fifo.v",
]


def main():
    ap = argparse.ArgumentParser()
    add_sim_args(ap)
    args = ap.parse_args()
    tools = check_simulator(args.sim, args.vivado_bin)

    ok, out = simulate(tools, SOURCES, "tb_ili9488_spi_ctrl", BUILD / "lcd_ili9488")
    lines = [l.strip() for l in out.splitlines()
             if l.strip().startswith(("T1", "T2", "T3", "T4", "T5", "T6",
                                      "bytes", "TEST", "ERROR"))]
    print("\n".join("    " + l for l in lines) if lines else out)
    passed = ok and "TEST PASSED" in out
    if not ok:
        print(out)
    print("PASS" if passed else "FAIL")
    sys.exit(0 if passed else 1)


if __name__ == "__main__":
    main()
