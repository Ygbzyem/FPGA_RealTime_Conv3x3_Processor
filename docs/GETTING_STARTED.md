# Getting Started: clone, simulate, synthesize

Step-by-step guide for running every test of this repository on a fresh
machine. All commands are given for **Windows PowerShell** and are run from the
repository root. Each step lists what you should see; if you do not see it, go
to [Troubleshooting](#troubleshooting).

| Step | What it checks | Command | Time |
| --- | --- | --- | --- |
| 1 | tools installed | `python --version`, Vivado path | 1 min |
| 2 | full RTL regression (both cores, 4 image sizes, 36 kernels) | `python scripts/run_sim.py` | ~5 min |
| 3 | AXI4-Stream / AXI4-Lite wrapper | `python tb/axi_wrapper/run_axis_tb.py --rtl RTL/systolic_aray` | ~1 min |
| 4 | your own image through the RTL | `python scripts/run_image.py <image>` | ~1 min |
| 5 | compare RTL outputs with the golden model | `python golden_model/compare_my_image.py ...` | seconds |
| 6 | synthesis: 9 DSP per core, timing | `vivado -mode batch -source scripts/synth/synth_cores.tcl` | ~2 min |
| 7 | (optional) Vivado GUI project | see step 7 | - |
| 8 | (optional) bitstream + board | README section 12 | - |

---

## 1. Requirements

| Tool | Version | Used for |
| --- | --- | --- |
| Vivado (any edition, WebPACK is free) | 2020.2 or newer | xsim simulator, synthesis, bitstream |
| Python | 3.8 or newer | golden model, test vectors, scripts |
| numpy, Pillow | see `sw/host/requirements.txt` | golden model, images |
| git | any | clone |

```powershell
git clone https://github.com/Ygbzyem/FPGA_RealTime_Conv3x3_Processor.git
cd FPGA_RealTime_Conv3x3_Processor
python -m pip install numpy pillow
python --version
```

The scripts find Vivado by themselves: on `PATH`, in the `XILINX_VIVADO`
variable, or the newest install under `C:/Xilinx/Vivado/<version>` or
`C:/AMDDesignTools/<version>/Vivado`. If yours is elsewhere, add
`--vivado-bin "<vivado>/bin"` to the simulation commands below.

Everything the tools generate goes to `build/` (ignored by git), so the
repository stays clean.

---

## 2. Full RTL regression

```powershell
python scripts/run_sim.py
```

What it does:

1. `tb/tb_conv_core.v`: both cores with 36 kernels (identity, sharpen, blur,
   Gaussian, Sobel, Laplacian, emboss, random...), random bubbles, kernel changes
   between frames. Expect `TEST PASSED`.
2. For 64x64, 128x128, 256x256 and 37x23 images and for both architectures:
   generates vectors with the golden model, runs `tb/testbench_top.v`
   (sharpen / blur x zero / replicate padding, two frames each) and re-checks
   every output pixel in Python.

Expected last line: **`ALL PASS`**. Every case prints
`[PASS] ... bit-exact, max err 0`.

Options: `--sizes 64x64 37x23` (only some sizes), `--gap 30` (30 % idle input
cycles), `--skip-core`, `--no-log` (do not append to
`golden_model/verification_logs/verification_log.csv`).

---

## 3. AXI wrapper test

```powershell
python tb/axi_wrapper/run_axis_tb.py --rtl RTL/systolic_aray
python tb/axi_wrapper/run_axis_tb.py --rtl RTL/adder_tree
```

Expected: `[PASS] 3 frames, 5101 pixels, all bit-exact`. The test writes the
kernel over AXI4-Lite and streams three frames of different sizes with random
`TVALID` / `TREADY` stalls.

---

## 4. Run your own image

Put the image anywhere (png, jpg, bmp, ...):

```powershell
python scripts/run_image.py C:/Users/<you>/Pictures/photo.jpg
python scripts/run_image.py C:/Users/<you>/Pictures/photo.jpg --size 320x240 --arch both
```

| Part | Meaning |
| --- | --- |
| image path | any image; put it in quotes if the path has spaces |
| `--size WxH` | size after resizing, 3x3 to 4095x4095. Default: keep the aspect ratio, longest side 256 px |
| `--arch` | `systolic_aray` (default), `adder_tree` or `both` |

The image is converted to 8-bit grayscale, then simulated with sharpen and blur,
zero and replicate padding.

Results: `build/image_test/<name>_<W>x<H>/<arch>/`

| File | Content |
| --- | --- |
| `preview.png` | **open this one**: input + the 4 RTL outputs, each marked `OK` when bit-exact |
| `input.png` / `input.hex` | the grayscale image that was simulated |
| `output_<filter>_<pad>.png` / `.hex` | RTL result |
| `expected_<filter>_<pad>.png` / `.hex` | golden model result |

To turn any folder of `.hex` files into images:
`python scripts/hex_to_image/hex_to_png.py <folder>` (e.g. `tb/vectors/64x64`).

---

## 5. Compare with the golden model

Steps 2 and 4 already compare every pixel. To re-check a folder on its own and
get the report (pixel errors, PSNR, a `*.diff.png` for any mismatch, one line
per case in `golden_model/verification_logs/verification_log.csv`):

```powershell
python golden_model/compare_my_image.py --size 64x64 --arch "Systolic Array"
python golden_model/compare_my_image.py --size 320x240 --vectors build/image_test/photo_320x240/systolic_aray --arch "Systolic Array"
```

`--size` must match the folder. Expected: four `[PASS]` lines and
`RESULT: PASS - RTL is 100 % bit-exact with the golden model`.

The golden model itself (`golden_model/golden_model.py`) can also be used
directly: `gen` writes vectors, `compare` checks one output file. Run
`python golden_model/golden_model.py gen -h` or `compare -h` for the options.

---

## 6. Synthesis (DSP count and timing)

```powershell
C:\Xilinx\Vivado\2020.2\bin\vivado.bat -mode batch -source scripts/synth/synth_cores.tcl
```

(Use your Vivado version in the path.) Out-of-context synthesis of both cores
for the EBAZ4205 part `xc7z010clg400-1` at 5.5 ns. Other part / period:
`-tclargs <part> <period_ns>`.

Expected summary at the end of the log (also in `build/synth/summary.txt`):

```
== conv3x3_systolic    DSP48E1 =  9  LUT =  133  FF =  321  WNS = 2.481 ns @ 5.5 ns (MET)
== conv3x3_adder_tree  DSP48E1 =  9  LUT =  161  FF =   97  WNS = -0.854 ns @ 5.5 ns (VIOLATED)
```

Both cores must use **9 DSP48E1**. The adder tree does not reach 182 MHz
(about 157 MHz) because of its single-cycle 10-input adder; this is the expected
trade-off against the systolic array (README section 9). Both are far above
the 100 MHz used on the board. Detailed reports:
`build/synth/<core>_utilization.rpt`, `<core>_timing.rpt`.

---

## 7. Optional: Vivado GUI project

One project per architecture (both `top_module.v` files define the same module).

1. *Create Project*, location `<repo>/build`, RTL project.
2. *Add Files*: `RTL/common/*.v` and the 4 files of `RTL/systolic_aray/`
   (or `RTL/adder_tree/`). **Untick "Copy sources into project".**
3. Constraints: `constraint/constraints.xdc`. Part: `xc7z010clg400-1`.
4. *Add Sources > simulation sources*: `tb/testbench_top.v`; set
   `tb_top_module` as simulation top. It simulates 64x64 by default; for
   another size see the note after step 6.
5. In the Tcl Console:
   ```
   set_property -name {xsim.simulate.runtime} -value {all} -objects [get_filesets sim_1]
   set_property -name {xsim.simulate.xsim.more_options} -value {-testplusarg DATA_DIR=<repo>/tb/vectors/64x64} -objects [get_filesets sim_1]
   ```
   Use the absolute path with `/`.
6. *Run Behavioral Simulation*: four `[PASS]` lines and `ALL TESTS PASSED`.

   Other size (e.g. 128x128): generate the vectors first (step 2 or
   `golden_model.py gen`), then in the Tcl Console
   ```
   set_property generic {IMG_W=128 IMG_H=128} [get_filesets sim_1]
   set_property -name {xsim.simulate.xsim.more_options} -value {-testplusarg DATA_DIR=<repo>/tb/vectors/128x128} -objects [get_filesets sim_1]
   ```
   Images wider than 256 also need `MAX_WIDTH=<W>` in the generic list.
7. Synthesis: add `-mode out_of_context` to *Settings > Synthesis > More
   Options* (the core has more ports than the package has pins), then
   *Run Synthesis*, *Report Utilization* (9 DSP) and *Report Timing Summary*.

---

## 8. Optional: bitstream and board

See README section 12 (*On-board Deployment: EBAZ4205*). The bitstream can be
built without the board:

```powershell
C:\Xilinx\Vivado\2020.2\bin\vivado.bat -mode batch -source scripts/vivado/build_ebaz4205.tcl -tclargs systolic_aray
```

---

## Troubleshooting

| Message | Fix |
| --- | --- |
| `Vivado xsim not found` | add `--vivado-bin "C:/Xilinx/Vivado/<version>/bin"` |
| `... is not recognized as the name of a cmdlet` (PowerShell) | wrong Vivado version in the path; check `C:\Xilinx\Vivado\` |
| `No module named numpy` / `PIL` | `python -m pip install numpy pillow` |
| a test prints `[FAIL]` | open `build/sim/<test>/xvlog.log`, `xelab.log`, `xsim.log`; for image mismatches look at the `*.diff.png` |
| GUI simulation stops early or prints nothing | `xsim.simulate.runtime` must be `all` (default is 1000 ns) |
| GUI simulation reads `tb/vectors/...` and fails | `DATA_DIR` must be an absolute path |
| `--sim iverilog` | Icarus Verilog is also supported, but Vivado xsim is the reference flow |
