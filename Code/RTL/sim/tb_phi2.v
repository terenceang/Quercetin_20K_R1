// tb_phi2: measure the PHI2 high phase for each class of cycle at 1.023 MHz.
//
// Real //e PHI2 is crystal-regular (488.9 ns high).  Quercetin holds PHI2 high
// when a DDR3 (aux display window) access is still in flight.  This bench:
//   - a main block-RAM window read                 -> 56 ticks (488.9 ns)
//   - a U11 SRAM read                               -> 56 ticks
//   - an aux window read with a fast DDR3 (10 ticks) -> 56 ticks (no hold)
//   - an aux window read with a slow DDR3 (70 ticks)-> >56 ticks (the hold)
// and asserts the hold actually engaged in the last case.  That is the Phase 4
// measurement: at 1.023 MHz the real arbiter's latency is far inside the high
// phase; only a refresh/row-miss-class stall stretches the bus.
`default_nettype none
`timescale 1ns/1ps

module tb_phi2;
    reg clk = 1'b0;
    always #4.365 clk = ~clk;               // 114.545 MHz, 8.73 ns

    reg rst = 1'b1;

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

    // ---- U11 model: 128K x 8 at {bank, A[15:13], A12, A[11:0]} ----
    reg [7:0] smem [0:131071];
    wire [16:0] sphys = {sram_a16, a[15:13], sram_a12, a[11:0]};
    wire sram_rd = !sram_ce && !sram_oe;
    assign d = sram_rd ? smem[sphys] : 8'bz;
    always @(posedge sram_we) if (!sram_ce) smem[sphys] <= d;

    // ---- DDR3 model: one command, latency set by `lat` ----
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;
    reg  [6:0]  m_cnt = 7'd0;
    reg  [6:0]  lat = 7'd10;                 // clocks from go to done
    always @(posedge clk)
        if (m_go && !m_busy) begin
            m_busy <= 1'b1;
            m_cnt  <= lat;
        end else if (m_busy) begin
            if (m_cnt == 7'd0) begin
                m_busy <= 1'b0;
                m_rdata <= 8'h5a;
            end else
                m_cnt <= m_cnt - 1'b1;
        end

    assign d = d_oe ? d_out : 8'bz;

    a2_bus dut (
        .clk(clk), .rst(rst), .cpu_run(1'b1), .hold_cpu(1'b0),
        .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'h00), .speed(2'd0),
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
        .dbg_last_stb(), .dbg_held(), .dbg_pin_ovr(), .dbg_pin_data(),
        .key_stb(1'b0), .key_byte(8'h00),
        .kbd_strobe_out(), .kbd_data_out(), .akd_out(),
        .cap_req(1'b0), .cap_addr(16'd0), .cap_byte_idx(5'd0),
        .cap_byte_out(), .cap_dbg_flags(), .cap_dbg_val(),
        .cap_aux(1'b0), .cap_window(1'b0), .fill_done(1'b0),
        .cap_fill_start(), .cap_fill_addr(), .cap_line_busy(), .cap_col(),
        .cap_aux_data(8'h00),
        .vclk(clk), .vaddr(16'h0400), .vdata(),
        .m_go(m_go), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .rw_bank(), .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16),
        .m_busy(m_busy), .m_rdata(m_rdata),
        .text_mode(), .mixed_mode(), .page2(), .hires_mode(), .col80(),
        .altchar(), .dhires(), .store80(), .spkr(),
        .mb_ce_psg(), .mb_left(), .mb_right(),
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
        .dsk_dbg_flags(),
        .dsk_rb_go(1'b0), .dsk_rb_drive(1'b0), .dsk_rb_word(19'd0),
        .dsk_rb_done(), .dsk_rb_data(),
        .rtc_sync_stb(1'b0), .rtc_sync_data(64'd0), .rtc_sync_ack(8'd0),
        .rtc_bcd(), .rtc_wr_seq(), .vbl(),
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(),
        .ssc_win_count(), .ssc_status(), .ssc_cmd(), .ssc_ctrl(),
        .ssc_tx_empty(), .ssc_attn()
    );

    integer errors = 0;
    integer i;
    reg [7:0] v;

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

    // Measure the high phase of one cycle in 8.73 ns clk_bus ticks.
    task measure;
        input        wr;
        input [15:0] addr;
        output integer ticks;
        real t0, t1;
        begin
            a_pin  <= addr;
            rw_pin <= !wr;
            @(posedge phi2);
            t0 = $realtime;
            @(negedge phi2);
            t1 = $realtime;
            ticks = $rtoi((t1 - t0) / 8.73 + 0.5);
            if (wr) begin
                do_q <= 8'h00; cpu_drv <= 1'b1;
                @(negedge phi2);
                cpu_drv <= 1'b0;
            end
        end
    endtask

    task check;
        input cond;
        input [255:0] what;
        begin
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s", what);
            end
        end
    endtask

    integer t;

    initial begin
        for (i = 0; i < 131072; i = i + 1) smem[i] = 8'h00;
        repeat (20) @(posedge clk);
        rst = 1'b0;
        wait (resb === 1'b1);
        repeat (10) @(posedge clk);
        @(negedge phi2);

        // main block-RAM window read ($0400): 56-tick high phase
        measure(1'b0, 16'h0400, t);
        check(t == 56, "main window read is not 56 ticks");

        // U11 SRAM read ($6000): no hold
        measure(1'b0, 16'h6000, t);
        check(t == 56, "U11 read is not 56 ticks");

        // Aux window read with a fast DDR3 (10 ticks): still 56
        bus(1'b1, 16'hC003, 8'h00, v);     // RAMRD on
        bus(1'b1, 16'hC005, 8'h00, v);     // RAMWRT on
        lat = 7'd10;
        measure(1'b0, 16'h0400, t);
        check(t == 56, "fast DDR3 aux read is not 56 ticks (unexpected hold)");

        // Aux window read with a 70-tick DDR3: the hold must stretch PHI2
        lat = 7'd70;
        measure(1'b0, 16'h0400, t);
        check(t >= 70 && t <= 80, "slow DDR3 aux read did not stretch ~70 ticks");
        check(dut.hold === 1'b0, "hold still asserted after the cycle");

        if (errors == 0) $display("tb_phi2: PASS (main/U11/fast=56, slow=%0d)", t);
        else             $display("tb_phi2: FAIL (%0d)", errors);
        $finish;
    end
endmodule

`default_nettype wire
