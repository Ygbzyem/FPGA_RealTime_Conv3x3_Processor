# Bộ xử lý tích chập 3×3 thời gian thực trên FPGA (bản tiếng Việt)

Tài liệu này dành cho người mới đọc project. Bản đầy đủ nằm ở
[README.vi.md](../README.vi.md) (tiếng Việt) và [README.md](../README.md) (tiếng Anh); giải thích từng module ở [MODULES.md](MODULES.md).

![Sơ đồ khối tổng](../image/Block_Diagram.png)

---

## 1. Project này làm gì?

Mạch nhận ảnh xám 8 bit, **mỗi xung clock một điểm ảnh**, và trả ra ảnh đã lọc
bằng một **kernel 3×3** (bộ lọc làm nét, làm mờ, phát hiện biên Sobel,
Laplacian, Gaussian…). Mỗi điểm ảnh ra được tính theo công thức:

```
y = kẹp_vào_[0, 255]( (w1·p11 + w2·p12 + … + w9·p33 + bias) >>> shift )
```

* `p11 … p33`: 9 điểm ảnh của cửa sổ 3×3 quanh điểm đang xét (p22 là tâm).
* `w1 … w9`: 9 hệ số của kernel, số có dấu 8 bit (−128 … 127).
* `bias`: số có dấu 16 bit cộng vào trước khi chia; `shift`: dịch phải 0 … 15 bit
  (tức là chia cho 2^shift để chuẩn hoá).

Ví dụ: làm mờ Gaussian `[1 2 1; 2 4 2; 1 2 1]` có tổng hệ số 16 nên dùng
`shift = 4`, `bias = 8` (để làm tròn). Làm nét `[0 −1 0; −1 5 −1; 0 −1 0]` có
tổng 1 nên `shift = 0`, `bias = 0`.

## 2. Những gì đã thay đổi so với bản cũ

| Vấn đề ở bản cũ | Cách sửa |
| --- | --- |
| Kernel viết cứng trong RTL, chỉ có 2 chế độ (`mode` = làm nét / làm mờ) | Kernel là **cổng vào** (`i_kernel`, `i_shift`, `i_bias`), đổi được lúc chạy, không cần tổng hợp lại |
| Không xử lý biên ảnh: cửa sổ ở mép trái lấy điểm ảnh của hàng trước, hàng đầu dùng dữ liệu rác, ảnh ra bị lệch | Thêm `frame_ctrl` đếm hàng/cột, đánh dấu biên; `window_3x3` đệm biên bằng 0 hoặc lặp lại điểm mép |
| Golden model che lỗi bằng cách tự dò độ lệch và chỉ cần đúng 95 % | Golden model mới so sánh **chính xác từng bit**, không dò lệch |
| Mảng systolic thực chất chỉ dùng 1 bộ nhân (các PE chạy lần lượt) | **9 PE chạy song song trên 9 DSP48E1**, nối chuỗi bằng đường cascade của DSP |
| Line buffer là 2 × W thanh ghi dịch, cố định một độ rộng | Một RAM 2 cổng, hỗ trợ mọi độ rộng tới `MAX_WIDTH` |
| Chỉ mô phỏng, chưa chạy trên board | Thêm wrapper AXI + phần mềm cho board **EBAZ4205** (Zynq-7010), PC gửi ảnh qua Ethernet |

## 3. Đường đi của một điểm ảnh

1. **`frame_ctrl`** biết điểm ảnh đang ở hàng nào, cột nào; biết tâm cửa sổ
   hiện tại có nằm ở mép trên/dưới/trái/phải không. Sau điểm ảnh cuối của khung
   hình, nó tự "đẩy" thêm W + 1 bước để hàng cuối ra hết (lúc này `o_ready` = 0).
2. **`line_buffer`** lưu 2 hàng ảnh phía trên trong một RAM, mỗi xung đọc ra một
   cột 3 điểm ảnh.
3. **`window_3x3`** ghép 3 cột liên tiếp thành cửa sổ 3×3 và thay các điểm nằm
   ngoài ảnh bằng 0 (zero padding) hoặc bằng điểm mép (replicate).
