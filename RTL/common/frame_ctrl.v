// ============================================================================
// frame_ctrl.v - Frame / border controller for the 3x3 streaming convolution
// ----------------------------------------------------------------------------
// Keeps track of where every pixel is inside the frame so that the pipeline
// produces EXACTLY W x H output pixels per frame, in raster order, with
// correct zero/replicate padding at the four image borders.
//
//  * Input side  : column/row counters for the accepted input pixels.
//  * Advance     : one "advance" = one step of line_buffer + window_3x3.
//                  Real advance  = data_valid_in && o_ready.
//                  Drain advance = internal step used after the LAST pixel of
//                  a frame to push out the last image row (W+1 steps).
//                  While draining, o_ready = 0 and the input must be held.
//  * Center      : the output pixel (window center) produced by an advance is
//                  the input pixel that arrived W+1 advances earlier:
//                      c_in == 0 : center = (r_in-2, W-1)
//                      c_in  > 0 : center = (r_in-1, c_in-1)
//                  The border flags (top/bottom/left/right) of that center are
//                  sent to window_3x3, which replaces the out-of-image
//                  neighbours (stale line-buffer data, previous row, next
//                  frame...) with padding.
//  * Output side : counts data_valid_out of the convolution core to make
//                  o_sof (first pixel of a frame) and o_eol (last pixel of a
//                  row). Independent of the core latency.
//
// Frames are counted from reset: the first accepted pixel after reset (or
// after the previous frame has drained) is pixel (0,0).
// Requirements: 2 <= W <= MAX_WIDTH, H >= 2, W/H stable during a frame.
// ============================================================================
module frame_ctrl #(
    parameter MAX_WIDTH = 64,                    // line buffer depth
    parameter ADDR_W    = $clog2(MAX_WIDTH)      // line buffer address width
)(
    input                   i_clk,
    input                   i_reset,             // synchronous, active-high
    input                   data_valid_in,       // input pixel valid
    input       [11:0]      i_img_width,         // W (pixels per row)
    input       [11:0]      i_img_height,        // H (rows per frame)
    input                   i_out_valid,         // data_valid_out of the core

    output                  o_ready,             // 0 while draining the last row
    output                  o_advance,           // step line_buffer this cycle
    output      [ADDR_W-1:0] o_col,              // line buffer address (= input column)
    output reg              o_frame_start,       // 1-cycle pulse: pixel (0,0) accepted
    output reg              o_center_valid,      // window center is a real pixel (aligned with line_buffer output)
    output reg              o_top,               // center on row 0
    output reg              o_bottom,            // center on row H-1
    output reg              o_left,              // center on column 0
    output reg              o_right,             // center on column W-1
    output                  o_sof,               // output pixel (0,0)
    output                  o_eol                // output pixel at column W-1
);

    // ------------------------------------------------------------------
    // Input position counters
    // r_in goes up to H+1 while draining (virtual rows below the image)
    // ------------------------------------------------------------------
    reg [11:0] c_in;
    reg [12:0] r_in;
    reg        draining;

    wire [12:0] H = {1'b0, i_img_height};

    assign o_ready   = ~draining;
    assign o_advance = (data_valid_in & ~draining) | draining;
    assign o_col     = c_in[ADDR_W-1:0];

    wire last_col     = (c_in == i_img_width - 12'd1);
    wire last_pixel   = ~draining & last_col & (r_in == H - 13'd1);
    wire drain_done   = draining & (c_in == 12'd0) & (r_in == H + 13'd1);

    // ------------------------------------------------------------------
    // Center (output) position of the current advance and its border flags
    // ------------------------------------------------------------------
    wire c_zero       = (c_in == 12'd0);
    wire center_ok    = c_zero ? (r_in >= 13'd2) : (r_in >= 13'd1);
    wire center_top   = c_zero ? (r_in == 13'd2)        : (r_in == 13'd1);
    wire center_bot   = c_zero ? (r_in == H + 13'd1)    : (r_in == H);
    wire center_left  = (c_in == 12'd1);
    wire center_right = c_zero;

    always @(posedge i_clk) begin
        if (i_reset) begin
            c_in           <= 12'd0;
            r_in           <= 13'd0;
            draining       <= 1'b0;
            o_frame_start  <= 1'b0;
            o_center_valid <= 1'b0;
            o_top          <= 1'b0;
            o_bottom       <= 1'b0;
            o_left         <= 1'b0;
            o_right        <= 1'b0;
        end
        else begin
            o_frame_start  <= o_advance & ~draining & c_zero & (r_in == 13'd0);
            o_center_valid <= o_advance & center_ok;

            if (o_advance) begin
                // flags are registered together with the line_buffer output
                o_top    <= center_top;
                o_bottom <= center_bot;
                o_left   <= center_left;
                o_right  <= center_right;

                if (drain_done) begin
                    // frame fully flushed: next accepted pixel is (0,0)
                    draining <= 1'b0;
                    c_in     <= 12'd0;
                    r_in     <= 13'd0;
                end
                else begin
                    if (last_pixel)
                        draining <= 1'b1;
                    if (last_col) begin
                        c_in <= 12'd0;
                        r_in <= r_in + 13'd1;
                    end
                    else begin
                        c_in <= c_in + 12'd1;
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------
    // Output position counters -> o_sof / o_eol
    // ------------------------------------------------------------------
    reg [11:0] c_out;
    reg [11:0] r_out;

    assign o_sof = i_out_valid & (c_out == 12'd0) & (r_out == 12'd0);
    assign o_eol = i_out_valid & (c_out == i_img_width - 12'd1);

    always @(posedge i_clk) begin
        if (i_reset) begin
            c_out <= 12'd0;
            r_out <= 12'd0;
        end
        else if (i_out_valid) begin
            if (c_out == i_img_width - 12'd1) begin
                c_out <= 12'd0;
                r_out <= (r_out == i_img_height - 12'd1) ? 12'd0 : r_out + 12'd1;
            end
            else begin
                c_out <= c_out + 12'd1;
            end
        end
    end

endmodule
