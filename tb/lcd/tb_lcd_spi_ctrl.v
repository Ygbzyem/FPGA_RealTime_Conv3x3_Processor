`timescale 1ns / 1ps
// ============================================================================
// tb_lcd_spi_ctrl.v
// ----------------------------------------------------------------------------
// Self-checking testbench for RTL/lcd/lcd_spi_ctrl.v.
//
// An AXI4-Lite master task writes the registers like the ARM does, an
// AXI4-Stream source plays the AXI DMA (with random idle cycles), and an SPI
// monitor plays the panel: it shifts MOSI in on every rising SCK edge while
// CS is low and records each finished byte together with DC. Every recorded
// byte is compared with the expected list.
//
// Checks:
//   T1  reset values (ID, CLKDIV, CTRL)
//   T2  CASET/PASET/RAMWR from the FIFO, then 37 grey pixels in RGB666
//       mode -> 111 data bytes; the DMA starts right after the last command write while the
//       commands still wait in the FIFO (commands must go first); PIXCNT = 37
//   T3  RAW mode at CLKDIV = 0 (50 MHz SCK): 64 bytes back to back, the
//       measured time must be 16 clocks per byte (no gaps)
//   T4  40 DATA writes into the 32-entry FIFO at a slow SCK: the bus is held,
//       no byte is lost
//   T5  soft reset in the middle of a stream: shifter stops, CS high, FIFO
//       and pixel empty; the next transfer is correct again
//   T6  touch pin and cs_hold bits
//   T7  RGB565 grey mode (ILI9341): 240x240 window, 40 pixels incl. 0x00 and
//       0xFF -> 80 data bytes {p[7:3],p[7:5]}, {p[4:2],p[7:3]}; CTRL read back
//   all SCK half periods >= CLKDIV + 1 clocks, DC constant within a byte,
//   CS never rises in the middle of a byte (except during T5)
//
// Run:  python tb/lcd/run_lcd_tb.py        (Vivado xsim)
// Result line: "TEST PASSED" / "TEST FAILED"
// ============================================================================
module tb_lcd_spi_ctrl;

    localparam CLK_NS = 10;                 // 100 MHz like FCLK0

    reg clk = 1'b0;
    always #(CLK_NS / 2) clk = ~clk;
    reg aresetn = 1'b0;

    // ---------------- AXI4-Lite master signals ----------------
    reg  [5:0]  awaddr = 0;  reg awvalid = 0;  wire awready;
    reg  [31:0] wdata  = 0;  reg [3:0] wstrb = 4'hF;  reg wvalid = 0;  wire wready;
    wire [1:0]  bresp;       wire bvalid;      reg bready = 0;
    reg  [5:0]  araddr = 0;  reg arvalid = 0;  wire arready;
    wire [31:0] rdata;       wire [1:0] rresp; wire rvalid;  reg rready = 0;

    // ---------------- AXI4-Stream source ----------------
    reg  [7:0] tdata = 0;
    reg        tvalid = 0;
    wire       tready;

    // ---------------- panel pins ----------------
    wire sck, mosi, dc, cs_n, lcd_rst_n, lcd_bl;
    reg  touch_irq_n = 1'b1;

    lcd_spi_ctrl dut (
        .aclk(clk), .aresetn(aresetn),
        .s_axi_awaddr(awaddr), .s_axi_awprot(3'd0), .s_axi_awvalid(awvalid), .s_axi_awready(awready),
        .s_axi_wdata(wdata), .s_axi_wstrb(wstrb), .s_axi_wvalid(wvalid), .s_axi_wready(wready),
        .s_axi_bresp(bresp), .s_axi_bvalid(bvalid), .s_axi_bready(bready),
        .s_axi_araddr(araddr), .s_axi_arprot(3'd0), .s_axi_arvalid(arvalid), .s_axi_arready(arready),
        .s_axi_rdata(rdata), .s_axi_rresp(rresp), .s_axi_rvalid(rvalid), .s_axi_rready(rready),
        .s_axis_tdata(tdata), .s_axis_tvalid(tvalid), .s_axis_tready(tready), .s_axis_tlast(1'b0),
        .o_lcd_sck(sck), .o_lcd_mosi(mosi), .o_lcd_dc(dc), .o_lcd_cs_n(cs_n),
        .o_lcd_rst_n(lcd_rst_n), .o_lcd_bl(lcd_bl), .i_touch_irq_n(touch_irq_n)
    );

    // register offsets
    localparam A_CTRL = 6'h00, A_STATUS = 6'h04, A_CLKDIV = 6'h08, A_CMD = 6'h0C,
               A_DATA = 6'h10, A_PIXCNT = 6'h14, A_ID = 6'h18;

    integer errors = 0;

    // ------------------------------------------------------------------
    // AXI4-Lite tasks (signals change 1 ns after the clock edge)
    // ------------------------------------------------------------------
    task axi_write(input [5:0] addr, input [31:0] data);
        reg a, w;
        begin
            @(posedge clk); #1;
            awaddr = addr; awvalid = 1'b1; wdata = data; wvalid = 1'b1;
            while (awvalid || wvalid) begin
                @(negedge clk);
                a = awvalid && awready;
                w = wvalid && wready;
                @(posedge clk); #1;
                if (a) awvalid = 1'b0;
                if (w) wvalid  = 1'b0;
            end
            bready = 1'b1;
            @(negedge clk);
            while (!bvalid) @(negedge clk);
            @(posedge clk); #1;
            bready = 1'b0;
        end
    endtask

    task axi_read(input [5:0] addr, output [31:0] data);
        begin
            @(posedge clk); #1;
            araddr = addr; arvalid = 1'b1;
            @(negedge clk);
            while (!arready) @(negedge clk);
            @(posedge clk); #1;
            arvalid = 1'b0; rready = 1'b1;
            @(negedge clk);
            while (!rvalid) @(negedge clk);
            data = rdata;
            @(posedge clk); #1;
            rready = 1'b0;
        end
    endtask

    task check(input [255:0] what, input [31:0] got, input [31:0] exp);
        begin
            if (got !== exp) begin
                $display("ERROR %0s: got 0x%08h, expected 0x%08h", what, got, exp);
                errors = errors + 1;
            end
        end
    endtask

    task wait_idle;
        reg [31:0] st;
        begin
            st = 1;
            while (st[0]) axi_read(A_STATUS, st);
            repeat (20) @(posedge clk);       // let the CS tail finish
        end
    endtask

    // ------------------------------------------------------------------
    // Expected byte list {dc, byte} and AXI4-Stream source memory
    // ------------------------------------------------------------------
    reg [8:0] exp_q [0:4095];
    integer   exp_n = 0;
    task expect_byte(input d, input [7:0] b);
        begin exp_q[exp_n] = {d, b}; exp_n = exp_n + 1; end
    endtask

    reg [7:0] src_mem [0:1023];
    integer   src_n = 0, src_idx = 0, src_gap = 0;
    reg       src_en = 1'b0;

    always @(posedge clk) begin
        if (!tvalid || tready) begin
            if (src_en && src_idx < src_n && (($random & 32'h7fffffff) % 100) >= src_gap) begin
                tvalid  <= 1'b1;
                tdata   <= src_mem[src_idx];
                src_idx <= src_idx + 1;
            end else begin
                tvalid <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // SPI monitor = the panel (mode 0: sample on the rising SCK edge)
    // ------------------------------------------------------------------
    reg [7:0] mon_sh = 0;
    integer   mon_bits = 0, got_n = 0;
    reg       mon_dc = 0;
    reg       mon_ignore = 1'b0;    // T5: partial bytes allowed

    always @(posedge sck) begin
        if (!cs_n) begin
            if (mon_bits == 0) mon_dc = dc;
            else if (dc !== mon_dc && !mon_ignore) begin
                $display("ERROR DC changed inside a byte at %0t", $time);
                errors = errors + 1;
            end
            mon_sh   = {mon_sh[6:0], mosi};
            mon_bits = mon_bits + 1;
            if (mon_bits == 8) begin
                mon_bits = 0;
                if (!mon_ignore) begin
                    if (got_n >= exp_n) begin
                        $display("ERROR extra byte {dc=%0d, 0x%02h} at %0t", mon_dc, mon_sh, $time);
                        errors = errors + 1;
                    end else if (exp_q[got_n] !== {mon_dc, mon_sh}) begin
                        $display("ERROR byte %0d: got {dc=%0d, 0x%02h}, expected {dc=%0d, 0x%02h}",
                                 got_n, mon_dc, mon_sh, exp_q[got_n][8], exp_q[got_n][7:0]);
                        errors = errors + 1;
                    end
                    got_n = got_n + 1;
                end
            end
        end else if (!mon_ignore) begin
            $display("ERROR SCK rising edge while CS is high at %0t", $time);
            errors = errors + 1;
        end
    end

    always @(posedge cs_n) begin
        if (mon_bits != 0 && !mon_ignore) begin
            $display("ERROR CS went high after %0d bits of a byte at %0t", mon_bits, $time);
            errors = errors + 1;
        end
        mon_bits = 0;
    end

    // SCK half-period check against the current CLKDIV
    integer half_min;            // clocks, set by each test
    realtime t_edge = 0;
    always @(sck) begin
        if (!cs_n && t_edge > 0 && ($realtime - t_edge) < half_min * CLK_NS - 0.1 && !mon_ignore) begin
            $display("ERROR SCK half period %0.1f ns < %0d ns at %0t",
                     $realtime - t_edge, half_min * CLK_NS, $time);
            errors = errors + 1;
        end
        t_edge = $realtime;
    end

    // ------------------------------------------------------------------
    // Stimulus
    // ------------------------------------------------------------------
    integer   i, n;
    reg [31:0] rd;
    realtime  t0, t1;

    initial begin
        half_min = 3;
        repeat (5) @(posedge clk);
        aresetn = 1'b1;
        repeat (3) @(posedge clk);

        // ---------------- T1: reset values ----------------
        axi_read(A_ID, rd);      check("ID", rd, 32'h1CD0_0200);
        axi_read(A_CLKDIV, rd);  check("CLKDIV reset", rd, 32'd2);
        axi_read(A_CTRL, rd);    check("CTRL reset", rd, 32'd0);
        check("lcd_rst_n after reset", lcd_rst_n, 0);
        check("cs_n idle", cs_n, 1);
        $display("T1 reset values done");

        // ---------------- T2: window + 37 grey pixels ----------------
        axi_write(A_CTRL, 32'h7);                 // enable, rst_n = 1, backlight
        check("lcd_rst_n", lcd_rst_n, 1);
        check("backlight", lcd_bl, 1);
        half_min = 3;
        n = 37;
        for (i = 0; i < n; i = i + 1) src_mem[i] = ($random & 8'hFF);
        src_n = n; src_idx = 0; src_gap = 30;
        expect_byte(0, 8'h2A); expect_byte(1, 8'h00); expect_byte(1, 8'h00);
        expect_byte(1, 8'h01); expect_byte(1, 8'hDF);
        expect_byte(0, 8'h2B); expect_byte(1, 8'h00); expect_byte(1, 8'h00);
        expect_byte(1, 8'h01); expect_byte(1, 8'h3F);
        expect_byte(0, 8'h2C);
        for (i = 0; i < n; i = i + 1) begin
            expect_byte(1, src_mem[i]); expect_byte(1, src_mem[i]); expect_byte(1, src_mem[i]);
        end
        axi_write(A_CMD,  8'h2A);
        axi_write(A_DATA, 8'h00); axi_write(A_DATA, 8'h00);
        axi_write(A_DATA, 8'h01); axi_write(A_DATA, 8'hDF);
        axi_write(A_CMD,  8'h2B);
        axi_write(A_DATA, 8'h00); axi_write(A_DATA, 8'h00);
        axi_write(A_DATA, 8'h01); axi_write(A_DATA, 8'h3F);
        axi_write(A_CMD,  8'h2C);
        // the DMA starts right after the last command write, while most of
        // the 11 command bytes still wait in the FIFO: they must go first
        axi_read(A_STATUS, rd);
        if (rd[2]) begin
            $display("ERROR T2 FIFO already empty, priority not exercised");
            errors = errors + 1;
        end
        src_en = 1'b1;
        while (src_idx < src_n || tvalid) @(posedge clk);
        wait_idle;
        src_en = 1'b0;
        axi_read(A_PIXCNT, rd);  check("PIXCNT", rd, n);
        check("T2 bytes received", got_n, exp_n);
        $display("T2 grey stream done: %0d bytes", got_n);

        // ---------------- T3: RAW mode, 50 MHz, back to back ----------------
        axi_write(A_PIXCNT, 0);
        axi_write(A_CLKDIV, 0);
        half_min = 1;
        axi_write(A_CTRL, 32'hF);                 // + raw_mode
        n = 64;
        for (i = 0; i < n; i = i + 1) begin
            src_mem[i] = i * 3 + 1;
            expect_byte(1, src_mem[i]);
        end
        src_n = n; src_idx = 0; src_gap = 0;
        src_en = 1'b1;
        @(negedge cs_n); t0 = $realtime;
        @(posedge cs_n); t1 = $realtime;
        src_en = 1'b0;
        wait_idle;
        axi_read(A_PIXCNT, rd);  check("PIXCNT raw", rd, n);
        check("T3 bytes received", got_n, exp_n);
        // 64 bytes * 16 clocks, plus the CS tail of CLKDIV + 2 clocks
        if ((t1 - t0) > (n * 16 + 4) * CLK_NS) begin
            $display("ERROR T3 not back to back: CS low for %0.0f ns, expected about %0d ns",
                     t1 - t0, (n * 16 + 2) * CLK_NS);
            errors = errors + 1;
        end
        $display("T3 raw stream at 50 MHz: CS low %0.0f ns for %0d bytes (%0.1f clocks/byte)",
                 t1 - t0, n, (t1 - t0) / CLK_NS / n);

        // ---------------- T4: FIFO full -> bus held, nothing lost ----------------
        axi_write(A_CLKDIV, 7);
        half_min = 8;
        for (i = 0; i < 40; i = i + 1) begin
            expect_byte(1, 8'hA0 + i);
            axi_write(A_DATA, 8'hA0 + i);
        end
        axi_read(A_STATUS, rd);
        wait_idle;
        check("T4 bytes received", got_n, exp_n);
        $display("T4 FIFO back-pressure done: %0d bytes total", got_n);

        // ---------------- T5: soft reset in the middle of a stream ----------------
        axi_write(A_CLKDIV, 3);
        half_min = 4;
        axi_write(A_CTRL, 32'h7);                 // grey mode again
        for (i = 0; i < 100; i = i + 1) src_mem[i] = i;
        src_n = 100; src_idx = 0; src_gap = 0;
        mon_ignore = 1'b1;
        src_en = 1'b1;
        repeat (500) @(posedge clk);
        // software stops the DMA first, then soft-resets the controller while
        // a byte is being shifted and a pixel is half sent
        src_en = 1'b0;
        @(posedge clk); #1;
        tvalid = 1'b0;
        axi_write(A_CTRL, 32'h8000_0007);         // soft reset, keep the panel bits
        repeat (4) @(posedge clk);
        axi_read(A_STATUS, rd);
        check("T5 STATUS after soft reset", rd & 32'h0000_000F, 32'h4);   // FIFO empty only
        check("T5 cs_n", cs_n, 1);
        check("T5 sck", sck, 0);
        axi_read(A_CTRL, rd);    check("T5 CTRL kept", rd, 32'h7);
        axi_read(A_PIXCNT, rd);  check("T5 PIXCNT cleared", rd, 0);
        repeat (20) @(posedge clk);
        mon_ignore = 1'b0;
        expect_byte(0, 8'h29);
        axi_write(A_CMD, 8'h29);                  // display on
        wait_idle;
        check("T5 bytes received", got_n, exp_n);
        $display("T5 soft reset done");

        // ---------------- T6: touch pin, cs_hold ----------------
        touch_irq_n = 1'b0;
        repeat (4) @(posedge clk);
        axi_read(A_STATUS, rd);  check("T6 touch pressed", rd[4], 1);
        touch_irq_n = 1'b1;
        repeat (4) @(posedge clk);
        axi_read(A_STATUS, rd);  check("T6 touch released", rd[4], 0);
        axi_write(A_CTRL, 32'h17);                // cs_hold
        repeat (3) @(posedge clk);
        check("T6 cs_hold low", cs_n, 0);
        axi_write(A_CTRL, 32'h07);
        repeat (3) @(posedge clk);
        check("T6 cs released", cs_n, 1);
        $display("T6 touch and cs_hold done");

        // ---------------- T7: RGB565 grey pixels (ILI9341) ----------------
        axi_write(A_PIXCNT, 0);
        axi_write(A_CLKDIV, 1);                   // 25 MHz
        half_min = 2;
        axi_write(A_CTRL, 32'h27);                // enable, rst_n, backlight, rgb565
        axi_read(A_CTRL, rd);    check("T7 CTRL read back", rd, 32'h27);
        n = 40;
        for (i = 0; i < n; i = i + 1) src_mem[i] = ($random & 8'hFF);
        src_mem[0] = 8'h00; src_mem[1] = 8'hFF; src_mem[2] = 8'h80; src_mem[3] = 8'h7F;
        src_n = n; src_idx = 0; src_gap = 40;
        expect_byte(0, 8'h2A); expect_byte(1, 8'h00); expect_byte(1, 8'h00);
        expect_byte(1, 8'h00); expect_byte(1, 8'hEF);
        expect_byte(0, 8'h2B); expect_byte(1, 8'h00); expect_byte(1, 8'h00);
        expect_byte(1, 8'h00); expect_byte(1, 8'hEF);
        expect_byte(0, 8'h2C);
        for (i = 0; i < n; i = i + 1) begin
            expect_byte(1, {src_mem[i][7:3], src_mem[i][7:5]});
            expect_byte(1, {src_mem[i][4:2], src_mem[i][7:3]});
        end
        axi_write(A_CMD,  8'h2A);
        axi_write(A_DATA, 8'h00); axi_write(A_DATA, 8'h00);
        axi_write(A_DATA, 8'h00); axi_write(A_DATA, 8'hEF);
        axi_write(A_CMD,  8'h2B);
        axi_write(A_DATA, 8'h00); axi_write(A_DATA, 8'h00);
        axi_write(A_DATA, 8'h00); axi_write(A_DATA, 8'hEF);
        axi_write(A_CMD,  8'h2C);
        src_en = 1'b1;
        while (src_idx < src_n || tvalid) @(posedge clk);
        wait_idle;
        src_en = 1'b0;
        axi_read(A_PIXCNT, rd);  check("T7 PIXCNT", rd, n);
        check("T7 bytes received", got_n, exp_n);
        $display("T7 RGB565 grey stream done: %0d bytes total", got_n);

        // ---------------- summary ----------------
        $display("bytes checked: %0d of %0d expected", got_n, exp_n);
        if (errors == 0 && got_n == exp_n)
            $display("TEST PASSED  [PASS] lcd_spi_ctrl");
        else
            $display("TEST FAILED  [FAIL] lcd_spi_ctrl: %0d errors", errors);
        $finish;
    end

    // watchdog
    initial begin
        #5_000_000;
        $display("TEST FAILED  [FAIL] timeout");
        $finish;
    end

endmodule
