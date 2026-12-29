# 2.8" ILI9341 LCD output on EBAZ4205

The board shows every frame and its convolution result on a 2.8" 320 x 240
ILI9341 SPI TFT with an XPT2046 resistive touch panel (the common red module
with an SD card slot). Touch buttons choose the kernel and the border mode
and re-run the accelerator on the last frame, so a new kernel needs neither
the PC nor a new bitstream.

![lcd_spi_ctrl block diagram](../image/lcd_spi_ctrl_module.png)

Screen layout (host mock-up of `ui.c`, 256 x 256 frame scaled to 240 x 240):

![LCD screen layout](../image/lcd_ui_ili9341.png)

The module and the touch panel were checked on an ESP32-S3 first (image,
colours, raw touch range); the numbers in `xpt2046.c` come from that test.

## 1. System

```
PC (conv_client.py) --Ethernet--> ARM (lwIP) --> DDR --> AXI DMA #1 --> conv3x3_axis_top --> AXI DMA #1 --> DDR
                                                  |
                                                  +--> AXI DMA #2 (MM2S) --> lcd_spi_ctrl --SPI--> ILI9341
ARM <-- PS SPI1 (EMIO, 1.3 MHz) <-- XPT2046 touch;  T_IRQ --> lcd_spi_ctrl STATUS[4]
```

| Block | Address | Role |
| --- | --- | --- |
| `axi_dma_lcd` | `0x4041_0000` | AXI DMA, MM2S only, 8-bit stream: reads the image from DDR |
| `lcd_0` (`lcd_spi_ctrl`) | `0x43C1_0000` | Command FIFO + pixel splitter + SPI shifter |
| PS SPI1 over EMIO | PS peripheral | XPT2046 touch controller (`XSpiPs` driver) |
| `IRQ_F2P[3]` | ID 64 | LCD DMA done (the driver polls, the interrupt is optional) |

## 2. Wiring (header DATA1, 2 x 10, 2.0 mm pitch, bank 35 = 3.3 V)

| LCD pin | Direction (FPGA) | DATA1 pin | FPGA ball | Top-level port |
| --- | --- | --- | --- | --- |
| SCK | out | 5 | A20 | `lcd_sck` |
| SDI (MOSI) | out | 6 | H16 | `lcd_mosi` |
| DC/RS | out | 7 | B19 | `lcd_dc` |
| CS | out | 8 | B20 | `lcd_cs_n` |
| RESET | out | 9 | C20 | `lcd_rst_n` |
| LED | out | 11 | H17 | `lcd_bl` |
| T_CLK | out | 13 | D20 | `touch_sclk` |
| T_CS | out | 14 | D18 | `touch_cs_n` |
| T_DIN | out | 15 | H18 | `touch_mosi` |
| T_DO | in (pull-up) | 16 | D19 | `touch_miso` |
| T_IRQ | in (pull-up) | 17 | F20 | `touch_irq_n` |
| SDO (MISO) | - | not connected | - | write-only controller, nothing is read back |
| SD_CS, SD_MOSI, SD_MISO, SD_SCK | - | not connected | - | SD card slot, not used |
| GND | - | 3 | - | common ground |
| VCC | - | **not from DATA1** | - | 5 V from a separate supply (the module has a 3.3 V regulator; 3.3 V only with jumper J1 closed) |

DATA1 pins 1-2 (`VCC-DATA`) carry the board input voltage (5-12 V), never
connect the LCD VCC there. Check pin 3 = GND with a multimeter first.
DATA1 has a 2.0 mm pitch: standard 2.54 mm Dupont wires do not fit, use
2.0 mm jumper wires or a 2.0 to 2.54 mm adapter. Keep the wires short
(under 15 cm) for 25 MHz SCK.

## 3. `lcd_spi_ctrl` interface

