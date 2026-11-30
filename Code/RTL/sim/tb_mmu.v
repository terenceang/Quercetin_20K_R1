// tb_mmu: the //e MMU decode, as data reaching the right store.
//
// The 2026-11-08 review found that 80STORE+PAGE2 only forced aux when PAGE2=1,
// so PAGE2=0 fell through to RAMRD/RAMWRT and could pick aux on a text/hires
// page-1 cycle.  These cases pin the correct mux in both directions, plus the
// language-card truth table, the write-only $C00x switches and $C07F (DHIRES).
//
// The bench acts as the W65C02S: it drives A/RWB through both phases, drives D
// on writes and samples it on reads.  U11 and the DDR3 port are small models, so
// a byte's destination is observable (smem / xm), not just its read-back.
`default_nettype none
`timescale 1ns/1ps

module tb_mmu;
    reg clk = 1'b0;
    always #4.365 clk = ~clk;               // 114.545 MHz

    reg rst = 1'b1;
    reg [1:0] speed = 2'd0;

    // ---- the bus, driven by the bench as if it were the CPU ----
    reg  [15:0] a_pin = 16'h0000;
    reg         rw_pin = 1'b1;
    reg  [7:0]  do_q = 8'h00;
    reg         cpu_drv = 1'b0;
    wire [7:0]  d;
    wire [15:0] a = a_pin;
    wire        rwb = rw_pin;
    assign d = cpu_drv ? do_q : 8'bz;

    wire phi2, resb, d_oe;
    wire [7:0] d_out;
    wire [7:0] d_bus = d;
    wire sram_ce, sram_oe, sram_we, sram_a12, sram_a16;

    // U11, 128K x 8: {bank A16, A[15:13], A12, A[11:0]}
    reg [7:0] smem [0:131071];
    wire [16:0] sphys = {sram_a16, a[15:13], sram_a12, a[11:0]};
    wire sram_rd = !sram_ce && !sram_oe;
    assign d = sram_rd ? smem[sphys] : 8'bz;
    always @(posedge sram_we) if (!sram_ce) smem[sphys] <= d;
    assign d = d_oe ? d_out : 8'bz;          // the FPGA's side of the bus

    // DDR3 port model: one byte per 16-bit word, a few clocks of latency.
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;
    reg  [3:0]  m_cnt = 4'd0;
    reg [7:0]  xm [0:131071];
    integer ddr_wr = 0, ddr_rd = 0;
    always @(posedge clk)
        if (m_go) begin
            if (m_busy) $display("FAIL: DDR3 go while busy at %t", $time);
            m_busy <= 1'b1;
            m_cnt  <= 4'd4;
        end else if (m_busy) begin
            if (m_cnt == 4'd0) begin
                m_busy <= 1'b0;
                if (m_we) begin xm[m_addr] <= m_wdata; ddr_wr = ddr_wr + 1; end
                else      begin m_rdata <= xm[m_addr]; ddr_rd = ddr_rd + 1; end
            end else
                m_cnt <= m_cnt - 4'd1;
        end

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'd0),
        .clk(clk), .rst(rst), .cpu_run(1'b1), .speed(speed),
        .a_in(a_pin), .d_in(d_bus), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
        .phi2(phi2), .resb(resb),
        .sc_hit(),
        .z80_master(1'b0), .z80_req(1'b0), .z80_addr(16'h0000),
        .z80_we(1'b0), .z80_wdata(8'h00), .z80_ack(), .z80_rdata(),
        .dbg_master(1'b0), .dbg_req(1'b0), .dbg_addr(16'h0000),
        .dbg_we(1'b0), .dbg_wdata(8'h00), .dbg_aux(1'b0),
        .dbg_tramp_sel(1'b0), .dbg_tramp_byte(8'h00), .dbg_go(1'b0),
        .dbg_phi2(), .dbg_ack(), .dbg_rdata(),
        .dbg_cmp_stb(), .dbg_a(), .dbg_rwb(),
        .dbg_last_stb(), .dbg_held(),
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

    integer errors = 0;
    integer i;

    task bus;
        input        wr;
        input [15:0] addr;
        input [7:0]  wdat;
        output [7:0] rdat;
        begin
            a_pin  <= addr;
            rw_pin <= !wr;
            @(posedge phi2);
            if (wr) begin
                do_q <= wdat; cpu_drv <= 1'b1;
                @(negedge phi2);
                cpu_drv <= 1'b0;
                rdat = 8'h00;
            end else begin
                @(negedge phi2);
                #1;
                rdat = d;
            end
        end
    endtask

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

    reg [7:0] v;

    initial begin
        for (i = 0; i < 131072; i = i + 1) begin smem[i] = 8'h00; xm[i] = 8'h00; end
        repeat (20) @(posedge clk);
        rst = 1'b0;
        wait (resb === 1'b1);
        repeat (10) @(posedge clk);
        @(negedge phi2);

        // ---- reset state: bank 2, ROM read, write protected
        check(dut.lc_bank2 === 1'b1, "reset: LC bank 2 not selected");
        check(dut.lc_read_ram === 1'b0, "reset: LC RAM read selected");
        check(dut.lc_write_ram === 1'b0, "reset: LC RAM write enabled");
        check(dut.ramrd === 1'b0 && dut.ramwrt === 1'b0 && dut.altzp === 1'b0,
              "reset: aux switches not cleared");

        // ---- $C00x are write-only: a read must not set the switch
        bus(1'b1, 16'hC002, 8'h00, v);            // RAMRD off
        bus(1'b0, 16'hC003, 8'h00, v);            // read the "on" switch
        check(dut.ramrd === 1'b0, "$C003 read changed RAMRD (should be write-only)");

        // ---- $C07E (IOUDIS, resets ON) gates $C05E/$C05F; $C07F returns DHIRES in bit 7
        bus(1'b0, 16'hC07E, 8'h00, v);
        check(v[7] === 1'b1, "reset: $C07E IOUDIS should default to ON (bit 7 = 1)");
        bus(1'b1, 16'hC05E, 8'h00, v);            // DHIRES on (IOUDIS=1)
        bus(1'b0, 16'hC07F, 8'h00, v);
        check(v[7] === 1'b1, "$C07F with DHIRES on is not bit7=1");
        bus(1'b1, 16'hC07F, 8'h00, v);            // IOUDIS off
        bus(1'b0, 16'hC07E, 8'h00, v);
        check(v[7] === 1'b0, "$C07E after $C07F write (IOUDISOFF) should be bit7=0");
        bus(1'b1, 16'hC05F, 8'h00, v);            // gated: must NOT clear DHIRES while IOUDIS=0
        bus(1'b0, 16'hC07F, 8'h00, v);
        check(v[7] === 1'b1, "$C05F cleared DHIRES while IOUDIS=0");
        bus(1'b1, 16'hC07E, 8'h00, v);            // IOUDIS on
        bus(1'b1, 16'hC05F, 8'h00, v);            // DHIRES off (IOUDIS=1)
        bus(1'b0, 16'hC07F, 8'h00, v);
        check(v[7] === 1'b0, "$C07F with DHIRES off is not bit7=0");

        // ---- language-card truth table (read RAM on 00/11, ROM on 01/10)
        bus(1'b0, 16'hC080, 8'h00, v);
        check(dut.lc_read_ram === 1'b1 && dut.lc_write_ram === 1'b0,
              "$C080 should read RAM and write-protect");
        bus(1'b0, 16'hC081, 8'h00, v);
        check(dut.lc_read_ram === 1'b0, "$C081 should read ROM");
        bus(1'b0, 16'hC082, 8'h00, v);
        check(dut.lc_read_ram === 1'b0, "$C082 should read ROM");
        bus(1'b0, 16'hC083, 8'h00, v);
        bus(1'b0, 16'hC083, 8'h00, v);
        check(dut.lc_read_ram === 1'b1 && dut.lc_write_ram === 1'b1,
              "$C083 twice should read RAM and enable writes");
        bus(1'b0, 16'hC080, 8'h00, v);
        check(dut.lc_write_ram === 1'b0, "an even LC switch should write-protect");

        // ---- main window seed
        bus(1'b1, 16'hC002, 8'h00, v);            // RAMRD off
        bus(1'b1, 16'hC004, 8'h00, v);            // RAMWRT off
        bus(1'b1, 16'hC000, 8'h00, v);            // 80STORE off
        bus(1'b1, 16'hC054, 8'h00, v);            // PAGE2 off
        bus(1'b1, 16'h0400, 8'h11, v);
        bus(1'b0, 16'h0400, 8'h00, v);
        check(v === 8'h11, "main $0400 seed did not read back");

        // ---- the regression: 80STORE=1, PAGE2=0, RAMRD/RAMWRT=1 -> MAIN
        bus(1'b1, 16'hC003, 8'h00, v);            // RAMRD on
        bus(1'b1, 16'hC005, 8'h00, v);            // RAMWRT on
        bus(1'b1, 16'hC001, 8'h00, v);            // 80STORE on
        bus(1'b1, 16'hC054, 8'h00, v);            // PAGE2 off
        bus(1'b0, 16'h0400, 8'h00, v);
        check(v === 8'h11, "80STORE=1 PAGE2=0 RAMRD=1: $0400 read not main");
        bus(1'b1, 16'h0400, 8'h22, v);
        check(dut.mem[15'd0] === 8'h22, "80STORE=1 PAGE2=0 RAMWRT=1: $0400 write not main");
        check(xm[17'h00400] !== 8'h22, "80STORE=1 PAGE2=0 write leaked to aux DDR3");

        // ---- PAGE2=1 selects aux for the same window
        bus(1'b1, 16'hC055, 8'h00, v);            // PAGE2 on
        bus(1'b1, 16'h0400, 8'h33, v);
        check(xm[17'h00400] === 8'h33, "80STORE=1 PAGE2=1: $0400 write not aux");
        check(dut.mem[15'd0] === 8'h22, "80STORE=1 PAGE2=1 write clobbered main");
        bus(1'b0, 16'h0400, 8'h00, v);
        check(v === 8'h33, "80STORE=1 PAGE2=1: $0400 read not aux");

        // ---- hires page 1 follows PAGE2 only when HIRES is on
        bus(1'b1, 16'hC057, 8'h00, v);            // HIRES on
        bus(1'b1, 16'hC054, 8'h00, v);            // PAGE2 off
        bus(1'b1, 16'h2000, 8'h44, v);
        check(dut.mem[15'd2048] === 8'h44, "HIRES+80STORE PAGE2=0: $2000 write not main");
        bus(1'b0, 16'h2000, 8'h00, v);
        check(v === 8'h44, "HIRES+80STORE PAGE2=0: $2000 read not main");
        bus(1'b1, 16'hC055, 8'h00, v);            // PAGE2 on
        bus(1'b1, 16'h2000, 8'h55, v);
        check(xm[17'h02000] === 8'h55, "HIRES+80STORE PAGE2=1: $2000 write not aux");
        check(dut.mem[15'd2048] === 8'h44, "HIRES+80STORE PAGE2=1 write clobbered main");
        bus(1'b0, 16'h2000, 8'h00, v);
        check(v === 8'h55, "HIRES+80STORE PAGE2=1: $2000 read not aux");

        // ---- HIRES off: 80STORE does not switch $2000, RAMRD does
        bus(1'b1, 16'hC056, 8'h00, v);            // HIRES off
        bus(1'b1, 16'hC055, 8'h00, v);            // PAGE2 on
        bus(1'b0, 16'h2000, 8'h00, v);
        check(v === 8'h55, "HIRES off: $2000 should still follow RAMRD (aux)");

        // ---- page 2 is not an 80STORE window: RAMRD/RAMWRT decide
        bus(1'b1, 16'hC057, 8'h00, v);            // HIRES back on
        bus(1'b1, 16'h0800, 8'h66, v);            // RAMWRT=1 -> aux
        check(xm[17'h00800] === 8'h66, "$0800 under RAMWRT did not go to aux");
        bus(1'b1, 16'hC004, 8'h00, v);            // RAMWRT off
        bus(1'b1, 16'h0800, 8'h77, v);            // -> main window
        check(dut.mem[15'd1024] === 8'h77, "$0800 under RAMWRT=0 did not go to main");
        bus(1'b1, 16'hC002, 8'h00, v);            // RAMRD off
        bus(1'b0, 16'h0800, 8'h00, v);
        check(v === 8'h77, "$0800 under RAMWRT=0 read not main");

        // ---- aux zero page is ALTZP, and it is U11 bank 0 (only the display
        // windows are DDR3).
        bus(1'b1, 16'hC002, 8'h00, v);            // RAMRD off
        bus(1'b1, 16'hC009, 8'h00, v);            // ALTZP on
        bus(1'b1, 16'h0000, 8'h88, v);
        check(smem[17'h00000] === 8'h88, "ALTZP $0000 did not reach U11 bank 0");
        check(xm[17'h00000] !== 8'h88, "ALTZP $0000 leaked to DDR3");
        bus(1'b1, 16'hC008, 8'h00, v);            // ALTZP off

        if (errors == 0) $display("tb_mmu: PASS");
        else             $display("tb_mmu: FAIL (%0d)", errors);
        $finish;
    end
endmodule

`default_nettype wire
