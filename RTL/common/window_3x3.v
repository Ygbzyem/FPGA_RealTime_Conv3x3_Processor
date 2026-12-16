// ============================================================================
// window_3x3.v - 3x3 sliding window with border padding
// ----------------------------------------------------------------------------
// Stage 1 (data_valid_in): shift the raw 3x3 register window by one column
//          (new column = q1/q2/q3 from line_buffer) and latch the border
//          flags of the window center from frame_ctrl.
// Stage 2: replace the neighbours that fall outside the image:
//          i_pad_mode = 0 -> zero padding      (out-of-image pixel = 0)
//          i_pad_mode = 1 -> replicate padding (out-of-image pixel = nearest
//                            edge pixel, same as numpy.pad(mode='edge'))
//          Columns are fixed first, then rows, so corners are correct.
//          data_valid_out pulses once per real output pixel (W*H per frame).
//
// Window layout (row r-1..r+1 / column c-1..c+1 around center p22):
//      p11 p12 p13      <- q1 (oldest row)
//      p21 p22 p23      <- q2
//      p31 p32 p33      <- q3 (newest row)
// ============================================================================
module window_3x3 (
    input               i_clk,
    input               i_reset,          // synchronous, active-high
    input       [7:0]   q1, q2, q3,       // new column from line_buffer
    input               data_valid_in,    // line_buffer o_valid
    input               i_center_valid,   // center is a real image pixel
    input               i_top,            // center on row 0
    input               i_bottom,         // center on row H-1
    input               i_left,           // center on column 0
    input               i_right,          // center on column W-1
    input               i_pad_mode,       // 0 = zero, 1 = replicate

    output reg  [7:0]   p11, p12, p13,
    output reg  [7:0]   p21, p22, p23,
    output reg  [7:0]   p31, p32, p33,
    output reg          data_valid_out    // padded window valid
);

    // ------------------------------------------------------------------
    // Stage 1: raw window shift register + border flags
    // ------------------------------------------------------------------
    reg [7:0] r11, r12, r13;
    reg [7:0] r21, r22, r23;
    reg [7:0] r31, r32, r33;
    reg       s1_valid, s1_top, s1_bottom, s1_left, s1_right;

    always @(posedge i_clk) begin
        if (i_reset) begin
            {r11, r12, r13} <= 24'd0;
            {r21, r22, r23} <= 24'd0;
            {r31, r32, r33} <= 24'd0;
            s1_valid  <= 1'b0;
            s1_top    <= 1'b0;
            s1_bottom <= 1'b0;
            s1_left   <= 1'b0;
            s1_right  <= 1'b0;
        end
        else begin
            s1_valid <= data_valid_in & i_center_valid;
            if (data_valid_in) begin
                r11 <= r12; r12 <= r13; r13 <= q1;
                r21 <= r22; r22 <= r23; r23 <= q2;
                r31 <= r32; r32 <= r33; r33 <= q3;
                s1_top    <= i_top;
                s1_bottom <= i_bottom;
                s1_left   <= i_left;
                s1_right  <= i_right;
            end
        end
    end

    // ------------------------------------------------------------------
    // Stage 2: padding (combinational) + output register
    // ------------------------------------------------------------------
    // step A: columns
    wire [7:0] a11 = s1_left  ? (i_pad_mode ? r12 : 8'd0) : r11;
    wire [7:0] a21 = s1_left  ? (i_pad_mode ? r22 : 8'd0) : r21;
    wire [7:0] a31 = s1_left  ? (i_pad_mode ? r32 : 8'd0) : r31;
    wire [7:0] a13 = s1_right ? (i_pad_mode ? r12 : 8'd0) : r13;
    wire [7:0] a23 = s1_right ? (i_pad_mode ? r22 : 8'd0) : r23;
    wire [7:0] a33 = s1_right ? (i_pad_mode ? r32 : 8'd0) : r33;

    // step B: rows (uses the column-fixed values -> correct corners)
    wire [7:0] b11 = s1_top    ? (i_pad_mode ? a21 : 8'd0) : a11;
    wire [7:0] b12 = s1_top    ? (i_pad_mode ? r22 : 8'd0) : r12;
    wire [7:0] b13 = s1_top    ? (i_pad_mode ? a23 : 8'd0) : a13;
    wire [7:0] b31 = s1_bottom ? (i_pad_mode ? a21 : 8'd0) : a31;
    wire [7:0] b32 = s1_bottom ? (i_pad_mode ? r22 : 8'd0) : r32;
    wire [7:0] b33 = s1_bottom ? (i_pad_mode ? a23 : 8'd0) : a33;

    always @(posedge i_clk) begin
        if (i_reset) begin
            {p11, p12, p13} <= 24'd0;
            {p21, p22, p23} <= 24'd0;
            {p31, p32, p33} <= 24'd0;
            data_valid_out  <= 1'b0;
        end
        else begin
            data_valid_out <= s1_valid;
            if (s1_valid) begin
                p11 <= b11; p12 <= b12; p13 <= b13;
                p21 <= a21; p22 <= r22; p23 <= a23;
                p31 <= b31; p32 <= b32; p33 <= b33;
            end
        end
    end

endmodule
