`timescale 1ps / 1ps
`default_nettype none

// tb_prodos_hd: slot 7 ProDOS hard disk testbench with real Apple //e ROM and 65C02.
// Adapted for Quercetin 20K (a2_bus + cpu_65c02 + behavioral DDR3 & SD card).

module tb_prodos_hd;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    /* The DDR3 HD port is shared with the SD streamer, and prodos_hd holds a
     * request it could not issue (go_pend).  Tie it off and that path never runs;
     * toggle it and every access that lands in the busy half has to survive it. */
    reg  [7:0] pb_cnt = 8'd0;
    wire       port_busy = pb_cnt[6];        // 64 of every 128 clk
    always @(posedge clk) pb_cnt <= pb_cnt + 8'd1;


    reg  rst = 1'b1, cpu_run = 1'b0;
    reg  [1:0] speed = 2'd2;                // 1.023 MHz standard Apple //e speed
    wire [15:0] a;
    wire [7:0]  d, d_out;
    wire        d_oe, rwb, phi2, resb;
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;

    localparam integer LAT = 60;             // ~0.5 us DDR3 latency

    wire        hd_go, hd_we, wb_go, wb_drv, rb_go;
    wire [1:0]  hd_be;
    wire [24:0] hd_addr;
    wire [15:0] hd_wdata, wb_blk;
    reg  [15:0] hd_rdata = 16'h0000;
    reg         hd_ack = 1'b0;
    reg         sd_busy = 1'b0;

    // U11: the CPU-only main ranges and the language card (phase S2)
    wire        sram_ce, sram_oe, sram_we, sram_a12, sram_a16;

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'd0),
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
        .hd_present(2'b01), .hd_ro(2'b00), .hd_size0(16'hFFFF), .hd_size1(16'h0000),
        .hd_go(hd_go), .hd_addr(hd_addr), .hd_we(hd_we), .hd_be(hd_be),
        .hd_wdata(hd_wdata), .hd_rdata(hd_rdata), .hd_ack(hd_ack),
        .hd_wb_go(wb_go), .hd_wb_drv(wb_drv), .hd_wb_blk(wb_blk),
        .hd_rb_go(rb_go), .hd_rb_ok(1'b1), .hd_sd_busy(sd_busy), .hd_port_busy(port_busy),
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

    sram_model u_sram (
        .a(a), .d(d), .ce_n(sram_ce), .oe_n(sram_oe), .we_n(sram_we),
        .a12(sram_a12), .a16(sram_a16)
    );

    // ---------------------------------------------------------- W65C02S
    wire [15:0] ab;
    wire [7:0]  dout;
    wire        we;
    reg  [7:0]  di_q = 8'h00, do_q = 8'h00;
    reg  [15:0] ab_q = 16'h0000;
    reg         we_q = 1'b0, core_clk = 1'b0;
    wire [15:0] pc;
    cpu_65c02 cpu (
        .clk(core_clk), .reset(~resb), .AB(ab), .DI(di_q), .DO(dout), .WE(we),
        .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1), .SYNC(),
        .debug_a(), .debug_x(), .debug_y(), .debug_s(), .debug_p(), .debug_pc(pc), .debug_ir()
    );
    initial begin cpu.AXYS[0] = 8'h00; cpu.AXYS[1] = 8'hFF; cpu.AXYS[2] = 8'h00; cpu.AXYS[3] = 8'h00; end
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

    // ------------------------------------------------------ Aux/LC DDR3 port
    reg [7:0] xm [0:131071];
    integer mi, lat = 35, m_cnt = 0;
    initial for (mi = 0; mi < 131072; mi = mi + 1) xm[mi] = 8'h00;
    always @(posedge clk)
        if (m_go) begin
            m_busy <= 1'b1;
            m_cnt  <= lat;
        end else if (m_busy) begin
            if (m_cnt == 0) begin
                m_busy <= 1'b0;
                if (m_we) xm[m_addr] <= m_wdata;
                else      m_rdata    <= xm[m_addr];
            end else
                m_cnt <= m_cnt - 1;
        end

    // ------------------------------------------------- Hard Disk Image & Tests
    reg [7:0] img [0:8191];
    integer i, fails = 0, reqs = 0, held = 0;
    initial begin
        for (i = 0; i < 8192; i = i + 1) img[i] = 8'h00;
        for (i = 100; i < 512; i = i + 1) img[i] = i * 7 + 3;
        for (i = 5 * 512; i < 6 * 512; i = i + 1) img[i] = 8'h5A;
        img[0] = 8'h01;
        img[1] = 8'hA9; img[2] = 8'h02;                       //       LDA #$02
        img[3] = 8'h85; img[4] = 8'h42;                       //       STA $42
        img[5] = 8'hA9; img[6] = 8'h00;                       //       LDA #$00
        img[7] = 8'h85; img[8] = 8'h44;                       //       STA $44
        img[9] = 8'h85; img[10] = 8'h47;                      //       STA $47
        img[11] = 8'hA9; img[12] = 8'h08;                     //       LDA #$08
        img[13] = 8'h85; img[14] = 8'h45;                     //       STA $45
        img[15] = 8'hA9; img[16] = 8'h05;                     //       LDA #$05
        img[17] = 8'h85; img[18] = 8'h46;                     //       STA $46
        img[19] = 8'h20; img[20] = 8'h0A; img[21] = 8'hC7;    //       JSR $C70A
        img[22] = 8'hB0; img[23] = 8'h44;                     //       BCS FAIL
        img[24] = 8'hA9; img[25] = 8'h01;                     //       LDA #$01
        img[26] = 8'h85; img[27] = 8'h42;                     //       STA $42
        img[28] = 8'hA9; img[29] = 8'h10;                     //       LDA #$10
        img[30] = 8'h85; img[31] = 8'h45;                     //       STA $45
        img[32] = 8'h20; img[33] = 8'h0A; img[34] = 8'hC7;    //       JSR $C70A
        img[35] = 8'hB0; img[36] = 8'h37;                     //       BCS FAIL
        img[37] = 8'hA0; img[38] = 8'h00;                     //       LDY #$00
        img[39] = 8'hB9; img[40] = 8'h00; img[41] = 8'h08;    // CMP:  LDA $0800,Y
        img[42] = 8'hD9; img[43] = 8'h00; img[44] = 8'h10;    //       CMP $1000,Y
        img[45] = 8'hD0; img[46] = 8'h2D;                     //       BNE FAIL
        img[47] = 8'hB9; img[48] = 8'h00; img[49] = 8'h09;    //       LDA $0900,Y
        img[50] = 8'hD9; img[51] = 8'h00; img[52] = 8'h11;    //       CMP $1100,Y
        img[53] = 8'hD0; img[54] = 8'h25;                     //       BNE FAIL
        img[55] = 8'hC8;                                      //       INY
        img[56] = 8'hD0; img[57] = 8'hED;                     //       BNE CMP
        img[58] = 8'hA9; img[59] = 8'h00;                     //       LDA #$00
        img[60] = 8'h85; img[61] = 8'h42;                     //       STA $42
        img[62] = 8'h20; img[63] = 8'h0A; img[64] = 8'hC7;    //       JSR $C70A
        img[65] = 8'hB0; img[66] = 8'h19;                     //       BCS FAIL
        img[67] = 8'hE0; img[68] = 8'hFF;                     //       CPX #$FF
        img[69] = 8'hD0; img[70] = 8'h15;                     //       BNE FAIL
        img[71] = 8'hC0; img[72] = 8'hFF;                     //       CPY #$FF
        img[73] = 8'hD0; img[74] = 8'h11;                     //       BNE FAIL
        img[75] = 8'hA9; img[76] = 8'hF0;                     //       LDA #$F0
        img[77] = 8'h85; img[78] = 8'h43;                     //       STA $43
        img[79] = 8'h20; img[80] = 8'h0A; img[81] = 8'hC7;    //       JSR $C70A
        img[82] = 8'h90; img[83] = 8'h08;                     //       BCC FAIL
        img[84] = 8'hC9; img[85] = 8'h28;                     //       CMP #$28
        img[86] = 8'hD0; img[87] = 8'h04;                     //       BNE FAIL
        img[88] = 8'h4C; img[89] = 8'h00; img[90] = 8'h09;    //       JMP SP ($0900)
        img[91] = 8'hEA;                                      //       NOP
        // SP ($0900): SmartPort call through slot bus $C800 claim
        img[256] = 8'h20; img[257] = 8'h0D; img[258] = 8'hC7; // SP:   JSR $C70D
        img[259] = 8'h00; img[260] = 8'h30; img[261] = 8'h09; //       STATUS, list $0930
        img[262] = 8'hB0; img[263] = 8'h1E;                   //       BCS SPFAIL
        img[264] = 8'hAD; img[265] = 8'h80; img[266] = 8'h02; //       LDA $0280
        img[267] = 8'hC9; img[268] = 8'h02;                   //       CMP #$02     two units
        img[269] = 8'hD0; img[270] = 8'h17;                   //       BNE SPFAIL
        img[271] = 8'h20; img[272] = 8'h0D; img[273] = 8'hC7; //       JSR $C70D
        img[274] = 8'h00; img[275] = 8'h38; img[276] = 8'h09; //       STATUS, list $0938
        img[277] = 8'hB0; img[278] = 8'h0F;                   //       BCS SPFAIL
        img[279] = 8'hAD; img[280] = 8'h85; img[281] = 8'h02; //       LDA $0285
        img[282] = 8'hC9; img[283] = 8'h54;                   //       CMP #'T'     the DIB's name
        img[284] = 8'hD0; img[285] = 8'h08;                   //       BNE SPFAIL
        img[286] = 8'hA9; img[287] = 8'hAA;                   //       LDA #$AA
        img[288] = 8'h8D; img[289] = 8'h00; img[290] = 8'h03; //       STA $0300
        img[291] = 8'h4C; img[292] = 8'h23; img[293] = 8'h09; //       JMP *
        img[294] = 8'hA9; img[295] = 8'hEE;                   // SPFAIL: LDA #$EE
        img[296] = 8'h8D; img[297] = 8'h00; img[298] = 8'h03; //       STA $0300
        img[299] = 8'h4C; img[300] = 8'h2B; img[301] = 8'h09; //       JMP *
        img[304] = 8'h03; img[305] = 8'h00; img[306] = 8'h80; img[307] = 8'h02; img[308] = 8'h00;  // unit 0, code 0
        img[312] = 8'h03; img[313] = 8'h01; img[314] = 8'h80; img[315] = 8'h02; img[316] = 8'h03;  // unit 1, the DIB
        img[92] = 8'hA9; img[93] = 8'hEE;                     // FAIL: LDA #$EE
        img[94] = 8'h8D; img[95] = 8'h00; img[96] = 8'h03;    // DONE: STA $0300
        img[97] = 8'h4C; img[98] = 8'h61; img[99] = 8'h08;    // HANG: JMP HANG
    end

    // HD DDR3 behavioral interface
    reg        pend = 1'b0;
    reg [7:0]  t = 8'd0;
    reg [24:0] a_q;
    reg        we_q_hd;
    reg [15:0] d_q_hd;
    reg [1:0]  be_q_hd;
    always @(posedge clk) begin
        hd_ack <= 1'b0;
        if (port_busy && dut.u_slots.u_prodos_hd.go_pend) held = held + 1;
        if (hd_go) begin
            reqs = reqs + 1;
            if (pend) begin $display("FAIL: request at %0t while one is out", $time); fails = fails + 1; end
            if (hd_addr[24:12] != 13'd0) begin $display("FAIL: drive %0d block %0d outside bench image", hd_addr[24], hd_addr[23:8]); fails = fails + 1; end
            pend <= 1'b1; t <= 8'd0; a_q <= hd_addr; we_q_hd <= hd_we; d_q_hd <= hd_wdata; be_q_hd <= hd_be;
        end else if (pend) begin
            t <= t + 8'd1;
            if (t == LAT) begin
                pend <= 1'b0; hd_ack <= 1'b1;
                if (we_q_hd) begin
                    if (be_q_hd[0]) img[{a_q[11:0], 1'b0}] <= d_q_hd[7:0];
                    if (be_q_hd[1]) img[{a_q[11:0], 1'b1}] <= d_q_hd[15:8];
                end else
                    hd_rdata <= {img[{a_q[11:0], 1'b1}], img[{a_q[11:0], 1'b0}]};
            end
        end
    end

    // TF / SD card behavioral model
    integer wbs = 0, wb_bad = 0, bt = 0, rbs = 0, rb_bad = 0;
    always @(posedge clk) begin
        if (rb_go) begin
            rbs = rbs + 1;
            if (wb_drv !== 1'b0 || (wb_blk !== 16'd0 && wb_blk !== 16'd5)) rb_bad = rb_bad + 1;
            if (sd_busy || hd_go) rb_bad = rb_bad + 1;
            sd_busy <= 1'b1; bt = 2000;
        end else if (hd_go && sd_busy) begin
            $display("FAIL: DDR3 request at %0t while TF card is busy", $time); fails = fails + 1;
        end
        if (wb_go) begin
            wbs = wbs + 1;
            if (wb_drv !== 1'b0 || wb_blk !== 16'd5) wb_bad = wb_bad + 1;
            if (sd_busy) wb_bad = wb_bad + 1;
            sd_busy <= 1'b1; bt = 0;
        end else if (sd_busy) begin
            bt = bt + 1;
            if (bt == 3000) sd_busy <= 1'b0;
        end
    end

    reg seen_c700 = 1'b0;
    always @(posedge clk) if (pc == 16'hC701) seen_c700 <= 1'b1;

    integer ms_cnt = 0;
    initial begin
        #200000; @(posedge clk); rst = 1'b0;
        #1000000; @(posedge clk); cpu_run = 1'b1;

        while (u_sram.mem[17'h10300] !== 8'hAA && u_sram.mem[17'h10300] !== 8'hEE && $time < 400_000_000_000) begin
            #1_000_000_000; // 1 ms
            ms_cnt = ms_cnt + 1;
            if (ms_cnt % 5 == 0)
                $display("time: %0d ms, PC: %04x, $0300: %02x, seen_c700: %b, reqs: %0d",
                         ms_cnt, pc, u_sram.mem[17'h10300], seen_c700, reqs);
        end

        if (!seen_c700) begin $display("FAIL: Autostart never ran $C700"); fails = fails + 1; end
        if (u_sram.mem[17'h10300] !== 8'hAA) begin
            $display("FAIL: test program result $%02x (EE = driver call failed), PC=%04x", u_sram.mem[17'h10300], pc);
            fails = fails + 1;
        end
        for (i = 0; i < 512; i = i + 1)
            if (img[5 * 512 + i] !== img[i]) begin
                if (fails < 10) $display("FAIL: block 5 byte %0d = %02x, block 0 has %02x", i, img[5 * 512 + i], img[i]);
                fails = fails + 1;
            end

        if (dut.u_slots.u_prodos_hd.rd_max !== 16'd3 || dut.u_slots.u_prodos_hd.wr_max < 16'd11 || dut.u_slots.u_prodos_hd.wr_max > 16'd12) begin
            $display("FAIL: profile read max %0d (want 3), write max %0d (want 11-12)",
                     dut.u_slots.u_prodos_hd.rd_max, dut.u_slots.u_prodos_hd.wr_max); fails = fails + 1;
        end
        if (rbs != 2 || rb_bad != 0) begin
            $display("FAIL: %0d block reads (%0d wrong), want blocks 0 and 5", rbs, rb_bad); fails = fails + 1;
        end
        if (wbs != 1 || wb_bad != 0) begin
            $display("FAIL: %0d write-backs (%0d wrong), want one of drive 1 block 5", wbs, wb_bad); fails = fails + 1;
        end
        if (held == 0) begin
            $display("FAIL: no request was ever held while port_busy -- go_pend never ran");
            fails = fails + 1;
        end
        $display("%0d DDR3 requests, %0d cycles held for port_busy", reqs, held);
        if (fails == 0) $display("tb_prodos_hd: PASS");
        else            $display("tb_prodos_hd: FAIL (%0d)", fails);
        $finish;
    end
endmodule
