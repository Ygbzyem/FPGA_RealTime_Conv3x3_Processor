"""
run_sim.py - one-command regression for both architectures (Vivado xsim)
=============================================================================
  0. core unit test tb/tb_conv_core.v: kernel_regs + both 9-DSP cores,
     36 kernels, bit-exact + fixed latency            (skip: --skip-core)
  For every image size and both cores (adder tree, systolic array):
  1. generate test vectors with the golden model   (tb/vectors/<W>x<H>/)
  2. compile + run the self-checking testbench     (xvlog / xelab / xsim)
  3. re-check every RTL output file with the golden model in Python
     (strict 100 % bit-exact, result appended to verification_logs)

Run from anywhere:   python scripts/run_sim.py
Options:             python scripts/run_sim.py --sizes 64x64 37x23 --gap 20
                     python scripts/run_sim.py --vivado-bin "C:/Xilinx/Vivado/2023.2/bin"
                     python scripts/run_sim.py --sim iverilog   (Icarus instead)
Requires: python3 + numpy, Vivado (xvlog/xelab/xsim), see scripts/sim_tools.py
Simulator work folders: build/sim/<test>/ (xsim.dir, xvlog/xelab/xsim.log)
=============================================================================
"""

import argparse
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sim_tools import BUILD, ROOT, add_sim_args, check_simulator, simulate  # noqa: E402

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

# core unit test: only the core files (the top_module.v files are not needed)
CORE_TB_SOURCES = [
    "tb/tb_conv_core.v",
    "RTL/common/kernel_regs.v",
    "RTL/systolic_aray/systolic_pe.v",
    "RTL/systolic_aray/shift_delay.v",
    "RTL/systolic_aray/conv3x3_systolic.v",
    "RTL/adder_tree/conv3x3_adder_tree.v",
]


def show(out, prefixes):
    lines = [l for l in out.splitlines() if l.lstrip().startswith(prefixes)]
    print("\n".join("    " + l.strip() for l in lines))


def run_core_tb(tools):
    print("\n=== core unit test (tb_conv_core: kernel_regs + both cores) ===")
    ok, out = simulate(tools, [ROOT / s for s in CORE_TB_SOURCES], "tb_conv_core",
                       BUILD / "tb_conv_core")
    show(out, ("windows in", "systolic", "adder tree", "latency errors", "TEST", "ERROR"))
    if not ok or "TEST PASSED" not in out:
        if not ok:
            print(out)
        return 1
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--sizes", nargs="+", default=["64x64", "128x128", "256x256", "37x23"])
    ap.add_argument("--gap", type=int, default=10, help="percent of idle input cycles")
    ap.add_argument("--no-log", action="store_true")
    ap.add_argument("--skip-core", action="store_true", help="skip tb_conv_core")
    add_sim_args(ap)
    a = ap.parse_args()

    tools = check_simulator(a.sim, a.vivado_bin)
    failures = 0 if a.skip_core else run_core_tb(tools)

    for size in a.sizes:
        W, H = (int(x) for x in size.lower().split("x"))
        vec = f"tb/vectors/{W}x{H}"
        src = ["--input-hex", INPUT_HEX[(W, H)]] if (W, H) in INPUT_HEX else ["--pattern", "random"]
        r = subprocess.run([str(c) for c in [sys.executable, GOLDEN, "gen", "--width", W, "--height", H,
                                             "--out", vec, *src]],
                           cwd=ROOT, capture_output=True, text=True)
        print("\n  " + r.stdout.strip())
        if r.returncode:
            print(r.stderr); return 1

        for arch, arch_name in ARCHS.items():
            print(f"\n=== {W}x{H} - {arch_name} ===")
            rtl = sorted((ROOT / "RTL" / "common").glob("*.v")) + sorted((ROOT / "RTL" / arch).glob("*.v"))
            ok, out = simulate(
                tools, [ROOT / "tb" / "testbench_top.v", *rtl], "tb_top_module",
                BUILD / f"{arch}_{W}x{H}",
                generics={"IMG_W": W, "IMG_H": H, "MAX_WIDTH": max(W, 64), "GAP_PCT": a.gap},
                # absolute path: the simulator runs in build/sim/<test>/
                plusargs={"DATA_DIR": (ROOT / vec).as_posix()})
            show(out, ("[", "ERROR"))
            if not ok or "ALL TESTS PASSED" not in out:
                if not ok:
                    print(out)
                failures += 1
                continue

            for f in FILTERS:
                for p in PADS:
                    out_hex = f"{vec}/output_{f}_{p}.hex"
                    cmd = [sys.executable, GOLDEN, "compare", "--width", W, "--height", H,
                           "--input-hex", f"{vec}/input.hex", "--rtl-hex", out_hex,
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
