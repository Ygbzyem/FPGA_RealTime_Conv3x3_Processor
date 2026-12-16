// ============================================================================
// sync_fifo.v
// ----------------------------------------------------------------------------
// Single-clock FIFO, first-word-fall-through (o_dout is valid whenever
// o_empty = 0). Storage is inferred as block RAM when DEPTH is large; a small
// output register keeps the BRAM read synchronous.
// Synchronous active-high reset.
// ============================================================================
module sync_fifo #(
    parameter WIDTH      = 8,
    parameter ADDR_WIDTH = 12              // DEPTH = 2**ADDR_WIDTH
)(
    input                     i_clk,
    input                     i_reset,
    input                     i_wr_en,
    input      [WIDTH-1:0]    i_din,
    input                     i_rd_en,     // pop the word on o_dout
    output     [WIDTH-1:0]    o_dout,
    output                    o_empty,
    output                    o_full,
    output reg [ADDR_WIDTH:0] o_count      // words currently stored
);
    localparam DEPTH = 1 << ADDR_WIDTH;

    reg [WIDTH-1:0]      mem [0:DEPTH-1];
    reg [ADDR_WIDTH-1:0] wr_ptr, rd_ptr;

    // FWFT output stage
    reg [WIDTH-1:0] dout_r;
    reg             dout_valid;

    // words held in RAM (not yet moved to the output register)
    reg [ADDR_WIDTH:0] ram_count;

    wire ram_empty = (ram_count == 0);
    wire pop       = i_rd_en && dout_valid;
    wire load      = !ram_empty && (!dout_valid || pop);   // RAM -> output reg
    wire push      = i_wr_en && !o_full;

    assign o_dout  = dout_r;
    assign o_empty = !dout_valid;
    assign o_full  = (o_count == DEPTH);

    always @(posedge i_clk) begin
        if (push) mem[wr_ptr] <= i_din;
        if (load) dout_r      <= mem[rd_ptr];
    end

    always @(posedge i_clk) begin
        if (i_reset) begin
            wr_ptr     <= 0;
            rd_ptr     <= 0;
            ram_count  <= 0;
            dout_valid <= 1'b0;
            o_count    <= 0;
        end else begin
            if (push) wr_ptr <= wr_ptr + 1'b1;
            if (load) rd_ptr <= rd_ptr + 1'b1;
            ram_count <= ram_count + push - load;
            if (load)     dout_valid <= 1'b1;
            else if (pop) dout_valid <= 1'b0;
            o_count <= o_count + push - pop;
        end
    end

endmodule
