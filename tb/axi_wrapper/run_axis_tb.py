"""Generate stimulus for tb_conv3x3_axis_top.v, run it with Vivado xsim
(default) and report PASS/FAIL.

Usage (from any folder):
    python tb/axi_wrapper/run_axis_tb.py                            # core_model.v
    python tb/axi_wrapper/run_axis_tb.py --rtl RTL/systolic_aray    # real core
    python tb/axi_wrapper/run_axis_tb.py --rtl RTL/adder_tree --sim iverilog
The simulator runs in build/sim/axis_<core>/ (frames_*.hex are written there).
"""
import argparse
import glob
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, os.path.join(ROOT, "sw", "host"))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
from conv3x3_golden import KERNELS, conv3x3, pack_kernel_regs  # noqa: E402
from sim_tools import BUILD, add_sim_args, check_simulator, simulate  # noqa: E402

rng = np.random.default_rng(2026)

# (W, H, kernel, shift, bias, border, ctrl_bits)
# ctrl: bit0 irq_en, bit1 border (filled in below), bit2 tlast_line
random_k = rng.integers(-128, 128, size=(3, 3)).tolist()
FRAMES = [
    (64, 64, *KERNELS["sharpen"],  "zero",      0b000),
    (17, 5,  random_k, 7, -1234,   "replicate", 0b101),
    (40, 23, *KERNELS["gaussian"], "replicate", 0b000),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--rtl", help="folder with the real top_module.v core "
                                  "(default: behavioural core_model.v)")
    add_sim_args(ap)
    args = ap.parse_args()
    tools = check_simulator(args.sim, args.vivado_bin)

    cfg, pin, pexp = [], [], []
    for (w, h, k, s, b, border, ctrl) in FRAMES:
        img = rng.integers(0, 256, size=(h, w), dtype=np.uint8)
        out = conv3x3(img, k, s, b, border)
        k0, k1, k2 = pack_kernel_regs(k)
        ctrl |= (border == "replicate") << 1
        cfg += [w, h, k0, k1, k2, s, b & 0xFFFF, ctrl]
        pin += img.flatten().tolist()
        pexp += out.flatten().tolist()

    max_tot = 3 * 64 * 64                     # MAX_TOT in the testbench
    assert len(pin) <= max_tot
    pin += [0] * (max_tot - len(pin))
    pexp += [0] * (max_tot - len(pexp))

    work = BUILD / ("axis_" + (os.path.basename(os.path.normpath(args.rtl))
                               if args.rtl else "core_model"))
    work.mkdir(parents=True, exist_ok=True)
    # the testbench reads these with relative paths -> simulator cwd = work
    with open(work / "frames_cfg.hex", "w") as f:
        f.writelines(f"{v:08x}\n" for v in cfg)
    with open(work / "frames_in.hex", "w") as f:
        f.writelines(f"{v:02x}\n" for v in pin)
    with open(work / "frames_exp.hex", "w") as f:
        f.writelines(f"{v:02x}\n" for v in pexp)

    srcs = sorted(glob.glob(os.path.join(ROOT, "RTL", "axi_wrapper", "*.v")))
    if args.rtl:
        srcs += sorted(glob.glob(os.path.join(ROOT, args.rtl, "*.v")))
        srcs += sorted(glob.glob(os.path.join(ROOT, "RTL", "common", "*.v")))
    else:
        srcs.append(os.path.join(HERE, "core_model.v"))
    srcs.append(os.path.join(HERE, "tb_conv3x3_axis_top.v"))

    ok, out = simulate(tools, srcs, "tb_conv3x3_axis_top", work)
    print(out)
    sys.exit(0 if ok and "[PASS]" in out else 1)


if __name__ == "__main__":
    main()
