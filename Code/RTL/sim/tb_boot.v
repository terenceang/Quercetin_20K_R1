// tb_boot: the acceptance test for the bus.  a2_bus (the display windows in its
// block RAM) + a model of the fitted U11 (language card and the CPU-only main
// ranges) + a pin-level W65C02S model + a model of src/ddr3_port.v (aux RAM,
// +lat=N clk ticks per operation, default 35 = 306 ns) boot the
// real //e ROM, and the test checks:
//   - no two drivers on D at once (FPGA, CPU)
//   - PHI2 phases never shorter than the W65C02S minimum (62 ns)
//   - the ROM reaches the BASIC prompt: "Apple //e" on the top line and "]"
//     at the start of a line, read back from the main RAM's text page
//   - then a warm reset into a program at $0300 (through $3F2): it writes
//     256 bytes of aux RAM (RAMWRT) and 2 x 256 bytes of language-card bank 2
//     RAM ($C083 twice), reads them back (RAMRD, LC read), and leaves $01 at
//     $02F0 (or $FF, with the failing index at $02F1); the DDR3 model must
//     hold the same bytes at their {main, physical} addresses
// Runs at 7.16 MHz (+speed=2, the default) so the boot fits in ~0.15 s of
// machine time; +speed=0 runs it at 1.023 MHz.
//   cd Code/RTL && python sim/run_sim.py tb_boot        (+speed=2 +ms=200)
`timescale 1ps / 1ps

module tb_boot;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg  rst = 1'b1, cpu_run = 1'b0;
    reg  [1:0] speed;
    wire [15:0] a;
    wire [7:0]  d, d_out;
    wire        d_oe, rwb, phi2, resb;
    wire        m_go, m_we;
    wire        sram_ce, sram_oe, sram_we, sram_a12, sram_a16;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;

    reg         hold = 1'b0, sp_we = 1'b0;
    reg  [15:0] sp_a = 16'd0;
    reg  [7:0]  sp_d = 8'd0;
    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(hold), .splash_we(sp_we), .splash_addr(sp_a), .splash_data(sp_d),
        .clk(clk), .rst(rst), .cpu_run(cpu_run), .speed(speed),
        .a_in(a), .d_in(d), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
        .phi2(phi2), .resb(resb),
        // no SoftCard in this bench: the bus's Z80 side is idle
        .sc_hit(),
        .z80_master(1'b0), .z80_req(1'b0), .z80_addr(16'h0000),
        .z80_we(1'b0), .z80_wdata(8'h00), .z80_ack(), .z80_rdata(),
        // debugger idle: the debug master never asserts in this bench
        .dbg_master(1'b0), .dbg_req(1'b0), .dbg_addr(16'h0000),
        .dbg_we(1'b0), .dbg_wdata(8'h00), .dbg_aux(1'b0),
        .dbg_tramp_sel(1'b0), .dbg_tramp_byte(8'h00), .dbg_go(1'b0),
        .dbg_phi2(), .dbg_ack(), .dbg_rdata(),
        .dbg_cmp_stb(), .dbg_a(), .dbg_rwb(),
        .vclk(clk), .vaddr(16'h0400), .vdata(),
        .m_go(m_go), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .m_busy(m_busy), .m_rdata(m_rdata),
        .text_mode(), .mixed_mode(), .page2(), .hires_mode(), .col80(),
        .altchar(), .dhires(), .store80(), .spkr(),
        .hd_present(2'b00), .hd_size0(16'd0), .hd_size1(16'd0),
        .hd_go(), .hd_addr(), .hd_we(), .hd_be(), .hd_wdata(),
        .hd_rdata(16'd0), .hd_ack(1'b0),
        .hd_wb_go(), .hd_wb_drv(), .hd_wb_blk(),
        .hd_rb_go(), .hd_rb_ok(1'b0), .hd_sd_busy(1'b0), .hd_port_busy(1'b0),
        .dsk_go(), .dsk_addr(), .dsk_we(), .dsk_wdata(),
        .dsk_rdata(16'd0), .dsk_ack(1'b0),
        .dsk_fl_wr(), .dsk_fl_wr_drv(), .dsk_fl_wr_blk(),
        .dsk_up_go(1'b0), .dsk_up_drv(1'b0), .dsk_up_addr(20'd0),
        .dsk_up_data(8'd0), .dsk_up_last(1'b0), .dsk_up_ro(1'b0),
        .dsk_up_bad(1'b0), .dsk_up_busy(), .dsk_up_done(), .dsk_head(),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16)
    );
    assign d = d_oe ? d_out : 8'bz;

    // ---------------------------------------------------------- W65C02S
    // Arlet's core is built for synchronous RAM: AB, WE and DO are
    // combinational, and the data for the address taken at one clock must be
    // on DI by the next.  So at each PHI2 fall: take D (the cycle that just
    // ended) onto DI, let AB/WE/DO settle on it, capture them as the next bus
    // cycle, then clock the core.  The pins then follow the W65C02S datasheet
    // maxima at 3.3 V: address/RWB 40 ns after the fall (tADS), write data
    // 40 ns after the rise (tMDS), held 10 ns past the fall (tDHW).
    wire [15:0] ab;
    wire [7:0]  dout;
    wire        we;
    reg  [7:0]  di_q = 8'h00, do_q = 8'h00;
    reg  [15:0] ab_q = 16'h0000;
    reg         we_q = 1'b0, core_clk = 1'b0;
    cpu_65c02 cpu (
        .clk(core_clk), .reset(~resb), .AB(ab), .DI(di_q), .DO(dout), .WE(we),
        .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1), .SYNC(),
        .debug_a(), .debug_x(), .debug_y(), .debug_s(), .debug_p(), .debug_pc(), .debug_ir()
    );
    // A real 65C02 powers up with random registers; X would poison the sim
    initial begin cpu.AXYS[0] = 8'h00; cpu.AXYS[1] = 8'hFF; cpu.AXYS[2] = 8'h00; cpu.AXYS[3] = 8'h00; end  // [1] is S
    reg [15:0] a_pin = 16'h0000;
    reg        rw_pin = 1'b1;
    reg        cpu_drv = 1'b0;
    always @(negedge phi2) begin
        di_q = d;
        #1 begin ab_q = ab; we_q = we && resb; do_q = dout; end
        #1 core_clk = 1'b1;
        #1 core_clk = 1'b0;
    end
    always @(negedge phi2) begin
        #10000 cpu_drv <= 1'b0;
        #30000 begin a_pin <= ab_q; rw_pin <= ~we_q; end
    end
    always @(posedge phi2) #40000 cpu_drv <= !rw_pin;
    assign a   = a_pin;
    assign rwb = rw_pin;
    assign d   = cpu_drv ? do_q : 8'bz;

    // ------------------------------------------------------ U11 (language card)
    // The part sees the CPU address (A0-A15 from the bus) and the FPGA's A12/A16.
    reg [7:0] smem [0:131071];
    wire [16:0] sphys = {sram_a16, a[15:13], sram_a12, a[11:0]};
    wire sram_rd = !sram_ce && !sram_oe;
    assign d = sram_rd ? smem[sphys] : 8'bz;
    always @(posedge sram_we) if (!sram_ce) smem[sphys] <= d;

    integer errors = 0;

    // ------------------------------------------------------ DDR3 port
    reg [7:0] xm [0:131071];
    integer i, lat, m_cnt = 0, m_rd = 0, m_wr = 0;
    initial begin
        for (i = 0; i < 131072; i = i + 1) begin xm[i] = 8'h00; smem[i] = 8'h00; end
        if (!$value$plusargs("lat=%d", lat)) lat = 35;
    end
    always @(posedge clk)
        if (m_go) begin
            if (m_busy) begin $display("FAIL: DDR3 go while busy at %t", $time); errors = errors + 1; end
            m_busy <= 1'b1;
            m_cnt  <= (m_rd % 16 == 15) ? 300 : lat;   // now and then late enough to hold PHI2
        end else if (m_busy) begin
            if (m_cnt == 0) begin
                m_busy <= 1'b0;
                if (m_we) begin xm[m_addr] <= m_wdata; m_wr = m_wr + 1; end
                else      begin m_rdata <= xm[m_addr]; m_rd = m_rd + 1; end
            end else
                m_cnt <= m_cnt - 1;
        end

    // The disk's bit cells count CPU cycles: one step a cycle, however long DDR3 holds it.
    reg step_seen = 1'b0;
    reg step_held = 1'b0;
    always @(posedge clk) begin
        if (!phi2) step_seen <= 1'b0;
        else if (dut.u_slots.u_disk2.step) begin
            if (step_seen && !step_held) begin
                $display("FAIL: disk stepped twice in one CPU cycle at %t", $time);
                errors = errors + 1;
                step_held <= 1'b1;
            end
            step_seen <= 1'b1;
        end
    end

    // ----------------------------------------------------------- checks
    always @(*) if ((d_oe + cpu_drv) > 1 && !rst) begin
        if (errors < 10) $display("FAIL: bus contention at %t: fpga=%b cpu=%b a=%h",
                                  $time, d_oe, cpu_drv, a);
        errors = errors + 1;
    end
    realtime t_edge = 0;
    always @(phi2) begin
        if (resb && t_edge > 0 && ($realtime - t_edge) < 62000) begin
            $display("FAIL: PHI2 %s phase %0.1f ns", phi2 ? "low" : "high", ($realtime - t_edge) / 1000.0);
            errors = errors + 1;
        end
        t_edge = $realtime;
    end

    // Text page 1 (main RAM), as the //e lays it out
    function [15:0] row_addr(input integer r);
        row_addr = 16'h0400 + (r % 8) * 128 + (r / 8) * 40;
    endfunction

    // Phase S2: only the two main display windows are in a2_bus's block RAM, at
    // a compacted index; the CPU-only ranges are in U11 (smem, main at 0x10000+).
    // Keep both in step with src/a2_bus.v.
    function win;
        input [15:0] a;
        win = (a[15:10] == 6'b000001) || (a[15:10] == 6'b000010) ||
              (a[15:13] == 3'b001)    || (a[15:13] == 3'b010);
    endfunction
    function [14:0] mem_idx;
        input [15:0] a;
        mem_idx = (a[15:13] == 3'b001 || a[15:13] == 3'b010)
                ? 15'd2048 + {1'b0, a[13:0] - 14'h2000}
                : {4'b0, a[10:0] - 11'h400};
    endfunction
    function [7:0] peek;
        input [15:0] ad;
        peek = win(ad) ? dut.mem[mem_idx(ad)] : smem[17'h10000 | ad];
    endfunction
    task poke;
        input [15:0] ad;
        input [7:0]  v;
        begin
            if (win(ad)) dut.mem[mem_idx(ad)] = v;
            else         smem[17'h10000 | ad] = v;
        end
    endtask
    reg [8*40-1:0] line;
    integer r, c, prompt;
    reg [7:0] ch;
    task show_screen;
        begin
            prompt = 0;
            for (r = 0; r < 24; r = r + 1) begin
                for (c = 0; c < 40; c = c + 1) begin
                    ch = peek(row_addr(r) + c) & 8'h7F;
                    if (ch < 8'h20) ch = ch + 8'h40;    // inverse/flash glyphs
                    line[8*(39-c) +: 8] = ch;
                end
                $display("|%s|", line);
                if (line[8*39 +: 8] == "]") prompt = 1;
            end
        end
    endtask

    // +trace=N prints the first N bus cycles after RESB rises
    integer trace = 0, ncyc = 0;
    initial if (!$value$plusargs("trace=%d", trace)) trace = 0;
    always @(negedge phi2) if (resb && ncyc < trace) begin
        ncyc = ncyc + 1;
        $display("cyc %0d a=%h %s d=%h pc=%h", ncyc, a, rwb ? "R" : "W", d, cpu.debug_pc);
    end

    reg [8*96-1:0] mtest = 768'h8D05C0A2008A495A9D0008E8D0F78D04C08D03C0A2008A495ADD0008D037E8D0F58D02C0AD83C0AD83C0A2008A49A59D00D09D00E0E8D0F4A2008A49A5DD00D0D013DD00E0D00EE8D0F0AD82C0A9018DF0024C52038EF102A9FF8DF0024C5203;
    integer ms, elapsed_ms = 0;
    reg [8*9-1:0] top;
    reg booted = 1'b0;
    integer ci, ri;
    initial begin
        if (!$value$plusargs("speed=%d", speed)) speed = 2'd2;
        if (!$value$plusargs("ms=%d", ms)) ms = (speed == 0) ? 1500 : 300;
        #200000 rst = 1'b0;
        // Boot splash: a write lands while RESB is low.  The address comes a
        // frame before its data (a2_bus registers the window check), and the
        // write is registered once more before it reaches the block RAM.
        @(posedge clk); sp_a = 16'h0400;
        repeat (2) @(posedge clk);
        sp_d = 8'hC1; sp_we = 1'b1;
        @(posedge clk); sp_we = 1'b0;
        repeat (3) @(posedge clk);
        if (peek(16'h0400) !== 8'hC1) begin
            $display("FAIL: splash write while RESB low"); errors = errors + 1;
        end
        #1000000 cpu_run = 1'b1;
        while (elapsed_ms < ms && !booted) begin
            #10000000000; // 10 ms
            elapsed_ms = elapsed_ms + 10;
            for (ci = 0; ci < 9; ci = ci + 1) top[8*(8-ci) +: 8] = peek(row_addr(0) + 15 + ci) & 8'h7F;
            if (top == "Apple //e") begin
                for (ri = 0; ri < 24; ri = ri + 1) begin
                    if ((peek(row_addr(ri)) & 8'h7F) == "]") booted = 1'b1;
                end
            end
        end
        show_screen;
        for (c = 0; c < 9; c = c + 1) top[8*(8-c) +: 8] = peek(row_addr(0) + 15 + c) & 8'h7F;
        if (top != "Apple //e") begin $display("FAIL: top line is \"%s\", not \"Apple //e\"", top); errors = errors + 1; end
        if (!prompt) begin $display("FAIL: no ] prompt"); errors = errors + 1; end
        if (booted) begin
            for (ci = 0; ci < 96; ci = ci + 1) begin   // aux too: under RAMRD the code is fetched from aux
                poke(16'h0300 + ci, mtest[8*(95-ci) +: 8]);
                smem[17'h00300 + ci]   = mtest[8*(95-ci) +: 8];
            end
            poke(16'h03F2, 8'h00); poke(16'h03F3, 8'h03); poke(16'h03F4, 8'h03 ^ 8'hA5);
            poke(16'h02F0, 8'h00);
            cpu_run = 1'b0;
            #20000000 cpu_run = 1'b1;           // 20 us
            for (ci = 0; ci < 500 && peek(16'h02F0) == 8'h00; ci = ci + 1) #1000000000;   // up to 500 ms (the reset beeps first)
            if (peek(16'h02F0) != 8'h01) begin
                $display("FAIL: aux/LC memory test result %h (index %h)", peek(16'h02F0), peek(16'h02F1));
                errors = errors + 1;
            end
            for (ci = 0; ci < 256; ci = ci + 1)
                if (xm[17'h00800 + ci] != (ci ^ 8'h5A) || smem[17'h1D000 + ci] != (ci ^ 8'hA5) ||
                    smem[17'h1E000 + ci] != (ci ^ 8'hA5)) begin
                    if (errors < 10) $display("FAIL: aux (DDR3) / LC (U11) byte %0d not at its address", ci);
                    errors = errors + 1;
                end
        end
        $display("DDR3 port: %0d reads, %0d writes (aux RAM / language card)", m_rd, m_wr);
        // Boot splash: ignored once the CPU runs, and hold_cpu stops it
        @(posedge phi2);
        sp_a = 16'h0BFF;
        repeat (2) @(posedge clk);
        sp_d = 8'h5A; sp_we = 1'b1;
        @(posedge clk); sp_we = 1'b0;
        repeat (3) @(posedge clk);
        if (peek(16'h0BFF) === 8'h5A) begin
            $display("FAIL: splash write with the CPU running"); errors = errors + 1;
        end
        hold = 1'b1;
        // RESB edges are gated onto the middle of PHI2 low: allow one cycle.
        @(negedge phi2); @(negedge phi2);
        repeat (8) @(posedge clk);
        if (resb !== 1'b0) begin
            $display("FAIL: hold_cpu did not pull RESB low"); errors = errors + 1;
        end
        if (errors == 0) $display("PASS: booted to the BASIC prompt at speed %0d", speed);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
