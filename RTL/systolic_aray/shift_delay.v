// ============================================================================
// shift_delay - delays i_data by DEPTH clock cycles (DEPTH = 0 is a wire).
// Used by conv3x3_systolic to skew each pixel / coefficient so it reaches its PE
// at the same cycle as the partial sum coming from the previous PE.
//
// The data path has no reset on purpose: a reset-less shift register maps
// onto SRL16/SRL32 LUTs instead of DEPTH x WIDTH flip-flops. Correctness does
// not depend on the reset value because the valid chain is reset instead.
// ============================================================================
module shift_delay #(
    parameter WIDTH = 8,
    parameter DEPTH = 1
)(
    input              i_clk,
    input  [WIDTH-1:0] i_data,
    output [WIDTH-1:0] o_data
);

generate
    if (DEPTH == 0) begin : g_wire
        assign o_data = i_data;
    end
    else begin : g_delay
        reg [WIDTH-1:0] pipe [0:DEPTH-1];
        integer i;

        always @(posedge i_clk) begin
            pipe[0] <= i_data;
            for (i = 1; i < DEPTH; i = i + 1)
                pipe[i] <= pipe[i-1];
        end

        assign o_data = pipe[DEPTH-1];
    end
endgenerate

endmodule
