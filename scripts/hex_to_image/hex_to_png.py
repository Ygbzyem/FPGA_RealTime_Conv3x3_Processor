"""
hex_to_png.py - turn the simulation .hex files into images you can look at
=============================================================================
Converts every *.hex in a vector folder (input.hex, expected_*.hex,
output_*.hex written by the testbench) to a PNG, and builds preview.png:

    row 1: input | output sharpen/zero | sharpen/replicate | blur/zero | blur/replicate
    (each output tile is the RTL result; a red frame means it differs from
     the golden model)

Run from the repository root after a simulation:
    python scripts/hex_to_image/hex_to_png.py tb/vectors/64x64
    python scripts/hex_to_image/hex_to_png.py tb/vectors/37x23 --scale 4
The size is read from the folder name (<W>x<H>) or given with --size WxH.
Needs numpy + Pillow.
=============================================================================
"""

import argparse
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

CASES = ("sharpen_zero", "sharpen_replicate", "blur_zero", "blur_replicate")


def load(path, W, H):
    vals = [int(t, 16) for t in path.read_text().split()]
    if len(vals) != W * H:
        print(f"  warning: {path.name} has {len(vals)} pixels, expected {W * H}")
        vals = (vals + [0] * (W * H))[:W * H]
    return np.array(vals, dtype=np.uint8).reshape(H, W)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("folder", help="vector folder, e.g. tb/vectors/64x64")
    ap.add_argument("--scale", type=int, default=0, help="zoom of preview tiles (default: auto)")
    ap.add_argument("--size", help="WxH (default: taken from the folder name)")
    a = ap.parse_args()
    return make_previews(Path(a.folder), a.size, a.scale)


def make_previews(folder, size=None, scale=0, verbose=True):
    folder = Path(folder)
    W, H = (int(x) for x in (size or folder.name).lower().split("x"))
    for hx in sorted(folder.glob("*.hex")):
        Image.fromarray(load(hx, W, H), mode="L").save(hx.with_suffix(".png"))
        if verbose:
            print(f"  {hx.with_suffix('.png')}")

    scale = scale or max(1, 256 // max(W, H))
    tiles = [("input", folder / "input.hex", None)]
    tiles += [(c, folder / f"output_{c}.hex", folder / f"expected_{c}.hex") for c in CASES]
    tw, th, pad, label = W * scale, H * scale, 8, 16
    sheet = Image.new("RGB", (len(tiles) * (tw + pad) + pad, th + 2 * pad + label), "white")
    draw = ImageDraw.Draw(sheet)
    for i, (name, hx, exp) in enumerate(tiles):
        x = pad + i * (tw + pad)
        if not hx.exists():
            draw.text((x, pad), f"{name}: missing", fill="black")
            continue
        img = load(hx, W, H)
        sheet.paste(Image.fromarray(img, mode="L").resize((tw, th), Image.NEAREST).convert("RGB"),
                    (x, pad + label))
        text = name
        if exp is not None and exp.exists():
            bad = int(np.count_nonzero(img != load(exp, W, H)))
            text += "  OK" if bad == 0 else f"  {bad} px differ"
            if bad:
                draw.rectangle([x - 2, pad + label - 2, x + tw + 1, pad + label + th + 1], outline="red", width=2)
        draw.text((x, pad), text, fill="black")
    out = folder / "preview.png"
    sheet.save(out)
    print(f"  {out}  <- open this one")
    return 0


if __name__ == "__main__":
    sys.exit(main())
