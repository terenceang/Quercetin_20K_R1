// tb_ramworks: the 16 MB RAMWorks bank latch and the DDR3 bank window.
//
// Bank 0 keeps the existing U11/DDR3 layout and is always the video bank.
// Banks 1..255 are CPU-only DDR3 at 0x0100_0000 + bank*0x1_0000, for every aux
// address including the language card.  The register is $C073 (plus the
// $C071/$C075/$C077 mirrors), zero on power-up, and NOT cleared by RESET.
`default_nettype none
`timescale 1ns/1ps

module tb_ramworks;
    reg clk = 1'b0;
    always #4.365 clk = ~clk;               // 114.545 MHz

    reg rst = 1'b1;
    reg [1:0] speed = 2'd0;
    reg cpu_run = 1'b1;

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

    // DDR3 model: bank 0 at 0x00000..0x0FFFF, bank 1 at 0x10000..0x1FFFF,
    // bank 2 at 0x20000..0x2FFFF, bank 0x11 at 0x30000..0x3FFFF,
    // bank 0xFF at 0x40000..0x4FFFF.
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    wire [7:0]  rw_bank;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;
    reg  [3:0]  m_cnt = 4'd0;
    reg  [7:0]  xm [0:327679];               // 0x50000 (5 x 64 KB)
    integer ddr_wr = 0, ddr_rd = 0;

    function [18:0] xidx;
        input [25:0] x;
        if (x[25:24] == 2'b01) begin
            case (x[23:16])
                8'h01:   xidx = {3'd1, x[15:0]};
                8'h02:   xidx = {3'd2, x[15:0]};
                8'h11:   xidx = {3'd3, x[15:0]};
                8'hFF:   xidx = {3'd4, x[15:0]};
                default: xidx = {3'd0, x[15:0]};
            endcase
        end else begin
            xidx = {3'd0, x[15:0]};
        end
    endfunction

    always @(posedge clk)
        if (m_go) begin
            if (m_busy) $display("FAIL: DDR3 go while busy at %t", $time);
            m_busy <= 1'b1;
            m_cnt  <= 4'd4;
        end else if (m_busy) begin
            if (m_cnt == 4'd0) begin
                m_busy <= 1'b0;
                if (m_we) begin xm[xidx(m_addr)] <= m_wdata; ddr_wr = ddr_wr + 1; end
                else      begin m_rdata <= xm[xidx(m_addr)]; ddr_rd = ddr_rd + 1; end
            end else
                m_cnt <= m_cnt - 4'd1;
        end

    reg [2:0] rw_cfg = 3'd6;   // default 16 MB

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'd0),
        .clk(clk), .rst(rst), .cpu_run(cpu_run), .speed(speed), .rw_cfg(rw_cfg),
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
        .m_busy(m_busy), .m_rdata(m_rdata), .rw_bank(rw_bank),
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
        for (i = 0; i < 327680; i = i + 1) xm[i] = 8'h00;
        for (i = 0; i < 131072; i = i + 1) smem[i] = 8'h00;
        repeat (20) @(posedge clk);
        rst = 1'b0;
        wait (resb === 1'b1);
        repeat (10) @(posedge clk);
        @(negedge phi2);

        check(rw_bank === 8'd0, "power-up bank is not 0");

        // bank 0: aux low RAM in U11, aux LC in U11
        bus(1'b1, 16'hC005, 8'h00, v);            // RAMWRT = 1
        bus(1'b1, 16'hC003, 8'h00, v);            // RAMRD = 1
        bus(1'b1, 16'h0300, 8'h11, v);
        check(smem[17'h00300] === 8'h11, "bank 0 aux $0300 not in U11");

        bus(1'b0, 16'hC083, 8'h00, v);            // LC read/write enable
        bus(1'b0, 16'hC083, 8'h00, v);
        bus(1'b1, 16'hC009, 8'h00, v);            // ALTZP = 1
        bus(1'b1, 16'hD000, 8'hA0, v);
        check(smem[17'h0D000] === 8'hA0, "bank 0 aux LC not in U11");

        // select bank 1 ($C073 data = 1)
        bus(1'b1, 16'hC073, 8'h01, v);
        check(rw_bank === 8'd1, "bank latch did not take 1");

        ddr_wr = 0;
        bus(1'b1, 16'h0300, 8'h22, v);            // aux low RAM -> DDR3 bank 1
        check(smem[17'h00300] === 8'h11, "bank 1 write clobbered U11 bank 0");
        check(xm[19'h10300] === 8'h22, "bank 1 aux $0300 not at DDR3 bank 1");
        check(ddr_wr != 0, "bank 1 aux write did not reach DDR3");

        bus(1'b0, 16'h0300, 8'h00, v);
        check(v === 8'h22, "bank 1 aux $0300 read-back");

        bus(1'b1, 16'hD000, 8'hA1, v);            // aux LC -> DDR3 bank 1
        check(smem[17'h0D000] === 8'hA0, "bank 1 LC write clobbered U11 bank 0");
        check(xm[19'h1D000] === 8'hA1, "bank 1 aux LC not at DDR3 bank 1");
        bus(1'b0, 16'hD000, 8'h00, v);
        check(v === 8'hA1, "bank 1 aux LC read-back");

        // aux display window in bank 1: DDR3, never the main block RAM
        ddr_wr = 0;
        bus(1'b1, 16'h0400, 8'h33, v);
        check(xm[19'h10400] === 8'h33, "bank 1 window write not at DDR3 bank 1");
        check(dut.mem[15'd0] !== 8'h33, "bank 1 window write clobbered block RAM");
        check(ddr_wr != 0, "bank 1 window write did not reach DDR3");
        bus(1'b0, 16'h0400, 8'h00, v);
        check(v === 8'h33, "bank 1 window read-back");

        // bank 2 is independent
        bus(1'b1, 16'hC073, 8'h02, v);
        check(rw_bank === 8'd2, "bank latch did not take 2");
        bus(1'b1, 16'h0300, 8'h44, v);
        check(xm[19'h20300] === 8'h44, "bank 2 aux $0300 not at DDR3 bank 2");
        check(xm[19'h10300] === 8'h22, "bank 2 write clobbered bank 1");

        // all 8 data bits are latched on a 16 MB card (0x11 -> bank 17, 0xFF -> bank 255)
        bus(1'b1, 16'hC073, 8'h11, v);
        check(rw_bank === 8'h11, "bank latch did not take 0x11");
        bus(1'b1, 16'h0300, 8'h55, v);
        check(xm[19'h30300] === 8'h55, "bank 0x11 aux $0300 not at DDR3 bank 0x11");
        check(xm[19'h10300] === 8'h22, "bank 0x11 write clobbered bank 1");
        bus(1'b0, 16'h0300, 8'h00, v);
        check(v === 8'h55, "bank 0x11 aux $0300 read-back");

        bus(1'b1, 16'hC073, 8'hFF, v);
        check(rw_bank === 8'hFF, "bank latch did not take 0xFF");
        bus(1'b1, 16'h0300, 8'h66, v);
        check(xm[19'h40300] === 8'h66, "bank 0xFF aux $0300 not at DDR3 bank 0xFF");
        check(xm[19'h30300] === 8'h55, "bank 0xFF write clobbered bank 0x11");
        bus(1'b0, 16'h0300, 8'h00, v);
        check(v === 8'h66, "bank 0xFF aux $0300 read-back");

        // the $C071/$C075/$C077 mirrors
        bus(1'b1, 16'hC071, 8'h02, v);
        check(rw_bank === 8'd2, "$C071 mirror did not select bank 2");
        bus(1'b1, 16'hC075, 8'h01, v);
        check(rw_bank === 8'd1, "$C075 mirror did not select bank 1");
        bus(1'b1, 16'hC077, 8'h00, v);
        check(rw_bank === 8'd0, "$C077 mirror did not select bank 0");

        // RESET keeps the bank (only power-up clears it)
        bus(1'b1, 16'hC073, 8'hA3, v);
        a_pin = 16'h0000; rw_pin = 1'b1;          // park on a read, not a held bank write
        cpu_run = 1'b0;
        repeat (20) @(posedge clk);
        cpu_run = 1'b1;
        wait (resb === 1'b1);
        repeat (4) @(negedge phi2);
        check(rw_bank === 8'hA3, "RESET cleared the RAMWorks bank");

        // power-up (rst) clears it
        a_pin = 16'h0000; rw_pin = 1'b1;
        rst = 1'b1;
        repeat (4) @(posedge clk);
        rst = 1'b0;
        wait (resb === 1'b1);
        repeat (4) @(negedge phi2);
        check(rw_bank === 8'd0, "rst did not clear the RAMWorks bank");

        // Configurable RamWorks III size (rw_cfg bank wrapping)
        rw_cfg = 3'd3; // 1 MB (16 banks, mask 0x0F)
        bus(1'b1, 16'hC073, 8'h15, v);
        check(rw_bank === 8'h05, "1MB mode did not wrap bank 0x15 -> 0x05");

        rw_cfg = 3'd1; // 256 KB (4 banks, mask 0x03) — live shrink clamps 0x05 -> 0x01
        repeat (3) @(posedge clk);
        check(rw_bank === 8'h01, "live shrink to 256KB did not clamp bank 0x05 -> 0x01");
        bus(1'b1, 16'hC073, 8'hFF, v);
        check(rw_bank === 8'h03, "256KB mode did not wrap bank 0xFF -> 0x03");

        rw_cfg = 3'd0; // 64 KB (stock 80-col, mask 0x00)
        bus(1'b1, 16'hC073, 8'h07, v);
        check(rw_bank === 8'h00, "64KB mode did not force bank 0");

        rw_cfg = 3'd6; // back to 16 MB
        bus(1'b1, 16'hC073, 8'hFF, v);
        check(rw_bank === 8'hFF, "16MB mode did not allow bank 0xFF");

        if (errors == 0) $display("tb_ramworks: PASS");
        else             $display("tb_ramworks: FAIL (%0d)", errors);
        $finish;
    end
endmodule

`default_nettype wire
