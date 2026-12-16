"""PC client for the conv3x3 accelerator running on the EBAZ4205 board.

Reads any image (PNG, JPG, BMP, ...), sends it and a 3x3 kernel to the board
over TCP, receives the filtered image and shows
    original | FPGA result | golden model | |FPGA - golden|
side by side, with a bit-exact check and the measured hardware time.

Examples
    python conv_client.py --image photo.jpg --kernel sobel_x --ip 192.168.1.10
    python conv_client.py --image photo.jpg --kernel "0,-1,0,-1,5,-1,0,-1,0" --border replicate
    python conv_client.py --image photo.jpg --kernel gaussian --color rgb --save out.png
    python conv_client.py --image photo.jpg --kernel edge --sim      # no board, golden only
    python conv_client.py --list-kernels

Requires: numpy, pillow, matplotlib (pip install -r requirements.txt)
"""
import argparse
import socket
import struct
import sys
import time

import numpy as np
from PIL import Image

from conv3x3_golden import KERNELS, check_params, conv3x3

REQ_FMT = "<4sHHHHBBh9b7x"     # 32-byte request header
RSP_FMT = "<4siII"             # 16-byte response header
PL_CLK_HZ = 100e6              # FCLK0 of the block design
MAX_W, MAX_H = 2048, 4095


def parse_kernel(text, shift, bias):
    """Preset name or 9 comma-separated integers. Returns (k, shift, bias)."""
    if text in KERNELS:
        k, s, b = KERNELS[text]
        return k, (s if shift is None else shift), (b if bias is None else bias)
    vals = [int(v) for v in text.replace(";", ",").split(",") if v.strip()]
    if len(vals) != 9:
        raise SystemExit("kernel must be a preset name or 9 comma-separated integers")
    k = [vals[0:3], vals[3:6], vals[6:9]]
    return k, (shift or 0), (bias or 0)


def load_image(path, color, resize):
    img = Image.open(path)
    img = img.convert("RGB" if color == "rgb" else "L")
    if resize:
        w, h = (int(v) for v in resize.lower().split("x"))
        img = img.resize((w, h), Image.BILINEAR)
    if img.width > MAX_W or img.height > MAX_H:
        scale = min(MAX_W / img.width, MAX_H / img.height)
        img = img.resize((int(img.width * scale), int(img.height * scale)), Image.BILINEAR)
        print(f"[info] image scaled to {img.width}x{img.height} (hardware limit {MAX_W}x{MAX_H})")
    arr = np.asarray(img, dtype=np.uint8)
    return arr if arr.ndim == 3 else arr[:, :, None]          # (H, W, C)


