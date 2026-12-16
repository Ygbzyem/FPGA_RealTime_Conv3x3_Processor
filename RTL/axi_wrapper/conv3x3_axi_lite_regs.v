// ============================================================================
// conv3x3_axi_lite_regs.v
// ----------------------------------------------------------------------------
// AXI4-Lite slave register file for the 3x3 convolution accelerator.
// Holds the runtime configuration (image size, 9 kernel coefficients, shift,
// bias, border mode) written by the ARM (PS) and exposes status/performance
// counters back to software.
//
// Register map (byte address, 32-bit registers):
//   0x00 CTRL       [0]  irq_en       : 1 = assert o_irq when a frame is done
//                   [1]  border_mode  : 0 = zero padding, 1 = replicate edge
//                   [2]  tlast_line   : 0 = TLAST at end of frame (AXI DMA)
//                                       1 = TLAST at end of every line
//                   [31] soft_reset   : write 1 -> 1-cycle reset pulse (self-clearing)
//   0x04 STATUS     [0]  busy (RO)
//                   [1]  done (sticky, write 1 to clear)
//                   [31:16] frame_count (RO, frames finished since reset)
//   0x08 IMG_WIDTH  [11:0]  2..2048 pixels per line (<= MAX_WIDTH of the core)
//   0x0C IMG_HEIGHT [11:0]  2..4095 lines
//   0x10 KERNEL_0   {w4, w3, w2, w1}   each signed 8-bit, w1 multiplies p11
//   0x14 KERNEL_1   {w8, w7, w6, w5}
//   0x18 KERNEL_2   {24'b0, w9}        w9 multiplies p33
//   0x1C SHIFT      [3:0]   result = (sum + bias) >>> shift
//   0x20 BIAS       [15:0]  signed 16-bit, added before the shift
//   0x24 CYCLES     (RO) clock cycles of the last frame (first input -> last output)
//   0x28 ID         (RO) 0xC0A3_0100 = "conv3x3" core, register map v1.0
//
// Reset values give an identity kernel (w5 = 1), 64x64 image, zero padding.
// Coding style: synchronous active-high reset (matches DSP48 requirement).
// ============================================================================
module conv3x3_axi_lite_regs #(
    parameter C_S_AXI_ADDR_WIDTH = 6,
    parameter C_S_AXI_DATA_WIDTH = 32
)(
    // ---------------- AXI4-Lite slave ----------------
    input                                 s_axi_aclk,
    input                                 s_axi_aresetn,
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

    // ---------------- Configuration to the datapath ----------------
    output reg [11:0]                     o_img_width,
    output reg [15:0]                     o_img_height,
    output     [71:0]                     o_kernel,      // {w9, ..., w1}
    output reg [3:0]                      o_shift,
    output reg [15:0]                     o_bias,
    output                                o_border_mode,
    output                                o_tlast_line,
    output                                o_irq_en,
    output reg                            o_soft_reset,  // 1-cycle pulse

    // ---------------- Status from the datapath ----------------
    input                                 i_busy,
    input                                 i_frame_done,  // 1-cycle pulse
    input      [31:0]                     i_frame_cycles
);

    localparam [31:0] CORE_ID = 32'hC0A3_0100;

    localparam [3:0] REG_CTRL   = 4'h0,  // 0x00
                     REG_STATUS = 4'h1,  // 0x04
                     REG_WIDTH  = 4'h2,  // 0x08
                     REG_HEIGHT = 4'h3,  // 0x0C
                     REG_KER0   = 4'h4,  // 0x10
                     REG_KER1   = 4'h5,  // 0x14
                     REG_KER2   = 4'h6,  // 0x18
                     REG_SHIFT  = 4'h7,  // 0x1C
                     REG_BIAS   = 4'h8,  // 0x20
                     REG_CYCLES = 4'h9,  // 0x24
                     REG_ID     = 4'hA;  // 0x28

    wire rst = ~s_axi_aresetn;

    reg [2:0]  ctrl_r;          // {tlast_line, border_mode, irq_en}
    reg [31:0] ker0_r, ker1_r;
    reg [7:0]  ker2_r;
    reg        done_r;
    reg [15:0] frame_cnt_r;
    reg [31:0] cycles_r;

    assign o_irq_en      = ctrl_r[0];
    assign o_border_mode = ctrl_r[1];
    assign o_tlast_line  = ctrl_r[2];
    assign o_kernel      = {ker2_r, ker1_r, ker0_r};

    assign s_axi_bresp = 2'b00;   // OKAY
    assign s_axi_rresp = 2'b00;   // OKAY

    // ------------------------------------------------------------------
    // Write channel: accept AW and W together (one outstanding write).
    // ------------------------------------------------------------------
    reg [C_S_AXI_ADDR_WIDTH-1:0] awaddr_r;
    reg                          aw_hold, w_hold;
    reg [31:0]                   wdata_r;
    reg [3:0]                    wstrb_r;

    wire do_write = aw_hold && w_hold && !s_axi_bvalid;
    wire [3:0] wr_idx = awaddr_r[5:2];

    // byte-enable merge helper
    function [31:0] merge;
        input [31:0] old_v, new_v;
        input [3:0]  strb;
        integer b;
        begin
            for (b = 0; b < 4; b = b + 1)
                merge[b*8 +: 8] = strb[b] ? new_v[b*8 +: 8] : old_v[b*8 +: 8];
        end
    endfunction

    always @(posedge s_axi_aclk) begin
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
            // address phase
            s_axi_awready <= !aw_hold && !s_axi_awready && s_axi_awvalid;
            if (s_axi_awready && s_axi_awvalid) begin
                aw_hold  <= 1'b1;
                awaddr_r <= s_axi_awaddr;
            end
            // data phase
            s_axi_wready <= !w_hold && !s_axi_wready && s_axi_wvalid;
            if (s_axi_wready && s_axi_wvalid) begin
                w_hold  <= 1'b1;
                wdata_r <= s_axi_wdata;
                wstrb_r <= s_axi_wstrb;
            end
            // response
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
    // Register write + status bookkeeping
    // ------------------------------------------------------------------
    always @(posedge s_axi_aclk) begin
        if (rst) begin
            ctrl_r       <= 3'b000;
            o_img_width  <= 12'd64;
            o_img_height <= 16'd64;
            ker0_r       <= 32'h0000_0000;
            ker1_r       <= 32'h0000_0001;   // w5 = 1 -> identity kernel
            ker2_r       <= 8'h00;
            o_shift      <= 4'd0;
            o_bias       <= 16'd0;
            o_soft_reset <= 1'b0;
            done_r       <= 1'b0;
            frame_cnt_r  <= 16'd0;
            cycles_r     <= 32'd0;
        end else begin
            o_soft_reset <= 1'b0;

            if (i_frame_done) begin
                done_r      <= 1'b1;
                frame_cnt_r <= frame_cnt_r + 16'd1;
                cycles_r    <= i_frame_cycles;
            end

            if (do_write) begin
                case (wr_idx)
                    REG_CTRL: begin
                        if (wstrb_r[0]) ctrl_r <= wdata_r[2:0];
                        if (wstrb_r[3] && wdata_r[31]) begin
                            o_soft_reset <= 1'b1;
                            done_r       <= 1'b0;
                            frame_cnt_r  <= 16'd0;
                        end
                    end
                    REG_STATUS: if (wstrb_r[0] && wdata_r[1]) done_r <= 1'b0; // W1C
                    REG_WIDTH:  o_img_width  <= merge({20'd0, o_img_width},  wdata_r, wstrb_r);
                    REG_HEIGHT: o_img_height <= merge({16'd0, o_img_height}, wdata_r, wstrb_r);
                    REG_KER0:   ker0_r       <= merge(ker0_r, wdata_r, wstrb_r);
                    REG_KER1:   ker1_r       <= merge(ker1_r, wdata_r, wstrb_r);
                    REG_KER2:   if (wstrb_r[0]) ker2_r <= wdata_r[7:0];
                    REG_SHIFT:  if (wstrb_r[0]) o_shift <= wdata_r[3:0];
                    REG_BIAS:   o_bias       <= merge({16'd0, o_bias}, wdata_r, wstrb_r);
                    default: ;  // read-only / unmapped: ignore
                endcase
            end
        end
    end

    // ------------------------------------------------------------------
    // Read channel
    // ------------------------------------------------------------------
    wire [3:0] rd_idx = s_axi_araddr[5:2];
    reg  [31:0] rd_mux;

    always @(*) begin
        case (rd_idx)
            REG_CTRL:   rd_mux = {29'd0, ctrl_r};
            REG_STATUS: rd_mux = {frame_cnt_r, 14'd0, done_r, i_busy};
            REG_WIDTH:  rd_mux = {20'd0, o_img_width};
            REG_HEIGHT: rd_mux = {16'd0, o_img_height};
            REG_KER0:   rd_mux = ker0_r;
            REG_KER1:   rd_mux = ker1_r;
            REG_KER2:   rd_mux = {24'd0, ker2_r};
            REG_SHIFT:  rd_mux = {28'd0, o_shift};
            REG_BIAS:   rd_mux = {16'd0, o_bias};
            REG_CYCLES: rd_mux = cycles_r;
            REG_ID:     rd_mux = CORE_ID;
            default:    rd_mux = 32'd0;
        endcase
    end

    always @(posedge s_axi_aclk) begin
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
