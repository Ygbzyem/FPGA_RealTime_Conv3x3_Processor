// ============================================================================
// lcd_spi_ctrl.v
// ----------------------------------------------------------------------------
// SPI write-only controller for ILI9341 / ILI9488 class TFT panels (4-wire
// SPI: SCK, MOSI, DC, CS). The EBAZ4205 design drives a 2.8" ILI9341 240x320.
// It lets the ARM send commands through an AXI4-Lite register file, and lets
// an AXI DMA (MM2S) stream image pixels to the panel with no CPU work.
//
//   ARM (AXI4-Lite)  --CMD/DATA writes-->  command FIFO --+
//                                                         +--> byte shifter --> SCK/MOSI/DC/CS
//   AXI DMA (AXIS 8-bit) --> pixel splitter (1, 2 or 3 B) +
//
// GRAY mode turns one 8-bit grey pixel p from the stream into panel colour:
//   CTRL.rgb565 = 1 (ILI9341, COLMOD 0x55): 2 bytes, RGB565 with R = G = B,
//       byte 1 = {p[7:3], p[7:5]}   (R5, G6 upper 3 bits)
//       byte 2 = {p[4:2], p[7:3]}   (G6 lower 3 bits, B5)
//   CTRL.rgb565 = 0 (RGB666, COLMOD 0x66, e.g. ILI9488): 3 bytes {p, p, p}
//       (the panel keeps the 6 upper bits of each byte)
// In RAW mode every stream byte is sent once (software prepares the colour
// bytes, e.g. for coloured buttons and text).
//
// Ordering rule: the command FIFO has priority over starting a new pixel, so
// the ARM can write CASET / PASET / RAMWR and then start the DMA right away;
// a pixel that is half sent always finishes first.
// Software must wait for STATUS.busy = 0 before it writes the next command
// sequence after a stream.
//
// SPI mode 0 (CPOL = 0, CPHA = 0), MSB first. The panel samples MOSI and DC on
// the rising edge of SCK; this block changes them on the falling edge.
//   f_SCK = f_aclk / (2 * (CLKDIV + 1))   (100 MHz: 0 -> 50 MHz, 1 -> 25 MHz,
//                                          2 -> 16.7 MHz (reset value))
// Bytes are sent back to back (16 * (CLKDIV + 1) clocks per byte) while data
// is available. CS goes low together with the first bit and goes high
// CLKDIV + 2 clocks after the last falling SCK edge, unless CTRL.cs_hold = 1.
//
// Register map (byte address, 32-bit registers, base 0x43C1_0000 on EBAZ4205):
//   0x00 CTRL    [0] enable     : 1 = accept pixels from the AXI4-Stream
//                [1] lcd_rst_n  : drives the panel RESET pin (0 = held in reset)
//                [2] backlight  : drives the LED pin (1 = on)
//                [3] raw_mode   : 0 = GRAY (1 stream byte -> 2 or 3 SPI bytes)
//                                 1 = RAW  (1 stream byte -> 1 SPI byte)
//                [4] cs_hold    : 1 = keep CS low even when idle
//                [5] rgb565     : GRAY format, 1 = RGB565 (2 B), 0 = RGB666 (3 B)
//                [31] soft_reset: write 1 -> flush FIFO, stop the shifter (self-clearing)
//   0x04 STATUS  (RO) [0] busy (FIFO, pixel or shifter not empty)
//                     [1] cmd FIFO full   [2] cmd FIFO empty
//                     [3] pixel in progress
//                     [4] touch pressed (XPT2046 T_IRQ is low, synchronised)
//                     [13:8] cmd FIFO word count
//   0x08 CLKDIV  [7:0] SCK half period = CLKDIV + 1 aclk cycles
//   0x0C CMD     (WO) [7:0] push one command byte (DC = 0)
//   0x10 DATA    (WO) [7:0] push one parameter / data byte (DC = 1)
//   0x14 PIXCNT  (RO) stream bytes accepted since the last clear; write = clear
//   0x18 ID      (RO) 0x1CD0_0200 = "LCD SPI controller", map v2.0
//                (v1.0 = 0x9488_0100 had no rgb565 bit)
// A write to CMD / DATA while the FIFO is full is held (no BVALID) until a slot
// frees, so no byte is ever lost.
//
// Coding style: one clock (aclk), synchronous active-high reset inside.
// ============================================================================
module lcd_spi_ctrl #(
    parameter C_S_AXI_ADDR_WIDTH = 6,
    parameter C_S_AXI_DATA_WIDTH = 32,
    parameter CMD_FIFO_AW        = 5          // command FIFO depth = 2**CMD_FIFO_AW
)(
    // (X_INTERFACE attributes let Vivado IP integrator infer the buses when
    //  this file is added to a block design as an RTL module reference)
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:s_axis, ASSOCIATED_RESET aresetn" *)
    input                                 aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input                                 aresetn,

    // ---------------- AXI4-Lite slave (registers) ----------------
    input      [C_S_AXI_ADDR_WIDTH-1:0]   s_axi_awaddr,
    input      [2:0]                      s_axi_awprot,
    input                                 s_axi_awvalid,
    output reg                            s_axi_awready,
    input      [C_S_AXI_DATA_WIDTH-1:0]   s_axi_wdata,
    input      [C_S_AXI_DATA_WIDTH/8-1:0] s_axi_wstrb,
    input                                 s_axi_wvalid,
    output reg                            s_axi_wready,
    output     [1:0]                      s_axi_bresp,
    output reg                            s_axi_bvalid,
    input                                 s_axi_bready,
    input      [C_S_AXI_ADDR_WIDTH-1:0]   s_axi_araddr,
    input      [2:0]                      s_axi_arprot,
    input                                 s_axi_arvalid,
    output reg                            s_axi_arready,
    output reg [C_S_AXI_DATA_WIDTH-1:0]   s_axi_rdata,
    output     [1:0]                      s_axi_rresp,
    output reg                            s_axi_rvalid,
    input                                 s_axi_rready,

    // ---------------- AXI4-Stream slave (pixels from AXI DMA MM2S) -------
    input      [7:0]                      s_axis_tdata,
    input                                 s_axis_tvalid,
    output                                s_axis_tready,
    input                                 s_axis_tlast,   // accepted, not used

    // ---------------- Panel pins ----------------
    output reg                            o_lcd_sck,
    output reg                            o_lcd_mosi,
    output reg                            o_lcd_dc,
    output reg                            o_lcd_cs_n,
    output                                o_lcd_rst_n,
    output                                o_lcd_bl,
    input                                 i_touch_irq_n   // XPT2046 PENIRQ (low = touched)
);

    localparam [31:0] CORE_ID = 32'h1CD0_0200;

    localparam [3:0] REG_CTRL   = 4'h0,  // 0x00
                     REG_STATUS = 4'h1,  // 0x04
                     REG_CLKDIV = 4'h2,  // 0x08
                     REG_CMD    = 4'h3,  // 0x0C
                     REG_DATA   = 4'h4,  // 0x10
                     REG_PIXCNT = 4'h5,  // 0x14
                     REG_ID     = 4'h6;  // 0x18

    wire rst = ~aresetn;

    // ------------------------------------------------------------------
    // Registers
    // ------------------------------------------------------------------
    reg [5:0]  ctrl_r;          // {rgb565, cs_hold, raw_mode, backlight, lcd_rst_n, enable}
    reg [7:0]  clkdiv_r;
    reg [31:0] pixcnt_r;
    reg        soft_rst_r;      // 1-cycle pulse from CTRL[31]

    wire ctrl_enable   = ctrl_r[0];
    wire ctrl_raw      = ctrl_r[3];
    wire ctrl_cs_hold  = ctrl_r[4];
    wire ctrl_rgb565   = ctrl_r[5];
    assign o_lcd_rst_n = ctrl_r[1];
    assign o_lcd_bl    = ctrl_r[2];

    wire dp_rst = rst | soft_rst_r;    // datapath reset (FIFO, splitter, shifter)

    assign s_axi_bresp = 2'b00;   // OKAY
    assign s_axi_rresp = 2'b00;   // OKAY

    // ------------------------------------------------------------------
    // Command FIFO: {dc, byte}
    // ------------------------------------------------------------------
    wire [8:0]           fifo_dout;
    wire                 fifo_empty, fifo_full;
    wire [CMD_FIFO_AW:0] fifo_count;
    wire                 fifo_push;
    wire [8:0]           fifo_din;
    wire                 fifo_pop;

    sync_fifo #(.WIDTH(9), .ADDR_WIDTH(CMD_FIFO_AW)) u_cmd_fifo (
        .i_clk   (aclk),
        .i_reset (dp_rst),
        .i_wr_en (fifo_push),
        .i_din   (fifo_din),
        .i_rd_en (fifo_pop),
        .o_dout  (fifo_dout),
        .o_empty (fifo_empty),
        .o_full  (fifo_full),
        .o_count (fifo_count)
    );

    // ------------------------------------------------------------------
    // AXI4-Lite write channel: AW and W are captured separately, the write
    // is done when both are held (one outstanding write). A write to CMD or
    // DATA waits while the FIFO is full (back-pressure on the bus).
    // ------------------------------------------------------------------
    reg [C_S_AXI_ADDR_WIDTH-1:0] awaddr_r;
    reg                          aw_hold, w_hold;
    reg [31:0]                   wdata_r;
    reg [3:0]                    wstrb_r;

    wire [3:0] wr_idx     = awaddr_r[5:2];
    wire       wr_is_fifo = (wr_idx == REG_CMD) || (wr_idx == REG_DATA);
    wire       do_write   = aw_hold && w_hold && !s_axi_bvalid &&
                            !(wr_is_fifo && fifo_full);

    assign fifo_push = do_write && wr_is_fifo && wstrb_r[0];
    assign fifo_din  = {(wr_idx == REG_DATA), wdata_r[7:0]};

    always @(posedge aclk) begin
        if (rst) begin
            s_axi_awready <= 1'b0;
            s_axi_wready  <= 1'b0;
            s_axi_bvalid  <= 1'b0;
            aw_hold       <= 1'b0;
            w_hold        <= 1'b0;
            awaddr_r      <= {C_S_AXI_ADDR_WIDTH{1'b0}};
            wdata_r       <= 32'd0;
            wstrb_r       <= 4'd0;
        end else begin
            s_axi_awready <= !aw_hold && !s_axi_awready && s_axi_awvalid;
            if (s_axi_awready && s_axi_awvalid) begin
                aw_hold  <= 1'b1;
                awaddr_r <= s_axi_awaddr;
            end
            s_axi_wready <= !w_hold && !s_axi_wready && s_axi_wvalid;
            if (s_axi_wready && s_axi_wvalid) begin
                w_hold  <= 1'b1;
                wdata_r <= s_axi_wdata;
                wstrb_r <= s_axi_wstrb;
            end
            if (do_write) begin
                s_axi_bvalid <= 1'b1;
                aw_hold      <= 1'b0;
                w_hold       <= 1'b0;
            end else if (s_axi_bvalid && s_axi_bready) begin
                s_axi_bvalid <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // Pixel splitter: holds one stream byte and how many SPI bytes of it
    // are still to send (GRAY: 2 for RGB565, 3 for RGB666; RAW: 1).
    // The format is latched with the pixel, so a CTRL write in the middle
    // of a pixel cannot split it wrongly.
    // A new pixel is taken only when the previous one is fully handed to the
    // shifter and no command is waiting.
    // ------------------------------------------------------------------
    reg [7:0] pix_r;
    reg [1:0] pix_left;
    reg       pix_565;          // this pixel is sent as RGB565

    // RGB565 bytes of a grey pixel (R = G = B)
    wire [7:0] g565_hi = {pix_r[7:3], pix_r[7:5]};
    wire [7:0] g565_lo = {pix_r[4:2], pix_r[7:3]};
    wire [7:0] pix_byte = !pix_565        ? pix_r   :
                          (pix_left == 2'd2) ? g565_hi : g565_lo;

    assign s_axis_tready = ctrl_enable && !soft_rst_r && (pix_left == 2'd0) && fifo_empty;
    wire pix_take = s_axis_tvalid && s_axis_tready;

    // next byte for the shifter: an unfinished pixel first, then a command
    wire       src_pix    = (pix_left != 2'd0);
    wire       src_cmd    = !src_pix && !fifo_empty;
    wire       byte_avail = src_pix || src_cmd;
    wire [7:0] next_byte  = src_pix ? pix_byte : fifo_dout[7:0];
    wire       next_dc    = src_pix ? 1'b1  : fifo_dout[8];

    // ------------------------------------------------------------------
    // Byte shifter (SPI mode 0, MSB first)
    //   load      : a new byte enters; MOSI = bit 7, SCK = 0, CS = 0
    //   tick      : divcnt reached CLKDIV -> one SCK half period is over
    //   rising    : SCK 0 -> 1 (panel samples MOSI / DC)
    //   falling   : SCK 1 -> 0, next bit on MOSI; after bit 0 the byte ends
    // A byte that is ready loads on the same clock as the last falling edge,
    // so consecutive bytes leave without a gap.
    // ------------------------------------------------------------------
    reg       active;           // a byte is being shifted
    reg       cs_tail;          // keep CS low one more half period after a byte
    reg [7:0] sh;
    reg [2:0] bitcnt;
    reg [7:0] divcnt;

    wire tick      = (divcnt == clkdiv_r);
    wire last_fall = active && tick && o_lcd_sck && (bitcnt == 3'd7);
    wire load      = byte_avail && (!active || last_fall);

    assign fifo_pop = load && src_cmd;

    always @(posedge aclk) begin
        if (dp_rst) begin
            pix_r    <= 8'd0;
            pix_left <= 2'd0;
            pix_565  <= 1'b0;
        end else if (pix_take) begin
            pix_r    <= s_axis_tdata;
            pix_565  <= !ctrl_raw && ctrl_rgb565;
            pix_left <= ctrl_raw    ? 2'd1 :
                        ctrl_rgb565 ? 2'd2 : 2'd3;
        end else if (load && src_pix) begin
            pix_left <= pix_left - 2'd1;
        end
    end

    always @(posedge aclk) begin
        if (dp_rst) begin
            active     <= 1'b0;
            cs_tail    <= 1'b0;
            sh         <= 8'd0;
            bitcnt     <= 3'd0;
            divcnt     <= 8'd0;
            o_lcd_sck  <= 1'b0;
            o_lcd_mosi <= 1'b0;
            o_lcd_dc   <= 1'b0;
            o_lcd_cs_n <= 1'b1;
        end else begin
            if (load) begin
                sh         <= next_byte;
                o_lcd_mosi <= next_byte[7];
                o_lcd_dc   <= next_dc;
                o_lcd_sck  <= 1'b0;
                bitcnt     <= 3'd0;
                divcnt     <= 8'd0;
                active     <= 1'b1;
                cs_tail    <= 1'b0;
            end else if (active) begin
                if (tick) begin
                    divcnt <= 8'd0;
                    if (!o_lcd_sck) begin
                        o_lcd_sck <= 1'b1;                  // rising edge
                    end else begin
                        o_lcd_sck <= 1'b0;                  // falling edge
                        if (bitcnt == 3'd7) begin
                            active  <= 1'b0;                // byte done
                            cs_tail <= 1'b1;
                        end else begin
                            bitcnt     <= bitcnt + 3'd1;
                            sh         <= {sh[6:0], 1'b0};
                            o_lcd_mosi <= sh[6];
                        end
                    end
                end else begin
                    divcnt <= divcnt + 8'd1;
                end
            end else if (cs_tail) begin
                if (tick) begin
                    divcnt  <= 8'd0;
                    cs_tail <= 1'b0;
                end else begin
                    divcnt <= divcnt + 8'd1;
                end
            end
            o_lcd_cs_n <= !(load || active || cs_tail || ctrl_cs_hold);
        end
    end

    wire busy = active || cs_tail || src_pix || !fifo_empty;

    // ------------------------------------------------------------------
    // Touch interrupt synchroniser (asynchronous input pin)
    // ------------------------------------------------------------------
    reg [1:0] touch_sync;
    always @(posedge aclk) begin
        if (rst) touch_sync <= 2'b11;
        else     touch_sync <= {touch_sync[0], i_touch_irq_n};
    end
    wire touch_pressed = ~touch_sync[1];

    // ------------------------------------------------------------------
    // Register writes, pixel counter, soft reset
    // ------------------------------------------------------------------
    always @(posedge aclk) begin
        if (rst) begin
            ctrl_r     <= 6'b000000;     // panel held in reset, backlight off
            clkdiv_r   <= 8'd2;          // 16.7 MHz at 100 MHz
            pixcnt_r   <= 32'd0;
            soft_rst_r <= 1'b0;
        end else begin
            soft_rst_r <= 1'b0;
            if (pix_take)
                pixcnt_r <= pixcnt_r + 32'd1;
            if (do_write) begin
                case (wr_idx)
                    REG_CTRL: begin
                        if (wstrb_r[0]) ctrl_r <= wdata_r[5:0];
                        if (wstrb_r[3] && wdata_r[31]) soft_rst_r <= 1'b1;
                    end
                    REG_CLKDIV: if (wstrb_r[0]) clkdiv_r <= wdata_r[7:0];
                    REG_PIXCNT: pixcnt_r <= 32'd0;
                    default: ;   // CMD / DATA go to the FIFO, others read-only
                endcase
            end
            if (soft_rst_r) pixcnt_r <= 32'd0;
        end
    end

    // ------------------------------------------------------------------
    // Read channel
    // ------------------------------------------------------------------
    wire [3:0] rd_idx = s_axi_araddr[5:2];
    wire [5:0] fifo_count6 = fifo_count;     // STATUS[13:8] (CMD_FIFO_AW <= 5)
    reg  [31:0] rd_mux;

    always @(*) begin
        case (rd_idx)
            REG_CTRL:   rd_mux = {26'd0, ctrl_r};
            REG_STATUS: rd_mux = {18'd0, fifo_count6, 3'd0,
                                  touch_pressed, src_pix, fifo_empty, fifo_full, busy};
            REG_CLKDIV: rd_mux = {24'd0, clkdiv_r};
            REG_PIXCNT: rd_mux = pixcnt_r;
            REG_ID:     rd_mux = CORE_ID;
            default:    rd_mux = 32'd0;
        endcase
    end

    always @(posedge aclk) begin
        if (rst) begin
            s_axi_arready <= 1'b0;
            s_axi_rvalid  <= 1'b0;
            s_axi_rdata   <= 32'd0;
        end else begin
            s_axi_arready <= !s_axi_arready && !s_axi_rvalid && s_axi_arvalid;
            if (s_axi_arready && s_axi_arvalid) begin
                s_axi_rvalid <= 1'b1;
                s_axi_rdata  <= rd_mux;
            end else if (s_axi_rvalid && s_axi_rready) begin
                s_axi_rvalid <= 1'b0;
            end
        end
    end

endmodule
