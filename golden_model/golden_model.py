"""
=============================================================================
GOLDEN MODEL - FPGA RealTime Conv3x3 Processor
=============================================================================
Bit-exact software model of the RTL pipeline:

    frame_ctrl + line_buffer + window_3x3 (zero / replicate padding)
    -> 3x3 multiply-accumulate -> (sum + bias) >>> shift -> clip [0, 255]

The output image has EXACTLY the same size as the input (W x H), in raster
order. There is no offset search and no pass threshold any more: the RTL
must match the golden output 100 %, pixel by pixel, including the borders.

Kernel presets (identical to the current RTL):
    sharpen : [[0,-1,0],[-1,5,-1],[0,-1,0]], shift 0, bias 0
    blur    : all 114, shift 10, bias 0    (= (sum * 114) >>> 10 ~ sum / 9)
A runtime kernel is described by (kernel[3][3] signed 8-bit, shift, bias):
    y = min(255, max(0, (sum(kernel * window) + bias) >> shift))
">>" is an arithmetic shift (floor), same as Verilog ">>>" on signed values.

Usage (run from the repository root):
    # 1) make test vectors (input + expected outputs) for the testbench
    python golden_model/golden_model.py gen --input-hex results/64x64/adder_tree/input_data_64.hex --width 64 --height 64 --out tb/vectors/64x64
    python golden_model/golden_model.py gen --pattern random --width 37 --height 23 --out tb/vectors/37x23

    # 2) compare an RTL output file with the golden output (strict)
    python golden_model/golden_model.py compare --input-hex tb/vectors/64x64/input.hex --width 64 --height 64 \
        --rtl-hex tb/vectors/64x64/output_sharpen_zero.hex --filter sharpen --pad zero --label 64x64_adder --arch "Adder Tree"
=============================================================================
"""

from __future__ import annotations

import argparse
import csv
import datetime
import sys
from dataclasses import dataclass
from pathlib import Path

import numpy as np

try:
    from PIL import Image
    HAVE_PIL = True
except ImportError:  # PIL is only needed for images, not for hex vectors
    HAVE_PIL = False


# =============================================================================
# 1. KERNEL DESCRIPTION
# =============================================================================

@dataclass(frozen=True)
class KernelConfig:
    weights: tuple          # 3x3, signed 8-bit, row-major (w1=p11 ... w9=p33)
    shift: int = 0          # arithmetic right shift after the sum (0..15)
    bias: int = 0           # signed 16-bit, added before the shift

    def array(self) -> np.ndarray:
        k = np.array(self.weights, dtype=np.int64).reshape(3, 3)
        if k.min() < -128 or k.max() > 127:
            raise ValueError("kernel weights must be signed 8-bit (-128..127)")
        return k


PRESETS = {
    "sharpen": KernelConfig(weights=(0, -1, 0, -1, 5, -1, 0, -1, 0), shift=0, bias=0),
    "blur":    KernelConfig(weights=(114,) * 9, shift=10, bias=0),
}

PAD_MODES = ("zero", "replicate")


# =============================================================================
# 2. GOLDEN CONVOLUTION (vectorised, integer only)
# =============================================================================

def pad_image(img: np.ndarray, pad: str) -> np.ndarray:
    """Pad 1 pixel on every side, same rule as window_3x3.v."""
    if pad == "zero":
        return np.pad(img, 1, mode="constant", constant_values=0)
    if pad == "replicate":
        return np.pad(img, 1, mode="edge")
    raise ValueError(f"unknown pad mode '{pad}' (use zero or replicate)")


def conv3x3(img: np.ndarray, cfg: KernelConfig, pad: str = "zero") -> np.ndarray:
    """Return the W x H uint8 output image, bit-exact with the RTL."""
    img = np.asarray(img, dtype=np.int64)
    H, W = img.shape
    k = cfg.array()
    p = pad_image(img, pad)
    acc = np.zeros((H, W), dtype=np.int64)
    for dr in range(3):
        for dc in range(3):
            acc += k[dr, dc] * p[dr:dr + H, dc:dc + W]
    acc = (acc + cfg.bias) >> cfg.shift          # floor shift = Verilog >>>
    return np.clip(acc, 0, 255).astype(np.uint8)


