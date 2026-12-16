// ============================================================================
// systolic_pe - one Processing Element of the 1-D weight-stationary systolic
// array used by conv3x3_systolic. Each PE is one multiply-accumulate that maps
// onto exactly one DSP48E1 slice:
//
//     o_partial_sum = i_partial_sum_in + i_pixel * i_weight
//
// Register stages match the DSP48E1 internal pipeline so Vivado can absorb
// them into the slice (synchronous reset is required for that):
//     a_r / b_r      -> AREG / BREG   (input registers)
//     m_r            -> MREG          (multiplier register)
//     o_partial_sum  -> PREG          (post-adder / accumulator register)
// The i_partial_sum_in -> o_partial_sum path is a single adder between two
// PREGs, which Vivado maps onto the dedicated PCIN/PCOUT cascade.
//
// Latency: i_pixel / i_weight -> o_partial_sum = 3 cycles
//          i_partial_sum_in   -> o_partial_sum = 1 cycle
// ============================================================================
(* use_dsp = "yes" *)
module systolic_pe #(
    parameter ACC_WIDTH = 20                            // accumulator width (signed)
)(
    input                               i_clk,
    input                               i_reset,          // synchronous, active-high
    input       [7:0]                   i_pixel,          // unsigned pixel, already skewed
    input       signed [7:0]            i_weight,         // signed kernel coefficient, already skewed
    input       signed [ACC_WIDTH-1:0]  i_partial_sum_in, // from previous PE (bias for PE1)
    output reg  signed [ACC_WIDTH-1:0]  o_partial_sum     // registered partial sum
);

    reg signed [8:0]  a_r;   // pixel zero-extended to signed 9 bit
    reg signed [7:0]  b_r;
    reg signed [16:0] m_r;   // 9b x 8b signed product

    always @(posedge i_clk) begin
        if (i_reset) begin
            a_r           <= 9'sd0;
            b_r           <= 8'sd0;
            m_r           <= 17'sd0;
            o_partial_sum <= {ACC_WIDTH{1'b0}};
        end
        else begin
            a_r           <= $signed({1'b0, i_pixel});
            b_r           <= i_weight;
            m_r           <= a_r * b_r;
            o_partial_sum <= i_partial_sum_in + m_r;   // m_r is sign-extended by Verilog rules
        end
    end

endmodule
