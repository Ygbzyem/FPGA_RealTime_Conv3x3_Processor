"""Software stand-in for the EBAZ4205 TCP server (sw/ebaz4205_app).

Speaks exactly the same protocol as conv_server.c but computes the result
with the golden model, so conv_client.py can be tested without a board:
    python board_emulator.py                 # listens on 127.0.0.1:7000
    python conv_client.py --image x.png --ip 127.0.0.1
"""
import argparse
import socket
import struct

import numpy as np

from conv3x3_golden import conv3x3

REQ_FMT = "<4sHHHHBBh9b7x"
RSP_FMT = "<4siII"


def recv_exact(conn, n):
    buf = bytearray()
    while len(buf) < n:
        chunk = conn.recv(n - len(buf))
        if not chunk:
            return None
        buf += chunk
    return bytes(buf)


def handle(conn):
    while True:
        hdr = recv_exact(conn, 32)
        if hdr is None:
            return
        magic, ver, flags, w, h, c, shift, bias, *k = struct.unpack(REQ_FMT, hdr)
        if magic != b"C3X3" or ver != 1 or not 1 <= c <= 3:
            conn.sendall(struct.pack(RSP_FMT, b"C3R1", -10, 0, 0))
            return
        data = recv_exact(conn, w * h * c)
        planes = np.frombuffer(data, dtype=np.uint8).reshape(c, h, w)
        kern = [k[0:3], k[3:6], k[6:9]]
        border = "replicate" if flags & 1 else "zero"
        out = np.stack([conv3x3(p, kern, shift, bias, border) for p in planes])
        cycles = c * (w * h + w + 16)          # rough model of the hardware
        print(f"{w}x{h}x{c} kernel={k} shift={shift} bias={bias} border={border}")
        conn.sendall(struct.pack(RSP_FMT, b"C3R1", 0, cycles, out.size) + out.tobytes())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=7000)
    args = ap.parse_args()
    with socket.socket() as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind((args.host, args.port))
        s.listen(1)
        print(f"board emulator listening on {args.host}:{args.port}")
        while True:
            conn, addr = s.accept()
            with conn:
                handle(conn)


if __name__ == "__main__":
    main()
