"""
run_image.py - run your own image through the RTL (Vivado xsim) and look at it
=============================================================================
    python scripts/run_image.py my_photo.jpg
    python scripts/run_image.py my_photo.jpg --size 200x150 --arch adder_tree

1. converts the image to 8-bit grayscale, resized to --size (default: keeps
   the aspect ratio, longest side 256 px), and writes input.hex + the golden
   expected_<filter>_<pad>.hex files (golden_model.py gen --image)
2. simulates top_module (sharpen / blur x zero / replicate padding, two
   back-to-back frames each) with the self-checking testbench; every output
   pixel is compared with the golden model (100 % bit-exact)
3. converts all .hex files to .png and builds preview.png

Results: build/image_test/<image name>_<W>x<H>/<arch>/
           preview.png            input + the 4 RTL outputs, "OK" if bit-exact
           output_<filter>_<pad>.png / .hex     RTL results
           expected_<filter>_<pad>.png / .hex   golden model
           input.png / input.hex  the grayscale image that was simulated
Options: --arch systolic_aray | adder_tree | both (default systolic_aray),
         --gap <percent idle input cycles>, --sim / --vivado-bin as run_sim.py
Requires: numpy + Pillow, Vivado xsim.
=============================================================================
"""

import argparse
import re
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parent / "hex_to_image"))
from sim_tools import BUILD, ROOT, add_sim_args, check_simulator, simulate  # noqa: E402
from hex_to_png import make_previews  # noqa: E402
from PIL import Image  # noqa: E402

GOLDEN = ROOT / "golden_model" / "golden_model.py"
ARCHS = ("systolic_aray", "adder_tree")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("image", help="any image file (png, jpg, bmp, ...)")
    ap.add_argument("--size", help="WxH after resizing (default: longest side 256)")
    ap.add_argument("--arch", choices=ARCHS + ("both",), default="systolic_aray")
    ap.add_argument("--gap", type=int, default=10, help="percent of idle input cycles")
    add_sim_args(ap)
    a = ap.parse_args()

    img_path = Path(a.image).resolve()
    if a.size:
        W, H = (int(x) for x in a.size.lower().split("x"))
    else:
        w0, h0 = Image.open(img_path).size
        k = 256 / max(w0, h0)
        W, H = max(3, round(w0 * k)), max(3, round(h0 * k))
    if not (3 <= W <= 4095 and 3 <= H <= 4095):
        sys.exit("size must be between 3x3 and 4095x4095")

    tools = check_simulator(a.sim, a.vivado_bin)
    name = re.sub(r"[^A-Za-z0-9_-]+", "_", img_path.stem).strip("_") or "image"   # safe for xsim
    out_root = ROOT / "build" / "image_test" / f"{name}_{W}x{H}"
    failures = 0
    for arch in (ARCHS if a.arch == "both" else (a.arch,)):
        out = out_root / arch
        r = subprocess.run([sys.executable, str(GOLDEN), "gen", "--width", str(W), "--height", str(H),
                            "--image", str(img_path), "--out", str(out)],
                           cwd=ROOT, capture_output=True, text=True)
        print("  " + (r.stdout.strip() or r.stderr.strip()))
        if r.returncode:
            return 1

        print(f"\n=== {img_path.name} {W}x{H} - {arch} ===")
        rtl = sorted((ROOT / "RTL" / "common").glob("*.v")) + sorted((ROOT / "RTL" / arch).glob("*.v"))
        ok, log = simulate(
            tools, [ROOT / "tb" / "testbench_64x64.v", *rtl], "tb_top_module",
            BUILD / f"image_{arch}",
            generics={"IMG_W": W, "IMG_H": H, "MAX_WIDTH": max(W, 64), "GAP_PCT": a.gap},
            plusargs={"DATA_DIR": out.as_posix()})
        print("\n".join("    " + l.strip() for l in log.splitlines() if l.lstrip().startswith(("[", "ERROR"))))
        if not ok or "ALL TESTS PASSED" not in log:
            if not ok:
                print(log)
            failures += 1
        make_previews(out, f"{W}x{H}", verbose=False)

    print("\n" + ("PASS" if failures == 0 else f"{failures} FAILURE(S)") + f" - results in {out_root}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
