"""
=============================================================================
compare_my_image.py
-----------------------------------------------------------------------------
Check the RTL output files written by the testbench (ModelSim or Icarus)
against the golden model: 100 % bit-exact, no offset, no threshold.

Run from the repository root AFTER the simulation:

    python golden_model/compare_my_image.py --size 64x64 --arch "Adder Tree"

It compares tb/vectors/<size>/output_<filter>_<pad>.hex for the 2 filters
(sharpen, blur) x 2 paddings (zero, replicate) and appends the results to
golden_model/verification_logs/verification_log.csv.
(For the full automatic regression with Icarus: python scripts/run_sim.py)
=============================================================================
"""

import argparse
import sys
from pathlib import Path

import golden_model as gm

ROOT = Path(__file__).resolve().parent.parent


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--size", default="64x64", help="WxH, e.g. 64x64 or 37x23")
    ap.add_argument("--arch", default="Adder Tree", help="label for the log")
    ap.add_argument("--vectors", help="vector folder (default tb/vectors/<size>)")
    a = ap.parse_args()

    W, H = (int(x) for x in a.size.lower().split("x"))
    vec = Path(a.vectors) if a.vectors else ROOT / "tb" / "vectors" / f"{W}x{H}"
    fails = 0
    for filt in gm.PRESETS:
        for pad in gm.PAD_MODES:
            fails += gm.main(["compare", "--width", str(W), "--height", str(H),
                              "--input-hex", str(vec / "input.hex"),
                              "--rtl-hex", str(vec / f"output_{filt}_{pad}.hex"),
                              "--filter", filt, "--pad", pad,
                              "--label", f"{W}x{H}", "--arch", a.arch, "--log"])
    print("\nRESULT:", "PASS - RTL is 100 % bit-exact with the golden model" if fails == 0
          else f"FAIL - {fails} case(s) differ, see the *.diff.png files in {vec}")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
