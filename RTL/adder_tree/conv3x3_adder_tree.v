// ============================================================================
// conv3x3_adder_tree - 3x3 convolution core, parallel multipliers + adder tree.
//
//   o_pixel = clip_[0,255]( (sum_{k=1..9} w_k * p_k + bias) >>> shift )
//
// Architecture
//   * 9 multipliers work on the SAME window in the same cycle (9 DSP48E1,
//     using the AREG/BREG + MREG pipeline registers).
//   * The 9 products and the bias are summed in ONE combinational adder tree
//     (one register stage). This is the long critical path that the systolic
//     version (conv3x3_systolic) breaks into 9 single-add stages.
//   * Shift and bias travel with their window, so the kernel can change on any
//     window boundary without mixing two kernels in one output pixel.
//
// Coefficient packing: identical to conv3x3_systolic,
//   i_kernel[8k-1 -: 8] = w_k for p11 p12 p13 p21 p22 p23 p31 p32 p33.
//
// Latency: LATENCY = 5 cycles from (data_valid_in, p11..p33) to
//          (data_valid_out, o_pixel):
//          input reg -> product reg -> adder tree -> shift -> clip
//
// DSP mapping: use_dsp is set on the product registers only. A module-wide
// use_dsp = "yes" made Vivado also map the adder tree onto a cascade of 4
// extra DSP48E1 (13 in total) with an unregistered PCOUT->PCIN chain of
// ~7.5 ns; the tree is meant to be built from fabric carry chains.
// ============================================================================
module conv3x3_adder_tree #(
    parameter ACC_WIDTH = 20
)(
    input               i_clk,
    input               i_reset,          // synchronous, active-high
    input               data_valid_in,

    input      [71:0]   i_kernel,         // 9 x signed 8-bit coefficients
    input      [3:0]    i_shift,          // arithmetic right shift
    input      [15:0]   i_bias,           // signed, added before the shift

    input      [7:0]    p11, p12, p13,
    input      [7:0]    p21, p22, p23,
    input      [7:0]    p31, p32, p33,

    output reg [7:0]    o_pixel,
    output reg          data_valid_out
);

    localparam LATENCY = 5;

    wire [71:0] pix_bus = {p33, p32, p31, p23, p22, p21, p13, p12, p11};

    // ------------------------------------------------------------------------
    // Stage 1 (AREG/BREG) and stage 2 (MREG): 9 parallel multipliers.
    // ------------------------------------------------------------------------
    reg signed [8:0]  a_r [1:9];
    reg signed [7:0]  b_r [1:9];
    (* use_dsp = "yes" *) reg signed [16:0] m_r [1:9];
    integer k;

    always @(posedge i_clk) begin
        if (i_reset) begin
            for (k = 1; k <= 9; k = k + 1) begin
                a_r[k] <= 9'sd0;
                b_r[k] <= 8'sd0;
                m_r[k] <= 17'sd0;
            end
        end
        else begin
            for (k = 1; k <= 9; k = k + 1) begin
                a_r[k] <= $signed({1'b0, pix_bus[8*k-1 -: 8]});
                b_r[k] <= i_kernel[8*k-1 -: 8];
                m_r[k] <= a_r[k] * b_r[k];
            end
        end
    end

    // bias and shift follow their window through the pipeline
    reg [15:0] bias_d1, bias_d2;
    reg [3:0]  shift_d1, shift_d2, shift_d3;
    always @(posedge i_clk) begin
        bias_d1  <= i_bias;   bias_d2  <= bias_d1;
        shift_d1 <= i_shift;  shift_d2 <= shift_d1;  shift_d3 <= shift_d2;
    end

    // ------------------------------------------------------------------------
    // Stage 3: single-cycle adder tree of 9 products + bias.
    // ------------------------------------------------------------------------
    (* use_dsp = "no" *) reg signed [ACC_WIDTH-1:0] sum;
    always @(posedge i_clk) begin
        if (i_reset) sum <= {ACC_WIDTH{1'b0}};
        else         sum <= ((m_r[1] + m_r[2]) + (m_r[3] + m_r[4]))
                          + ((m_r[5] + m_r[6]) + (m_r[7] + m_r[8]))
                          + (m_r[9] + $signed(bias_d2));
    end

    // ------------------------------------------------------------------------
    // Stage 4: normalise (arithmetic shift). Stage 5: clip to 8 bit.
    // ------------------------------------------------------------------------
    reg signed [ACC_WIDTH-1:0] scaled;
    always @(posedge i_clk) begin
        if (i_reset) scaled <= {ACC_WIDTH{1'b0}};
        else         scaled <= sum >>> shift_d3;
    end

    reg [LATENCY-2:0] valid_sr;
    always @(posedge i_clk) begin
        if (i_reset) valid_sr <= {(LATENCY-1){1'b0}};
        else         valid_sr <= {valid_sr[LATENCY-3:0], data_valid_in};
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
