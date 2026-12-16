`timescale 1ns/1ps
// ============================================================================
// tb_conv_core - self-checking testbench for the runtime-configurable kernel.
//
// DUTs (driven with the same window stream, in parallel):
//   kernel_regs -> conv3x3_systolic   (9 PE / 9 DSP systolic array)
//              \-> conv3x3_adder_tree (9 DSP + adder tree)
//
// What is checked, for every output pixel of both cores:
//   * value is bit-exact vs. the reference
//         y = clip_[0,255]( (sum w_k * p_k + bias) >>> shift )
//   * latency is exactly SYS_LATENCY / TREE_LATENCY cycles
//   * the number of outputs equals the number of valid input windows
//
// Stimulus:
//   * standard kernels: identity (reset default), sharpen, legacy blur
//     (114 >> 10, bit-exact with the old RTL), box, Gaussian, Sobel X/Y,
//     Laplacian 4/8, emboss, worst-case range kernels, plus NUM_RANDOM random
//     kernels with random shift and bias
//   * random 3x3 windows plus corner cases (all 0, all 255, windows that drive
//     the sum to its maximum / minimum for the current kernel)
//   * random bubbles (data_valid_in = 0) between windows
//   * kernels switch back-to-back with no pipeline drain, and the staged
//     kernel inputs are overwritten with garbage in the middle of each frame
//     to prove the shadow registers only change on i_update
//
// Run: python scripts/run_sim.py   (runs this test first, Vivado xsim)
// By hand with xsim, from the repository root:
//   xvlog tb/tb_conv_core.v RTL/common/kernel_regs.v RTL/systolic_aray/systolic_pe.v RTL/systolic_aray/shift_delay.v RTL/systolic_aray/conv3x3_systolic.v RTL/adder_tree/conv3x3_adder_tree.v
//   xelab tb_conv_core -s sim
//   xsim sim -R
// (exclude top_module.v files: they are not needed here)
// ============================================================================
module tb_conv_core;

    parameter SYS_LATENCY   = 13;
    parameter TREE_LATENCY  = 5;
    parameter WIN_PER_FRAME = 1500;
    parameter NUM_RANDOM    = 20;
    parameter NUM_FIXED     = 15;
    parameter MAX_WIN       = (NUM_FIXED + NUM_RANDOM + 1) * WIN_PER_FRAME;

    // ------------------------------------------------------------------ clock
    reg i_clk = 1'b0;
    always #5 i_clk = ~i_clk;

    integer cyc = 0;
    always @(posedge i_clk) cyc <= cyc + 1;

    // ------------------------------------------------------------------- DUTs
    reg         i_reset;
    reg         i_update;
    reg  [71:0] stg_kernel;
    reg  [3:0]  stg_shift;
    reg  [15:0] stg_bias;
    reg         data_valid_in;
    reg  [7:0]  p [1:9];

    wire [71:0] act_kernel;
    wire [3:0]  act_shift;
    wire [15:0] act_bias;

    wire [7:0]  sys_pixel,  tree_pixel;
    wire        sys_valid,  tree_valid;

    kernel_regs u_regs (
        .i_clk(i_clk), .i_reset(i_reset), .i_update(i_update),
        .i_kernel(stg_kernel), .i_shift(stg_shift), .i_bias(stg_bias),
        .o_kernel(act_kernel), .o_shift(act_shift), .o_bias(act_bias));

    conv3x3_systolic u_sys (
        .i_clk(i_clk), .i_reset(i_reset), .data_valid_in(data_valid_in),
        .i_kernel(act_kernel), .i_shift(act_shift), .i_bias(act_bias),
        .p11(p[1]), .p12(p[2]), .p13(p[3]),
        .p21(p[4]), .p22(p[5]), .p23(p[6]),
        .p31(p[7]), .p32(p[8]), .p33(p[9]),
        .o_pixel(sys_pixel), .data_valid_out(sys_valid));

    conv3x3_adder_tree u_tree (
        .i_clk(i_clk), .i_reset(i_reset), .data_valid_in(data_valid_in),
        .i_kernel(act_kernel), .i_shift(act_shift), .i_bias(act_bias),
        .p11(p[1]), .p12(p[2]), .p13(p[3]),
        .p21(p[4]), .p22(p[5]), .p23(p[6]),
        .p31(p[7]), .p32(p[8]), .p33(p[9]),
        .o_pixel(tree_pixel), .data_valid_out(tree_valid));

    // ------------------------------------------------------ reference model
    // Model of the shadow registers (what the cores really use).
    reg [71:0] mdl_kernel;
    reg [3:0]  mdl_shift;
    reg [15:0] mdl_bias;

    function [7:0] ref_pixel;
        input [71:0] kern;
        input [3:0]  sh;
        input [15:0] bias;
        input [71:0] pix;
        integer k, acc;
        begin
            acc = $signed(bias);
            for (k = 1; k <= 9; k = k + 1)
                acc = acc + $signed(kern[8*k-1 -: 8]) * $signed({1'b0, pix[8*k-1 -: 8]});
            acc = acc >>> sh;
            if (acc < 0)        ref_pixel = 8'd0;
            else if (acc > 255) ref_pixel = 8'd255;
            else                ref_pixel = acc[7:0];
        end
    endfunction

    // Expected-output queue, filled at input time, read by both checkers.
    reg [7:0] exp_pix [0:MAX_WIN-1];
    integer   exp_cyc [0:MAX_WIN-1];
    integer   exp_frm [0:MAX_WIN-1];
    integer   n_in = 0;

    // ---------------------------------------------------------------- checkers
    integer sys_rd = 0, tree_rd = 0;
    integer sys_err = 0, tree_err = 0, lat_err = 0;
    integer frm_err_sys  [0:NUM_FIXED+NUM_RANDOM];
    integer frm_err_tree [0:NUM_FIXED+NUM_RANDOM];

    always @(negedge i_clk) begin
        if (!i_reset && sys_valid) begin
            if (sys_rd >= n_in) begin
                sys_err = sys_err + 1;
                $display("[ERR] systolic: unexpected output at cycle %0d", cyc);
            end
            else begin
                if (sys_pixel !== exp_pix[sys_rd]) begin
                    sys_err = sys_err + 1;
                    frm_err_sys[exp_frm[sys_rd]] = frm_err_sys[exp_frm[sys_rd]] + 1;
                    if (sys_err <= 10)
                        $display("[ERR] systolic win %0d: got %0d exp %0d", sys_rd, sys_pixel, exp_pix[sys_rd]);
                end
                if (cyc - exp_cyc[sys_rd] != SYS_LATENCY) begin
                    lat_err = lat_err + 1;
                    if (lat_err <= 10)
                        $display("[ERR] systolic win %0d: latency %0d", sys_rd, cyc - exp_cyc[sys_rd]);
                end
                sys_rd = sys_rd + 1;
            end
        end
        if (!i_reset && tree_valid) begin
            if (tree_rd >= n_in) begin
                tree_err = tree_err + 1;
                $display("[ERR] adder tree: unexpected output at cycle %0d", cyc);
            end
            else begin
                if (tree_pixel !== exp_pix[tree_rd]) begin
                    tree_err = tree_err + 1;
                    frm_err_tree[exp_frm[tree_rd]] = frm_err_tree[exp_frm[tree_rd]] + 1;
                    if (tree_err <= 10)
                        $display("[ERR] adder tree win %0d: got %0d exp %0d", tree_rd, tree_pixel, exp_pix[tree_rd]);
                end
                if (cyc - exp_cyc[tree_rd] != TREE_LATENCY) begin
                    lat_err = lat_err + 1;
                    if (lat_err <= 10)
                        $display("[ERR] adder tree win %0d: latency %0d", tree_rd, cyc - exp_cyc[tree_rd]);
                end
                tree_rd = tree_rd + 1;
            end
        end
    end

    // ------------------------------------------------------- kernel presets
    reg [8*14-1:0] kname;

    // pack 9 coefficients (w1 = p11 ... w9 = p33) into the 72-bit bus
    function [71:0] pack;
        input integer w1, w2, w3, w4, w5, w6, w7, w8, w9;
        begin
            pack = {w9[7:0], w8[7:0], w7[7:0], w6[7:0], w5[7:0],
                    w4[7:0], w3[7:0], w2[7:0], w1[7:0]};
        end
    endfunction

    task load_preset;
        input integer idx;
        begin
            case (idx)
            0:  begin kname = "sharpen";      stg_kernel = pack( 0,-1, 0, -1, 5,-1,  0,-1, 0); stg_shift = 0;  stg_bias = 0;    end
            1:  begin kname = "blur_legacy";  stg_kernel = pack(114,114,114,114,114,114,114,114,114); stg_shift = 10; stg_bias = 0; end
            2:  begin kname = "box_57/512";   stg_kernel = pack(57,57,57,57,57,57,57,57,57);   stg_shift = 9;  stg_bias = 256;  end
            3:  begin kname = "gaussian";     stg_kernel = pack( 1, 2, 1,  2, 4, 2,  1, 2, 1); stg_shift = 4;  stg_bias = 8;    end
            4:  begin kname = "sobel_x";      stg_kernel = pack(-1, 0, 1, -2, 0, 2, -1, 0, 1); stg_shift = 0;  stg_bias = 0;    end
            5:  begin kname = "sobel_y";      stg_kernel = pack(-1,-2,-1,  0, 0, 0,  1, 2, 1); stg_shift = 0;  stg_bias = 0;    end
            6:  begin kname = "sobel_x_off";  stg_kernel = pack(-1, 0, 1, -2, 0, 2, -1, 0, 1); stg_shift = 3;  stg_bias = 1024; end
            7:  begin kname = "laplacian4";   stg_kernel = pack( 0, 1, 0,  1,-4, 1,  0, 1, 0); stg_shift = 0;  stg_bias = 0;    end
            8:  begin kname = "laplacian8";   stg_kernel = pack(-1,-1,-1, -1, 8,-1, -1,-1,-1); stg_shift = 0;  stg_bias = 0;    end
            9:  begin kname = "lap8_offset";  stg_kernel = pack(-1,-1,-1, -1, 8,-1, -1,-1,-1); stg_shift = 2;  stg_bias = 512;  end
            10: begin kname = "emboss";       stg_kernel = pack(-2,-1, 0, -1, 1, 1,  0, 1, 2); stg_shift = 0;  stg_bias = 128;  end
            11: begin kname = "max_pos";      stg_kernel = pack(127,127,127,127,127,127,127,127,127); stg_shift = 15; stg_bias = 16'h7FFF; end
            12: begin kname = "max_neg";      stg_kernel = pack(-128,-128,-128,-128,-128,-128,-128,-128,-128); stg_shift = 0; stg_bias = 16'h8000; end
            13: begin kname = "neg_bias_ok";  stg_kernel = pack(-128,-128,-128,-128,-128,-128,-128,-128,-128); stg_shift = 15; stg_bias = 16'h7FFF; end
            14: begin kname = "mixed_sign";   stg_kernel = pack(127,-128,127,-128,127,-128,127,-128,127); stg_shift = 12; stg_bias = 16'h4000; end
            default: begin
                kname      = "random";
                stg_kernel = {$random, $random, $random};
                stg_shift  = $random;
                stg_bias   = $random;
            end
            endcase
        end
    endtask

    // ------------------------------------------------------- window stimulus
    integer k, r;
    reg [71:0] pix_bus;

    task make_window;
        begin
            r = {$random} % 100;
            for (k = 1; k <= 9; k = k + 1) begin
                if (r < 3)       p[k] = 8'd0;
                else if (r < 6)  p[k] = 8'd255;
                // extreme sums: 255 where w>0 (r<9) or where w<0 (r<12)
                else if (r < 9)  p[k] = ($signed(mdl_kernel[8*k-1 -: 8]) > 0) ? 8'd255 : 8'd0;
                else if (r < 12) p[k] = ($signed(mdl_kernel[8*k-1 -: 8]) < 0) ? 8'd255 : 8'd0;
                else             p[k] = $random;
            end
        end
    endtask

    // Drive one cycle. win = 1 -> valid window, upd = 1 -> pulse i_update.
    task drive;
        input win;
        input upd;
        input integer frame;
        begin
            @(posedge i_clk); #1;
            data_valid_in = win;
            i_update      = upd;
            if (win) make_window;
            else for (k = 1; k <= 9; k = k + 1) p[k] = $random;   // garbage in bubbles
            if (win) begin
                pix_bus = {p[9], p[8], p[7], p[6], p[5], p[4], p[3], p[2], p[1]};
                exp_pix[n_in] = ref_pixel(mdl_kernel, mdl_shift, mdl_bias, pix_bus);
                exp_cyc[n_in] = cyc;
                exp_frm[n_in] = frame;
                n_in = n_in + 1;
            end
            // the window driven in the update cycle still uses the old kernel
            if (upd) begin
                mdl_kernel = stg_kernel;
                mdl_shift  = stg_shift;
                mdl_bias   = stg_bias;
            end
        end
    endtask

    // --------------------------------------------------------------- sequence
    integer f, w, frame_wins [0:NUM_FIXED+NUM_RANDOM];
    reg [8*14-1:0] fname [0:NUM_FIXED+NUM_RANDOM];

    initial begin
        for (f = 0; f <= NUM_FIXED+NUM_RANDOM; f = f + 1) begin
            frm_err_sys[f]  = 0;
            frm_err_tree[f] = 0;
            frame_wins[f]   = 0;
        end
        i_reset = 1'b1; i_update = 1'b0; data_valid_in = 1'b0;
        stg_kernel = 72'd0; stg_shift = 4'd0; stg_bias = 16'd0;
        for (k = 1; k <= 9; k = k + 1) p[k] = 8'd0;
        // reset default of kernel_regs = identity
        mdl_kernel = 72'h00_00_00_00_01_00_00_00_00; mdl_shift = 0; mdl_bias = 0;
        repeat (4) @(posedge i_clk);
        #1 i_reset = 1'b0;

        // frame 0: no kernel loaded yet -> identity pass-through
        fname[0] = "identity(rst)";
        for (w = 0; w < WIN_PER_FRAME; w = w + 1) drive(1'b1, 1'b0, 0);

        for (f = 1; f <= NUM_FIXED + NUM_RANDOM; f = f + 1) begin
            // stage the next kernel, then pulse i_update in the cycle that
            // carries the last window of the previous frame (no drain gap)
            load_preset(f - 1);
            fname[f] = kname;
            drive(1'b1, 1'b1, f - 1);
            for (w = 0; w < WIN_PER_FRAME; w = w + 1) begin
                // overwrite the staged inputs mid-frame: must have no effect
                if (w == WIN_PER_FRAME/2) begin
                    stg_kernel = {$random, $random, $random};
                    stg_shift  = $random;
                    stg_bias   = $random;
                end
                drive(({$random} % 100) >= 15, 1'b0, f);   // ~15 % bubbles
            end
        end

        // drain
        @(posedge i_clk); #1 data_valid_in = 1'b0; i_update = 1'b0;
        repeat (SYS_LATENCY + 5) @(posedge i_clk);

        for (w = 0; w < n_in; w = w + 1) frame_wins[exp_frm[w]] = frame_wins[exp_frm[w]] + 1;

        $display("");
        $display("  frame  kernel          windows  err_systolic  err_adder_tree");
        for (f = 0; f <= NUM_FIXED + NUM_RANDOM; f = f + 1)
            $display("  %5d  %-14s  %7d  %12d  %14d", f, fname[f], frame_wins[f],
                     frm_err_sys[f], frm_err_tree[f]);
        $display("");
        $display("  windows in            : %0d", n_in);
        $display("  systolic   outputs    : %0d  mismatches: %0d", sys_rd,  sys_err);
        $display("  adder tree outputs    : %0d  mismatches: %0d", tree_rd, tree_err);
        $display("  latency errors        : %0d (expected %0d / %0d cycles)", lat_err, SYS_LATENCY, TREE_LATENCY);

        if (sys_err == 0 && tree_err == 0 && lat_err == 0 && sys_rd == n_in && tree_rd == n_in)
            $display("TEST PASSED");
        else
            $display("TEST FAILED");
        $finish;
    end

endmodule