| # | Gate | Type | Bit-width | Description |
| --- | --- | --- | --- | --- |
| 1 | `aclk` | Input | 1-bit | Clock, FCLK0 100 MHz |
| 2 | `aresetn` | Input | 1-bit | Reset, active low (synchronous) |
| 3 | `s_axi_*` | Input/Output | AXI4-Lite, 6-bit addr, 32-bit data | Register interface (section 4) |
| 4 | `s_axis_tdata` | Input | 8-bit | Pixel stream from the LCD DMA |
| 5 | `s_axis_tvalid` | Input | 1-bit | Pixel valid |
| 6 | `s_axis_tready` | Output | 1-bit | High when enabled, the previous pixel is handed over and no command is queued |
| 7 | `s_axis_tlast` | Input | 1-bit | Accepted, not used (the window size is set by CASET/PASET) |
| 8 | `o_lcd_sck` | Output | 1-bit | SPI clock, mode 0, `100 MHz / (2 (CLKDIV + 1))` |
| 9 | `o_lcd_mosi` | Output | 1-bit | SPI data, MSB first, changes on the falling SCK edge |
| 10 | `o_lcd_dc` | Output | 1-bit | 0 = command byte, 1 = parameter / pixel byte |
| 11 | `o_lcd_cs_n` | Output | 1-bit | Chip select, low from the first bit to CLKDIV + 2 clocks after the last bit |
| 12 | `o_lcd_rst_n` | Output | 1-bit | Panel reset = CTRL[1] (0 after reset: panel held in reset) |
| 13 | `o_lcd_bl` | Output | 1-bit | Backlight = CTRL[2] |
| 14 | `i_touch_irq_n` | Input | 1-bit | XPT2046 PENIRQ, synchronised, read in STATUS[4] |

Parameter: `CMD_FIFO_AW` (default 5, 32-entry command FIFO). Uses
`RTL/axi_wrapper/sync_fifo.v`.

## 4. Register map (base `0x43C1_0000`)

| Offset | Name | Access | Description |
| --- | --- | --- | --- |
| 0x00 | CTRL | RW | bit0 enable (accept stream), bit1 lcd_rst_n, bit2 backlight, bit3 raw_mode (0 = grey, 1 = raw: 1 byte -> 1 SPI byte), bit4 cs_hold, bit5 rgb565 (grey format: 1 = RGB565, 1 byte -> 2 SPI bytes; 0 = RGB666, 1 byte -> 3 SPI bytes), bit31 soft reset (self-clearing) |
| 0x04 | STATUS | RO | bit0 busy, bit1 FIFO full, bit2 FIFO empty, bit3 pixel in progress, bit4 touch pressed, [13:8] FIFO count |
| 0x08 | CLKDIV | RW | SCK half period = CLKDIV + 1 clocks (reset 2 = 16.7 MHz; 1 = 25 MHz; 0 = 50 MHz) |
| 0x0C | CMD | WO | Push one command byte (DC = 0) |
| 0x10 | DATA | WO | Push one parameter / data byte (DC = 1) |
| 0x14 | PIXCNT | RO / write clears | Stream bytes accepted |
| 0x18 | ID | RO | `0x1CD0_0200` (map v2.0; v1.0 `0x9488_0100` had no rgb565 bit) |

Grey pixel `p` in RGB565 mode (R = G = B):

| SPI byte | Bits 7..0 | Meaning |
| --- | --- | --- |
| 1 | `p[7:3], p[7:5]` | R5, upper 3 bits of G6 |
| 2 | `p[4:2], p[7:3]` | lower 3 bits of G6, B5 |

A CMD / DATA write while the FIFO is full is held on the bus (no BVALID)
until a slot is free, so software never loses a byte.

## 5. How one byte leaves the pins (clock by clock)

`d = CLKDIV + 1` clocks per SCK half period. Example `CLKDIV = 0` (d = 1, 50 MHz):

