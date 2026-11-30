// tb_ddr3_port: the Q2e DDR3 arbiter against the Gowin IP stand-in.
//
// This was the missing bench: ddr3_port.v (priorities, region address formation,
// byte masks, one-outstanding-command handshake, the 40-byte video fill) was only
// exercised on hardware.  It instantiates the real ddr3_port and the behavioural
// IP model, and drives the same four clients the machine does.
`default_nettype none
`timescale 1ps/1ps

module tb_ddr3_port;
    reg clk27 = 1'b0;                       // 27 MHz
    always #18519 clk27 = ~clk27;           // 37.037 ns period

    reg clk = 1'b0;                         // 114.545 MHz bus clock
    always #4365 clk = ~clk;

    wire ready;
    wire fill_done;
    reg         fill_done_q = 1'b0;
    integer     fd_edges = 0;
    always @(posedge clk) begin
        fill_done_q <= fill_done;
        if (fill_done !== fill_done_q) fd_edges = fd_edges + 1;
    end

    // CPU port
    reg         go = 1'b0, we = 1'b0;
    reg  [25:0] addr = 26'd0;
    reg  [7:0]  wdata = 8'h00;
    wire        busy;
    wire [7:0]  rdata;

    // Video fill
    reg         fill_start = 1'b0;
    reg  [15:0] fill_addr = 16'd0;
    reg  [5:0]  vcol = 6'd0;
    wire [7:0]  vdata;

    // Disk II
    reg         dsk_go = 1'b0;
    reg  [21:0] dsk_addr = 22'd0;
    reg         dsk_we = 1'b0;
    reg  [15:0] dsk_wdata = 16'd0;
    wire [15:0] dsk_rdata;
    wire        dsk_ack;

    // ProDOS HD
    reg         hd_go = 1'b0;
    reg  [24:0] hd_addr = 25'd0;
    reg         hd_we = 1'b0;
    reg  [1:0]  hd_be = 2'b11;
    reg  [15:0] hd_wdata = 16'd0;
    reg         hd_fb = 1'b0;

    // Splash framebuffer lines
    reg         fb_fill_start = 1'b0;
    reg  [8:0]  fb_fill_line = 9'd0;
    reg  [8:0]  fb_raddr = 9'd0;
    wire [31:0] fb_rdata;
    wire [15:0] hd_rdata;
    wire        hd_ack;

    wire [31:0] diag;
    reg         blk_go = 1'b0;
    reg  [25:0] blk_addr = 26'd0;
    wire [127:0] blk_rdata;
    wire        blk_ack;
    wire [15:0] ddr_dq;
    wire [1:0]  ddr_dqs, ddr_dqs_n;
    wire [13:0] ddr_a;
    wire [2:0]  ddr_ba;
    wire ddr_ncs, ddr_nras, ddr_ncas, ddr_nwe, ddr_ck, ddr_ck_n, ddr_cke, ddr_nreset, ddr_odt;
    wire [1:0] ddr_dm;

    ddr3_port dut (
        .clk27(clk27), .clk(clk), .ready(ready), .fill_done(fill_done),
        .go(go), .we(we), .addr(addr), .wdata(wdata), .busy(busy), .rdata(rdata),
        .vclk(clk), .fill_start(fill_start), .fill_addr(fill_addr), .vcol(vcol), .vdata(vdata),
        .dsk_go(dsk_go), .dsk_addr(dsk_addr), .dsk_we(dsk_we), .dsk_wdata(dsk_wdata),
        .dsk_rdata(dsk_rdata), .dsk_ack(dsk_ack),
        .hd_go(hd_go), .hd_addr(hd_addr), .hd_we(hd_we), .hd_be(hd_be), .hd_wdata(hd_wdata),
        .hd_rdata(hd_rdata), .hd_ack(hd_ack), .hd_fb(hd_fb),
        .fb_fill_start(fb_fill_start), .fb_fill_line(fb_fill_line),
        .fb_raddr(fb_raddr), .fb_rdata(fb_rdata),
        .blk_go(blk_go), .blk_addr(blk_addr), .blk_rdata(blk_rdata), .blk_ack(blk_ack),
        .diag(diag),
        .DDR3_DQ(ddr_dq), .DDR3_DQS(ddr_dqs), .DDR3_DQS_n(ddr_dqs_n), .DDR3_A(ddr_a),
        .DDR3_BA(ddr_ba), .DDR3_nCS(ddr_ncs), .DDR3_nRAS(ddr_nras), .DDR3_nCAS(ddr_ncas),
        .DDR3_nWE(ddr_nwe), .DDR3_CK(ddr_ck), .DDR3_CK_n(ddr_ck_n), .DDR3_CKE(ddr_cke),
        .DDR3_nRESET(ddr_nreset), .DDR3_ODT(ddr_odt), .DDR3_DM(ddr_dm)
    );

    integer errors = 0;
    integer i;
    integer kinds [0:15];
    integer nk = 0;
    reg dsk_seen = 1'b0, hd_seen = 1'b0;
    reg tbad_q = 1'b0;
    always @(posedge dut.mclk) begin
        if (dut.tbad && !tbad_q)
            $display("  boot self-test mismatch: idx=%0d tst=%0d addr=%07h tval=%04X",
                     dut.boot_idx, dut.tst, dut.m_addr, dut.tval);
        tbad_q <= dut.tbad;
    end

    always @(posedge clk) begin
        if (dsk_ack) dsk_seen <= 1'b1;
        if (hd_ack)  hd_seen  <= 1'b1;
    end

    // Record the kind of every command the scheduler emits.
    always @(posedge dut.mclk)
        if (dut.m_cmd_en && nk < 16) begin
            kinds[nk] = dut.kind;
            nk = nk + 1;
        end

    task check;
        input        cond;
        input [255:0] what;
        begin
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s", what);
            end
        end
    endtask

    // One CPU cycle (the a2_bus contract: go is one clk pulse, busy until ack).
    task cpu_op;
        input        wr;
        input [25:0] a;
        input [7:0]  d;
        output [7:0] q;
        begin
            @(posedge clk);
            go <= 1'b1; we <= wr; addr <= a; wdata <= d;
            @(posedge clk);
            go <= 1'b0;
            wait (busy === 1'b1);
            wait (busy === 1'b0);
            q = rdata;
        end
    endtask

    task disk_op;
        input        wr;
        input [21:0] a;
        input [15:0] d;
        output [15:0] q;
        begin
            @(posedge clk);
            dsk_go <= 1'b1; dsk_we <= wr; dsk_addr <= a; dsk_wdata <= d;
            @(posedge clk);
            dsk_go <= 1'b0;
            wait (dsk_ack === 1'b1);
            @(posedge clk);
            q = dsk_rdata;
        end
    endtask

    task hd_op;
        input        wr;
        input [24:0] a;
        input [1:0]  be;
        input [15:0] d;
        output [15:0] q;
        begin
            @(posedge clk);
            hd_go <= 1'b1; hd_we <= wr; hd_addr <= a; hd_be <= be; hd_wdata <= d;
            @(posedge clk);
            hd_go <= 1'b0;
            wait (hd_ack === 1'b1);
            @(posedge clk);
            q = hd_rdata;
        end
    endtask

    reg [7:0] q8;
    reg [15:0] q16;
    integer ln, w;
    reg [31:0] want;

    // Framebuffer word w of line ln: a value no other word shares.
    function [15:0] fbw(input integer l, input integer x);
        fbw = (l * 16'd1000 + x) ^ 16'h5A00;
    endfunction

    // Fetch one framebuffer line into its half and wait for the 45 bursts.
    task fb_fetch;
        input [8:0] l;
        begin
            @(posedge clk);
            fb_fill_start <= 1'b1; fb_fill_line <= l;
            @(posedge clk);
            fb_fill_start <= 1'b0;
            wait (dut.fbf_pend === 1'b1);
            wait (dut.fbf_pend === 1'b0);
            wait (dut.op_busy === 1'b0);
            repeat (20) @(posedge clk);       // the last burst's four block RAM writes
        end
    endtask

    // Compare a half of the line buffer with line l.
    task fb_check;
        input [8:0] l;
        begin
            for (w = 0; w < 180; w = w + 1) begin
                fb_raddr <= {l[0], w[7:0]};
                @(posedge clk); @(posedge clk); #1;
                want = {fbw(l, 2 * w + 1), fbw(l, 2 * w)};
                if (fb_rdata !== want) begin
                    errors = errors + 1;
                    if (errors < 8)
                        $display("FAIL: fb line %0d word %0d = %08X, want %08X", l, w, fb_rdata, want);
                end
            end
        end
    endtask

    initial begin
        // ---- calibration and the boot self-test complete
        wait (ready === 1'b1);
        $display("  calibrated, ready=1 at %0t", $time);

        // ---- CPU byte write/read (Region 0, one byte in the low half)
        cpu_op(1'b1, 17'h00010, 8'hA5, q8);
        cpu_op(1'b0, 17'h00010, 8'h00, q8);
        check(q8 === 8'hA5, "CPU region-0 byte read did not return A5");

        // ---- CPU word offsets inside one BL8 burst
        cpu_op(1'b1, 17'h00015, 8'h5A, q8);
        cpu_op(1'b0, 17'h00015, 8'h00, q8);
        check(q8 === 8'h5A, "CPU word-5 byte read did not return 5A");

        // ---- disk Region 1, 16-bit word
        disk_op(1'b1, 22'h000010, 16'hC33C, q16);
        disk_op(1'b0, 22'h000010, 16'h0000, q16);
        check(q16 === 16'hC33C, "disk region-1 word read did not return C33C");

        // ---- HD Region 4, byte-enable high byte only
        hd_op(1'b1, 25'h0000020, 2'b10, 16'hAB00, q16);
        hd_op(1'b0, 25'h0000020, 2'b11, 16'h0000, q16);
        check(q16 === 16'hAB00, "HD region-4 high-byte write/read did not return AB00");

        // ---- block read: one BL8 burst, 8 consecutive disk words
        for (i = 0; i < 8; i = i + 1)
            disk_op(1'b1, 22'h000100 + i[21:0], 16'hB000 + i[15:0], q16);
        @(posedge clk);
        blk_go <= 1'b1; blk_addr <= 26'h0400100;
        @(posedge clk);
        blk_go <= 1'b0;
        wait (blk_ack === 1'b1);
        @(posedge clk);
        for (i = 0; i < 8; i = i + 1)
            if (blk_rdata[16*i +: 16] !== (16'hB000 + i[15:0])) begin
                errors = errors + 1;
                $display("FAIL: block read word %0d = %04X, want %04X", i,
                         blk_rdata[16*i +: 16], 16'hB000 + i[15:0]);
            end

        // ---- video fill: 40 bytes from word 0, low bytes only
        for (i = 0; i < 40; i = i + 1)
            cpu_op(1'b1, 17'h00000 + i[16:0], 8'h10 + i[7:0], q8);
        @(posedge clk);
        fill_start <= 1'b1;
        @(posedge clk);
        fill_start <= 1'b0;
        wait (dut.fill_pend === 1'b1);            // the request crossed to clk
        wait (dut.fill_pend === 1'b0);            // ... and the arbiter took it
        repeat (2000) @(posedge clk);             // five bursts + read latency
        check(fd_edges == 1, "fill_done did not pulse once for a 5-burst fill");
        for (i = 0; i < 40; i = i + 1) begin
            vcol = i[5:0];
            @(posedge clk);
            #1;
            if (vdata !== (8'h10 + i[7:0])) begin
                errors = errors + 1;
                $display("FAIL: fill byte %0d = %02X, want %02X", i, vdata, 8'h10 + i[7:0]);
            end
        end

        // ---- priority: fill > CPU write > CPU read > disk > HD
        // Start the fill a few clocks early so fill_pend is set before the clients
        // are queued; then assert CPU, disk and HD together.
        nk = 0;
        @(posedge clk);
        fill_start <= 1'b1; fill_addr <= 16'h00080;
        @(posedge clk);
        fill_start <= 1'b0;
        repeat (4) @(posedge clk);
        dsk_seen = 1'b0; hd_seen = 1'b0;
        go <= 1'b1; we <= 1'b1; addr <= 17'h00030; wdata <= 8'h77;
        dsk_go <= 1'b1; dsk_we <= 1'b1; dsk_addr <= 22'h000100; dsk_wdata <= 16'h1234;
        hd_go <= 1'b1; hd_we <= 1'b1; hd_addr <= 25'h0000300; hd_be <= 2'b11; hd_wdata <= 16'h5678;
        @(posedge clk);
        go <= 1'b0; dsk_go <= 1'b0; hd_go <= 1'b0;
        wait (busy === 1'b1);
        wait (busy === 1'b0);
        wait (dsk_seen === 1'b1);
        wait (hd_seen === 1'b1);
        repeat (2000) @(posedge clk);             // let the queued fill finish
        check(nk >= 8, "priority test did not see all commands");
        if (nk >= 8) begin
            for (i = 0; i < 5; i = i + 1)
                check(kinds[i] == 3'd1, "first commands were not the five fill bursts");
            check(kinds[5] == 3'd2, "CPU write did not follow the fill");
            check(kinds[6] == 3'd5, "disk did not follow the CPU write");
            check(kinds[7] == 3'd6, "HD did not follow the disk");
        end

        // the queued writes must have landed
        cpu_op(1'b0, 17'h00030, 8'h00, q8);
        check(q8 === 8'h77, "queued CPU write lost");
        disk_op(1'b0, 22'h000100, 16'h0000, q16);
        check(q16 === 16'h1234, "queued disk write lost");
        hd_op(1'b0, 25'h0000300, 2'b11, 16'h0000, q16);
        check(q16 === 16'h5678, "queued HD write lost");

        // ---- a stalled IP must time out, release the bus and flag the fault
        cpu_op(1'b1, 17'h00050, 8'hA6, q8);       // a byte outside every other pattern
        force dut.m_cmd_ready = 1'b0;
        @(posedge clk);
        go <= 1'b1; we <= 1'b1; addr <= 17'h00040; wdata <= 8'h5A;
        @(posedge clk);
        go <= 1'b0;
        wait (busy === 1'b1);
        repeat (20000) @(posedge clk);            // ~174 us >> the watchdog
        check(diag[20] === 1'b1, "DDR3 watchdog did not flag a stalled command");
        check(busy === 1'b0, "DDR3 watchdog did not release the CPU");
        release dut.m_cmd_ready;
        repeat (20) @(posedge clk);
        cpu_op(1'b0, 17'h00050, 8'h00, q8);
        check(q8 === 8'hA6, "DDR3 did not recover after the timeout");

        // ---- never issue a second command before the first acked
        check(dut.op_busy === 1'b0, "arbiter left busy at the end");

        // ---- splash framebuffer: HD-port writes with hd_fb land in Region 3,
        // not on the volume word with the same low address bits.
        // Volume word 6 and framebuffer word 6 (line 0) differ only in the region
        // bits; the model's 64K slots keep them apart (and the lines below clear
        // of both), so a write that ignored hd_fb would land on the volume word.
        hd_op(1'b1, 25'h0000006, 2'b11, 16'hABCD, q16);
        hd_fb = 1'b1;
        hd_op(1'b1, 25'h0000006, 2'b11, 16'h1111, q16);
        for (ln = 6; ln < 8; ln = ln + 1)
            for (w = 0; w < 360; w = w + 1)
                hd_op(1'b1, ln * 512 + w, 2'b11, fbw(ln, w), q16);
        hd_fb = 1'b0;
        hd_op(1'b0, 25'h0000006, 2'b11, 16'h0000, q16);
        if (q16 !== 16'hABCD) $display("  volume word reads %04X", q16);
        check(q16 == 16'hABCD, "a framebuffer write reached the HD volume");

        nk = 0; w = fd_edges;
        fb_fetch(9'd6);
        check(nk == 16, "a framebuffer line fetch did not issue its bursts");
        check(fd_edges == w, "a framebuffer line toggled fill_done");
        fb_check(9'd6);
        fb_fetch(9'd7);                       // the other half
        fb_check(9'd7);
        fb_check(9'd6);                       // ... left line 6 alone

        if (errors == 0) $display("tb_ddr3_port: PASS");
        else             $display("tb_ddr3_port: FAIL (%0d)", errors);
        $finish;
    end

    initial begin
        #2_000_000_000;                         // 2 ms: boot test + watchdog
        $display("FAIL: timeout waiting for ready (diag=%08X)", diag);
        $display("      e=%0d cmd_ready=%b cmd_en=%b wd=%0d op_busy=%b init=%b tst=%0d idx=%0d addr=%07h",
                 dut.e, dut.m_cmd_ready, dut.m_cmd_en, dut.wd, dut.op_busy,
                 dut.init_done, dut.tst, dut.boot_idx, dut.m_addr);
        $finish;
    end
endmodule

`default_nettype wire