4. **`kernel_regs`** giữ kernel cố định trong suốt một khung hình; kernel mới
   chỉ được nạp khi điểm ảnh (0,0) của khung hình tiếp theo vào.
5. **Lõi tích chập** (chọn một trong hai) nhân 9 cặp, cộng, cộng bias, dịch phải,
   kẹp về 0 … 255.

Mỗi khung hình W × H vào thì ra đúng W × H điểm ảnh, `o_sof` đánh dấu điểm đầu,
`o_eol` đánh dấu điểm cuối mỗi hàng.

## 4. Hai kiến trúc lõi tích chập

### 4.1 Cây cộng (adder tree)

![Lõi adder tree](../image/adder_tree_block_diagram.png)

9 bộ nhân chạy cùng lúc, kết quả đi vào một cây cộng 9 đầu vào. Độ trễ
**5 clock**. Ưu điểm: trễ ngắn, dễ hiểu. Nhược điểm: phép cộng 9 số nằm gọn
trong một tầng nên là đường găng (giới hạn tần số) và tốn LUT hơn.

### 4.2 Mảng systolic (9 DSP nối chuỗi)

![Lõi systolic](../image/systolic_array_block_diagram.png)

9 phần tử xử lý (PE), mỗi PE là **một DSP48E1** làm phép `tổng_ra = tổng_vào + p × w`.
Tổng riêng phần đi qua PE1 → PE9, mỗi PE thêm một tích. Vì tổng đến PE thứ k
chậm hơn PE1 đúng k − 1 clock, điểm ảnh và hệ số của PE thứ k cũng được làm
trễ k − 1 clock (gọi là **skew**, dùng `shift_delay`). Bias được đưa vào làm
tổng ban đầu của PE1.

Độ trễ **13 clock**, nhưng mỗi tầng chỉ là một DSP nên chạy được tần số cao
hơn và gần như không tốn LUT cho phép cộng. Cả hai lõi đều nhận **1 cửa sổ mỗi
clock**.

| | Adder tree | Systolic |
| --- | --- | --- |
| DSP48E1 | 9 | 9 |
| Độ trễ lõi | 5 clock | 13 clock |
| Độ trễ toàn mạch (`top_module`) | 8 clock | 16 clock |
| Đường găng | cây cộng 9 đầu vào | một tầng DSP |
| LUT (Yosys, ước lượng) | ~158 | ~67 (+100 SRL16 cho skew) |

## 5. Chạy thử

Hướng dẫn từng bước cho người mới clone repo (tiếng Anh): [GETTING_STARTED.md](GETTING_STARTED.md).

Cần Python 3 (numpy) và Vivado (trình mô phỏng xsim có sẵn trong Vivado).
Script tự tìm Vivado trong `PATH`, biến `XILINX_VIVADO` hoặc bản cài mới nhất ở
`C:/Xilinx/Vivado/<phiên bản>`. Thư mục làm việc của xsim nằm ở `build/sim/`.

```powershell
# Một lệnh: kiểm tra lõi với 36 kernel (Sobel, Laplacian, Gaussian, ...),
# rồi chạy cả hai lõi trên ảnh 64x64, 128x128, 256x256, 37x23 và so sánh
# chính xác từng bit với golden model
python scripts/run_sim.py

# Nếu Vivado không nằm trong PATH
python scripts/run_sim.py --vivado-bin "C:/Xilinx/Vivado/2023.2/bin"

# Testbench của wrapper AXI với lõi thật
python tb/axi_wrapper/run_axis_tb.py --rtl RTL/systolic_aray

# Tổng hợp hai lõi: in số DSP48E1, LUT, FF và WNS của từng lõi
vivado -mode batch -source scripts/synth/synth_cores.tcl
```

Kết quả hiện tại: `tb_conv_core` đúng 46 099 / 46 099 cửa sổ cho cả hai lõi;
`run_sim.py` **ALL PASS** trên mọi kích thước ảnh, cả zero và replicate padding.

### Thử với ảnh của bạn

Ảnh để ở đâu cũng được (png, jpg, bmp, ...). Script tự chuyển sang ảnh xám 8 bit,
thu nhỏ để cạnh dài nhất là 256 px (hoặc theo `--size`), mô phỏng bằng xsim và
so sánh từng pixel với golden model.

