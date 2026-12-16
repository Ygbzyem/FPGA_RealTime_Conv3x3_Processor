// ============================================================================
// line_buffer.v - 2-line buffer for the 3x3 sliding window
// ----------------------------------------------------------------------------
// Stores the previous two image rows in ONE simple-dual-port RAM
// (16-bit word = {row r-1, row r-2} of the same column), addressed by the
// input column. This replaces the old 2 x W shift-register version:
//   - the old version reset/shifted every element each cycle (no BRAM,
//     W*16 flip-flops, huge reset fan-out);
//   - the old version kept data of the previous row/frame and fed it into
//     the window at the borders (stale data). Stale data is now harmless:
//     frame_ctrl flags every border and window_3x3 replaces it with padding.
//
// Timing (one "advance" per accepted pixel, plus drain steps):
//   cycle t   (i_advance=1, address = column c):  read  mem[c]
//   cycle t+1 (o_valid=1): q1/q2/q3 = column c of rows r-2 / r-1 / r
//             and mem[c] <= {pixel(r,c), row r-1}  (write-back, 1 cycle later)
// The write-back address never equals the next read address when W >= 2.
//
// q1 = oldest row (top of window), q3 = current row (bottom of window).
// ============================================================================
module line_buffer #(
    parameter MAX_WIDTH = 64,                    // RAM depth = max image width
    parameter ADDR_W    = $clog2(MAX_WIDTH)
)(
    input                   i_clk,
    input                   i_reset,             // synchronous, active-high (control only)
    input       [7:0]       i_pixel,
    input                   i_advance,           // step the buffer this cycle
    input       [ADDR_W-1:0] i_col,              // column of i_pixel
    output      [7:0]       q1,                  // row r-2
    output      [7:0]       q2,                  // row r-1
    output reg  [7:0]       q3,                  // row r   (current pixel, registered)
    output reg              o_valid              // q1..q3 valid this cycle
);

    reg [15:0] mem [0:MAX_WIDTH-1];              // {row r-1, row r-2}
    reg [15:0] rd_data;
    reg [ADDR_W-1:0] wr_addr;

    // Simulation / FPGA power-up value. Not required for correctness
    // (borders are padded), only keeps the simulation free of X.
    integer i;
    initial begin
        for (i = 0; i < MAX_WIDTH; i = i + 1)
            mem[i] = 16'd0;
    end

    // RAM: synchronous read, write-back one cycle later
    always @(posedge i_clk) begin
        if (i_advance)
            rd_data <= mem[i_col];
        if (o_valid)
            mem[wr_addr] <= {q3, rd_data[15:8]};
    end

    // Control
    always @(posedge i_clk) begin
        if (i_reset) begin
            o_valid <= 1'b0;
            q3      <= 8'd0;
            wr_addr <= {ADDR_W{1'b0}};
        end
        else begin
            o_valid <= i_advance;
            if (i_advance) begin
                q3      <= i_pixel;
                wr_addr <= i_col;
            end
        end
    end

    assign q2 = rd_data[15:8];
    assign q1 = rd_data[7:0];

endmodule
