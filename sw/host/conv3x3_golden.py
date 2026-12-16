"""Bit-exact software model of the runtime-configurable 3x3 convolution.

y(r, c) = clip_0_255( (sum_{m,n} w[m][n] * x(r+m-1, c+n-1) + bias) >> shift )

* w[m][n]  : signed 8-bit coefficients, row-major (w1 = w[0][0] multiplies p11)
* bias     : signed 16-bit, added before the shift
* shift    : 0..15, arithmetic right shift (floor division by 2**shift)
* border   : "zero" pads with 0, "replicate" repeats the nearest edge pixel
Output size is always equal to the input size (W x H).
"""
import numpy as np

KERNELS = {
    # name: (3x3 coefficients, shift, bias)
    "identity":  ([[0, 0, 0], [0, 1, 0], [0, 0, 0]], 0, 0),
    "sharpen":   ([[0, -1, 0], [-1, 5, -1], [0, -1, 0]], 0, 0),
    "box_blur":  ([[1, 1, 1], [1, 1, 1], [1, 1, 1]], 3, 0),       # /8 (closest power of 2 to 9)
    "gaussian":  ([[1, 2, 1], [2, 4, 2], [1, 2, 1]], 4, 0),       # /16
    "sobel_x":   ([[-1, 0, 1], [-2, 0, 2], [-1, 0, 1]], 0, 128),  # 128 = zero-gradient grey
    "sobel_y":   ([[-1, -2, -1], [0, 0, 0], [1, 2, 1]], 0, 128),
    "laplacian": ([[0, 1, 0], [1, -4, 1], [0, 1, 0]], 0, 128),
    "emboss":    ([[-2, -1, 0], [-1, 1, 1], [0, 1, 2]], 0, 0),
    "edge":      ([[-1, -1, -1], [-1, 8, -1], [-1, -1, -1]], 0, 0),
}


def check_params(kernel, shift, bias):
    k = np.asarray(kernel, dtype=np.int64).reshape(3, 3)
    if k.min() < -128 or k.max() > 127:
        raise ValueError("kernel coefficients must fit in signed 8 bit (-128..127)")
    if not 0 <= shift <= 15:
        raise ValueError("shift must be 0..15")
    if not -32768 <= bias <= 32767:
        raise ValueError("bias must fit in signed 16 bit")
    return k


def conv3x3(img, kernel, shift=0, bias=0, border="zero"):
    """img: 2-D uint8 array (H, W). Returns uint8 array of the same shape."""
    k = check_params(kernel, shift, bias)
    x = np.asarray(img, dtype=np.int64)
    if x.ndim != 2:
        raise ValueError("conv3x3 works on one channel at a time")
    mode = {"zero": "constant", "replicate": "edge"}[border]
    p = np.pad(x, 1, mode=mode)
    h, w = x.shape
    acc = np.zeros((h, w), dtype=np.int64)
    for m in range(3):
        for n in range(3):
            acc += k[m, n] * p[m:m + h, n:n + w]
    acc = (acc + bias) >> shift            # numpy >> on int64 is arithmetic
    return np.clip(acc, 0, 255).astype(np.uint8)


def pack_kernel_regs(kernel):
    """Return (KERNEL_0, KERNEL_1, KERNEL_2) register values."""
    k = check_params(kernel, 0, 0).flatten()
    b = [int(v) & 0xFF for v in k]
    k0 = b[0] | b[1] << 8 | b[2] << 16 | b[3] << 24
    k1 = b[4] | b[5] << 8 | b[6] << 16 | b[7] << 24
    k2 = b[8]
    return k0, k1, k2
