// ============================================================================
// top_module.v - Real-time 3x3 convolution, ADDER TREE core
// ----------------------------------------------------------------------------
// Pixel stream in (1 pixel/clk, raster order) -> exactly W*H pixels out per
// frame (same size as the input image, borders padded).
//
//   frame_ctrl  : row/column counters, border flags, last-row drain, SOF/EOL
//   line_buffer : 2 image rows in one dual-port RAM
//   window_3x3  : 3x3 window + zero/replicate padding
//   conv core   : conv3x3_adder_tree (runtime 3x3 kernel, shift, bias)
//   kernel_regs : shadow registers, new kernel applied at frame start
//
// Handshake: a pixel is accepted when data_valid_in && o_ready. After the
// last pixel of a frame, o_ready stays low for W+1 cycles while the last
// row is flushed out; hold the input pixel during that time.
// ============================================================================
module top_module #(
    parameter MAX_WIDTH = 256                    // largest supported image width (line buffer depth)
)(
    input           i_clk,
    input           i_reset,                     // synchronous, active-high
    input   [7:0]   i_pixel,
    input           data_valid_in,
    input   [71:0]  i_kernel,                    // 9 x signed 8-bit coefficients, w1 (p11) at [7:0]
    input   [3:0]   i_shift,                     // arithmetic right shift after the bias
    input   [15:0]  i_bias,                      // signed, added before the shift
    input   [11:0]  i_img_width,                 // W, 2..MAX_WIDTH
    input   [11:0]  i_img_height,                // H, >= 2
    input           i_pad_mode,                  // 0 = zero padding, 1 = replicate

    output  [7:0]   o_pixel,
    output          data_valid_out,
    output          o_sof,                       // first output pixel of a frame
    output          o_eol,                       // last output pixel of a row
    output          o_ready                      // input can be accepted
);
    localparam ADDR_W = $clog2(MAX_WIDTH);

    wire              advance;
    wire [ADDR_W-1:0] col;
    wire              frame_start;               // for the kernel register load (shadow regs)
    wire              center_valid, top, bottom, left, right;
    wire [7:0]        q1, q2, q3;
    wire              lb_valid;
    wire [7:0]        p11, p12, p13;
    wire [7:0]        p21, p22, p23;
    wire [7:0]        p31, p32, p33;
    wire              win_valid;
    wire [71:0]       kernel;                    // active (shadow) kernel
    wire [3:0]        shift;
    wire [15:0]       bias;

frame_ctrl #(
        .MAX_WIDTH(MAX_WIDTH)
    ) frame_ctrl_inst (
        .i_clk(i_clk),
        .i_reset(i_reset),
        .data_valid_in(data_valid_in),
        .i_img_width(i_img_width),
        .i_img_height(i_img_height),
        .i_out_valid(data_valid_out),
        .o_ready(o_ready),
        .o_advance(advance),
        .o_col(col),
        .o_frame_start(frame_start),
        .o_center_valid(center_valid),
        .o_top(top), .o_bottom(bottom), .o_left(left), .o_right(right),
        .o_sof(o_sof),
        .o_eol(o_eol)
    );

line_buffer #(
        .MAX_WIDTH(MAX_WIDTH)
    ) line_buffer_inst (
        .i_clk(i_clk),
        .i_reset(i_reset),
        .i_pixel(i_pixel),
        .i_advance(advance),
        .i_col(col),
        .q1(q1),
        .q2(q2),
        .q3(q3),
        .o_valid(lb_valid)
    );

window_3x3 window_inst (
        .i_clk(i_clk),
        .i_reset(i_reset),
        .q1(q1),
        .q2(q2),
        .q3(q3),
        .data_valid_in(lb_valid),
        .i_center_valid(center_valid),
        .i_top(top), .i_bottom(bottom), .i_left(left), .i_right(right),
        .i_pad_mode(i_pad_mode),
        .p11(p11), .p12(p12), .p13(p13),
        .p21(p21), .p22(p22), .p23(p23),
        .p31(p31), .p32(p32), .p33(p33),
        .data_valid_out(win_valid)
    );

kernel_regs kernel_regs_inst (
        .i_clk(i_clk),
        .i_reset(i_reset),
        .i_update(frame_start),                  // load the staged kernel at every frame start
        .i_kernel(i_kernel),
        .i_shift(i_shift),
        .i_bias(i_bias),
        .o_kernel(kernel),
        .o_shift(shift),
        .o_bias(bias)
    );

conv3x3_adder_tree conv3x3_adder_tree_inst (
        .i_clk(i_clk),
        .i_reset(i_reset),
        .data_valid_in(win_valid),
        .i_kernel(kernel),
        .i_shift(shift),
        .i_bias(bias),
        .p11(p11), .p12(p12), .p13(p13),
        .p21(p21), .p22(p22), .p23(p23),
        .p31(p31), .p32(p32), .p33(p33),
        .o_pixel(o_pixel),
        .data_valid_out(data_valid_out)
    );

endmodule
