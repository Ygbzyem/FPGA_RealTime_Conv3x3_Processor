"""
run_sim.py - one-command regression for both architectures (Icarus Verilog)
=============================================================================
For every image size and both cores (adder tree, systolic array):
  1. generate test vectors with the golden model   (tb/vectors/<W>x<H>/)
  2. compile + run the self-checking testbench     (iverilog / vvp)
  3. re-check every RTL output file with the golden model in Python
     (strict 100 % bit-exact, result appended to verification_logs)

Run from anywhere:   python scripts/run_sim.py
Options:             python scripts/run_sim.py --sizes 64x64 37x23 --gap 20
Requires: python3 + numpy, iverilog/vvp on PATH (ModelSim users: see README).
=============================================================================
"""

import argparse
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
GOLDEN = ROOT / "golden_model" / "golden_model.py"
ARCHS = {"adder_tree": "Adder Tree", "systolic_aray": "Systolic Array"}
FILTERS = ("sharpen", "blur")
PADS = ("zero", "replicate")

# real test image for the standard sizes, random pattern for the others
INPUT_HEX = {
    (64, 64): "results/64x64/adder_tree/input_data_64.hex",
    (128, 128): "results/128x128/adder_tree/input_data_128.hex",
    (256, 256): "results/256x256/adder_tree/input_data_256.hex",
}


def run(cmd):
    print("  $ " + " ".join(str(c) for c in cmd))
    return subprocess.run([str(c) for c in cmd], cwd=ROOT, capture_output=True, text=True)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sizes", nargs="+", default=["64x64", "128x128", "256x256", "37x23"])
    ap.add_argument("--gap", type=int, default=10, help="percent of idle input cycles")
    ap.add_argument("--no-log", action="store_true")
    a = ap.parse_args()

    if not shutil.which("iverilog"):
        sys.exit("iverilog not found on PATH")

    failures = 0
    for size in a.sizes:
        W, H = (int(x) for x in size.lower().split("x"))
        vec = f"tb/vectors/{W}x{H}"
        src = ["--input-hex", INPUT_HEX[(W, H)]] if (W, H) in INPUT_HEX else ["--pattern", "random"]
        r = run([sys.executable, GOLDEN, "gen", "--width", W, "--height", H, "--out", vec, *src])
        print("  " + r.stdout.strip())
        if r.returncode:
            print(r.stderr); return 1

        for arch, arch_name in ARCHS.items():
            print(f"\n=== {W}x{H} - {arch_name} ===")
            vvp = ROOT / f"sim_{arch}_{W}x{H}.vvp"
            rtl = sorted((ROOT / "RTL" / "common").glob("*.v")) + sorted((ROOT / "RTL" / arch).glob("*.v"))
            r = run(["iverilog", "-g2005", "-o", vvp,
                     "-P", f"tb_top_module.IMG_W={W}", "-P", f"tb_top_module.IMG_H={H}",
                     "-P", f"tb_top_module.MAX_WIDTH={max(W, 64)}", "-P", f"tb_top_module.GAP_PCT={a.gap}",
                     "tb/testbench_64x64.v", *[p.relative_to(ROOT) for p in rtl]])
            if r.returncode:
                print(r.stdout, r.stderr); failures += 1; continue
            r = run(["vvp", "-n", vvp, f"+DATA_DIR={vec}"])
            vvp.unlink(missing_ok=True)
            print("\n".join("    " + l for l in r.stdout.splitlines() if l.startswith(("[", "  ERROR"))))
            if "ALL TESTS PASSED" not in r.stdout:
                failures += 1

            for f in FILTERS:
                for p in PADS:
                    out = f"{vec}/output_{f}_{p}.hex"
                    cmd = [sys.executable, GOLDEN, "compare", "--width", W, "--height", H,
                           "--input-hex", f"{vec}/input.hex", "--rtl-hex", out,
                           "--filter", f, "--pad", p, "--label", f"{W}x{H}_{arch}", "--arch", arch_name]
                    if not a.no_log:
                        cmd.append("--log")
                    r = subprocess.run([str(c) for c in cmd], cwd=ROOT, capture_output=True, text=True)
                    print("    " + (r.stdout.strip() or r.stderr.strip()).replace("\n", "\n    "))
                    failures += r.returncode != 0

    print("\n" + ("ALL PASS" if failures == 0 else f"{failures} FAILURE(S)"))
    return 0 if failures == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