```powershell
python scripts/run_image.py C:/Users/tungd/Pictures/images.jpg
python scripts/run_image.py C:/Users/tungd/Pictures/images.jpg --size 320x240 --arch both
```

Các phần có thể thay đổi:

| Phần | Ý nghĩa | Ví dụ |
| --- | --- | --- |
| `C:/Users/tungd/Pictures/images.jpg` | đường dẫn tới ảnh, đổi tên/thư mục tuỳ ý (png, jpg, bmp, ...) | `D:/anh/meo.png` |
| `--size 320x240` | kích thước `RỘNGxCAO` sau khi thu nhỏ, từ 3x3 đến 4095x4095; bỏ đi thì tự giữ tỉ lệ, cạnh dài 256 px | `--size 128x128` |
| `--arch both` | lõi chạy: `systolic_aray` (mặc định), `adder_tree` hoặc `both` | `--arch adder_tree` |

Đường dẫn có dấu cách thì đặt trong ngoặc kép: `"C:/Users/tungd/My Pictures/anh 1.jpg"`.
Ảnh càng lớn mô phỏng càng lâu (256 px khoảng 1 phút một lõi).

Kết quả nằm ở `build/image_test/<tên ảnh>_<W>x<H>/<lõi>/`. Mở `preview.png` để
xem ảnh gốc và 4 ảnh kết quả của RTL (sharpen/blur, padding zero/replicate).

## 6. Chạy trên board EBAZ4205

![Hệ thống EBAZ4205](../image/ebaz4205_system.png)

PC gửi ảnh và kernel qua mạng LAN tới board. Lõi ARM ghi kernel vào thanh ghi
AXI-Lite, AXI DMA đẩy ảnh qua bộ lọc rồi ghi lại vào DDR, ARM gửi ảnh kết quả về
PC. Đổi kernel **không cần nạp lại bitstream**.

```bash
vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl -tclargs systolic_aray
xsct scripts/vitis/create_app.tcl
python sw/host/conv_client.py --image anh.jpg --kernel sobel_x --ip 192.168.1.10
python sw/host/conv_client.py --image anh.jpg --kernel "0,-1,0,-1,5,-1,0,-1,0"
```

Chưa có board thì chạy `python sw/host/board_emulator.py` và dùng
`--ip 127.0.0.1` để thử phần mềm PC.

## 7. Cấu trúc thư mục

| Thư mục | Nội dung |
| --- | --- |
| `RTL/common/` | `frame_ctrl`, `line_buffer`, `window_3x3`, `kernel_regs` (dùng chung) |
| `RTL/adder_tree/` | Lõi cây cộng + `top_module` |
| `RTL/systolic_aray/` | Lõi systolic, `systolic_pe`, `shift_delay` + `top_module` |
| `RTL/axi_wrapper/` | IP AXI cho Zynq: `conv3x3_axis_top`, thanh ghi AXI-Lite, FIFO |
| `tb/` | Testbench tự kiểm tra, vector kiểm thử |
| `golden_model/` | Mô hình Python chính xác từng bit |
| `scripts/` | Mô phỏng một lệnh, tổng hợp, build Vivado/Vitis, chuyển ảnh ↔ hex |
| `sw/` | Phần mềm ARM (lwIP) và phần mềm PC |
| `docs/` | MODULES.md, file này, nguồn draw.io của các sơ đồ |
| `image/` | Sơ đồ khối (png/svg) |

## 8. Thuật ngữ

* **DSP48E1**: khối nhân-cộng cứng trong FPGA Xilinx 7-series, nhân 25×18 bit và cộng 48 bit.
* **Systolic**: dữ liệu "chảy" đều qua chuỗi phần tử giống nhau, mỗi clock một bước.
* **Skew**: làm trễ dữ liệu khác nhau cho từng phần tử để chúng gặp đúng tổng riêng phần.
* **Shadow register**: thanh ghi đệm; giá trị mới chỉ có hiệu lực ở thời điểm an toàn (đầu khung hình).
* **Padding**: cách lấp các điểm ảnh nằm ngoài ảnh khi cửa sổ ở mép.
* **Bit-exact**: kết quả phần cứng giống hệt mô hình phần mềm đến từng bit.
