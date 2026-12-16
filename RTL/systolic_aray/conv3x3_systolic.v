// ============================================================================
// conv3x3_systolic - 3x3 convolution core, 1-D weight-stationary systolic array.
//
//   o_pixel = clip_[0,255]( (sum_{k=1..9} w_k * p_k + bias) >>> shift )
//
// Architecture
//   * 9 systolic_pe instances, one per kernel tap, each a DSP48E1 MAC.
//   * PE k receives pixel p_k and coefficient w_k skewed by (k-1) cycles, so
//     it adds its product to the partial sum produced by PE k-1 for the SAME
//     window one cycle earlier. The partial sum flows PE1 -> PE9 through the
//     DSP cascade (PCOUT -> PCIN).
//   * Every clock cycle all 9 PEs are busy, each on a different window, so the
//     throughput is 1 window (1 output pixel) per clock.
//   * The bias enters as the partial-sum input of PE1 (DSP C/PCIN port), so it
//     costs no extra adder.
//   * Coefficients, shift and bias travel through the pipeline together with
//     their window, so a new kernel can be applied on the very next window
//     without draining the pipeline (no mixed-kernel output pixels).
//
// Coefficient packing: i_kernel[8k-1 -: 8] = w_k, k = 1..9, in the order
//   p11 p12 p13 p21 p22 p23 p31 p32 p33  (w1 = i_kernel[7:0], w9 = i_kernel[71:64])
//
// Latency: LATENCY = 13 cycles from (data_valid_in, p11..p33) to
//          (data_valid_out, o_pixel). Fixed, independent of image size.
//          = 8 (skew of PE9) + 3 (PE pipeline) + 2 (shift, clip)
// ============================================================================
module conv3x3_systolic #(
    parameter ACC_WIDTH = 20    // |sum| <= 9*255*128 + 2^15 < 2^19
)(
    input               i_clk,
    input               i_reset,          // synchronous, active-high
    input               data_valid_in,

    input      [71:0]   i_kernel,         // 9 x signed 8-bit coefficients
    input      [3:0]    i_shift,          // arithmetic right shift (divide by 2^shift)
    input      [15:0]   i_bias,           // signed, added before the shift

    input      [7:0]    p11, p12, p13,
    input      [7:0]    p21, p22, p23,
    input      [7:0]    p31, p32, p33,

    output reg [7:0]    o_pixel,
    output reg          data_valid_out
);

    localparam LATENCY = 13;

    wire [7:0] p_in [1:9];
    assign p_in[1] = p11; assign p_in[2] = p12; assign p_in[3] = p13;
    assign p_in[4] = p21; assign p_in[5] = p22; assign p_in[6] = p23;
    assign p_in[7] = p31; assign p_in[8] = p32; assign p_in[9] = p33;

    // ------------------------------------------------------------------------
    // PE chain: skew pixel + coefficient of tap k by (k-1) cycles, then MAC.
    // ------------------------------------------------------------------------
    wire signed [ACC_WIDTH-1:0] psum [0:9];

    // Bias is consumed by PE1's adder 2 cycles after the window is sampled
    // (after AREG and MREG), so it is delayed by 2 to stay with its window.
    wire [15:0] bias_d2;
    shift_delay #(.WIDTH(16), .DEPTH(2)) u_bias_dly (
        .i_clk (i_clk), .i_data(i_bias), .o_data(bias_d2));

    assign psum[0] = {{(ACC_WIDTH-16){bias_d2[15]}}, bias_d2};

    genvar k;
    generate
        for (k = 1; k <= 9; k = k + 1) begin : g_pe
            wire [7:0] pix_skew;
            wire [7:0] w_skew;

            shift_delay #(.WIDTH(16), .DEPTH(k-1)) u_skew (
                .i_clk (i_clk),
                .i_data({i_kernel[8*k-1 -: 8], p_in[k]}),
                .o_data({w_skew, pix_skew})
            );

            systolic_pe #(.ACC_WIDTH(ACC_WIDTH)) u_pe (
                .i_clk           (i_clk),
                .i_reset         (i_reset),
                .i_pixel         (pix_skew),
                .i_weight        (w_skew),
                .i_partial_sum_in(psum[k-1]),
                .o_partial_sum   (psum[k])
            );
        end
    endgenerate

    // ------------------------------------------------------------------------
    // Valid chain (the only control that needs a reset) and shift alignment.
    // psum[9] of a window is ready 11 cycles after it was sampled.
    // ------------------------------------------------------------------------
    // valid_sr[i] = data_valid_in delayed (i+1) cycles; the output register
    // adds the last cycle, so the chain is LATENCY-1 deep.
    reg [LATENCY-2:0] valid_sr;
    always @(posedge i_clk) begin
        if (i_reset) valid_sr <= {(LATENCY-1){1'b0}};
        else         valid_sr <= {valid_sr[LATENCY-3:0], data_valid_in};
    end

    wire [3:0] shift_d11;
    shift_delay #(.WIDTH(4), .DEPTH(11)) u_shift_dly (
        .i_clk(i_clk), .i_data(i_shift), .o_data(shift_d11));

    // ------------------------------------------------------------------------
    // Output stage 1: normalise (arithmetic shift). Stage 2: clip to 8 bit.
    // ------------------------------------------------------------------------
    reg signed [ACC_WIDTH-1:0] scaled;
    always @(posedge i_clk) begin
        if (i_reset) scaled <= {ACC_WIDTH{1'b0}};
        else         scaled <= psum[9] >>> shift_d11;
    end

    always @(posedge i_clk) begin
        if (i_reset) begin
            o_pixel        <= 8'd0;
            data_valid_out <= 1'b0;
        end
        else begin
            if (scaled < 0)                         o_pixel <= 8'd0;
            else if (scaled > $signed(20'sd255))    o_pixel <= 8'd255;
            else                                    o_pixel <= scaled[7:0];
            data_valid_out <= valid_sr[LATENCY-2];
        end
    end

endmodule
