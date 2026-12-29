# Module Guide

This file explains **what every module does and how it works inside**, in the
order a pixel travels through the design. Port tables live in the
[README](../README.md#6-interface-specifications). A Vietnamese overview for
new readers is in [README_vi.md](README_vi.md).

![Top-level block diagram](../image/Block_Diagram.png)

Conventions used everywhere:

* One clock `i_clk`, **synchronous active-high reset** `i_reset` (the AXI wrapper converts `aresetn`).
* Pixels are unsigned 8-bit, one pixel per clock at most, raster order.
* Kernel packing: `i_kernel[8k-1 -: 8] = w_k`, `w1` multiplies `p11` (top-left), `w9` multiplies `p33` (bottom-right).
* Output: `y = clip[0,255]( (Σ w_k · p_k + bias) >>> shift )` (floor shift, signed arithmetic).

---

## 1. Data path at a glance

```
i_pixel ──► line_buffer ──► window_3x3 ──► conv core ──► o_pixel
              ▲  (2 rows)      ▲ (padding)    ▲ (kernel, shift, bias)
              │                │              │
          frame_ctrl ──────────┘          kernel_regs ◄── i_kernel / i_shift / i_bias
       (counters, borders,                    ▲
        drain, o_ready, sof/eol)   o_frame_start (pixel (0,0) accepted)
```

| Stage | Module | Latency (clk) | Resource |
| --- | --- | --- | --- |
| Position + border flags | `frame_ctrl` | 1 (aligned with line buffer read) | counters |
| Two previous rows | `line_buffer` | 1 | 1 dual-port RAM (BRAM or LUTRAM) |
| 3×3 window + padding | `window_3x3` | 2 | 9×8 FF + 3 column regs |
| Multiply + sum + scale | `conv3x3_adder_tree` / `conv3x3_systolic` | 5 / 13 | 9 DSP48E1 each |
| **Total** pixel (1,1) in → pixel (0,0) out | `top_module` | **8 / 16** | |

---

## 2. `top_module` (`RTL/adder_tree/top_module.v`, `RTL/systolic_aray/top_module.v`)

**Role.** Glue for one complete stand-alone filter. The two files are identical
except for the core they instantiate.

**Inside.** `frame_ctrl` decides *when* the line buffer steps and *where* the
current window center is; `line_buffer` and `window_3x3` build the padded
window; `kernel_regs` freezes the coefficients for the whole frame; the core
computes the pixel.

**Handshake.** The input side is a simple valid/ready pair:
a pixel is consumed when `data_valid_in && o_ready`. `o_ready` drops for
W + 1 cycles after the last pixel of a frame (the drain, see `frame_ctrl`).
There is **no output backpressure**: whoever reads `o_pixel` must take it when
`data_valid_out` = 1 (the AXI wrapper solves this with a FIFO and credits).

**Frame markers.** `o_sof` is high on output pixel (0,0), `o_eol` on the last
pixel of each row. Exactly W × H output pixels are produced per frame.

**Parameters.** `MAX_WIDTH` sets the line buffer depth (largest W).

---

## 3. `frame_ctrl` (`RTL/common/frame_ctrl.v`)

**Role.** The "brain" that the old design did not have. It knows the (row,
column) of every pixel, so borders and row boundaries are handled correctly.

**Input counters.** `c_in` (0..W-1) and `r_in` (0..H+1) count *advances* of
the line buffer. An advance is either a real pixel (`data_valid_in && o_ready`)
or a *drain* step.

**Window center.** A 3×3 window is complete only when the pixel *below-right*
of its center has arrived. The center that belongs to the current advance is
therefore W + 1 pixels older:

```
c_in == 0 : center = (r_in - 2, W - 1)     (previous row's last column)
c_in  > 0 : center = (r_in - 1, c_in - 1)
```

The center is valid only if it lies inside the image. Its flags `top`,
`bottom`, `left`, `right` go to `window_3x3`, which replaces the neighbours that
fall outside the image.

**Drain.** After pixel (H-1, W-1) the windows of the last row still need
"pixels below the image". `frame_ctrl` creates W + 1 internal advances with
`o_ready` = 0, so the last row comes out without waiting for the next frame.

**Frame start.** `o_frame_start` pulses for one clock when pixel (0,0) is
accepted. `kernel_regs` uses it to load a new kernel.

**Output side.** It counts the core's `data_valid_out` to generate `o_sof` and
`o_eol`. This is independent of the core latency, so the same controller works
for both cores.

---

## 4. `line_buffer` (`RTL/common/line_buffer.v`)

**Role.** Stores the two rows above the current pixel.

**Inside.** One RAM of `MAX_WIDTH` words × 16 bit; word `c` holds
`{row r-1, row r-2}` of column `c`. Every advance at column `c`:

1. read word `c` → `q2` = row r-1, `q1` = row r-2;
2. write back `{new pixel, old row r-1}` to the same address.

So one read and one write per clock: a simple dual-port RAM, which maps to a
single BRAM18 (or LUTRAM for small widths). The old version used 2 × W shift
registers, which is expensive and fixed to one width.

`q3` is the current pixel registered so that `q1, q2, q3` (one column of the
window) leave the buffer in the same cycle with `o_valid`.

---

## 5. `window_3x3` (`RTL/common/window_3x3.v`)

**Role.** Turns a stream of columns into a 3×3 window and applies border
padding.

**Stage 1.** Shift register of 3 columns: `{q1,q2,q3}` enters on the right,
the window slides one column per valid input. Border flags are delayed by one
clock to stay aligned with the window.

**Stage 2 (padding, then register).** Padding is applied in two steps:

1. **columns**: if `left`, the left column is replaced; if `right`, the right
   column is replaced;
2. **rows**: if `top`, the top row is replaced; if `bottom`, the bottom row is
   replaced (corners are handled automatically by doing columns first).

The replacement is `0` for `i_pad_mode` = 0 (zero padding) or the center
row/column for `i_pad_mode` = 1 (replicate / clamp-to-edge).

`data_valid_out` pulses only for real centers, so exactly W × H windows reach
the core.

---

## 6. `kernel_regs` (`RTL/common/kernel_regs.v`)

**Role.** Shadow registers for the filter configuration.

**Inside.** Three registers: `o_kernel[71:0]`, `o_shift[3:0]`, `o_bias[15:0]`.
They copy `i_kernel / i_shift / i_bias` only on the clock where `i_update` = 1
(connected to `frame_ctrl.o_frame_start`). The user may change the inputs at
any time; the frame being processed is never torn.

**Reset value.** Identity kernel (`w5` = 1, all others 0, shift 0, bias 0), so
after reset the filter passes the image through unchanged.

**Why the update can be "late".** The core samples the configuration *together
with each window* (config travels down the pipeline with the data). Windows of
the previous frame that are still in the core keep their own coefficients, so
no pipeline drain is needed between kernels.

![kernel_regs](../image/kernel_regs_module.png)

---

## 7. `conv3x3_adder_tree` (`RTL/adder_tree/conv3x3_adder_tree.v`)

**Role.** The parallel (spatial) core: 9 multipliers side by side, then one
adder tree.

![Adder tree core](../image/adder_tree_block_diagram.png)

| Clock | What happens |
| --- | --- |
| 1 | Register `a_r[k] = {0, p_k}` (9-bit signed) and `b_r[k] = w_k` — DSP A/B registers |
| 2 | `m_r[k] = a_r[k] × b_r[k]` (17-bit) — DSP M register |
| 3 | `sum = Σ m_r[k] + bias` (20-bit) — adder tree (LUT + CARRY4, or DSP post-adders) |
| 4 | `scaled = sum >>> shift` |
| 5 | `o_pixel = clip(scaled)`, `data_valid_out` |

`bias` and `shift` are delayed so that each window uses the bias/shift that
arrived with it. **Latency 5.** Short latency, but the 9-input adder is one
wide combinational stage: it limits Fmax and uses more LUTs.

---

## 8. `conv3x3_systolic` (`RTL/systolic_aray/conv3x3_systolic.v`)

**Role.** The pipelined (temporal) core: a 1-D weight-stationary systolic
chain of 9 PEs, one DSP48E1 each, with the partial sum flowing PE1 → PE9.

![Systolic core](../image/systolic_array_block_diagram.png)

**Skew.** The partial sum of a window reaches PE k one clock after PE k-1.
So pixel `p_k` and weight `w_k` of the window must reach PE k exactly k-1
clocks later than PE 1. A `shift_delay` of depth k-1 per tap does this
(depth 0 for PE1 … 8 for PE9). The weight is skewed together with the pixel,
which is what allows a new kernel on the very next window.

**Bias.** Enters as the partial sum of PE1 (`psum[0]`), delayed 2 clocks to
meet PE1's multiplier output. No extra adder.

**Chain.** `psum[k] = psum[k-1] + p_k × w_k` inside PE k's DSP (P register),
`PCOUT → PCIN` cascade, so no fabric adders and no wide combinational paths:
every stage is one DSP.

| Clock | What happens |
| --- | --- |
| 1 … 8 | Skew delays (PE9 waits 8 clocks) |
| 9 … 11 | PE9: A/B reg → M reg → P reg (last partial sum = full sum + bias) |
| 12 | `scaled = psum[9] >>> shift` (shift delayed 11 clocks) |
| 13 | clip, `data_valid_out` |

**Latency 13**, throughput 1 window/clock, critical path = one DSP stage.

---

## 9. `systolic_pe` (`RTL/systolic_aray/systolic_pe.v`)

**Role.** One processing element = one DSP48E1 multiply-accumulate.

![Systolic PE](../image/systolic_pe_module.png)

```
a_r  <= {1'b0, i_pixel}          // A register (9-bit signed, pixel unsigned)
b_r  <= i_weight                 // B register (8-bit signed)
m_r  <= a_r * b_r                // M register (17-bit)
o_partial_sum <= i_partial_sum_in + m_r   // P register (20-bit)
```

`(* use_dsp = "yes" *)` and the exact A/B → M → P register pattern let
synthesis put the whole PE into one DSP48E1 (no LUT multiplier). The pixel is
zero-extended to 9 bits so that 255 stays positive in the signed multiply.

---

## 10. `shift_delay` (`RTL/systolic_aray/shift_delay.v`)

**Role.** A `DEPTH`-clock delay line of `WIDTH` bits (DEPTH = 0 → wire).

It has **no reset on purpose**: a shift register without reset maps to SRL16
LUTs (one LUT per bit for up to 16 clocks) instead of DEPTH × WIDTH
flip-flops. Data validity is tracked separately by the `valid` chain, which
does have a reset, so stale contents never reach the output as valid.

![shift_delay](../image/shift_delay_module.png)

---

## 11. `conv3x3_axis_top` (`RTL/axi_wrapper/conv3x3_axis_top.v`)

**Role.** Turns `top_module` into an IP for the Zynq: AXI4-Stream pixels
in/out (connected to the AXI DMA) and AXI4-Lite registers (written by the ARM).

**Flow control by credits.** The core cannot be stopped once a pixel is
inside, so the wrapper puts a 4096-entry FIFO after it and accepts a new input
pixel only while `accepted − sent < FIFO depth`. Every pixel in flight always
has a free FIFO slot, so nothing is ever lost, whatever `m_axis_tready` does.

**Configuration.** Kernel, shift, bias, size and border mode are copied from
the register file only when no frame is running. `m_axis_tuser` marks the
first pixel, `m_axis_tlast` the last pixel of the frame (or of each line when
`CTRL.tlast_line` = 1). `o_irq` signals frame done. `CYCLES` reports the
measured clocks per frame.

## 12. `conv3x3_axi_lite_regs` (`RTL/axi_wrapper/conv3x3_axi_lite_regs.v`)

Standard AXI4-Lite slave (32-bit data, 6-bit address). Register map: see README
§6.8 (`CTRL`, `STATUS`, `IMG_WIDTH`, `IMG_HEIGHT`, `KERNEL_0..2`, `SHIFT`,
`BIAS`, `CYCLES`, `ID` = 0xC0A3_0100). `CTRL[31]` is a self-clearing soft
reset of the datapath; `STATUS.done` is write-1-to-clear.

## 13. `sync_fifo` (`RTL/axi_wrapper/sync_fifo.v`)

First-word-fall-through FIFO, `WIDTH` = 8, `ADDR_WIDTH` = 12 (4096 words,
one BRAM36). `o_dout` already shows the head word when `o_empty` = 0, so it
drives `m_axis_tdata` directly.

---

## 14. `lcd_spi_ctrl` (`RTL/lcd/lcd_spi_ctrl.v`)

Write-only 4-wire SPI controller (SCK, MOSI, DC, CS) for the 2.8" ILI9341 LCD
(also works with RGB666 panels such as the ILI9488). The ARM writes commands
through an AXI4-Lite register file into a command FIFO; a second AXI DMA
(MM2S) streams pixels on an 8-bit AXI4-Stream. In GRAY mode one grey byte p
is sent as two RGB565 bytes {p[7:3], p[7:5]}, {p[4:2], p[7:3]} (CTRL.rgb565 = 1)
or as three RGB666 bytes {p, p, p} (CTRL.rgb565 = 0); in RAW mode every byte
is sent once. Commands have priority over starting a new pixel. SPI mode 0,
f_SCK = f_aclk / (2 * (CLKDIV + 1)).
Full description, wiring and register map: [LCD_ILI9341.md](LCD_ILI9341.md).

---

## 15. Verification and tools

| Item | What it checks |
| --- | --- |
| `tb/tb_conv_core.v` | Both cores side by side against a reference model in the testbench: 36 kernels (identity, Sobel, Laplacian, Gaussian, box, sharpen, emboss, random…), 46,099 windows, ~15 % input bubbles, kernel change on the last window of a frame. Checks value, latency (13 / 5) and count. Prints `TEST PASSED`. |
| `tb/testbench_top.v` | Full `top_module` on real images, any size (`IMG_W`/`IMG_H` parameters): sharpen/blur x zero/replicate, two frames each, every pixel checked bit-exact against the golden model |
| `golden_model/golden_model.py` | Bit-exact Python model; generates `tb/vectors/<W>x<H>` and compares strictly (no tolerance, no offset search) |
| `scripts/run_sim.py` | One command: vectors + both cores + 64², 128², 256², 37×23 + compare |
| `tb/axi_wrapper/run_axis_tb.py` | Wrapper: AXI-Lite config, 3 frames with random stalls on both stream sides, kernel change between frames |
| `scripts/synth/synth_cores.tcl` | Vivado out-of-context synthesis of both cores, utilisation + timing reports |
| `scripts/vivado/`, `scripts/vitis/`, `sw/` | EBAZ4205 bitstream, bare-metal lwIP app, PC client (`conv_client.py`) |