# =============================================================================
# 3. HEX I/O (one 2-digit hex pixel per line, raster order)
# =============================================================================

def save_hex(img: np.ndarray, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w") as f:
        for v in np.asarray(img, dtype=np.uint8).ravel():
            f.write(f"{int(v):02X}\n")


def load_hex(path: Path) -> np.ndarray:
    vals = []
    with open(path) as f:
        for line in f:
            s = line.strip()
            if not s or s.startswith("//"):
                continue
            if "x" in s.lower() and not all(c in "0123456789abcdefABCDEF" for c in s):
                raise ValueError(f"{path}: X/Z value '{s}' in RTL output")
            vals.append(int(s, 16))
    return np.array(vals, dtype=np.int64)


def load_hex_image(path: Path, W: int, H: int) -> np.ndarray:
    vals = load_hex(path)
    if vals.size != W * H:
        raise ValueError(f"{path}: {vals.size} pixels, expected {W}x{H} = {W * H}")
    return vals.reshape(H, W).astype(np.uint8)


# =============================================================================
# 4. TEST PATTERNS
# =============================================================================

def make_pattern(name: str, W: int, H: int) -> np.ndarray:
    rng = np.random.default_rng(42)
    if name == "random":
        return rng.integers(0, 256, size=(H, W), dtype=np.uint8)
    if name == "gradient":
        return ((np.arange(W)[None, :] * 7 + np.arange(H)[:, None] * 13) % 256).astype(np.uint8)
    if name == "checkerboard":
        return ((np.indices((H, W)).sum(axis=0) % 2) * 255).astype(np.uint8)
    if name == "corners":
        img = np.zeros((H, W), dtype=np.uint8)
        img[0, 0] = img[0, -1] = img[-1, 0] = img[-1, -1] = 255
        return img
    if name == "all_max":
        return np.full((H, W), 255, dtype=np.uint8)
    raise ValueError(f"unknown pattern '{name}'")


# =============================================================================
# 5. STRICT COMPARISON
# =============================================================================

def compare(golden: np.ndarray, rtl: np.ndarray, max_report: int = 10) -> dict:
    """Pixel-by-pixel, no offset, no threshold. PASS only if 100 % equal."""
    H, W = golden.shape
    diff = np.abs(golden.astype(np.int64) - rtl.astype(np.int64))
    bad = np.argwhere(diff != 0)
    mse = float(np.mean(diff.astype(np.float64) ** 2))
    psnr = float("inf") if mse == 0 else 10 * np.log10(255.0 ** 2 / mse)
    return {
        "pixels": W * H,
        "mismatches": int(bad.shape[0]),
        "max_abs_err": int(diff.max()) if diff.size else 0,
        "psnr_db": psnr,
        "first_mismatches": [(int(r), int(c), int(golden[r, c]), int(rtl[r, c]))
                             for r, c in bad[:max_report]],
        "PASS": bad.shape[0] == 0,
    }


def save_diff_png(golden: np.ndarray, rtl: np.ndarray, path: Path) -> None:
    if not HAVE_PIL:
        return
    diff = np.abs(golden.astype(np.int16) - rtl.astype(np.int16)).astype(np.uint8)
    path.parent.mkdir(parents=True, exist_ok=True)
    Image.fromarray(diff, mode="L").save(path)


def log_result(res: dict, label: str, arch: str, filt: str, pad: str,
               log_dir: Path = Path(__file__).parent / "verification_logs") -> None:
    log_dir.mkdir(parents=True, exist_ok=True)
    csv_path = log_dir / "verification_log.csv"
    new = not csv_path.exists()
    with open(csv_path, "a", newline="") as f:
        w = csv.writer(f)
        if new:
            w.writerow(["timestamp", "run_label", "architecture", "filter", "pad",
                        "pixels", "mismatches", "max_abs_err", "psnr_db", "result"])
        w.writerow([datetime.datetime.now().isoformat(timespec="seconds"), label, arch,
                    filt, pad, res["pixels"], res["mismatches"], res["max_abs_err"],
                    f"{res['psnr_db']:.2f}", "PASS" if res["PASS"] else "FAIL"])


# =============================================================================
# 6. COMMAND LINE
# =============================================================================

def cmd_gen(a) -> int:
    W, H = a.width, a.height
    if a.input_hex:
        img = load_hex_image(Path(a.input_hex), W, H)
    elif a.image:
        if not HAVE_PIL:
            sys.exit("Pillow is required for --image")
        img = np.array(Image.open(a.image).convert("L").resize((W, H)), dtype=np.uint8)
    else:
        img = make_pattern(a.pattern, W, H)
    out = Path(a.out)
    save_hex(img, out / "input.hex")
    for filt, cfg in PRESETS.items():
        for pad in PAD_MODES:
            save_hex(conv3x3(img, cfg, pad), out / f"expected_{filt}_{pad}.hex")
    print(f"[gen] {W}x{H} vectors written to {out}/ (input.hex + {len(PRESETS) * len(PAD_MODES)} expected files)")
    return 0


def cmd_compare(a) -> int:
    W, H = a.width, a.height
    img = load_hex_image(Path(a.input_hex), W, H)
    golden = conv3x3(img, PRESETS[a.filter], a.pad)
    rtl = load_hex_image(Path(a.rtl_hex), W, H)
    res = compare(golden, rtl)
    status = "PASS" if res["PASS"] else "FAIL"
    print(f"[{status}] {a.label} {a.arch} {a.filter}/{a.pad}: "
          f"{res['pixels'] - res['mismatches']}/{res['pixels']} pixels bit-exact, "
          f"max err {res['max_abs_err']}, PSNR {res['psnr_db']:.2f} dB")
    for r, c, g, v in res["first_mismatches"]:
        print(f"    mismatch at (row {r}, col {c}): golden {g:3d}  rtl {v:3d}")
    if not res["PASS"]:
        save_diff_png(golden, rtl, Path(a.rtl_hex).with_suffix(".diff.png"))
    if a.log:
        log_result(res, a.label, a.arch, a.filter, a.pad)
    return 0 if res["PASS"] else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Bit-exact golden model for the 3x3 convolution RTL")
    sub = ap.add_subparsers(dest="cmd", required=True)

    g = sub.add_parser("gen", help="write input.hex + expected_<filter>_<pad>.hex")
    g.add_argument("--width", type=int, required=True)
    g.add_argument("--height", type=int, required=True)
    src = g.add_mutually_exclusive_group()
    src.add_argument("--input-hex")
    src.add_argument("--image")
    src.add_argument("--pattern", default="random",
                     choices=["random", "gradient", "checkerboard", "corners", "all_max"])
    g.add_argument("--out", required=True)
    g.set_defaults(func=cmd_gen)

    c = sub.add_parser("compare", help="strict compare of an RTL output hex with the golden model")
    c.add_argument("--width", type=int, required=True)
    c.add_argument("--height", type=int, required=True)
    c.add_argument("--input-hex", required=True)
    c.add_argument("--rtl-hex", required=True)
    c.add_argument("--filter", choices=list(PRESETS), required=True)
    c.add_argument("--pad", choices=PAD_MODES, required=True)
    c.add_argument("--label", default="run")
    c.add_argument("--arch", default="")
    c.add_argument("--log", action="store_true", help="append the result to verification_logs/verification_log.csv")
    c.set_defaults(func=cmd_compare)

    a = ap.parse_args(argv)
    return a.func(a)


if __name__ == "__main__":
    sys.exit(main())