def recv_exact(sock, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = sock.recv(min(1 << 20, n - len(buf)))
        if not chunk:
            raise ConnectionError("board closed the connection")
        buf += chunk
    return bytes(buf)


def run_on_board(ip, port, planes, kernel, shift, bias, border, timeout):
    """planes: (C, H, W) uint8. Returns (planes_out, cycles, wall_seconds)."""
    c, h, w = planes.shape
    flat_k = [int(v) for row in kernel for v in row]
    hdr = struct.pack(REQ_FMT, b"C3X3", 1, 1 if border == "replicate" else 0,
                      w, h, c, shift, bias, *flat_k)
    t0 = time.perf_counter()
    with socket.create_connection((ip, port), timeout=timeout) as s:
        s.sendall(hdr + planes.tobytes())
        magic, status, cycles, length = struct.unpack(RSP_FMT, recv_exact(s, 16))
        if magic != b"C3R1":
            raise RuntimeError(f"bad response magic {magic!r}")
        if status != 0:
            raise RuntimeError(f"board returned error {status}")
        payload = recv_exact(s, length)
    wall = time.perf_counter() - t0
    return np.frombuffer(payload, dtype=np.uint8).reshape(c, h, w), cycles, wall


def show(orig, fpga, gold, title):
    import matplotlib.pyplot as plt
    diff = np.abs(fpga.astype(np.int16) - gold.astype(np.int16)).astype(np.uint8)
    imgs = [(orig, "original"), (fpga, "FPGA (EBAZ4205)"), (gold, "golden model"),
            (diff, f"|FPGA - golden| (max {diff.max()})")]
    fig, axes = plt.subplots(1, 4, figsize=(16, 4.5))
    for ax, (im, name) in zip(axes, imgs):
        gray = im.shape[2] == 1
        ax.imshow(im[:, :, 0] if gray else im, cmap="gray" if gray else None,
                  vmin=0, vmax=255)
        ax.set_title(name)
        ax.axis("off")
    fig.suptitle(title)
    fig.tight_layout()
    plt.show()


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--image", help="input image file (any format Pillow reads)")
    ap.add_argument("--kernel", default="sharpen",
                    help="preset name (see --list-kernels) or 9 integers 'w1,...,w9'")
    ap.add_argument("--shift", type=int, help="right shift 0..15 (overrides preset)")
    ap.add_argument("--bias", type=int, help="signed 16-bit bias (overrides preset)")
    ap.add_argument("--border", choices=["zero", "replicate"], default="replicate")
    ap.add_argument("--color", choices=["gray", "rgb"], default="gray",
                    help="rgb = 3 passes, one per channel")
    ap.add_argument("--resize", help="resize before sending, e.g. 320x240")
    ap.add_argument("--ip", default="192.168.1.10")
    ap.add_argument("--port", type=int, default=7000)
    ap.add_argument("--timeout", type=float, default=30.0)
    ap.add_argument("--sim", action="store_true",
                    help="no board: use the golden model as the 'FPGA' result")
    ap.add_argument("--save", help="save the FPGA result to this file")
    ap.add_argument("--no-show", action="store_true", help="do not open a window")
    ap.add_argument("--list-kernels", action="store_true")
    args = ap.parse_args()

    if args.list_kernels:
        for name, (k, s, b) in KERNELS.items():
            print(f"{name:10s} {k}  shift={s} bias={b}")
        return 0
    if not args.image:
        ap.error("--image is required")

    kernel, shift, bias = parse_kernel(args.kernel, args.shift, args.bias)
    check_params(kernel, shift, bias)
    img = load_image(args.image, args.color, args.resize)        # (H, W, C)
    h, w, c = img.shape
    planes = np.ascontiguousarray(img.transpose(2, 0, 1))         # (C, H, W)
    gold = np.stack([conv3x3(p, kernel, shift, bias, args.border) for p in planes])

    print(f"[info] {w}x{h}x{c}, kernel {kernel}, shift {shift}, bias {bias}, border {args.border}")
    if args.sim:
        fpga, cycles, wall = gold.copy(), 0, 0.0
        print("[info] --sim: no board used")
    else:
        fpga, cycles, wall = run_on_board(args.ip, args.port, planes, kernel,
                                          shift, bias, args.border, args.timeout)
        hw_s = cycles / PL_CLK_HZ
        print(f"[info] PL time {hw_s * 1e3:.3f} ms ({cycles} cycles @100 MHz, "
              f"{w * h * c / max(cycles, 1):.3f} pixel/clk), round trip {wall * 1e3:.1f} ms")

    mism = int(np.count_nonzero(fpga != gold))
    print("[PASS] FPGA output is bit-exact with the golden model" if mism == 0
          else f"[FAIL] {mism} of {fpga.size} pixels differ")

    out = fpga.transpose(1, 2, 0)
    if args.save:
        Image.fromarray(out[:, :, 0] if c == 1 else out).save(args.save)
        print(f"[info] saved {args.save}")
    if not args.no_show:
        show(img, out, gold.transpose(1, 2, 0),
             f"kernel={args.kernel}  shift={shift}  bias={bias}  border={args.border}")
    return 0 if mism == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
