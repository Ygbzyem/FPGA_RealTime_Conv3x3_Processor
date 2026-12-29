# FPGA_RealTime_Conv3x3_Processor

[English](README.md) | **Tiếng Việt**

[![HDL](https://img.shields.io/badge/HDL-Verilog--2001-1f6feb)](RTL)
[![Vivado](https://img.shields.io/badge/Vivado-2020.2-orange)](docs/GETTING_STARTED.md)
[![Simulation](https://img.shields.io/badge/xsim-bit--exact%20PASS-brightgreen)](docs/GETTING_STARTED.md)
[![DSP](https://img.shields.io/badge/DSP48E1-9%20m%E1%BB%97i%20l%C3%B5i-8a2be2)](#66-lõi-tích-chập)
[![Board](https://img.shields.io/badge/Board-EBAZ4205%20%28Zynq--7010%29-c51a4a)](#12-chạy-trên-board-ebaz4205)
[![AXI](https://img.shields.io/badge/Interface-AXI4--Stream%20%2B%20AXI4--Lite-555555)](#67-conv3x3_axis_top)
[![License](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

`#FPGA` `#Verilog` `#Image-Processing` `#Convolution` `#Systolic-Array` `#Adder-Tree` `#DSP48E1` `#Zynq` `#EBAZ4205` `#AXI4-Stream` `#Vivado` `#Real-Time`

---

## 1. Mô tả dự án

Dự án hiện thực một bộ xử lý ảnh thời gian thực trên FPGA, dùng phép tích chập 3x3 để chạy các bộ lọc ảnh thông dụng như làm mờ (Blur) và làm nét (Sharpen). Lõi tích chập, tức phần cộng dồn 9 tích của cửa sổ 3x3, được hiện thực bằng **hai kiến trúc phần cứng khác nhau**:

1. **Adder Tree** (`conv3x3_adder_tree.v`): 9 bộ nhân (9 DSP48E1) cùng làm trên một cửa sổ, 9 tích được cộng tổ hợp trong một chu kỳ clock bằng một cây bộ cộng.
2. **Systolic Array** (`conv3x3_systolic.v` + `systolic_pe.v` + `shift_delay.v`): cùng phép cộng 9 số hạng đó được tách thành một chuỗi 9 phần tử xử lý (PE), mỗi PE một DSP48E1, nối với nhau qua đường cascade của DSP. Mỗi PE làm một phép nhân và một phép cộng mỗi chu kỳ, cả 9 PE chạy song song trên 9 cửa sổ khác nhau.

Kernel 3x3 **không viết cứng**: 9 hệ số có dấu, một giá trị dịch (shift) để chuẩn hoá và một bias là các ngõ vào lúc chạy, nên mọi bộ lọc (sharpen, blur, Gaussian, Sobel, Laplacian, emboss, ...) đều nạp được mà không cần tổng hợp lại. Thiết kế nhắm tới board Zynq-7010 (EBAZ4205) qua một wrapper AXI4-Stream / AXI4-Lite (Mục 12).

Hai kiến trúc cho cùng kết quả tích chập nhưng khác nhau về độ dài đường găng (critical path), độ trễ pipeline và tài nguyên phần cứng. Sự đánh đổi này là phần so sánh chính của dự án (xem từ Mục 8).

### 1.2 Mục tiêu

- Hiểu phép tích chập 3x3 hoạt động thế nào và được hiện thực bằng RTL ra sao.
- Hiểu bộ cộng dồn kiểu cây cộng tổ hợp (adder tree) và giới hạn đường găng của nó khi kernel lớn lên.
- Hiểu bộ cộng dồn kiểu mảng systolic (mỗi tầng một MAC) và cách nó đổi độ trễ lấy đường găng ngắn, không phụ thuộc kích thước kernel.
- So sánh định lượng hai kiến trúc về tài nguyên (LUT/FF/DSP) và tần số tối đa (Fmax) bằng báo cáo synthesis và implementation của Vivado, với nhiều độ phân giải ảnh (64x64, 128x128, 256x256).
- Chạy bộ xử lý trên phần cứng thật (EBAZ4205) với ảnh và kernel gửi từ PC.

---

## Mục lục

* [Mô tả dự án](#1-mô-tả-dự-án)
* [Tổng quan hệ thống](#2-tổng-quan-hệ-thống)
* [Sơ đồ khối tổng](#3-sơ-đồ-khối-tổng)
* [Cấu trúc thư mục](#4-cấu-trúc-thư-mục)
* [Danh sách module](#5-danh-sách-module)
* [Đặc tả giao tiếp](#6-đặc-tả-giao-tiếp)
* [Luồng hoạt động của hệ thống](#7-luồng-hoạt-động-của-hệ-thống)
* [Kết quả thực nghiệm](#8-kết-quả-thực-nghiệm)
* [So sánh và đánh đổi](#9-so-sánh-và-đánh-đổi)
* [Hạn chế](#10-hạn-chế)
* [Hướng phát triển](#11-hướng-phát-triển)
* [Chạy trên board EBAZ4205](#12-chạy-trên-board-ebaz4205)

---

## 2. Tổng quan hệ thống

Hệ thống xử lý ảnh xám qua một pipeline dạng luồng (streaming) thời gian thực:

- **Ngõ vào:** ảnh xám được đổi thành dữ liệu điểm ảnh thô (`.hex`/`.txt`) bằng một script Python. Dữ liệu này được đưa vào FPGA mỗi chu kỳ clock một điểm ảnh qua `i_pixel`, kèm tín hiệu `data_valid_in`.
- **Điều khiển khung và xử lý biên:** `frame_ctrl` đếm hàng/cột của từng điểm ảnh. Nó báo cho `window_3x3` khi tâm cửa sổ nằm trên biên ảnh, tự đẩy (drain) hàng cuối ra sau điểm ảnh cuối cùng của khung, và đánh dấu luồng ra bằng `o_sof` (đầu khung) và `o_eol` (cuối hàng).
- **Đệm dòng và tạo cửa sổ:** `line_buffer` lưu 2 hàng ảnh trước đó trong một RAM hai cổng, `window_3x3` ghép chúng với điểm ảnh hiện tại để tạo cửa sổ trượt 3x3 (`p11` đến `p33`). Điểm ảnh nằm ngoài ảnh được thay bằng đệm **zero** (số 0) hoặc **replicate** (lặp điểm mép) theo `i_pad_mode`, nên ảnh ra có **đúng cùng kích thước (W x H)** với ảnh vào.
- **Tích chập:** cửa sổ 3x3 được đưa vào lõi tích chập, nhân từng điểm ảnh với hệ số kernel tương ứng (các ngõ vào lúc chạy `i_kernel`, `i_shift`, `i_bias`, được nạp vào thanh ghi đệm (shadow register) ở đầu mỗi khung) rồi tính `clip_[0,255]((sum + bias) >>> shift)`. **Đây là tầng duy nhất mà Adder Tree và Systolic Array khác nhau**; mọi thứ trước và sau tầng này (`line_buffer`, `window_3x3`, xử lý ngõ ra) giống hệt nhau ở cả hai phiên bản.
- **Ngõ ra:** điểm ảnh kết quả ra ở `o_pixel`, đồng bộ với `data_valid_out`. Một script Python dựng lại luồng điểm ảnh ra thành ảnh xem được.


**Về mặt toán học, tầng tích chập ở trên tính tích chập rời rạc 2D với kernel 3×3, định nghĩa như sau:**

![Convolution General Formula](image/Convolution_General_Formula.png)


**Ghi chú:** x(i+m, j+n) là điểm ảnh của ảnh vào nằm trong cửa sổ 3×3 có tâm tại (i, j), w(m, n) là hệ số kernel ở vị trí (m, n), y(i, j) là điểm ảnh ra sau tích chập. Mục 6.6 mô tả cách Adder Tree và Systolic Array cùng tính công thức này bằng hai cấu trúc phần cứng khác nhau.

---

## 3. Sơ đồ khối tổng

![System Block Diagram](image/Block_Diagram.png)

**Bắt đầu nhanh:** [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md) (clone, chạy toàn bộ mô phỏng, thử ảnh của bạn, synthesis, từng bước một).

Đọc thêm: [docs/MODULES.md](docs/MODULES.md) (cách từng module hoạt động bên trong) và [docs/README_vi.md](docs/README_vi.md) (tóm tắt tiếng Việt cho người mới). Xuất ảnh ra LCD trên board: [docs/LCD_ILI9341.md](docs/LCD_ILI9341.md).

---

## 4. Cấu trúc thư mục

```
FPGA_RealTime_Conv3x3_Processor/
├── RTL/
│   ├── common/                           # dùng chung cho cả hai kiến trúc
│   │   ├── frame_ctrl.v                        # Bộ đếm hàng/cột, cờ biên, drain hàng cuối, SOF/EOL
│   │   ├── line_buffer.v                       # Lưu hai dòng ảnh trước trong một RAM hai cổng
│   │   ├── window_3x3.v                        # Cửa sổ trượt 3x3 + đệm biên zero/replicate
│   │   └── kernel_regs.v                       # Thanh ghi đệm: 9 hệ số, shift, bias (nạp ở đầu khung)
│   ├── adder_tree/                       # Kiến trúc Adder Tree
│   │   ├── conv3x3_adder_tree.v                # conv3x3_adder_tree: 9 bộ nhân DSP + cây cộng 1 chu kỳ
│   │   └── top_module.v                        # Top-level dùng conv3x3_adder_tree
│   ├── systolic_aray/                    # Kiến trúc Systolic Array
│   │   ├── shift_delay.v                       # Dây trễ DEPTH chu kỳ (SRL), căn lệch (skew)
│   │   ├── systolic_pe.v                       # 1 phần tử xử lý = 1 phép nhân-cộng trên DSP48E1
│   │   ├── conv3x3_systolic.v                  # conv3x3_systolic: 9 PE nối chuỗi cascade DSP
│   │   └── top_module.v                        # Top-level dùng conv3x3_systolic
│   ├── axi_wrapper/                      # Tích hợp SoC (AXI4-Stream + AXI4-Lite)
│   │   ├── conv3x3_axis_top.v                  # Top của IP đặt trong block design Zynq
│   │   ├── conv3x3_axi_lite_regs.v             # Tệp thanh ghi AXI4-Lite (kernel, kích thước, điều khiển, trạng thái)
│   │   └── sync_fifo.v                         # FIFO ngõ ra (4096 x 8, BRAM) chịu backpressure
│   └── lcd/                          # Xuất ảnh ra LCD SPI ILI9341 2.8" (EBAZ4205)
│       └── lcd_spi_ctrl.v                      # Bộ điều khiển ghi SPI: lệnh qua AXI4-Lite + điểm ảnh qua AXI4-Stream
├── constraint/
│   ├── constraints.xdc                   # ràng buộc clock cho các lõi chạy riêng
│   └── ebaz4205.xdc                      # chân EBAZ4205 (PHY Ethernet qua EMIO, LED)
├── tb/
│   ├── testbench_top.v                         # testbench top-level tự kiểm tra, mọi kích thước (tham số IMG_W/IMG_H)
│   ├── tb_conv_core.v                          # testbench lõi tự kiểm tra, 36 kernel, cả hai lõi
│   ├── vectors/<W>x<H>/                        # input.hex + expected_<filter>_<pad>.hex (từ golden model)
│   └── axi_wrapper/                            # testbench wrapper (tb_conv3x3_axis_top.v, core_model.v, run_axis_tb.py)
├── golden_model/                         # Công cụ kiểm chứng Python
│   ├── golden_model.py                         # Mô hình bit-exact + sinh vector + so sánh chặt (CLI)
│   ├── compare_my_image.py                     # Kiểm tra ngõ ra của testbench (ví dụ sau khi chạy mô phỏng)
│   └── verification_logs/verification_log.csv  # Bảng Pass/Fail (mỗi dòng một filter x padding x lần chạy)
├── scripts/
│   ├── run_sim.py                        # Regression một lệnh (Vivado xsim): vector + hai lõi + so sánh
│   ├── sim_tools.py                      # Tìm Vivado và chạy xvlog/xelab/xsim (hoặc Icarus) cho các script
│   ├── run_image.py                      # Đưa ảnh của bạn qua RTL (xsim) -> ảnh PNG kết quả + preview
│   ├── synth/synth_cores.tcl             # Synthesis out-of-context hai lõi bằng Vivado (DSP/LUT/FF, timing)
│   ├── vivado/                           # build_ebaz4205.tcl (block design + bitstream + XSA), preset PS7
│   ├── vitis/create_app.tcl              # XSCT: build file ELF bare-metal
│   ├── image_to_hex/                     # Đổi ảnh gốc (.png/.jpg) thành file .hex để nạp vào RTL
│   └── hex_to_image/                     # Đổi file .hex (ngõ ra RTL) thành ảnh xem được
├── sw/
│   ├── ebaz4205_app/src/                       # ứng dụng ARM bare-metal (server TCP lwIP + driver DMA)
│   └── host/                                   # phía PC: conv_client.py, golden model, giả lập board
├── results/<W>x<H>/{adder_tree,systolic_array}/  # ngõ ra RTL, ảnh preview và báo cáo synthesis theo kích thước
├── docs/
│   ├── GETTING_STARTED.md                    # từng bước: clone, mô phỏng, ảnh riêng, synthesis
│   ├── MODULES.md                            # hướng dẫn từng module
│   ├── LCD_ILI9341.md                        # LCD ILI9341 2.8" + cảm ứng trên EBAZ4205
│   ├── README_vi.md                          # tóm tắt tiếng Việt cho người mới
│   └── diagrams/                             # file nguồn draw.io của mọi sơ đồ khối
├── image/                                  # sơ đồ khối (png/svg) + hình minh hoạ
├── README.md                               # README tiếng Anh
└── README.vi.md                            # README tiếng Việt (file này)
```

---

## 5. Danh sách module

| # | Module | File | Vai trò |
| --- | --- | --- | --- |
| 1 | `top_module` | `RTL/<arch>/top_module.v` | Top-level của bộ xử lý luồng: điều khiển khung, line buffer, cửa sổ, thanh ghi kernel và một lõi tích chập. |
| 2 | `frame_ctrl` | `frame_ctrl.v` | Bộ đếm hàng/cột: cờ biên cho tâm cửa sổ, drain hàng cuối (`o_ready`), `o_sof`/`o_eol`, `o_frame_start`. |
| 3 | `line_buffer` | `line_buffer.v` | Lưu 2 dòng ảnh trước trong một RAM hai cổng (hợp với BRAM), xuất một cột gồm 3 hàng. |
| 4 | `window_3x3` | `window_3x3.v` | Tạo cửa sổ 3x3 (p11 đến p33) và đệm zero/replicate ở biên ảnh. |
| 5 | `kernel_regs` | `kernel_regs.v` | Thanh ghi đệm cho kernel lúc chạy: hệ số / shift / bias mới có hiệu lực từ đầu khung kế tiếp. Giá trị reset = kernel đồng nhất (identity). |
| 6 | `conv3x3_adder_tree` | `conv3x3_adder_tree.v` | Lõi tích chập **Adder Tree**: 9 bộ nhân DSP48E1 trên cùng một cửa sổ, các tích + bias được cộng trong một cây cộng tổ hợp, rồi dịch và kẹp. Độ trễ 5 clk. |
| 7 | `conv3x3_systolic` | `conv3x3_systolic.v` | Lõi tích chập **Systolic Array**: 9 PE trên 9 DSP48E1 nối chuỗi cascade, mọi PE đều bận mỗi chu kỳ với một cửa sổ khác nhau. Cổng giống `conv3x3_adder_tree`. Độ trễ 13 clk. |
| 8 | `systolic_pe` | `systolic_pe.v` | Một phần tử xử lý = một DSP48E1: `psum_out = psum_in + pixel x weight` (AREG/BREG, MREG, PREG). |
| 9 | `shift_delay` | `shift_delay.v` | Dây trễ DEPTH chu kỳ tổng quát (không reset, map vào SRL16). Căn điểm ảnh, hệ số, bias và shift theo chuỗi PE. |
| 10 | `conv3x3_axis_top` | `RTL/axi_wrapper/conv3x3_axis_top.v` | Wrapper AXI4-Stream vào/ra + AXI4-Lite của lõi tích chập; là IP đặt cạnh AXI DMA trong block design Zynq. |
| 11 | `conv3x3_axi_lite_regs` | `RTL/axi_wrapper/conv3x3_axi_lite_regs.v` | Tệp thanh ghi AXI4-Lite: 9 hệ số kernel, shift, bias, kích thước ảnh, chế độ biên, trạng thái và bộ đếm chu kỳ. |
| 12 | `sync_fifo` | `RTL/axi_wrapper/sync_fifo.v` | FIFO ngõ ra kiểu first-word-fall-through (4096 x 8 bit) hấp thụ backpressure của AXI-Stream. |
| 13 | `tb_top_module` | `tb/testbench_top.v` | Testbench top-level tự kiểm tra: đưa vào các khung có chu kỳ rảnh ngẫu nhiên, so từng điểm ảnh với golden model. |
| 14 | `tb_conv_core` | `tb/tb_conv_core.v` | Testbench lõi tự kiểm tra: hai lõi so với mô hình tham chiếu, 46.099 cửa sổ, 36 kernel, có kiểm tra độ trễ. |
| 15 | `tb_conv3x3_axis_top` | `tb/axi_wrapper/tb_conv3x3_axis_top.v` | Testbench wrapper tự kiểm tra: cấu hình qua AXI-Lite, các khung AXI-Stream có dừng (stall) ngẫu nhiên. |
| 16 | `lcd_spi_ctrl` | `RTL/lcd/lcd_spi_ctrl.v` | Bộ điều khiển SPI 4 dây cho LCD ILI9341 2.8" trên EBAZ4205: FIFO lệnh qua AXI4-Lite + điểm ảnh AXI4-Stream từ một AXI DMA thứ hai (điểm ảnh xám 8 bit gửi thành 2 byte RGB565, hoặc 3 byte RGB666). Xem [docs/LCD_ILI9341.md](docs/LCD_ILI9341.md). |

---

## 6. Đặc tả giao tiếp

### 6.1 `top_module`

![top_module structure](image/top_module.png)

Tham số: `MAX_WIDTH` (mặc định 256) = độ rộng ảnh lớn nhất = độ sâu của line buffer.

| # | Cổng             | Loại   | Độ rộng | Mô tả                                                              |
| --- | ---------------- | ------ | --------- | ------------------------------------------------------------------ |
| 1 | `i_clk`          | Input  | 1-bit     | Clock hệ thống                                                     |
| 2 | `i_reset`        | Input  | 1-bit     | Reset toàn mạch (đồng bộ, tích cực mức cao)                        |
| 3 | `i_pixel`        | Input  | 8-bit     | Điểm ảnh vào (ảnh xám), theo thứ tự quét raster                    |
| 4 | `data_valid_in`  | Input  | 1-bit     | Điểm ảnh vào hợp lệ (được nhận khi `data_valid_in && o_ready`)     |
| 5 | `i_kernel`       | Input  | 72-bit    | 9 trọng số có dấu 8 bit (w1=p11 ở [7:0] .. w9=p33 ở [71:64])       |
| 6 | `i_shift`        | Input  | 4-bit     | Dịch phải số học sau phép cộng (nạp ở đầu khung)                   |
| 7 | `i_bias`         | Input  | 16-bit    | Bias có dấu: o_pixel = clip((sum + bias) >>> shift)                |
| 8 | `i_img_width`    | Input  | 12-bit    | Độ rộng ảnh W (2 .. `MAX_WIDTH`), giữ nguyên trong một khung       |
| 9 | `i_img_height`   | Input  | 12-bit    | Chiều cao ảnh H (>= 2), giữ nguyên trong một khung                 |
| 10 | `i_pad_mode`     | Input  | 1-bit     | Đệm biên: 0 (zero), 1 (replicate)                                  |
| 11 | `o_pixel`        | Output | 8-bit     | Điểm ảnh kết quả                                                   |
| 12 | `data_valid_out` | Output | 1-bit     | Điểm ảnh ra hợp lệ (đúng W x H xung mỗi khung)                     |
| 13 | `o_sof`          | Output | 1-bit     | Đầu khung: điểm ảnh ra đầu tiên (hàng 0, cột 0)                    |
| 14 | `o_eol`          | Output | 1-bit     | Cuối hàng: điểm ảnh ra cuối cùng của mỗi hàng                      |
| 15 | `o_ready`        | Output | 1-bit     | Bằng 0 trong W+1 chu kỳ sau điểm ảnh cuối của khung (drain hàng cuối) |

**Định thời khung:** điểm ảnh ra ở (hàng r, cột c) cần điểm ảnh vào (r+1, c+1), nên luồng có độ trễ cố định là W+1 điểm ảnh được nhận cộng với độ trễ pipeline (2 chu kỳ cho `window_3x3` + độ trễ của lõi: 5 clk với adder tree, 13 clk với systolic). Sau điểm ảnh cuối của khung, lõi tự sinh W+1 bước còn thiếu (`o_ready` = 0 trong lúc đó), nên mỗi khung cho ra đúng W x H điểm ảnh. Khung được đếm từ lúc reset; không cần ngõ vào báo đầu khung. `i_kernel`, `i_shift` và `i_bias` được chép vào `kernel_regs` khi điểm ảnh (0,0) của khung được nhận (`frame_start`), nên có thể đổi chúng bất cứ lúc nào và chúng có hiệu lực từ khung kế tiếp.

### 6.2 `line_buffer`

![line_buffer structure](image/line_buffer_module.png)

| # | Cổng        | Loại   | Độ rộng  | Mô tả                                                         |
| --- | ----------- | ------ | ---------- | ------------------------------------------------------------- |
| 1 | `i_clk`     | Input  | 1-bit      | Clock hệ thống                                                |
| 2 | `i_reset`   | Input  | 1-bit      | Reset các thanh ghi điều khiển (đồng bộ, tích cực mức cao)    |
| 3 | `i_pixel`   | Input  | 8-bit      | Điểm ảnh vào (ảnh xám)                                        |
| 4 | `i_advance` | Input  | 1-bit      | Bước buffer (điểm ảnh được nhận hoặc bước drain, từ `frame_ctrl`) |
| 5 | `i_col`     | Input  | `ADDR_W`-bit | Cột của `i_pixel` = địa chỉ RAM                             |
| 6 | `q1`        | Output | 8-bit      | Cùng cột, 2 dòng trước (hàng trên của cửa sổ)                 |
| 7 | `q2`        | Output | 8-bit      | Cùng cột, dòng trước (hàng giữa)                              |
| 8 | `q3`        | Output | 8-bit      | Điểm ảnh hiện tại, đã qua thanh ghi (hàng dưới)               |
| 9 | `o_valid`   | Output | 1-bit      | `q1..q3` hợp lệ (1 chu kỳ sau `i_advance`)                    |

Hai dòng trước được gói trong một RAM hai cổng đơn giản `MAX_WIDTH x 16-bit` (`{hàng r-1, hàng r-2}`), đọc theo `i_col` và ghi lại một chu kỳ sau. Dữ liệu cũ còn trong RAM từ hàng hoặc khung trước không bao giờ được dùng: `window_3x3` thay nó bằng giá trị đệm.

### 6.3 `window_3x3`

![window_3x3 structure](image/window_3x3_module.png)

| # | Cổng                 | Loại   | Độ rộng | Mô tả                                                   |
| --- | -------------------- | ------ | --------- | -------------------------------------------------------- |
| 1 | `i_clk`              | Input  | 1-bit     | Clock hệ thống                                          |
| 2 | `i_reset`            | Input  | 1-bit     | Reset toàn mạch (đồng bộ, tích cực mức cao)             |
| 3 | `q1`, `q2`, `q3`     | Input  | 8-bit     | Cột cửa sổ mới từ `line_buffer`                         |
| 4 | `data_valid_in`      | Input  | 1-bit     | Ngõ ra `line_buffer` hợp lệ                             |
| 5 | `i_center_valid`     | Input  | 1-bit     | Tâm cửa sổ là một điểm ảnh thật của ảnh                 |
| 6 | `i_top`, `i_bottom`  | Input  | 1-bit     | Tâm nằm ở hàng 0 / hàng H-1                             |
| 7 | `i_left`, `i_right`  | Input  | 1-bit     | Tâm nằm ở cột 0 / cột W-1                               |
| 8 | `i_pad_mode`         | Input  | 1-bit     | 0 = đệm zero, 1 = đệm replicate                         |
| 9 | `p11...p33`          | Output | 8-bit(x9) | 9 điểm ảnh của cửa sổ 3x3 đã đệm biên                   |
| 10 | `data_valid_out`    | Output | 1-bit     | Cửa sổ đã đệm hợp lệ (một xung cho mỗi điểm ảnh ra)     |

Tầng 1 dịch các thanh ghi 3x3 thô; tầng 2 thay các điểm lân cận nằm ngoài ảnh (cột trước, rồi đến hàng, nên các góc đúng). Đệm replicate dùng điểm mép gần nhất, giống `numpy.pad(mode='edge')`.

### 6.4 `frame_ctrl`

![frame_ctrl structure](image/frame_ctrl_module.png)

| # | Cổng               | Loại   | Độ rộng  | Mô tả                                                           |
| --- | ------------------ | ------ | ---------- | ---------------------------------------------------------------- |
| 1 | `i_clk`            | Input  | 1-bit      | Clock hệ thống                                                  |
| 2 | `i_reset`          | Input  | 1-bit      | Reset các bộ đếm (đồng bộ, tích cực mức cao)                    |
| 3 | `data_valid_in`    | Input  | 1-bit      | Điểm ảnh vào hợp lệ                                             |
| 4 | `i_img_width`      | Input  | 12-bit     | Độ rộng ảnh W                                                   |
| 5 | `i_img_height`     | Input  | 12-bit     | Chiều cao ảnh H                                                 |
| 6 | `i_out_valid`      | Input  | 1-bit      | `data_valid_out` của lõi tích chập (cho bộ đếm ngõ ra)          |
| 7 | `o_ready`          | Output | 1-bit      | Bằng 0 trong lúc drain hàng cuối                                |
| 8 | `o_advance`        | Output | 1-bit      | Bước `line_buffer` (điểm ảnh được nhận hoặc bước drain)         |
| 9 | `o_col`            | Output | `ADDR_W`-bit | Cột ngõ vào = địa chỉ `line_buffer`                           |
| 10 | `o_frame_start`   | Output | 1-bit      | Xung 1 chu kỳ khi điểm ảnh (0,0) của khung được nhận            |
| 11 | `o_center_valid`  | Output | 1-bit      | Tâm cửa sổ là điểm ảnh thật (căn theo ngõ ra `line_buffer`)     |
| 12 | `o_top`, `o_bottom` | Output | 1-bit    | Tâm ở hàng 0 / hàng H-1                                         |
| 13 | `o_left`, `o_right` | Output | 1-bit    | Tâm ở cột 0 / cột W-1                                           |
| 14 | `o_sof`           | Output | 1-bit      | Điểm ảnh ra (0,0)                                               |
| 15 | `o_eol`           | Output | 1-bit      | Điểm ảnh ra ở cột W-1                                           |

### 6.5 `kernel_regs`

![kernel_regs structure](image/kernel_regs_module.png)

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | Clock hệ thống |
| 2 | `i_reset` | Input | 1-bit | Reset đồng bộ; nạp kernel đồng nhất (identity) |
| 3 | `i_update` | Input | 1-bit | Xung 1 chu kỳ ở đầu khung: chép giá trị đang chờ ra ngõ ra |
| 4 | `i_kernel` | Input | 72-bit | Hệ số đang chờ (đổi được bất cứ lúc nào) |
| 5 | `i_shift` | Input | 4-bit | Shift đang chờ |
| 6 | `i_bias` | Input | 16-bit | Bias đang chờ |
| 7 | `o_kernel` | Output | 72-bit | Hệ số đang dùng, đưa tới lõi |
| 8 | `o_shift` | Output | 4-bit | Shift đang dùng |
| 9 | `o_bias` | Output | 16-bit | Bias đang dùng |

Trong `top_module`, `i_update` được nối với `frame_ctrl.o_frame_start`, nên kernel ghi vào giữa khung chỉ áp dụng từ khung sau và không bao giờ làm "rách" ảnh.

### 6.6 Lõi tích chập

Lõi tích chập là tầng duy nhất khác nhau giữa hai kiến trúc. Hai lõi có cổng giống hệt nhau, nên lõi nào cũng gắn được vào `top_module.v` mà không cần sửa module khác, và cả hai cùng tính

```
o_pixel = clip_[0,255]( ( sum_{k=1..9} w_k * p_k  +  bias ) >>> shift )
```

với `w_k` có dấu 8 bit, `bias` có dấu 16 bit, `shift` 0..15 (dịch số học, làm tròn về âm vô cùng; dùng `bias = 2^(shift-1)` để làm tròn về số gần nhất). Kernel không còn viết cứng và không còn cổng `mode`: kernel 3x3 bất kỳ được nạp lúc chạy mà không cần tổng hợp lại.

Cách xếp hệ số trên `i_kernel[71:0]`:

| Bit | `[7:0]` | `[15:8]` | `[23:16]` | `[31:24]` | `[39:32]` | `[47:40]` | `[55:48]` | `[63:56]` | `[71:64]` |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Hệ số | w1 (p11) | w2 (p12) | w3 (p13) | w4 (p21) | w5 (p22) | w6 (p23) | w7 (p31) | w8 (p32) | w9 (p33) |

Ví dụ kernel (tất cả đã kiểm chứng bit-exact trong `tb_conv_core.v`):

| Kernel | Hệ số (w1..w9) | shift | bias |
| --- | --- | --- | --- |
| Identity (mặc định khi reset) | 0 0 0 0 1 0 0 0 0 | 0 | 0 |
| Sharpen (làm nét) | 0 -1 0 -1 5 -1 0 -1 0 | 0 | 0 |
| Box blur (~1/9) | 57 x 9 | 9 | 256 |
| Blur cũ (RTL trước, x114 >> 10) | 114 x 9 | 10 | 0 |
| Gaussian | 1 2 1 2 4 2 1 2 1 | 4 | 8 |
| Sobel X | -1 0 1 -2 0 2 -1 0 1 | 0 | 0 |
| Sobel Y | -1 -2 -1 0 0 0 1 2 1 | 0 | 0 |
| Laplacian | 0 1 0 1 -4 1 0 1 0 | 0 | 0 |
| Laplacian 8 (dời về xám giữa) | -1 -1 -1 -1 8 -1 -1 -1 -1 | 2 | 512 |
| Emboss (chạm nổi) | -2 -1 0 -1 1 1 0 1 2 | 0 | 128 |

#### 6.6.1 Adder Tree: `conv3x3_adder_tree.v`

![conv3x3_adder_tree structure](image/adder_tree_block_diagram.png)

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | Clock hệ thống |
| 2 | `i_reset` | Input | 1-bit | Reset đồng bộ, tích cực mức cao |
| 3 | `data_valid_in` | Input | 1-bit | `p11..p33` đang giữ một cửa sổ hợp lệ |
| 4 | `i_kernel` | Input | 72-bit | 9 hệ số có dấu 8 bit (cách xếp ở trên) |
| 5 | `i_shift` | Input | 4-bit | Dịch phải số học sau khi cộng bias |
| 6 | `i_bias` | Input | 16-bit (có dấu) | Cộng vào tổng 9 số hạng trước khi dịch |
| 7 | `p11...p33` | Input | 8-bit (x9) | Cửa sổ điểm ảnh 3x3 |
| 8 | `o_pixel` | Output | 8-bit | Kết quả tích chập, kẹp trong 0..255 |
| 9 | `data_valid_out` | Output | 1-bit | `o_pixel` hợp lệ (`data_valid_in` trễ 5 clk) |

**Cách hoạt động:** tầng 1-2: 9 DSP48E1 nhân 9 điểm ảnh của cùng một cửa sổ với hệ số của chúng (AREG/BREG, MREG). Tầng 3: một cây cộng tổ hợp cộng 9 tích và bias. Tầng 4: dịch số học. Tầng 5: kẹp. Bias và shift được làm trễ cùng cửa sổ nên kernel có thể đổi giữa hai cửa sổ liên tiếp.

#### 6.6.2 Systolic Array

![Systolic Array overview](image/systolic_array_block_diagram.png)

**Cách hoạt động:** mảng systolic 1 chiều kiểu weight-stationary (trọng số đứng yên). PE thứ k giữ hệ số w_k và nhận điểm ảnh p_k đã bị làm lệch k-1 chu kỳ (`shift_delay`), nên nó cộng tích của mình vào tổng riêng phần mà PE k-1 đã tính cho cùng cửa sổ đó một chu kỳ trước. Tổng riêng phần đi từ PE1 -> PE9 trên đường cascade của DSP48E1 (PCOUT -> PCIN); bias đi vào PE1 làm tổng riêng phần ban đầu. Mỗi chu kỳ cả 9 DSP đều làm việc, mỗi DSP trên một cửa sổ khác nhau, nên thông lượng là 1 điểm ảnh/clk mà đường găng mỗi tầng chỉ có một bộ cộng. Độ trễ 13 clk = 8 (skew) + 3 (pipeline DSP) + 2 (shift, kẹp).

##### 6.6.2.1 `conv3x3_systolic.v`

Bảng cổng giống mục 6.6.1 (cổng 1 đến 9); `data_valid_out` là `data_valid_in` trễ **13** clk.

##### 6.6.2.2 `systolic_pe.v`

![systolic_pe structure](image/systolic_pe_module.png)

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | Clock hệ thống |
| 2 | `i_reset` | Input | 1-bit | Reset đồng bộ, tích cực mức cao |
| 3 | `i_pixel` | Input | 8-bit | Điểm ảnh ứng với vị trí của PE này, đã làm lệch |
| 4 | `i_weight` | Input | 8-bit (có dấu) | Hệ số ứng với vị trí của PE này, đã làm lệch |
| 5 | `i_partial_sum_in` | Input | 20-bit (có dấu) | Tổng riêng phần từ PE trước (bias với PE1) |
| 6 | `o_partial_sum` | Output | 20-bit (có dấu) | `i_partial_sum_in + i_pixel x i_weight`, qua thanh ghi |

Tham số: `ACC_WIDTH` (mặc định 20). Độ trễ pixel/weight -> ngõ ra 3 clk, tổng riêng phần -> ngõ ra 1 clk.

##### 6.6.2.3 `shift_delay.v`

![shift_delay structure](image/shift_delay_module.png)

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | Clock hệ thống |
| 2 | `i_data` | Input | `WIDTH`-bit | Tín hiệu cần làm trễ |
| 3 | `o_data` | Output | `WIDTH`-bit | `i_data` trễ `DEPTH` clk (`DEPTH = 0`: nối thẳng) |

Cố ý không có reset: dây trễ được map vào LUT SRL16; chuỗi valid mới mang reset.

### 6.7 `conv3x3_axis_top`

![conv3x3_axis_top structure](image/conv3x3_axis_top.png)

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1 | `aclk` | Input | 1-bit | Clock (FCLK0, 100 MHz trên EBAZ4205) |
| 2 | `aresetn` | Input | 1-bit | Reset AXI, tích cực mức thấp (đồng bộ) |
| 3 | `s_axi_*` | Input/Output | AXI4-Lite, địa chỉ 6-bit, dữ liệu 32-bit | Giao tiếp thanh ghi (xem 6.8) |
| 4 | `s_axis_tdata` | Input | 8-bit | Luồng điểm ảnh vào (từ AXI DMA MM2S) |
| 5 | `s_axis_tvalid` | Input | 1-bit | Điểm ảnh vào hợp lệ |
| 6 | `s_axis_tready` | Output | 1-bit | Wrapper nhận được điểm ảnh (lõi sẵn sàng, còn credit FIFO, khung chưa xong) |
| 7 | `s_axis_tlast`, `s_axis_tuser` | Input | 1-bit | Có nhận nhưng không dùng (kích thước khung lấy từ IMG_WIDTH / IMG_HEIGHT) |
| 8 | `m_axis_tdata` | Output | 8-bit | Luồng điểm ảnh ra (tới AXI DMA S2MM) |
| 9 | `m_axis_tvalid` | Output | 1-bit | Điểm ảnh ra hợp lệ |
| 10 | `m_axis_tready` | Input | 1-bit | Phía sau sẵn sàng (backpressure) |
| 11 | `m_axis_tlast` | Output | 1-bit | Điểm ảnh cuối của khung (hoặc của mỗi hàng khi CTRL.tlast_line = 1) |
| 12 | `m_axis_tuser` | Output | 1-bit | Điểm ảnh đầu của khung (start of frame) |
| 13 | `o_irq` | Output | 1-bit | Ngắt báo xong khung (mức, STATUS.done & CTRL.irq_en) |

**Cách hoạt động:** lõi không có backpressure, nên wrapper chỉ nhận điểm ảnh khi (số điểm đã nhận − số điểm đã gửi) < độ sâu FIFO. Nhờ vậy mọi điểm ảnh đang ở trong lõi luôn có sẵn một ô trống trong FIFO. Kernel, shift, bias, kích thước và chế độ biên chỉ được chép vào thanh ghi đệm khi không có khung nào đang chạy, nên kernel mới không bao giờ làm rách ảnh. Mỗi khung cho ra đúng W × H điểm ảnh.

### 6.8 `conv3x3_axi_lite_regs`

![conv3x3_axi_lite_regs structure](image/conv3x3_axi_lite_regs.png)

| Offset | Tên | Truy cập | Mô tả |
| --- | --- | --- | --- |
| 0x00 | CTRL | RW | bit0 irq_en, bit1 biên (0 zero, 1 replicate), bit2 tlast_line, bit31 soft reset (tự xoá) |
| 0x04 | STATUS | RO / W1C | bit0 busy, bit1 done (ghi 1 để xoá), [31:16] số khung |
| 0x08 | IMG_WIDTH | RW | 2..2048 điểm ảnh |
| 0x0C | IMG_HEIGHT | RW | 2..4095 dòng |
| 0x10 | KERNEL_0 | RW | {w4, w3, w2, w1}, mỗi số có dấu 8 bit, w1 nhân với p11 |
| 0x14 | KERNEL_1 | RW | {w8, w7, w6, w5} |
| 0x18 | KERNEL_2 | RW | {w9} |
| 0x1C | SHIFT | RW | 0..15, kết quả = (sum + bias) >>> shift |
| 0x20 | BIAS | RW | có dấu 16 bit, cộng trước khi dịch |
| 0x24 | CYCLES | RO | số chu kỳ clock của khung vừa xong (từ ngõ vào đầu tới ngõ ra cuối) |
| 0x28 | ID | RO | 0xC0A3_0100 |

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1-7 | `s_axi_*` | Input/Output | AXI4-Lite | AXI4-Lite slave chuẩn (một giao dịch ghi/đọc mỗi lần, phản hồi OKAY) |
| 8 | `o_img_width` / `o_img_height` | Output | 12 / 16-bit | Kích thước ảnh |
| 9 | `o_kernel` | Output | 72-bit | {w9, ..., w1} |
| 10 | `o_shift` | Output | 4-bit | Shift chuẩn hoá |
| 11 | `o_bias` | Output | 16-bit có dấu | Bias |
| 12 | `o_border_mode`, `o_tlast_line`, `o_irq_en` | Output | 1-bit | Các bit CTRL |
| 13 | `o_soft_reset` | Output | 1-bit | Xung reset datapath 1 chu kỳ |
| 14 | `i_busy`, `i_frame_done` | Input | 1-bit | Trạng thái từ wrapper |
| 15 | `i_frame_cycles` | Input | 32-bit | Số chu kỳ của khung vừa xong |

### 6.9 `sync_fifo`

![sync_fifo structure](image/sync_fifo.png)

| # | Cổng | Loại | Độ rộng | Mô tả |
| --- | --- | --- | --- | --- |
| 1 | `i_clk` | Input | 1-bit | Clock |
| 2 | `i_reset` | Input | 1-bit | Reset đồng bộ, tích cực mức cao |
| 3 | `i_wr_en` | Input | 1-bit | Cho phép ghi (`data_valid_out` của lõi) |
| 4 | `i_din` | Input | WIDTH | Dữ liệu vào |
| 5 | `i_rd_en` | Input | 1-bit | Lấy word đang ở `o_dout` ra |
| 6 | `o_dout` | Output | WIDTH | Đầu FIFO (hợp lệ khi `o_empty` = 0) |
| 7 | `o_empty` | Output | 1-bit | FIFO rỗng |
| 8 | `o_full` | Output | 1-bit | FIFO đầy |
| 9 | `o_count` | Output | ADDR_WIDTH+1 | Số word đang lưu |

---

## 7. Luồng hoạt động của hệ thống

### 1. Tầng ngõ vào

- **Tiền xử lý (Python):** ảnh gốc được đổi thành ma trận giá trị điểm ảnh 8 bit (0–255) bằng `image_to_hex.py`, lưu vào `input_data.hex`.
- **Nạp dữ liệu:** khi mô phỏng (`tb/testbench_top.v`), file `.hex` được đọc và đẩy từng điểm ảnh vào `i_pixel` (mỗi clock được nhận một điểm ảnh, cho phép có chu kỳ rảnh ngẫu nhiên).

### 2. Tầng xử lý

- **Điều khiển khung:** `frame_ctrl.v` theo dõi hàng/cột của từng điểm ảnh, đánh dấu biên ảnh và drain hàng cuối ở cuối mỗi khung.
- **Đệm dữ liệu:** `line_buffer.v` lưu 2 dòng trước trong một RAM hai cổng.
- **Tạo cửa sổ 3x3:** `window_3x3.v` ghép dữ liệu line buffer với điểm ảnh hiện tại để lấy cửa sổ 3x3 (`p11` đến `p33`) và đệm biên (zero hoặc replicate).
- **Tính tích chập:** cửa sổ 3x3 được gửi vào lõi tích chập (`conv3x3_adder_tree.v` hoặc `conv3x3_systolic.v`, tuỳ kiến trúc được gắn trong `top_module.v`), lõi áp kernel lúc chạy (`kernel_regs`) và tính `clip((sum + bias) >>> shift)`.

### 3. Tầng ngõ ra

- **Đồng bộ:** `data_valid_out` lên 1 để báo `o_pixel` đã sẵn sàng (đúng W x H lần mỗi khung); `o_sof` / `o_eol` đánh dấu ranh giới khung và hàng.
- **Hậu xử lý (Python):** file `.hex` ngõ ra được `hex_to_image.py` đọc và dựng lại thành ảnh xem được.

### 4. Kiểm chứng

Hướng dẫn từng bước cho người vừa clone repo: [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md).

Golden model (`golden_model/golden_model.py`) tính cùng kết quả số nguyên cố định như RTL, kể cả biên zero/replicate: `y = clip_[0,255]((sum(w * p) + bias) >>> shift)` (sharpen: kernel `[0,-1,0; -1,5,-1; 0,-1,0]`, shift 0; blur: tất cả bằng 114, shift 10, tức `sum * 114 >>> 10`). Phép so sánh là **chặt: đúng 100 % từng bit, không dò độ lệch, không có ngưỡng đạt.**

Trình mô phỏng là **Vivado xsim** (`xvlog` / `xelab` / `xsim`, có sẵn trong mọi bản cài Vivado). `run_sim.py` tìm nó trên `PATH`, trong `$XILINX_VIVADO`, hoặc trong bản cài mới nhất ở `C:/Xilinx/Vivado/<version>`; nếu không thấy thì truyền `--vivado-bin`. Thư mục làm việc (`xsim.dir`, log) nằm ở `build/sim/<test>/`, không được commit. Cần Python 3 + numpy.

```powershell
# một lệnh: test lõi + vector + hai lõi + mọi kích thước + so sánh chặt
python scripts/run_sim.py
python scripts/run_sim.py --sizes 64x64 37x23                          # chỉ một số kích thước
python scripts/run_sim.py --vivado-bin "C:/Xilinx/Vivado/2020.2/bin"   # Vivado không có trên PATH
python scripts/run_sim.py --sim iverilog                               # dùng Icarus thay cho xsim

# hoặc chạy tay bằng xsim, từ thư mục gốc repo (adder tree, 64x64)
python golden_model/golden_model.py gen --input-hex results/64x64/adder_tree/input_data_64.hex --width 64 --height 64 --out tb/vectors/64x64
xvlog tb/testbench_top.v RTL/common/frame_ctrl.v RTL/common/kernel_regs.v RTL/common/line_buffer.v RTL/common/window_3x3.v RTL/adder_tree/conv3x3_adder_tree.v RTL/adder_tree/top_module.v
xelab tb_top_module -s sim                 # kích thước khác: thêm -generic_top IMG_W=128 -generic_top IMG_H=128
xsim sim -R                                # vector lấy từ tb/vectors/<IMG_W>x<IMG_H> (hoặc -testplusarg DATA_DIR=...)
python golden_model/compare_my_image.py --size 64x64 --arch "Adder Tree"
```

Trong giao diện Vivado: thêm `RTL/common/*.v` và `RTL/<arch>/*.v` của **một** kiến trúc làm design source, `tb/testbench_top.v` làm simulation source, đặt `tb_top_module` làm simulation top và thêm `-testplusarg DATA_DIR=<repo>/tb/vectors/<W>x<H>` vào *Simulation Settings > xsim.simulate.xsim.more_options* (GUI chạy từ thư mục riêng của nó, nên dùng đường dẫn tuyệt đối). Testbench mặc định mô phỏng 64x64; muốn kích thước khác thì đặt tham số trong Tcl Console: `set_property generic {IMG_W=128 IMG_H=128} [get_filesets sim_1]` (thêm `MAX_WIDTH=<W>` nếu ảnh rộng hơn 256).

**Ảnh của bạn** (mọi định dạng Pillow đọc được, đổi sang ảnh xám 8 bit và thu nhỏ để cạnh dài nhất là 256 px, trừ khi có `--size WxH`, tối đa 4095 x 4095):

```powershell
python scripts/run_image.py C:/Users/me/Pictures/cat.jpg
python scripts/run_image.py C:/Users/me/Pictures/cat.jpg --size 320x240 --arch both
```

Kết quả nằm ở `build/image_test/<tên>_<W>x<H>/<arch>/`: `preview.png` (ảnh vào + 4 ảnh ra của RTL, mỗi ảnh ghi OK nếu bit-exact với golden model), cùng `input.png`, `output_<filter>_<pad>.png` và `expected_<filter>_<pad>.png` với các file `.hex` của chúng. Thư mục vector nào cũng đổi được thành ảnh bằng `python scripts/hex_to_image/hex_to_png.py <thư mục>`.

Mỗi lần chạy testbench gửi mọi cấu hình (sharpen/blur x zero/replicate) thành hai khung liền nhau với 10 % chu kỳ rảnh ngẫu nhiên ở ngõ vào, rồi kiểm tra từng điểm ảnh, `o_sof`, `o_eol`, số điểm ảnh ra (đúng 2 x W x H) và độ trễ không đổi.

| Kích thước ảnh | Adder Tree | Systolic Array |
|---|---|---|
| 64x64   | 4/4 PASS, 0 sai khác | 4/4 PASS, 0 sai khác |
| 128x128 | 4/4 PASS, 0 sai khác | 4/4 PASS, 0 sai khác |
| 256x256 | 4/4 PASS, 0 sai khác | 4/4 PASS, 0 sai khác |
| 37x23 (không vuông, ngẫu nhiên) | 4/4 PASS, 0 sai khác | 4/4 PASS, 0 sai khác |

Độ trễ (điểm ảnh (1,1) được nhận -> điểm ảnh ra (0,0) hợp lệ): 8 chu kỳ (adder tree), 16 chu kỳ (systolic array).

Các lõi cũng được test riêng với kernel bất kỳ (`tb/tb_conv_core.v`): 46.099 cửa sổ, 36 kernel (identity, sharpen, box, blur cũ, Gaussian, Sobel X/Y, Laplacian, emboss, các kernel giá trị cực biên và 20 kernel ngẫu nhiên với shift và bias ngẫu nhiên), bong bóng (bubble) ngẫu nhiên, đổi kernel liên tục và ghi đè thanh ghi đang chờ giữa khung. Cả hai lõi: 0 sai khác, 0 lỗi độ trễ.

`run_sim.py` chạy test này đầu tiên. Chạy tay bằng xsim:

```powershell
xvlog tb/tb_conv_core.v RTL/common/kernel_regs.v RTL/systolic_aray/systolic_pe.v RTL/systolic_aray/shift_delay.v RTL/systolic_aray/conv3x3_systolic.v RTL/adder_tree/conv3x3_adder_tree.v
xelab tb_conv_core -s sim
xsim sim -R         # in bảng kết quả theo từng kernel và TEST PASSED
```

---

## 8. Kết quả thực nghiệm

### 8.1 Phương pháp đo timing

Fmax được suy ra từ báo cáo Timing Summary của Vivado sau implementation, theo công thức:

```
Fmax = 1 / (Chu kỳ clock − WNS)
```

trong đó **WNS (Worst Negative Slack)** đọc trực tiếp từ Design Timing Summary. Cùng một file ràng buộc clock (`constraints.xdc`, chu kỳ 5,500 ns) được dùng cho mọi kích thước ảnh và cả hai kiến trúc, nên các giá trị Fmax so sánh trực tiếp được với nhau.

> Bảng 8.2 và 8.3 được đo trên RTL cũ (kernel viết cứng, line buffer bằng thanh ghi dịch). Với hệ số hằng, Vivado gộp mọi phép nhân thành bộ cộng LUT, nên cả hai lõi chỉ dùng **1 DSP** (phép `x114` của blur). Chúng sẽ được thay bằng kết quả ở mục 8.4.

### 8.2 Adder Tree (`conv3x3_adder_tree.v`, RTL cũ)

| Kích thước ảnh | LUT | FF | DSP | WNS (ns) | Fmax (MHz) |
|---|---|---|---|---|---|
| 64x64   | 201 | 259 | 1 | 0.150  | 186.9 |
| 128x128 | 233 | 323 | 1 | 0.116  | 185.7 |
| 256x256 | 297 | 451 | 1 | -0.002 | 181.75 |

Độ trễ pipeline: **3 chu kỳ clock** (cố định, không phụ thuộc kích thước ảnh)

### 8.3 Systolic Array (`conv3x3_systolic.v`, RTL cũ)

| Kích thước ảnh | LUT | FF | DSP | WNS (ns) | Fmax (MHz) |
|---|---|---|---|---|---|
| 64x64   | 579 | 478 | 1 | 0.133  | 186.3 |
| 128x128 | 611 | 542 | 1 | -0.013 | 181.4 |
| 256x256 | 671 | 670 | 1 | 0.037  | 183.05 |

Độ trễ pipeline: **10 chu kỳ clock** (cố định, không phụ thuộc kích thước ảnh)

### 8.4 Lõi kernel lúc chạy (RTL hiện tại)

| Lõi | DSP48E1 | Độ trễ lõi | Nguồn |
| --- | --- | --- | --- |
| `conv3x3_adder_tree` | 9 | 5 clk | Yosys `synth_xilinx -family xc7 -flatten` |
| `conv3x3_systolic` | 9 | 13 clk | Yosys `synth_xilinx -family xc7 -flatten` |

**Vivado 2020.2, xc7z010clg400-1, synthesis out-of-context, clock 5,5 ns (182 MHz):**

| Thiết kế | DSP48E1 | LUT | FF | BRAM | WNS (setup) | WHS (hold) | Fmax ước tính |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `top_module` (systolic, MAX_WIDTH 256) | 9 | 301 | 504 | 1 x RAMB18 | +0.483 ns | +0.083 ns | ~199 MHz |
| `conv3x3_systolic` (chỉ lõi, `synth_cores.tcl`) | 9 | 133 | 321 | - | +2.481 ns | - | ~330 MHz |
| `conv3x3_adder_tree` (chỉ lõi, `synth_cores.tcl`) | 9 | 161 | 97 | - | -0.854 ns | - | ~157 MHz |

Ước tính sau synthesis (trước place & route), 0 cảnh báo. Adder tree bị giới hạn bởi bộ cộng 10 ngõ vào chạy trong một chu kỳ (ngõ ra DSP -> chuỗi carry -> thanh ghi `sum`); systolic array mỗi tầng chỉ có một bộ cộng sau (post-adder) của DSP. Cả hai đều cao hơn nhiều so với clock fabric 100 MHz dùng trên EBAZ4205. Mô phỏng hành vi bằng xsim trên cùng project: 64x64, 4/4 cấu hình bit-exact.

Vivado: `vivado -mode batch -source scripts/synth/synth_cores.tcl` (mặc định part xc7z010clg400-1, 5,5 ns; part/chu kỳ khác: `-tclargs <part> <period_ns>`) in một dòng tóm tắt cho mỗi lõi (DSP48E1, LUT, FF, WNS) và ghi `build/synth/summary.txt`, `<core>_utilization.rpt` và `<core>_timing.rpt`. Kỳ vọng: DSP48E1 = 9 mỗi lõi và WNS >= 0.

---

## 9. So sánh và đánh đổi

### Adder Tree
- Ít LUT/FF hơn Systolic Array ở mọi kích thước ảnh đã thử, vì không cần thanh ghi dịch để căn điểm ảnh.
- Độ trễ pipeline thấp nhất (5 chu kỳ cho lõi), không phụ thuộc kích thước ảnh.
- Fmax gần bằng Systolic Array ở mọi kích thước (xem ghi chú bên dưới).

### Systolic Array
- Nhiều LUT/FF hơn Adder Tree, chủ yếu do các chuỗi `shift_delay` cần để căn từng điểm ảnh trong 9 điểm (và hệ số) theo vị trí của nó trong chuỗi PE; các chuỗi này giờ map vào LUT SRL16 thay vì flip-flop.
- Độ trễ cao hơn (13 chu kỳ cho lõi), là đánh đổi có chủ ý để có đường găng mỗi tầng ngắn và không phụ thuộc kích thước.
- Fmax gần bằng Adder Tree ở mọi kích thước (xem ghi chú bên dưới).
- **Phần LUT/FF dôi ra (tương đối) giảm khi ảnh lớn lên**: 2,88×/1,85× ở 64x64, còn 2,62×/1,68× ở 128x128 và 2,26×/1,49× ở 256x256 (Systolic so với Adder Tree). Điều này hợp lý: các chuỗi căn `shift_delay` có kích thước theo *kernel* (cố định 9 vị trí), không theo kích thước ảnh, còn chi phí của `line_buffer` (dùng chung cho hai kiến trúc) tăng theo độ rộng ảnh. Khi ảnh lớn lên, phần chi phí chung đang tăng này làm loãng phần chi phí cố định riêng của Systolic Array.

> **Ghi chú: vì sao Fmax gần như bằng nhau:** ở RTL cũ, cả hai lõi dùng chung tầng blur cuối (`sum × 114 >>> 10`), nhiều khả năng đó mới là đường găng thật, chứ không phải phần cộng khác nhau giữa hai thiết kế. Với kernel 3x3, phép cộng của Adder Tree (4 mức cộng) đã đủ nhanh nên rút ngắn nó bằng Systolic Array không cho Fmax cao hơn đáng kể. Với hệ số lúc chạy (mục 8.4), các bộ nhân là DSP thật và tầng `x114` đã bỏ, nên phải đo lại để so sánh. Kết quả cũng có thể khác với kernel lớn hơn (5x5, 7x7), khi phép cộng sâu hơn của Adder Tree có thể trở thành đường găng.

---

## 10. Hạn chế

- Chỉ kiểm chứng bằng mô phỏng RTL và synthesis (các bảng Vivado ở Mục 8.2–8.3 đo trên RTL cũ); chưa chạy trên phần cứng FPGA thật (chưa đo Fmax/công suất trên board).
- Chỉ thử với ảnh xám; ảnh RGB được xử lý thành 3 lượt, mỗi lượt một kênh 8 bit (mỗi lượt một lần truyền DMA).
- Kích thước ảnh tối đa 2048 x 4095 trên wrapper AXI.
- `top_module` không có backpressure ở ngõ ra (phía sau phải nhận một điểm ảnh mỗi chu kỳ); wrapper AXI thêm backpressure bằng FIFO ngõ ra.
- Không được đổi kích thước ảnh và chế độ đệm biên giữa một khung.
- Các số Fmax lấy từ phân tích timing tĩnh của Vivado, không đo trên chip thật; Fmax thực trên board có thể khác một chút do nhiệt độ/điện áp/sai lệch quy trình.

---

## 11. Hướng phát triển

- Tuỳ chọn lấy trị tuyệt đối ở ngõ ra (|Gx| cho Sobel mà không cần bias dời) và chế độ kết hợp |Gx| + |Gy|.
- Mở rộng so sánh cho kernel lớn hơn (5x5, 7x7) để xem khoảng cách Fmax giữa Adder Tree và Systolic Array tăng theo kích thước kernel thế nào.
- RGB song song (3 lõi, 27 DSP, vẫn nằm trong 80 DSP của Zynq-7010).
- Số liệu tài nguyên / Fmax / công suất đo trên board EBAZ4205 (mục 12).

---

## 12. Chạy trên board EBAZ4205

![EBAZ4205 system](image/ebaz4205_system.png)

PC gửi ảnh và kernel qua Ethernet. Lõi ARM (bare-metal, lwIP) ghi các thanh ghi kernel, khởi động AXI DMA để đẩy điểm ảnh qua `conv3x3_axis_top` rồi trả về DDR, sau đó gửi kết quả lại cho PC. Đổi kernel không bao giờ cần bitstream mới.

**Phần cứng cần có:** EBAZ4205 (XC7Z010), nguồn 12 V, USB-UART 3,3 V ở J7 (115200 baud), cáp JTAG tương thích Xilinx, cáp LAN.

**Build và chạy**

```bash
# 1. mô phỏng wrapper (Vivado xsim + Python), lõi thật
python tb/axi_wrapper/run_axis_tb.py --rtl RTL/systolic_aray

# 2. bitstream + XSA (Vivado 2020.2 trở lên), core = systolic_aray hoặc adder_tree
vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl -tclargs systolic_aray

# 3. ứng dụng bare-metal (Vitis Classic XSCT)
xsct scripts/vitis/create_app.tcl
#    nạp FPGA + chạy ELF từ Vitis qua JTAG; IP của board = 192.168.1.10

# 4. phía PC
pip install -r sw/host/requirements.txt
python sw/host/conv_client.py --image photo.jpg --kernel sobel_x --ip 192.168.1.10
python sw/host/conv_client.py --image photo.jpg --kernel "0,-1,0,-1,5,-1,0,-1,0" --border replicate
python sw/host/conv_client.py --list-kernels
```

Không có board thì chạy `python sw/host/board_emulator.py` và dùng `--ip 127.0.0.1` để thử công cụ phía PC với cùng giao thức.

**Xuất ra LCD (tuỳ chọn):** một LCD SPI ILI9341 2.8" có cảm ứng cắm vào header DATA1 hiển thị từng khung và kết quả; các nút cảm ứng đổi kernel ngay trên board. Sơ đồ nối dây, bản đồ thanh ghi và các bước build: [docs/LCD_ILI9341.md](docs/LCD_ILI9341.md).

**Kết quả trên EBAZ4205** (sẽ điền sau lần chạy board đầu tiên): LUT / FF / DSP / BRAM, WNS ở 100 MHz, số điểm ảnh/clk đo từ thanh ghi CYCLES.
