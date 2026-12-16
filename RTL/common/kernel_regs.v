// ============================================================================
// kernel_regs - shadow registers for the runtime-configurable kernel.
//
// The user (testbench, AXI4-Lite block or PS software) may change i_kernel,
// i_shift and i_bias at any time. The values used by the convolution core
// (o_kernel, o_shift, o_bias) only change on a 1-cycle i_update pulse, which
// top_module drives at the start of every frame. A kernel change in the middle
// of a frame therefore never tears the image: it takes effect on the next one.
//
// Reset value = identity kernel (w5 = 1, all others 0, shift 0, bias 0), so an
// unconfigured core passes the image through unchanged.
//
// Coefficient packing: i_kernel[8k-1 -: 8] = w_k (signed), k = 1..9, for
//   p11 p12 p13 p21 p22 p23 p31 p32 p33.
// ============================================================================
module kernel_regs (
    input               i_clk,
    input               i_reset,        // synchronous, active-high
    input               i_update,       // 1-cycle pulse: copy inputs to outputs

    input      [71:0]   i_kernel,       // 9 x signed 8-bit, staged value
    input      [3:0]    i_shift,
    input      [15:0]   i_bias,

    output reg [71:0]   o_kernel,       // active value, to the core
    output reg [3:0]    o_shift,
    output reg [15:0]   o_bias
);

    localparam [71:0] IDENTITY_KERNEL = 72'h00_00_00_00_01_00_00_00_00;

    always @(posedge i_clk) begin
        if (i_reset) begin
            o_kernel <= IDENTITY_KERNEL;
            o_shift  <= 4'd0;
            o_bias   <= 16'd0;
        end
        else if (i_update) begin
            o_kernel <= i_kernel;
            o_shift  <= i_shift;
            o_bias   <= i_bias;
        end
    end

endmodule
