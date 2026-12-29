# FPGA_RealTime_Conv3x3_Processor

**English** | [Tiếng Việt](README.vi.md)

[![HDL](https://img.shields.io/badge/HDL-Verilog--2001-1f6feb)](RTL)
[![Vivado](https://img.shields.io/badge/Vivado-2020.2-orange)](docs/GETTING_STARTED.md)
[![Simulation](https://img.shields.io/badge/xsim-bit--exact%20PASS-brightgreen)](docs/GETTING_STARTED.md)
[![DSP](https://img.shields.io/badge/DSP48E1-9%20per%20core-8a2be2)](#66-convolution-core)
[![Board](https://img.shields.io/badge/Board-EBAZ4205%20%28Zynq--7010%29-c51a4a)](#12-on-board-deployment-ebaz4205)
[![AXI](https://img.shields.io/badge/Interface-AXI4--Stream%20%2B%20AXI4--Lite-555555)](#67-conv3x3_axis_top)
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

`#FPGA` `#Verilog` `#Image-Processing` `#Convolution` `#Systolic-Array` `#Adder-Tree` `#DSP48E1` `#Zynq` `#EBAZ4205` `#AXI4-Stream` `#Vivado` `#Real-Time`
---

## 1. Project Description

This project implements a real-time image processor on an FPGA using a 3x3 Convolution algorithm to perform common image filters such as Blur and Sharpening. The convolution core — the part of the system responsible for accumulating the 9 multiply results of the 3x3 window — is implemented in **two alternative hardware architectures**:

1. **Adder Tree** (`conv3x3_adder_tree.v`): 9 multipliers (9 DSP48E1) work on the same window, and the 9 products are summed combinationally in a single clock cycle using a tree of adders.
2. **Systolic Array** (`conv3x3_systolic.v` + `systolic_pe.v` + `shift_delay.v`): the same 9-term accumulation is broken into a chain of 9 Processing Elements (PE), one DSP48E1 each, connected through the DSP cascade. Every PE performs one multiply and one add per clock cycle, all 9 PEs working in parallel on 9 different windows.

The 3x3 kernel is **not hardcoded**: the 9 signed coefficients, a normalisation shift and a bias are runtime inputs, so any filter (sharpen, blur, Gaussian, Sobel, Laplacian, emboss, ...) is loaded without re-synthesis. The design targets a Zynq-7010 board (EBAZ4205) through an AXI4-Stream / AXI4-Lite wrapper (Section 12).

Both architectures are functionally equivalent (produce the same convolution result) but differ in critical path length, pipeline latency, and hardware resource usage — this trade-off is the central comparison of this project (see Section 8 onward).

### 1.2 Objective

- Understand how 3x3 convolution works and how it is implemented in RTL.
- Understand how a combinational adder tree accumulator works, and its critical-path limitation as kernel size grows.
- Understand how a systolic-array (single-MAC-per-stage) accumulator works, and how it trades latency for a shorter, size-independent critical path.
- Compare both architectures quantitatively — hardware resource usage (LUT/FF/DSP) and maximum clock frequency (Fmax) — using Vivado synthesis and implementation reports, across multiple image resolutions (64x64, 128x128, 256x256).
- Run the processor on real hardware (EBAZ4205) with images and kernels sent from a PC.

---

## Table of Contents

* [Project Description](#1-project-description)
* [System Overview](#2-system-overview)
* [General Block Diagram](#3-general-block-diagram)
* [Repository Structure](#4-repository-structure)
* [Module Index](#5-module-index)
* [Interface Specifications](#6-interface-specifications)
* [System Workflow](#7-system-workflow)
* [Experimental Results](#8-experimental-results)
* [Comparison & Trade-off Discussion](#9-comparison--trade-off-discussion)
* [Limitations](#10-limitations)
* [Future Work](#11-future-work)
* [On-board Deployment: EBAZ4205](#12-on-board-deployment-ebaz4205)

---

## 2. System Overview

The system processes a grayscale image through a real-time streaming pipeline:

- **Input:** A grayscale image is converted into raw pixel data (`.hex`/`.txt`) using a Python preprocessing script. This data is streamed into the FPGA one pixel per clock cycle through `i_pixel`, gated by `data_valid_in`.
- **Frame control & Border handling:** `frame_ctrl` counts the row/column of every pixel. It tells `window_3x3` when the window center sits on an image border, flushes the last image row after the final pixel of a frame, and marks the output stream with `o_sof` (start of frame) and `o_eol` (end of line).
- **Buffering & Windowing:** The `line_buffer` module stores 2 previous rows of the image in one dual-port RAM, and `window_3x3` combines them with the current pixel to form a 3x3 sliding window (`p11` to `p33`). Pixels outside the image are replaced by **zero** or **replicate** padding (`i_pad_mode`), so the output image has **exactly the same size (W x H)** as the input.
- **Convolution:** The 3x3 window is passed to the convolution core, which multiplies each pixel by its corresponding kernel coefficient (runtime inputs `i_kernel`, `i_shift`, `i_bias`, loaded into shadow registers at every frame start) and computes `clip_[0,255]((sum + bias) >>> shift)`. **This is the stage where the Adder Tree and Systolic Array architectures differ** — everything before and after this stage (`line_buffer`, `window_3x3`, output handling) is identical between both versions.
- **Output:** The resulting pixel is output through `o_pixel`, synchronized with `data_valid_out`. A Python postprocessing script reconstructs the output pixel stream back into a viewable image.


**Mathematically, the Convolution stage above computes 2D discrete convolution over a 3×3 kernel, defined as:** 

![Convolution General Formula](image/Convolution_General_Formula.png)


**Note:**  where x(i+m, j+n) is a pixel of the input image within the 3×3 window centered at (i, j), w(m, n) is the kernel/filter coefficient at position (m, n), and y(i, j) is the output pixel after convolution. Section 6.6 describes how the Adder Tree and Systolic Array architectures each compute this same formula using structurally different hardware.

---

## 3. General Block Diagram

![System Block Diagram](image/Block_Diagram.png)

**Quick start:** [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md) (clone, run every simulation, your own image, synthesis, step by step).

More reading: [docs/MODULES.md](docs/MODULES.md) (how each module works inside) and [docs/README_vi.md](docs/README_vi.md) (short Vietnamese overview). LCD output on the board: [docs/LCD_ILI9341.md](docs/LCD_ILI9341.md). Full Vietnamese README: [README.vi.md](README.vi.md).

---

## 4. Repository Structure

```
FPGA_RealTime_Conv3x3_Processor/
├── RTL/
│   ├── common/                           # shared by both architectures
│   │   ├── frame_ctrl.v                        # Row/column counters, border flags, last-row drain, SOF/EOL
│   │   ├── line_buffer.v                       # Stores the previous two image lines in one dual-port RAM
│   │   ├── window_3x3.v                        # 3x3 sliding window + zero/replicate border padding
│   │   └── kernel_regs.v                       # Shadow registers: 9 coefficients, shift, bias (load at frame start)
│   ├── adder_tree/                       # Adder Tree Architecture
│   │   ├── conv3x3_adder_tree.v                # conv3x3_adder_tree: 9 DSP multipliers + 1-cycle adder tree
│   │   └── top_module.v                        # Top-level with conv3x3_adder_tree
│   ├── systolic_aray/                    # Systolic Array Architecture
│   │   ├── shift_delay.v                       # DEPTH-cycle delay line (SRL), skew alignment
│   │   ├── systolic_pe.v                       # 1 Processing Element = 1 DSP48E1 multiply-accumulate
│   │   ├── conv3x3_systolic.v                  # conv3x3_systolic: 9 PEs in a DSP cascade chain
│   │   └── top_module.v                        # Top-level with conv3x3_systolic
│   ├── axi_wrapper/                      # SoC integration (AXI4-Stream + AXI4-Lite)
│   │   ├── conv3x3_axis_top.v                  # Top of the IP used in the Zynq block design
│   │   ├── conv3x3_axi_lite_regs.v             # AXI4-Lite register file (kernel, size, control, status)
│   │   └── sync_fifo.v                         # Output FIFO (4096 x 8, BRAM) for stream backpressure
│   └── lcd/                          # 2.8" ILI9341 SPI LCD output (EBAZ4205)
│       └── lcd_spi_ctrl.v                      # SPI write controller: AXI4-Lite commands + AXI4-Stream pixels
├── constraint/
│   ├── constraints.xdc                   # clock constraint for the stand-alone cores
│   └── ebaz4205.xdc                      # EBAZ4205 pins (Ethernet PHY over EMIO, LEDs)
├── tb/
│   ├── testbench_top.v                         # self-checking top-level testbench, any size (IMG_W/IMG_H parameters)
│   ├── tb_conv_core.v                          # self-checking core testbench, 36 kernels, both cores
│   ├── vectors/<W>x<H>/                        # input.hex + expected_<filter>_<pad>.hex (golden model)
│   └── axi_wrapper/                            # wrapper testbench (tb_conv3x3_axis_top.v, core_model.v, run_axis_tb.py)
├── golden_model/                         # Python Verification Tool
│   ├── golden_model.py                         # Bit-exact model + vector generator + strict compare (CLI)
│   ├── compare_my_image.py                     # Check testbench outputs (e.g. after a ModelSim run)
│   └── verification_logs/verification_log.csv  # Pass/Fail table (one line per filter x padding x run)
├── scripts/
│   ├── run_sim.py                        # One-command regression (Vivado xsim): vectors + both cores + compare
│   ├── sim_tools.py                      # Finds Vivado and runs xvlog/xelab/xsim (or Icarus) for the scripts
│   ├── run_image.py                      # Your own image through the RTL (xsim) -> PNG results + preview
│   ├── synth/synth_cores.tcl             # Vivado out-of-context synthesis of both cores (DSP/LUT/FF, timing)
│   ├── vivado/                           # build_ebaz4205.tcl (block design + bitstream + XSA), PS7 preset
│   ├── vitis/create_app.tcl              # XSCT: builds the bare-metal ELF
│   ├── image_to_hex/                     # Convert original image (.png/.jpg) to a .hex file for loading into RTL
│   └── hex_to_image/                     # Convert the .hex file (RTL output) into a viewable image
├── sw/
│   ├── ebaz4205_app/src/                       # bare-metal ARM app (lwIP TCP server + DMA driver)
│   └── host/                                   # PC side: conv_client.py, golden model, board emulator
├── results/<W>x<H>/{adder_tree,systolic_array}/  # RTL outputs, previews and synthesis reports per size
├── docs/
│   ├── GETTING_STARTED.md                    # step-by-step: clone, simulate, own image, synthesize
│   ├── MODULES.md                            # module-by-module guide
│   ├── LCD_ILI9341.md                        # 2.8" ILI9341 LCD + touch on EBAZ4205
│   ├── README_vi.md                          # Vietnamese overview
│   └── diagrams/                             # draw.io sources of every block diagram
├── image/                                  # block diagrams (png/svg) + figures
├── README.md                               # this file (English)
└── README.vi.md                            # Vietnamese README
```

---

## 5. Module Index

| # | Module | File | Role |
| --- | --- | --- | --- |
| 1 | `top_module` | `RTL/<arch>/top_module.v` | Top level of the stream processor: frame control, line buffer, window, kernel registers and one convolution core. |
| 2 | `frame_ctrl` | `frame_ctrl.v` | Row/column counters: border flags for the window center, last-row drain (`o_ready`), `o_sof`/`o_eol`, `o_frame_start`. |
| 3 | `line_buffer` | `line_buffer.v` | Stores the previous 2 image lines in one dual-port RAM (BRAM-friendly), outputs one column of 3 rows. |
| 4 | `window_3x3` | `window_3x3.v` | Builds the 3x3 pixel window (p11 to p33) and applies zero/replicate padding at the image borders. |
| 5 | `kernel_regs` | `kernel_regs.v` | Shadow registers for the runtime kernel: new coefficients / shift / bias take effect at the next frame start. Reset value = identity kernel. |
| 6 | `conv3x3_adder_tree` | `conv3x3_adder_tree.v` | Convolution core, **Adder Tree**: 9 DSP48E1 multipliers on the same window, products + bias summed in one combinational adder tree, then shift and clip. Latency 5 clk. |
| 7 | `conv3x3_systolic` | `conv3x3_systolic.v` | Convolution core, **Systolic Array**: 9 PEs on 9 DSP48E1 in a cascade chain, every PE busy every cycle on a different window. Same ports as `conv3x3_adder_tree`. Latency 13 clk. |
| 8 | `systolic_pe` | `systolic_pe.v` | One Processing Element = one DSP48E1: `psum_out = psum_in + pixel x weight` (AREG/BREG, MREG, PREG). |
| 9 | `shift_delay` | `shift_delay.v` | Generic DEPTH-cycle delay (no reset, maps to SRL16). Aligns pixel, coefficient, bias and shift with the PE chain. |
| 10 | `conv3x3_axis_top` | `RTL/axi_wrapper/conv3x3_axis_top.v` | AXI4-Stream in/out + AXI4-Lite wrapper of the convolution core; the IP placed next to the AXI DMA in the Zynq block design. |
| 11 | `conv3x3_axi_lite_regs` | `RTL/axi_wrapper/conv3x3_axi_lite_regs.v` | AXI4-Lite register file: 9 kernel coefficients, shift, bias, image size, border mode, status and cycle counter. |
| 12 | `sync_fifo` | `RTL/axi_wrapper/sync_fifo.v` | First-word-fall-through output FIFO (4096 x 8 bit) that absorbs AXI-Stream backpressure. |
| 13 | `tb_top_module` | `tb/testbench_top.v` | Self-checking top-level testbench: drives frames with random idle cycles, checks every pixel against the golden model. |
| 14 | `tb_conv_core` | `tb/tb_conv_core.v` | Self-checking core testbench: both cores vs. a reference model, 46,099 windows, 36 kernels, latency checked. |
| 15 | `tb_conv3x3_axis_top` | `tb/axi_wrapper/tb_conv3x3_axis_top.v` | Self-checking wrapper testbench: AXI-Lite configuration, AXI-Stream frames with random stalls. |
| 16 | `lcd_spi_ctrl` | `RTL/lcd/lcd_spi_ctrl.v` | 4-wire SPI controller for the 2.8" ILI9341 LCD on EBAZ4205: AXI4-Lite command FIFO + AXI4-Stream pixels from a second AXI DMA (gray 8-bit pixel sent as 2 RGB565 bytes, or 3 RGB666 bytes). See [docs/LCD_ILI9341.md](docs/LCD_ILI9341.md). |

---

## 6. Interface Specifications

### 6.1 `top_module`

![top_module structure](image/top_module.png)

Parameter: `MAX_WIDTH` (default 256) = largest image width = line buffer depth.

| # | Gate             | Type   | Bit-width | Description                                                        |
| --- | ---------------- | ------ | --------- | ------------------------------------------------------------------ |
| 1 | `i_clk`          | Input  | 1-bit     | System clock signal                                                |
| 2 | `i_reset`        | Input  | 1-bit     | Resets the entire circuit (synchronous, active-high)               |
| 3 | `i_pixel`        | Input  | 8-bit     | Input pixel data (grayscale), raster order                         |
| 4 | `data_valid_in`  | Input  | 1-bit     | Input pixel valid (accepted when `data_valid_in && o_ready`)       |
| 5 | `i_kernel`       | Input  | 72-bit    | 9 signed 8-bit weights (w1=p11 at [7:0] .. w9=p33 at [71:64])     |
| 6 | `i_shift`        | Input  | 4-bit     | Arithmetic right shift after the sum (loaded at frame start)       |
| 7 | `i_bias`         | Input  | 16-bit    | Signed bias: o_pixel = clip((sum + bias) >>> shift)                |
| 8 | `i_img_width`    | Input  | 12-bit    | Image width W (2 .. `MAX_WIDTH`), stable during a frame            |
| 9 | `i_img_height`   | Input  | 12-bit    | Image height H (>= 2), stable during a frame                       |
| 10 | `i_pad_mode`     | Input  | 1-bit     | Border padding: 0 (zero), 1 (replicate)                            |
| 11 | `o_pixel`        | Output | 8-bit     | Processed pixel result                                             |
| 12 | `data_valid_out` | Output | 1-bit     | Output pixel valid (exactly W x H pulses per frame)                |
| 13 | `o_sof`          | Output | 1-bit     | Start of frame: first output pixel (row 0, column 0)               |
| 14 | `o_eol`          | Output | 1-bit     | End of line: last output pixel of each row                         |
| 15 | `o_ready`        | Output | 1-bit     | 0 for W+1 cycles after the last pixel of a frame (last-row drain)  |

**Frame timing:** the output pixel at (row r, column c) needs input pixel (r+1, c+1), so the stream has a fixed delay of W+1 accepted pixels plus the pipeline latency (2 cycles for `window_3x3` + the core latency: 5 clk adder tree, 13 clk systolic). After the last pixel of a frame the core generates the missing W+1 steps by itself (`o_ready` = 0 during that time), so every frame produces exactly W x H output pixels. Frames are counted from reset; no start-of-frame input is needed. `i_kernel`, `i_shift` and `i_bias` are copied into `kernel_regs` when pixel (0,0) of a frame is accepted (`frame_start`), so they may be changed at any time and take effect on the next frame.

### 6.2 `line_buffer`

![line_buffer structure](image/line_buffer_module.png)

| # | Gate        | Type   | Bit-width  | Description                                                   |
| --- | ----------- | ------ | ---------- | ------------------------------------------------------------- |
| 1 | `i_clk`     | Input  | 1-bit      | System clock signal                                           |
| 2 | `i_reset`   | Input  | 1-bit      | Resets the control registers (synchronous, active-high)       |
| 3 | `i_pixel`   | Input  | 8-bit      | Input pixel data (grayscale)                                  |
| 4 | `i_advance` | Input  | 1-bit      | Step the buffer (accepted pixel or drain step, from `frame_ctrl`) |
| 5 | `i_col`     | Input  | `ADDR_W`-bit | Column of `i_pixel` = RAM address                           |
| 6 | `q1`        | Output | 8-bit      | Same column, 2 lines ago (top row of the window)              |
| 7 | `q2`        | Output | 8-bit      | Same column, previous line (middle row)                       |
| 8 | `q3`        | Output | 8-bit      | Current pixel, registered (bottom row)                        |
| 9 | `o_valid`   | Output | 1-bit      | `q1..q3` valid (1 cycle after `i_advance`)                    |

The two previous lines are packed in one `MAX_WIDTH x 16-bit` simple dual-port RAM (`{row r-1, row r-2}`), read with `i_col` and written back one cycle later. Old data left in the RAM from the previous row or frame is never used: `window_3x3` replaces it with padding.

### 6.3 `window_3x3`

![window_3x3 structure](image/window_3x3_module.png)

| # | Gate                 | Type   | Bit-width | Description                                             |
| --- | -------------------- | ------ | --------- | -------------------------------------------------------- |
| 1 | `i_clk`              | Input  | 1-bit     | System clock signal                                     |
| 2 | `i_reset`            | Input  | 1-bit     | Resets the entire circuit (synchronous, active-high)    |
| 3 | `q1`, `q2`, `q3`     | Input  | 8-bit     | New window column from `line_buffer`                    |
| 4 | `data_valid_in`      | Input  | 1-bit     | `line_buffer` output valid                              |
| 5 | `i_center_valid`     | Input  | 1-bit     | The window center is a real image pixel                 |
| 6 | `i_top`, `i_bottom`  | Input  | 1-bit     | Center is on row 0 / row H-1                            |
| 7 | `i_left`, `i_right`  | Input  | 1-bit     | Center is on column 0 / column W-1                      |
| 8 | `i_pad_mode`         | Input  | 1-bit     | 0 = zero padding, 1 = replicate padding                 |
| 9 | `p11...p33`          | Output | 8-bit(x9) | 9 pixels forming the padded 3x3 window                  |
| 10 | `data_valid_out`    | Output | 1-bit     | Padded window valid (one pulse per output pixel)        |

Stage 1 shifts the raw 3x3 registers; stage 2 replaces out-of-image neighbours (columns first, then rows, so corners are correct). Replicate padding uses the nearest edge pixel, same as `numpy.pad(mode='edge')`.

### 6.4 `frame_ctrl`

![frame_ctrl structure](image/frame_ctrl_module.png)

| # | Gate               | Type   | Bit-width  | Description                                                     |
| --- | ------------------ | ------ | ---------- | ---------------------------------------------------------------- |
| 1 | `i_clk`            | Input  | 1-bit      | System clock signal                                             |
| 2 | `i_reset`          | Input  | 1-bit      | Resets the counters (synchronous, active-high)                  |
| 3 | `data_valid_in`    | Input  | 1-bit      | Input pixel valid                                               |
| 4 | `i_img_width`      | Input  | 12-bit     | Image width W                                                   |
| 5 | `i_img_height`     | Input  | 12-bit     | Image height H                                                  |
| 6 | `i_out_valid`      | Input  | 1-bit      | `data_valid_out` of the convolution core (output counters)      |
| 7 | `o_ready`          | Output | 1-bit      | 0 while the last row is drained                                 |
| 8 | `o_advance`        | Output | 1-bit      | Step `line_buffer` (accepted pixel or drain step)               |
| 9 | `o_col`            | Output | `ADDR_W`-bit | Input column = `line_buffer` address                          |
| 10 | `o_frame_start`   | Output | 1-bit      | 1-cycle pulse when pixel (0,0) of a frame is accepted           |
| 11 | `o_center_valid`  | Output | 1-bit      | Window center is a real pixel (aligned with `line_buffer` output) |
| 12 | `o_top`, `o_bottom` | Output | 1-bit    | Center on row 0 / row H-1                                       |
| 13 | `o_left`, `o_right` | Output | 1-bit    | Center on column 0 / column W-1                                 |
| 14 | `o_sof`           | Output | 1-bit      | Output pixel (0,0)                                              |
| 15 | `o_eol`           | Output | 1-bit      | Output pixel at column W-1                                      |

### 6.5 `kernel_regs`

![kernel_regs structure](image/kernel_regs_module.png)

| # | Port | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | System clock |
| 2 | `i_reset` | Input | 1-bit | Synchronous reset; loads the identity kernel |
| 3 | `i_update` | Input | 1-bit | 1-cycle pulse at frame start: copy staged values to the outputs |
| 4 | `i_kernel` | Input | 72-bit | Staged coefficients (may change at any time) |
| 5 | `i_shift` | Input | 4-bit | Staged shift |
| 6 | `i_bias` | Input | 16-bit | Staged bias |
| 7 | `o_kernel` | Output | 72-bit | Active coefficients, to the core |
| 8 | `o_shift` | Output | 4-bit | Active shift |
| 9 | `o_bias` | Output | 16-bit | Active bias |

In `top_module`, `i_update` is driven by `frame_ctrl.o_frame_start`, so a kernel written in the middle of a frame is applied from the next frame on and never tears an image.

### 6.6 Convolution Core

The convolution core is the only stage that differs between the two architectures. Both share exactly the same ports, so either can be instantiated in `top_module.v` without changing any other module, and both compute

```
o_pixel = clip_[0,255]( ( sum_{k=1..9} w_k * p_k  +  bias ) >>> shift )
```

with `w_k` signed 8-bit, `bias` signed 16-bit, `shift` 0..15 (arithmetic shift,
rounds toward minus infinity; use `bias = 2^(shift-1)` for round-to-nearest).
The kernel is no longer hardcoded and there is no `mode` port: any 3x3 kernel is
loaded at run time without re-synthesis.

Coefficient packing on `i_kernel[71:0]`:

| Bits | `[7:0]` | `[15:8]` | `[23:16]` | `[31:24]` | `[39:32]` | `[47:40]` | `[55:48]` | `[63:56]` | `[71:64]` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Coefficient | w1 (p11) | w2 (p12) | w3 (p13) | w4 (p21) | w5 (p22) | w6 (p23) | w7 (p31) | w8 (p32) | w9 (p33) |

Example kernels (all verified bit-exact in `tb_conv_core.v`):

| Kernel | Coefficients (w1..w9) | shift | bias |
| --- | --- | --- | --- |
| Identity (reset default) | 0 0 0 0 1 0 0 0 0 | 0 | 0 |
| Sharpen | 0 -1 0 -1 5 -1 0 -1 0 | 0 | 0 |
| Box blur (~1/9) | 57 x 9 | 9 | 256 |
| Legacy blur (old RTL, x114 >> 10) | 114 x 9 | 10 | 0 |
| Gaussian | 1 2 1 2 4 2 1 2 1 | 4 | 8 |
| Sobel X | -1 0 1 -2 0 2 -1 0 1 | 0 | 0 |
| Sobel Y | -1 -2 -1 0 0 0 1 2 1 | 0 | 0 |
| Laplacian | 0 1 0 1 -4 1 0 1 0 | 0 | 0 |
| Laplacian 8 (offset to mid-grey) | -1 -1 -1 -1 8 -1 -1 -1 -1 | 2 | 512 |
| Emboss | -2 -1 0 -1 1 1 0 1 2 | 0 | 128 |

#### 6.6.1 Adder Tree: `conv3x3_adder_tree.v`

![conv3x3_adder_tree structure](image/adder_tree_block_diagram.png)

| # | Port | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | System clock |
| 2 | `i_reset` | Input | 1-bit | Synchronous reset, active-high |
| 3 | `data_valid_in` | Input | 1-bit | `p11..p33` hold a valid window |
| 4 | `i_kernel` | Input | 72-bit | 9 signed 8-bit coefficients (packing above) |
| 5 | `i_shift` | Input | 4-bit | Arithmetic right shift applied after the bias |
| 6 | `i_bias` | Input | 16-bit (signed) | Added to the 9-term sum before the shift |
| 7 | `p11...p33` | Input | 8-bit (x9) | 3x3 pixel window |
| 8 | `o_pixel` | Output | 8-bit | Convolution result, clipped to 0..255 |
| 9 | `data_valid_out` | Output | 1-bit | `o_pixel` is valid (`data_valid_in` delayed 5 clk) |

**How it works:** stage 1-2: 9 DSP48E1 multiply the 9 pixels of the same window by their coefficients (AREG/BREG, MREG). Stage 3: one combinational adder tree adds the 9 products and the bias. Stage 4: arithmetic shift. Stage 5: clip. Bias and shift are delayed with the window so the kernel can change between two windows.

#### 6.6.2 Systolic Array

![Systolic Array overview](image/systolic_array_block_diagram.png)

**How it works:** a 1-D weight-stationary systolic array. PE k holds coefficient w_k and receives pixel p_k skewed by k-1 cycles (`shift_delay`), so it adds its product to the partial sum that PE k-1 produced for the same window one cycle earlier. The partial sum moves PE1 -> PE9 on the DSP48E1 cascade (PCOUT -> PCIN); the bias enters PE1 as its partial-sum input. Every cycle all 9 DSPs work, each on a different window, so throughput is 1 pixel/clk with only one adder per stage on the critical path. Latency 13 clk = 8 (skew) + 3 (DSP pipeline) + 2 (shift, clip).

##### 6.6.2.1 `conv3x3_systolic.v`

Same port table as 6.6.1 (ports 1 to 9); `data_valid_out` is `data_valid_in` delayed **13** clk.

##### 6.6.2.2 `systolic_pe.v`

![systolic_pe structure](image/systolic_pe_module.png)

| # | Port | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | System clock |
| 2 | `i_reset` | Input | 1-bit | Synchronous reset, active-high |
| 3 | `i_pixel` | Input | 8-bit | Pixel of this PE's tap, already skewed |
| 4 | `i_weight` | Input | 8-bit (signed) | Coefficient of this PE's tap, already skewed |
| 5 | `i_partial_sum_in` | Input | 20-bit (signed) | Partial sum from the previous PE (bias for PE1) |
| 6 | `o_partial_sum` | Output | 20-bit (signed) | `i_partial_sum_in + i_pixel x i_weight`, registered |

Parameter: `ACC_WIDTH` (default 20). Latency pixel/weight -> output 3 clk, partial sum -> output 1 clk.

##### 6.6.2.3 `shift_delay.v`

![shift_delay structure](image/shift_delay_module.png)

| # | Port | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | System clock |
| 2 | `i_data` | Input | `WIDTH`-bit | Signal to delay |
| 3 | `o_data` | Output | `WIDTH`-bit | `i_data` delayed by `DEPTH` clk (`DEPTH = 0`: wire) |

No reset on purpose: the delay line maps to SRL16 LUTs; the valid chain carries the reset.

### 6.7 `conv3x3_axis_top`

![conv3x3_axis_top structure](image/conv3x3_axis_top.png)

| # | Gate | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `aclk` | Input | 1-bit | Clock (FCLK0, 100 MHz on EBAZ4205) |
| 2 | `aresetn` | Input | 1-bit | AXI reset, active-low (synchronous) |
| 3 | `s_axi_*` | Input/Output | AXI4-Lite, 6-bit addr, 32-bit data | Register interface (see 6.8) |
| 4 | `s_axis_tdata` | Input | 8-bit | Input pixel stream (from AXI DMA MM2S) |
| 5 | `s_axis_tvalid` | Input | 1-bit | Input pixel valid |
| 6 | `s_axis_tready` | Output | 1-bit | Wrapper can accept a pixel (core ready, FIFO credit available, frame not yet complete) |
| 7 | `s_axis_tlast`, `s_axis_tuser` | Input | 1-bit | Accepted but unused (frame size comes from IMG_WIDTH / IMG_HEIGHT) |
| 8 | `m_axis_tdata` | Output | 8-bit | Output pixel stream (to AXI DMA S2MM) |
| 9 | `m_axis_tvalid` | Output | 1-bit | Output pixel valid |
| 10 | `m_axis_tready` | Input | 1-bit | Downstream ready (backpressure) |
| 11 | `m_axis_tlast` | Output | 1-bit | Last pixel of the frame (or of each line when CTRL.tlast_line = 1) |
| 12 | `m_axis_tuser` | Output | 1-bit | First pixel of the frame (start of frame) |
| 13 | `o_irq` | Output | 1-bit | Frame-done interrupt (level, STATUS.done & CTRL.irq_en) |

**How it works:** the core has no backpressure, so the wrapper only accepts a pixel while (pixels accepted − pixels sent) < FIFO depth. Every pixel inside the core therefore always has a free FIFO slot. Kernel, shift, bias, size and border mode are copied to shadow registers only while no frame is running, so a new kernel never tears an image. Exactly W × H output pixels are produced per frame.

### 6.8 `conv3x3_axi_lite_regs`

![conv3x3_axi_lite_regs structure](image/conv3x3_axi_lite_regs.png)

| Offset | Name | Access | Description |
| --- | --- | --- | --- |
| 0x00 | CTRL | RW | bit0 irq_en, bit1 border (0 zero, 1 replicate), bit2 tlast_line, bit31 soft reset (self-clearing) |
| 0x04 | STATUS | RO / W1C | bit0 busy, bit1 done (write 1 to clear), [31:16] frame count |
| 0x08 | IMG_WIDTH | RW | 2..2048 pixels |
| 0x0C | IMG_HEIGHT | RW | 2..4095 lines |
| 0x10 | KERNEL_0 | RW | {w4, w3, w2, w1}, signed 8-bit each, w1 multiplies p11 |
| 0x14 | KERNEL_1 | RW | {w8, w7, w6, w5} |
| 0x18 | KERNEL_2 | RW | {w9} |
| 0x1C | SHIFT | RW | 0..15, result = (sum + bias) >>> shift |
| 0x20 | BIAS | RW | signed 16-bit, added before the shift |
| 0x24 | CYCLES | RO | clock cycles of the last frame (first input to last output) |
| 0x28 | ID | RO | 0xC0A3_0100 |

| # | Gate | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1-7 | `s_axi_*` | Input/Output | AXI4-Lite | Standard AXI4-Lite slave (one outstanding write/read, OKAY response) |
| 8 | `o_img_width` / `o_img_height` | Output | 12 / 16-bit | Image size |
| 9 | `o_kernel` | Output | 72-bit | {w9, ..., w1} |
| 10 | `o_shift` | Output | 4-bit | Normalisation shift |
| 11 | `o_bias` | Output | 16-bit signed | Bias |
| 12 | `o_border_mode`, `o_tlast_line`, `o_irq_en` | Output | 1-bit | CTRL bits |
| 13 | `o_soft_reset` | Output | 1-bit | One-cycle datapath reset pulse |
| 14 | `i_busy`, `i_frame_done` | Input | 1-bit | Status from the wrapper |
| 15 | `i_frame_cycles` | Input | 32-bit | Cycle count of the finished frame |

### 6.9 `sync_fifo`

![sync_fifo structure](image/sync_fifo.png)

| # | Gate | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | Clock |
| 2 | `i_reset` | Input | 1-bit | Synchronous reset, active-high |
| 3 | `i_wr_en` | Input | 1-bit | Write enable (core `data_valid_out`) |
| 4 | `i_din` | Input | WIDTH | Data in |
| 5 | `i_rd_en` | Input | 1-bit | Pop the word on `o_dout` |
| 6 | `o_dout` | Output | WIDTH | Head of the FIFO (valid when `o_empty` = 0) |
| 7 | `o_empty` | Output | 1-bit | FIFO empty |
| 8 | `o_full` | Output | 1-bit | FIFO full |
| 9 | `o_count` | Output | ADDR_WIDTH+1 | Words stored |

---

## 7. System Workflow

### 1. Input Stage

- **Preprocessing (Python):** The original image is converted into an 8-bit pixel value matrix (0–255) using `image_to_hex.py`, saved to `input_data.hex`.
- **Data Loading:** During simulation (`tb/testbench_top.v`), the `.hex` file is read and pushed pixel-by-pixel into `i_pixel` (one pixel per accepted clock, random idle cycles allowed).

### 2. Processing Stage

- **Frame Control:** `frame_ctrl.v` tracks the row/column of each pixel, flags the image borders and drains the last row at the end of each frame.
- **Data Buffering:** `line_buffer.v` stores the 2 previous lines in a dual-port RAM.
- **3x3 Window Generation:** `window_3x3.v` combines line buffer data with the current pixel to extract the 3x3 window (`p11` to `p33`) and pads the borders (zero or replicate).
- **Convolution Calculation:** The 3x3 window is sent to the convolution core (either `conv3x3_adder_tree.v` or `conv3x3_systolic.v`, depending on which architecture is instantiated in `top_module.v`), which applies the runtime kernel (`kernel_regs`) and computes `clip((sum + bias) >>> shift)`.

### 3. Output Stage

- **Synchronization:** `data_valid_out` is asserted to indicate `o_pixel` is ready (exactly W x H times per frame); `o_sof` / `o_eol` mark the frame and line boundaries.
- **Postprocessing (Python):** the output `.hex` is read by `hex_to_image.py` and reconstructed into a viewable image.

### 4. Verification

Step-by-step instructions for a fresh clone: [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md).

The golden model (`golden_model/golden_model.py`) computes the same fixed-point result as the RTL, including the zero/replicate borders: `y = clip_[0,255]((sum(w * p) + bias) >>> shift)` (sharpen: kernel `[0,-1,0; -1,5,-1; 0,-1,0]`, shift 0; blur: all 114, shift 10, i.e. `sum * 114 >>> 10`). The comparison is **strict: 100 % bit-exact, no offset search, no pass threshold.**

The simulator is **Vivado xsim** (`xvlog` / `xelab` / `xsim`, shipped with every Vivado install). `run_sim.py` finds it on `PATH`, in `$XILINX_VIVADO`, or in the newest `C:/Xilinx/Vivado/<version>` install; otherwise pass `--vivado-bin`. Work folders (`xsim.dir`, logs) go to `build/sim/<test>/`, which is not committed. Needs Python 3 + numpy.

```powershell
# one command: core unit test + vectors + both cores + all sizes + strict compare
python scripts/run_sim.py
python scripts/run_sim.py --sizes 64x64 37x23                          # only some sizes
python scripts/run_sim.py --vivado-bin "C:/Xilinx/Vivado/2020.2/bin"   # Vivado not on PATH
python scripts/run_sim.py --sim iverilog                               # Icarus instead of xsim

# or by hand with xsim, from the repo root (adder tree, 64x64)
python golden_model/golden_model.py gen --input-hex results/64x64/adder_tree/input_data_64.hex --width 64 --height 64 --out tb/vectors/64x64
xvlog tb/testbench_top.v RTL/common/frame_ctrl.v RTL/common/kernel_regs.v RTL/common/line_buffer.v RTL/common/window_3x3.v RTL/adder_tree/conv3x3_adder_tree.v RTL/adder_tree/top_module.v
xelab tb_top_module -s sim                 # other size: add -generic_top IMG_W=128 -generic_top IMG_H=128
xsim sim -R                                # vectors from tb/vectors/<IMG_W>x<IMG_H> (or -testplusarg DATA_DIR=...)
python golden_model/compare_my_image.py --size 64x64 --arch "Adder Tree"
```

In the Vivado GUI: add `RTL/common/*.v` and the `RTL/<arch>/*.v` of **one** architecture as design sources, `tb/testbench_top.v` as simulation source, set `tb_top_module` as simulation top and add `-testplusarg DATA_DIR=<repo>/tb/vectors/<W>x<H>` to *Simulation Settings > xsim.simulate.xsim.more_options* (the GUI runs from its own folder, so use the absolute path). The testbench simulates 64x64 by default; for another size set the parameters in the Tcl Console: `set_property generic {IMG_W=128 IMG_H=128} [get_filesets sim_1]` (add `MAX_WIDTH=<W>` above 256).

**Your own image** (any format Pillow reads, converted to 8-bit grayscale and resized so the longest side is 256 px unless `--size WxH` is given, up to 4095 x 4095):

```powershell
python scripts/run_image.py C:/Users/me/Pictures/cat.jpg
python scripts/run_image.py C:/Users/me/Pictures/cat.jpg --size 320x240 --arch both
```

Results go to `build/image_test/<name>_<W>x<H>/<arch>/`: `preview.png` (input + the 4 RTL outputs, each marked OK when bit-exact with the golden model), plus `input.png`, `output_<filter>_<pad>.png` and `expected_<filter>_<pad>.png` with their `.hex` files. Any vector folder can also be turned into images with `python scripts/hex_to_image/hex_to_png.py <folder>`.

Each testbench run sends every configuration (sharpen/blur x zero/replicate) as two back-to-back frames with 10 % random idle input cycles and checks every pixel, `o_sof`, `o_eol`, the output count (exactly 2 x W x H) and a constant latency.

| Image size | Adder Tree | Systolic Array |
|---|---|---|
| 64x64   | 4/4 PASS, 0 mismatches | 4/4 PASS, 0 mismatches |
| 128x128 | 4/4 PASS, 0 mismatches | 4/4 PASS, 0 mismatches |
| 256x256 | 4/4 PASS, 0 mismatches | 4/4 PASS, 0 mismatches |
| 37x23 (non-square, random) | 4/4 PASS, 0 mismatches | 4/4 PASS, 0 mismatches |

Latency (pixel (1,1) accepted -> output pixel (0,0) valid): 8 cycles (adder tree), 16 cycles (systolic array).

The cores are also tested on their own with any kernel (`tb/tb_conv_core.v`): 46,099 windows, 36 kernels (identity, sharpen, box, legacy blur, Gaussian, Sobel X/Y, Laplacian, emboss, extreme-range and 20 random kernels with random shift and bias), random bubbles, back-to-back kernel changes and staged-register overwrites in the middle of a frame. Both cores: 0 mismatches, 0 latency errors.

`run_sim.py` runs this test first. By hand with xsim:

```powershell
xvlog tb/tb_conv_core.v RTL/common/kernel_regs.v RTL/systolic_aray/systolic_pe.v RTL/systolic_aray/shift_delay.v RTL/systolic_aray/conv3x3_systolic.v RTL/adder_tree/conv3x3_adder_tree.v
xelab tb_conv_core -s sim
xsim sim -R         # prints a per-kernel table and TEST PASSED
```

---

## 8. Experimental Results

### 8.1 Timing Methodology

Fmax is derived from Vivado's Timing Summary report after implementation, using:

```
Fmax = 1 / (Clock Period − WNS)
```

where **WNS (Worst Negative Slack)** is read directly from the Design Timing Summary. The same clock constraint file (`constraints.xdc`, 5.500 ns period) was used across all image sizes and both architectures, so the resulting Fmax values are directly comparable.

> The tables in 8.2 and 8.3 were measured on the previous RTL (hardcoded kernel, shift-register line buffer). With constant coefficients Vivado folded every multiply into LUT adders, so both cores used only **1 DSP** (the `x114` of blur). They will be replaced by the results of section 8.4.

### 8.2 Adder Tree (`conv3x3_adder_tree.v`, previous RTL)

| Image Size | LUT | FF | DSP | WNS (ns) | Fmax (MHz) |
|---|---|---|---|---|---|
| 64x64   | 201 | 259 | 1 | 0.150  | 186.9 |
| 128x128 | 233 | 323 | 1 | 0.116  | 185.7 |
| 256x256 | 297 | 451 | 1 | -0.002 | 181.75 |

Pipeline Latency: **3 clock cycles** (fixed, independent of image size)

### 8.3 Systolic Array (`conv3x3_systolic.v`, previous RTL)

| Image Size | LUT | FF | DSP | WNS (ns) | Fmax (MHz) |
|---|---|---|---|---|---|
| 64x64   | 579 | 478 | 1 | 0.133  | 186.3 |
| 128x128 | 611 | 542 | 1 | -0.013 | 181.4 |
| 256x256 | 671 | 670 | 1 | 0.037  | 183.05 |

Pipeline Latency: **10 clock cycles** (fixed, independent of image size)

### 8.4 Runtime-kernel cores (current RTL)

| Core | DSP48E1 | Core latency | Source |
| --- | --- | --- | --- |
| `conv3x3_adder_tree` | 9 | 5 clk | Yosys `synth_xilinx -family xc7 -flatten` |
| `conv3x3_systolic` | 9 | 13 clk | Yosys `synth_xilinx -family xc7 -flatten` |

**Vivado 2020.2, xc7z010clg400-1, out-of-context synthesis, clock 5.5 ns (182 MHz):**

| Design | DSP48E1 | LUT | FF | BRAM | WNS (setup) | WHS (hold) | Est. Fmax |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `top_module` (systolic, MAX_WIDTH 256) | 9 | 301 | 504 | 1 x RAMB18 | +0.483 ns | +0.083 ns | ~199 MHz |
| `conv3x3_systolic` (core only, `synth_cores.tcl`) | 9 | 133 | 321 | - | +2.481 ns | - | ~330 MHz |
| `conv3x3_adder_tree` (core only, `synth_cores.tcl`) | 9 | 161 | 97 | - | -0.854 ns | - | ~157 MHz |

Post-synthesis estimates (before place & route), 0 warnings. The adder tree is limited by its single-cycle 10-input adder (DSP output -> carry chains -> `sum` register); the systolic array only has one DSP post-adder per stage. Both are far above the 100 MHz fabric clock used on the EBAZ4205. Behavioural xsim of the same project: 64x64, 4/4 configurations bit-exact.

Vivado: `vivado -mode batch -source scripts/synth/synth_cores.tcl` (default part xc7z010clg400-1, 5.5 ns; other part/period: `-tclargs <part> <period_ns>`) prints one summary line per core (DSP48E1, LUT, FF, WNS) and writes `build/synth/summary.txt`, `<core>_utilization.rpt` and `<core>_timing.rpt`. Expected: DSP48E1 = 9 per core and WNS >= 0.

---

## 9. Comparison & Trade-off Discussion

### Adder Tree
- Fewer LUT/FF than Systolic Array at every tested image size — no pixel-alignment shift-registers needed.
- Lowest pipeline latency (5 cycles for the core), independent of image size.
- Fmax stays close to the Systolic Array's at every size (see note below).

### Systolic Array
- More LUT/FF than Adder Tree — mainly from the `shift_delay` chains needed to align each of the 9 pixels (and coefficients) with its position in the PE chain; these now map to SRL16 LUTs instead of flip-flops.
- Higher latency (13 cycles for the core) — a deliberate trade-off for a shorter, size-independent critical path per stage.
- Fmax stays close to the Adder Tree's at every size (see note below).
- **The relative LUT/FF overhead shrinks as image size grows** — 2.88×/1.85× at 64x64, down to 2.62×/1.68× at 128x128, and 2.26×/1.49× at 256x256 (Systolic vs Adder Tree). This is expected: the `shift_delay` alignment chains are sized by the *kernel* (fixed at 9 positions), not by image size, while `line_buffer`'s cost — shared by both architectures — grows with image width. As image size increases, this common, growing cost dilutes the fixed overhead that is unique to the Systolic Array.

> **Note — why Fmax is nearly identical:** in the previous RTL both cores shared the same final blur stage (`sum × 114 >>> 10`), which was likely the true critical path — not the summation that differs between the two designs. At a 3x3 kernel, the Adder Tree's summation (4 addition levels) is already fast enough that shortening it via the Systolic Array gives no measurable Fmax gain. With runtime coefficients (section 8.4) the multipliers are real DSPs and the `x114` stage is gone, so the comparison has to be re-measured. It may also change at larger kernels (5x5, 7x7), where the deeper Adder Tree summation could dominate the critical path instead.

---

## 10. Limitations

- Verified via RTL simulation and synthesis only (the Vivado tables in Section 8 were measured on the previous RTL and must be re-run); not yet deployed on physical FPGA hardware (no on-board Fmax/power measurement).
- Tested on grayscale images only; RGB is processed as 3 passes of one 8-bit channel (one per DMA transfer).
- Maximum image size 2048 x 4095 on the AXI wrapper.
- `top_module` has no output back-pressure (the downstream must accept one pixel per cycle); the AXI wrapper adds back-pressure with its output FIFO.
- The image size and padding mode must not change in the middle of a frame.
- Fmax figures are derived from Vivado's static timing analysis (post-implementation), not measured on physical silicon; actual on-board Fmax may differ slightly due to temperature/voltage/process variation.

---

## 11. Future Work

- Optional absolute value at the output (|Gx| for Sobel without a bias offset) and a combined |Gx| + |Gy| mode.
- Extending the comparison to larger kernel sizes (5x5, 7x7) to observe how the Fmax gap between Adder Tree and Systolic Array grows with kernel size.
- Parallel RGB (3 cores, 27 DSP, still within the 80 DSP of the Zynq-7010).
- On-board resource / Fmax / power figures for EBAZ4205 (section 12).

---

## 12. On-board Deployment: EBAZ4205

![EBAZ4205 system](image/ebaz4205_system.png)

The PC sends an image and a kernel over Ethernet. The ARM core (bare metal, lwIP) writes the kernel registers, starts the AXI DMA, which streams the pixels through `conv3x3_axis_top` and back to DDR, and returns the result to the PC. Changing the kernel never needs a new bitstream.

**Hardware needed:** EBAZ4205 (XC7Z010), 12 V supply, USB-UART 3.3 V on J7 (115200 baud), Xilinx-compatible JTAG cable, LAN cable.

**Build and run**

```bash
# 1. simulate the wrapper (Vivado xsim + Python), real core
python tb/axi_wrapper/run_axis_tb.py --rtl RTL/systolic_aray

# 2. bitstream + XSA (Vivado 2020.2 or newer), core = systolic_aray or adder_tree
vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl -tclargs systolic_aray

# 3. bare-metal app (Vitis Classic XSCT)
xsct scripts/vitis/create_app.tcl
#    program the FPGA + run the ELF from Vitis over JTAG; board IP = 192.168.1.10

# 4. PC side
pip install -r sw/host/requirements.txt
python sw/host/conv_client.py --image photo.jpg --kernel sobel_x --ip 192.168.1.10
python sw/host/conv_client.py --image photo.jpg --kernel "0,-1,0,-1,5,-1,0,-1,0" --border replicate
python sw/host/conv_client.py --list-kernels
```

Without a board, `python sw/host/board_emulator.py` plus `--ip 127.0.0.1` tests the PC tool with the same protocol.

**LCD output (optional):** a 2.8" ILI9341 SPI LCD with touch on header DATA1 shows each frame and its result; touch buttons change the kernel on the board. Wiring, register map and build steps: [docs/LCD_ILI9341.md](docs/LCD_ILI9341.md).

**Results on EBAZ4205** (to be filled after the first board run): LUT / FF / DSP / BRAM, WNS at 100 MHz, measured pixel/clk from the CYCLES register.
