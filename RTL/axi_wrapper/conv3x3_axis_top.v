// ============================================================================
// conv3x3_axis_top.v
// ----------------------------------------------------------------------------
// AXI4-Stream + AXI4-Lite wrapper around the streaming 3x3 convolution core.
// This is the module that is dropped into the Zynq block design next to the
// AXI DMA:
//
//   AXI DMA MM2S --> s_axis (8-bit pixels) --> [conv3x3 core] --> output FIFO
//                                                               --> m_axis --> AXI DMA S2MM
//   ARM (M_AXI_GP0) --> s_axi (AXI4-Lite) --> kernel / size / control regs
//
// Flow control
//   The convolution core is a free-running pipeline without backpressure.
//   The wrapper therefore uses a credit scheme: an input pixel is only
//   accepted while (pixels accepted but not yet sent on m_axis) < FIFO depth.
//   Every pixel inside the core is then guaranteed a free FIFO slot, so the
//   output never overflows even if the DMA S2MM side stalls. The FIFO must be
//   deeper than the core latency (about one image line + pipeline) to keep
//   1 pixel/clk throughput: FIFO_AW = 12 (4096 x 8 bit = 1 BRAM36) covers
//   lines up to 2048 pixels.
//
// Framing
//   Exactly IMG_WIDTH x IMG_HEIGHT pixels make one frame. After the last
//   input pixel s_axis_tready stays low until the last output pixel has left
//   on m_axis, so two frames never mix inside the core.
//   m_axis_tuser = 1 on the first pixel of a frame.
//   m_axis_tlast = 1 on the last pixel of the frame (CTRL.tlast_line = 0,
//   needed by AXI DMA S2MM) or of every line (CTRL.tlast_line = 1).
//   s_axis_tlast / s_axis_tuser are accepted but not needed (frame size comes
//   from the registers).
//
// Configuration shadowing
//   Kernel, shift, bias, size and border mode are copied from the AXI-Lite
//   registers into "active" registers only while no frame is in progress,
//   so changing the kernel in the middle of a frame never tears the image.
// ============================================================================
module conv3x3_axis_top #(
    parameter MAX_WIDTH = 2048,  // longest image line supported by the line buffer
    parameter FIFO_AW   = 12     // output FIFO depth = 2**FIFO_AW (>= core latency)
)(
    // ---------------- clock / reset ----------------
    // (X_INTERFACE attributes let Vivado IP integrator infer the bus
    //  interfaces when this file is used as a block-design module reference)
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 aclk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF s_axi:s_axis:m_axis, ASSOCIATED_RESET aresetn" *)
    input         aclk,
    (* X_INTERFACE_INFO = "xilinx.com:signal:reset:1.0 aresetn RST" *)
    (* X_INTERFACE_PARAMETER = "POLARITY ACTIVE_LOW" *)
    input         aresetn,

    // ---------------- AXI4-Lite slave (configuration) ----------------
    input  [5:0]  s_axi_awaddr,
    input  [2:0]  s_axi_awprot,
    input         s_axi_awvalid,
    output        s_axi_awready,
    input  [31:0] s_axi_wdata,
    input  [3:0]  s_axi_wstrb,
    input         s_axi_wvalid,
    output        s_axi_wready,
    output [1:0]  s_axi_bresp,
    output        s_axi_bvalid,
    input         s_axi_bready,
    input  [5:0]  s_axi_araddr,
    input  [2:0]  s_axi_arprot,
    input         s_axi_arvalid,
    output        s_axi_arready,
    output [31:0] s_axi_rdata,
    output [1:0]  s_axi_rresp,
    output        s_axi_rvalid,
    input         s_axi_rready,

    // ---------------- AXI4-Stream slave (input pixels) ----------------
    input  [7:0]  s_axis_tdata,
    input         s_axis_tvalid,
    output        s_axis_tready,
    input         s_axis_tlast,
    input         s_axis_tuser,

    // ---------------- AXI4-Stream master (output pixels) ----------------
    output [7:0]  m_axis_tdata,
    output        m_axis_tvalid,
    input         m_axis_tready,
    output        m_axis_tlast,
    output        m_axis_tuser,

    // ---------------- interrupt ----------------
    (* X_INTERFACE_INFO = "xilinx.com:signal:interrupt:1.0 o_irq INTERRUPT" *)
    (* X_INTERFACE_PARAMETER = "SENSITIVITY LEVEL_HIGH" *)
    output reg    o_irq          // level, high while STATUS.done = 1 and CTRL.irq_en = 1
);

    // ------------------------------------------------------------------
    // Register file
    // ------------------------------------------------------------------
    wire [11:0] reg_width;
    wire [15:0] reg_height;
    wire [71:0] reg_kernel;
    wire [3:0]  reg_shift;
    wire [15:0] reg_bias;
    wire        reg_border, reg_tlast_line, reg_irq_en, soft_reset;

    reg         busy;
    reg         frame_done;      // 1-cycle pulse
    reg  [31:0] cycle_cnt;

    conv3x3_axi_lite_regs u_regs (
        .s_axi_aclk     (aclk),
        .s_axi_aresetn  (aresetn),
        .s_axi_awaddr   (s_axi_awaddr),
        .s_axi_awprot   (s_axi_awprot),
        .s_axi_awvalid  (s_axi_awvalid),
        .s_axi_awready  (s_axi_awready),
        .s_axi_wdata    (s_axi_wdata),
        .s_axi_wstrb    (s_axi_wstrb),
        .s_axi_wvalid   (s_axi_wvalid),
        .s_axi_wready   (s_axi_wready),
        .s_axi_bresp    (s_axi_bresp),
        .s_axi_bvalid   (s_axi_bvalid),
        .s_axi_bready   (s_axi_bready),
        .s_axi_araddr   (s_axi_araddr),
        .s_axi_arprot   (s_axi_arprot),
        .s_axi_arvalid  (s_axi_arvalid),
        .s_axi_arready  (s_axi_arready),
        .s_axi_rdata    (s_axi_rdata),
        .s_axi_rresp    (s_axi_rresp),
        .s_axi_rvalid   (s_axi_rvalid),
        .s_axi_rready   (s_axi_rready),
        .o_img_width    (reg_width),
        .o_img_height   (reg_height),
        .o_kernel       (reg_kernel),
        .o_shift        (reg_shift),
        .o_bias         (reg_bias),
        .o_border_mode  (reg_border),
        .o_tlast_line   (reg_tlast_line),
        .o_irq_en       (reg_irq_en),
        .o_soft_reset   (soft_reset),
        .i_busy         (busy),
        .i_frame_done   (frame_done),
        .i_frame_cycles (cycle_cnt)
    );

    // datapath reset: AXI reset or software reset
    reg rst;
    always @(posedge aclk) rst <= ~aresetn | soft_reset;

    // ------------------------------------------------------------------
    // Active (shadow) configuration: frozen while a frame is in progress
    // ------------------------------------------------------------------
    reg [11:0] act_width;
    reg [15:0] act_height;
    reg [71:0] act_kernel;
    reg [3:0]  act_shift;
    reg [15:0] act_bias;
    reg        act_border, act_tlast_line;

    always @(posedge aclk) begin
        if (!busy) begin
            act_width      <= reg_width;
            act_height     <= reg_height;
            act_kernel     <= reg_kernel;
            act_shift      <= reg_shift;
            act_bias       <= reg_bias;
            act_border     <= reg_border;
            act_tlast_line <= reg_tlast_line;
        end
    end

    // ------------------------------------------------------------------
    // Input side: credit check + frame length
    // ------------------------------------------------------------------
    localparam FIFO_DEPTH = 1 << FIFO_AW;

    // The credit scheme dead-locks if the FIFO cannot hold every pixel that
    // is inside the core (one line + pipeline). Simulation-time check:
    // synthesis translate_off
    initial if (FIFO_DEPTH <= MAX_WIDTH + 32)
        $display("ERROR: conv3x3_axis_top FIFO_AW=%0d too small for MAX_WIDTH=%0d", FIFO_AW, MAX_WIDTH);
    // synthesis translate_on

    reg  [FIFO_AW:0] credit_used;     // accepted on s_axis, not yet sent on m_axis
    reg  [11:0] in_col;
    reg  [15:0] in_row;
    reg         in_frame_full;        // all W*H pixels of this frame accepted

    wire [7:0]  core_pixel;
    wire        core_valid;
    wire        core_ready;

    wire in_last_col = (in_col == act_width  - 12'd1);
    wire in_last_row = (in_row == act_height - 16'd1);

    assign s_axis_tready = !rst && core_ready && !in_frame_full && (credit_used < FIFO_DEPTH);
    wire   in_fire       = s_axis_tvalid && s_axis_tready;

    // ------------------------------------------------------------------
    // Convolution core (line buffer + window + border + MAC + clip)
    // ------------------------------------------------------------------

    // Streaming core = RTL/<arch>/top_module.v (adder_tree or systolic_aray).
    // core_ready = 0 while the core flushes the last line of a frame
    // (about W+1 cycles); the input must be held during that time.
    top_module #(
        .MAX_WIDTH      (MAX_WIDTH)
    ) u_core (
        .i_clk          (aclk),
        .i_reset        (rst),
        .i_pixel        (s_axis_tdata),
        .data_valid_in  (in_fire),
        .i_img_width    (act_width),
        .i_img_height   (act_height[11:0]),
        .i_pad_mode     (act_border),
        .i_kernel       (act_kernel),
        .i_shift        (act_shift),
        .i_bias         (act_bias),
        .o_pixel        (core_pixel),
        .data_valid_out (core_valid),
        .o_sof          (),
        .o_eol          (),
        .o_ready        (core_ready)
    );

    // ------------------------------------------------------------------
    // Output FIFO (absorbs AXI-Stream backpressure)
    // ------------------------------------------------------------------
    wire fifo_empty, fifo_full;
    wire [FIFO_AW:0] fifo_count;
    wire out_fire = m_axis_tvalid && m_axis_tready;

    sync_fifo #(.WIDTH(8), .ADDR_WIDTH(FIFO_AW)) u_out_fifo (
        .i_clk   (aclk),
        .i_reset (rst),
        .i_wr_en (core_valid),
        .i_din   (core_pixel),
        .i_rd_en (out_fire),
        .o_dout  (m_axis_tdata),
        .o_empty (fifo_empty),
        .o_full  (fifo_full),
        .o_count (fifo_count)
    );

    assign m_axis_tvalid = !fifo_empty;

    // ------------------------------------------------------------------
    // Output side: TUSER / TLAST generation by counting
    // ------------------------------------------------------------------
    reg [11:0] out_col;
    reg [15:0] out_row;

    wire out_last_col = (out_col == act_width  - 12'd1);
    wire out_last_row = (out_row == act_height - 16'd1);

    assign m_axis_tuser = (out_col == 12'd0) && (out_row == 16'd0);
    assign m_axis_tlast = out_last_col && (act_tlast_line || out_last_row);

    wire frame_end = out_fire && out_last_col && out_last_row;

    // ------------------------------------------------------------------
    // Counters and frame state
    // ------------------------------------------------------------------
    always @(posedge aclk) begin
        if (rst) begin
            credit_used   <= 0;
            in_col        <= 12'd0;
            in_row        <= 16'd0;
            in_frame_full <= 1'b0;
            out_col       <= 12'd0;
            out_row       <= 16'd0;
            busy          <= 1'b0;
            frame_done    <= 1'b0;
            cycle_cnt     <= 32'd0;
        end else begin
            frame_done  <= 1'b0;
            credit_used <= credit_used + in_fire - out_fire;

            // input position
            if (in_fire) begin
                if (in_last_col) begin
                    in_col <= 12'd0;
                    if (in_last_row) begin
                        in_row        <= 16'd0;
                        in_frame_full <= 1'b1;
                    end else begin
                        in_row <= in_row + 16'd1;
                    end
                end else begin
                    in_col <= in_col + 12'd1;
                end
            end

            // output position
            if (out_fire) begin
                if (out_last_col) begin
                    out_col <= 12'd0;
                    out_row <= out_last_row ? 16'd0 : out_row + 16'd1;
                end else begin
                    out_col <= out_col + 12'd1;
                end
            end

            // busy: first accepted pixel -> last pixel sent
            if (in_fire && !busy) begin
                busy      <= 1'b1;
                cycle_cnt <= 32'd1;
            end else if (busy) begin
                cycle_cnt <= cycle_cnt + 32'd1;
            end

            if (frame_end) begin
                busy          <= 1'b0;
                in_frame_full <= 1'b0;
                frame_done    <= 1'b1;
            end
        end
    end

    // ------------------------------------------------------------------
    // Interrupt: level, mirrors STATUS.done gated by CTRL.irq_en
    // ------------------------------------------------------------------
    reg done_flag;
    always @(posedge aclk) begin
        if (rst)
            done_flag <= 1'b0;
        else if (frame_done)
            done_flag <= 1'b1;
        else if (s_axi_awvalid && s_axi_wvalid && s_axi_awaddr[5:2] == 4'h1 && s_axi_wdata[1])
            done_flag <= 1'b0;
        else if (in_fire && !busy)
            done_flag <= 1'b0;
        o_irq <= done_flag && reg_irq_en;
    end

endmodule