| Clock | Event | SCK | MOSI | CS_n |
| --- | --- | --- | --- | --- |
| 0 | `load`: byte enters `sh`, `bitcnt = 0`, `divcnt = 0` | 0 | bit 7 | 0 |
| 1 | `tick`: rising edge, the panel samples bit 7 | 1 | bit 7 | 0 |
| 2 | `tick`: falling edge, `bitcnt = 1`, next bit | 0 | bit 6 | 0 |
| ... | two clocks per bit | | | |
| 15 | rising edge, the panel samples bit 0 | 1 | bit 0 | 0 |
| 16 | falling edge = `last_fall`: if another byte is ready it loads now (no gap), else `cs_tail` | 0 | next bit 7 | 0 |
| 17-18 | `cs_tail` for one half period, then CS goes high | 0 | - | 1 at 18 |

So one byte takes exactly `16 d` clocks, one grey pixel `32 d` clocks in
RGB565 mode (0.32 us at 50 MHz SCK), `48 d` in RGB666 mode. The testbench measures 16.0 clocks per byte at
CLKDIV = 0.

Byte priority: (1) the remaining bytes of a pixel already taken, (2) the
command FIFO, (3) a new pixel from the stream. A new pixel is taken only when
the FIFO is empty, so `CASET / PASET / RAMWR` written just before the DMA
starts always reach the panel first.

## 6. Frame rate (SPI limit, RGB565 = 2 bytes per pixel)

| Area | Bits per frame | 16.7 MHz | 25 MHz | 50 MHz |
| --- | --- | --- | --- | --- |
| 128 x 128 | 262,144 | 63.6 fps | 95.4 fps | 190.7 fps |
| 240 x 240 (image area) | 921,600 | 18.1 fps | 27.1 fps | 54.3 fps |
| 320 x 240 (full screen) | 1,228,800 | 13.6 fps | 20.3 fps | 40.7 fps |

The driver starts at 25 MHz (`LCD_CLKDIV_DEFAULT = 1` in
`sw/ebaz4205_app/src/lcd_ili9341.h`). The ILI9341 datasheet write cycle is
100 ns (10 MHz); most modules work at 25-40 MHz with short wires. If the
picture shows noise, use `LCD_CLKDIV_DEFAULT = 4` (10 MHz).

## 7. Software (`sw/ebaz4205_app/src/`)

| File | Role |
| --- | --- |
| `lcd_ili9341.c/.h` | Panel reset and init (RGB565, landscape MADCTL `0x28`), window set, grey / RGB565 drawing through the LCD DMA |
| `xpt2046.c/.h` | Touch read over PS SPI1 (median of 7 samples, pressure >= 1000), calibration |
| `ui.c/.h` | Screen layout: image area 240 x 240 on the left (frame scaled to fit), panel 80 x 240: kernel name, `<` `>` buttons, Show IN/OUT, Pad ZERO/REPL, status (PL cycles, fps) |
| `font8x16.h` | 8 x 16 ASCII font, made by `sw/ebaz4205_app/tools/make_font.py` |
| `conv_server.c` | After each gray frame: keep a copy, show it; touch -> re-run `conv3x3_run()` on the copy |

Touch calibration: the default values in `xpt2046.c` were measured on this
module (both axes run opposite to the screen in landscape). A press counts
after two settled readings in a row (`PRESS_POLLS` in `ui.c`). If the
buttons react at the wrong place, print the raw values of
`xpt2046_read_raw()` while touching the four corners and put them in
`xpt2046_cal_t`. If red and blue are swapped, change MADCTL `0x28` to `0x20`
in `lcd_ili9341.c`.

## 8. Build and run

```
python tb/lcd/run_lcd_tb.py
vivado -mode batch -source scripts/vivado/build_ebaz4205.tcl
xsct scripts/vitis/create_app.tcl
python sw/host/conv_client.py --image photo.jpg --kernel sharpen --ip 192.168.1.10
```

The first command runs the self-checking testbench (`TEST PASSED`). After
the board starts, the UART shows `lcd: ILI9341 ready`; each image sent from
the PC appears on the screen, and the buttons work on the last image.
