// ============================================================================
// core_model.v  (simulation only)
// ----------------------------------------------------------------------------
// Behavioural stand-in for RTL/<arch>/top_module.v, used to verify the
// AXI wrapper on its own. It follows the same port contract as the real core:
//   - exactly W*H outputs per frame, raster order, border = zero / replicate
//   - y = clip_0_255((sum(w_k * p_k) + bias) >>> shift)
//   - no output backpressure, o_ready = 0 while the last line is flushed
// It is NOT synthesizable and is never added to the Vivado project.
// ============================================================================
`timescale 1ns/1ps
module top_module #(
    parameter MAX_WIDTH = 2048,
    parameter LATENCY   = 5,          // extra pipeline delay after a window is ready
    parameter MAX_PIX   = 64*64
)(
    input             i_clk,
    input             i_reset,
    input      [7:0]  i_pixel,
    input             data_valid_in,
    input      [11:0] i_img_width,
    input      [11:0] i_img_height,
    input             i_pad_mode,
    input      [71:0] i_kernel,
    input      [3:0]  i_shift,
    input      [15:0] i_bias,
    output reg [7:0]  o_pixel,
    output reg        data_valid_out,
    output            o_sof,
    output            o_eol,
    output            o_ready
);
    reg [7:0] img [0:MAX_PIX-1];
    integer   in_cnt, out_idx, flush_cnt;
    integer   W, H, N;
    reg [7:0]  pipe_d [0:LATENCY-1];
    reg        pipe_v [0:LATENCY-1];
    integer    k;

    assign o_sof   = 1'b0;
    assign o_eol   = 1'b0;
    assign o_ready = !i_reset && (in_cnt < N || N == 0) && flush_cnt == 0;

    function [7:0] px;
        input integer r, c;
        integer rr, cc;
        begin
            if (r < 0 || r >= H || c < 0 || c >= W) begin
                if (i_pad_mode) begin
                    rr = (r < 0) ? 0 : (r >= H ? H-1 : r);
                    cc = (c < 0) ? 0 : (c >= W ? W-1 : c);
                    px = img[rr*W + cc];
                end else px = 8'd0;
            end else px = img[r*W + c];
        end
    endfunction

    function [7:0] conv_at;
        input integer idx;
        integer r, c, m, n, acc;
        reg signed [7:0] w;
        begin
            r = idx / W; c = idx % W; acc = 0;
            for (m = 0; m < 3; m = m + 1)
                for (n = 0; n < 3; n = n + 1) begin
                    w   = i_kernel[(m*3+n)*8 +: 8];
                    acc = acc + w * $signed({1'b0, px(r+m-1, c+n-1)});
                end
            acc = acc + $signed(i_bias);
            acc = acc >>> i_shift;
            conv_at = (acc < 0) ? 8'd0 : (acc > 255 ? 8'd255 : acc[7:0]);
        end
    endfunction

    always @(*) begin W = i_img_width; H = i_img_height; N = W*H; end

    reg [7:0] new_d; reg new_v;
    always @(posedge i_clk or posedge i_reset) begin
        if (i_reset) begin
            in_cnt <= 0; out_idx <= 0; flush_cnt <= 0;
            data_valid_out <= 0; o_pixel <= 0;
            for (k = 0; k < LATENCY; k = k + 1) begin pipe_v[k] <= 0; pipe_d[k] <= 0; end
        end else begin
            if (data_valid_in && o_ready) begin
                img[in_cnt] = i_pixel;           // blocking: visible this cycle
                in_cnt     <= in_cnt + 1;
                if (in_cnt + 1 == N) flush_cnt <= W + 1;
            end
            new_v = 0; new_d = 0;
            if (out_idx < N && (in_cnt > out_idx + W + 1 || in_cnt == N)) begin
                new_v = 1; new_d = conv_at(out_idx);
                out_idx <= out_idx + 1;
            end
            if (flush_cnt > 0) flush_cnt <= flush_cnt - 1;
            // end of frame: wait for all outputs, then restart counters
            if (in_cnt == N && out_idx == N && flush_cnt == 0) begin
                in_cnt <= 0; out_idx <= 0;
            end
            pipe_d[0] <= new_d; pipe_v[0] <= new_v;
            for (k = 1; k < LATENCY; k = k + 1) begin pipe_d[k] <= pipe_d[k-1]; pipe_v[k] <= pipe_v[k-1]; end
            o_pixel        <= pipe_d[LATENCY-1];
            data_valid_out <= pipe_v[LATENCY-1];
        end
    end
endmodule
