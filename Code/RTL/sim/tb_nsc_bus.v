// ============================================================================
// tb_nsc_bus.v - No-Slot Clock through the real bus decode (a2_bus)
//
// tb_nsc_clock drives nsc_clock directly; this one proves the wiring in
// a2_bus: reads the FPGA answers from motherboard ROM count as clock reads,
// D[0] alone is replaced while the other seven bits stay the ROM's, the
// sequence relocks after 64 bits, non-ROM cycles do not disturb the pattern,
// a wrong bit does, and a sync over the rtc_sync port lands in the registers
// the CPU knocks for.
//
// Cycles are driven by hand (no 65C02) so the test is a few hundred bus cycles
// instead of a full ROM boot.
// ============================================================================

`timescale 1ps / 1ps
`default_nettype none

module tb_nsc_bus;

    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg        rst = 1'b1, cpu_run = 1'b0;
    reg  [1:0] speed = 2'd0;                 // 1 MHz: half = 56 clk
    reg  [15:0] a_pin = 16'hD000;
    reg  [7:0]  d_pin = 8'h00;
    reg         rw_pin = 1'b1;
    reg         rtc_sync_stb = 1'b0;
    reg  [63:0] rtc_sync_data = 64'd0;
    reg  [7:0]  rtc_sync_ack = 8'd0;
    reg  [7:0]  seq0;

    wire [15:0] a = a_pin;
    wire [7:0]  d_out;
    wire        d_oe, phi2, resb;
    wire        kbd_strobe_out;
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    wire        mb_irq, mb_ce_psg;
    wire [15:0] mb_left, mb_right;

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'd0),
        .clk(clk), .rst(rst), .cpu_run(cpu_run), .speed(speed),
        .a_in(a), .d_in(d_pin), .d_out(d_out), .d_oe(d_oe), .rwb(rw_pin),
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
        .key_stb(1'b0), .key_byte(8'h00),
        .kbd_strobe_out(kbd_strobe_out), .kbd_data_out(), .akd_out(),
        .vclk(clk), .vaddr(16'h0400), .vdata(),
        .m_go(m_go), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .m_busy(1'b0), .m_rdata(8'h00),
        .text_mode(), .mixed_mode(), .page2(), .hires_mode(), .col80(),
        .altchar(), .dhires(), .store80(), .spkr(),
        .slot_irq(mb_irq), .mb_ce_psg(mb_ce_psg), .mb_left(mb_left), .mb_right(mb_right),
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
        .rtc_sync_stb(rtc_sync_stb), .rtc_sync_data(rtc_sync_data), .rtc_sync_ack(rtc_sync_ack)
    );

    localparam [63:0] PATTERN   = 64'h5CA33AC55CA33AC5;
    localparam [63:0] BOOT_TIME = 64'h2611030312000000;  // 2026-11-03 dow 3 12:00:00.00
    localparam [63:0] SYNC_TIME = 64'h2611030318304550;  // 2026-11-03 dow 3 18:30:45.50
    localparam [63:0] WR_TIME   = 64'h2712250407151625;  // 2027-12-25 dow 4 07:15:16.25

    reg [7:0]  sample;
    reg [63:0] data;
    integer    i, j;
    integer    fails = 0;

    // ------------------------------------------------------------ bus cycle
    // The address must be stable before low_last (end of PHI2 low), so it is
    // driven during the low phase; d_out settles at the start of PHI2 high.
    task bus_read(input [15:0] addr);
        begin
            a_pin  <= addr;
            rw_pin <= 1'b1;
            @(posedge phi2);
            repeat (10) @(posedge clk);
            sample = d_out;
            @(negedge phi2);
        end
    endtask

    task bus_write(input [15:0] addr, input [7:0] val);
        begin
            a_pin  <= addr;
            d_pin  <= val;
            rw_pin <= 1'b0;
            @(posedge phi2);
            repeat (10) @(posedge clk);
            @(negedge phi2);
            rw_pin <= 1'b1;
            d_pin  <= 8'h00;
        end
    endtask

    task knock;
        begin
            bus_read(16'hD004);    // the driver's read first: resets the pointer
            for (i = 0; i < 64; i = i + 1)
                bus_read(16'hD000 | PATTERN[i]);
        end
    endtask

    task read_clock(output [63:0] got);
        begin
            got = 64'd0;
            for (i = 0; i < 64; i = i + 1) begin
                if (dut.nsc_active !== 1'b1) begin
                    $display("ERROR: NSC relocked early at bit %0d", i);
                    fails = fails + 1;
                end
                bus_read(16'hD004);
                got[i] = sample[0];
                if ((sample & 8'hFE) !== (dut.rom[16'h1004] & 8'hFE)) begin
                    $display("ERROR: bit %0d: D[7:1]=%02X, ROM says %02X",
                             i, sample & 8'hFE, dut.rom[16'h1004] & 8'hFE);
                    fails = fails + 1;
                end
            end
        end
    endtask

    initial begin
        $display("--- No-Slot Clock on the a2_bus decode ---");
        rst = 1'b1; cpu_run = 1'b0;
        repeat (20) @(posedge clk);
        rst = 1'b0; cpu_run = 1'b1;
        repeat (20) @(posedge clk);

        // 1. Transparent before the knock: D[0] is the ROM's own bit.
        bus_read(16'hD000);
        if (sample !== dut.rom[16'h1000]) begin
            $display("ERROR: idle read at $D000 returned %02X, ROM has %02X",
                     sample, dut.rom[16'h1000]);
            fails = fails + 1;
        end
        if (dut.nsc_active !== 1'b0) begin
            $display("ERROR: NSC active before any knock");
            fails = fails + 1;
        end
        $display("[PASS] Idle ROM read is transparent");

        // 2. No time from the DS3231 yet: the chip still answers, with zeros.
        knock();
        read_clock(data);
        if (data !== 64'd0) begin
            $display("ERROR: no time yet read %016X", data);
            fails = fails + 1;
        end else begin
            $display("[PASS] No time yet: the knock unlocks and reads zeros");
        end
        rtc_sync_data <= BOOT_TIME;
        rtc_sync_stb  <= 1'b1;
        @(posedge clk);
        rtc_sync_stb  <= 1'b0;
        repeat (5) @(posedge clk);

        // Knock, then stream the time out through the bus.
        knock();
        if (dut.nsc_active !== 1'b1) begin
            $display("ERROR: 64-bit knock did not unlock the NSC");
            $finish;
        end
        read_clock(data);
        if (data !== BOOT_TIME) begin
            $display("ERROR: clock read %016X, expected %016X", data, BOOT_TIME);
            fails = fails + 1;
        end else begin
            $display("[PASS] Knock + 64-bit read: %016X", data);
        end

        // 3. Automatic relock: the next read is the ROM again.
        if (dut.nsc_active !== 1'b0) begin
            $display("ERROR: NSC still active after bit 63");
            fails = fails + 1;
        end
        bus_read(16'hD000);
        if (sample !== dut.rom[16'h1000]) begin
            $display("ERROR: read after relock returned %02X, ROM has %02X",
                     sample, dut.rom[16'h1000]);
            fails = fails + 1;
        end
        $display("[PASS] Relocked after 64 bits");

        // 4. RTC sync over the SPI port reaches the knocked registers.
        rtc_sync_data <= SYNC_TIME;
        rtc_sync_stb  <= 1'b1;
        @(posedge clk);
        rtc_sync_stb  <= 1'b0;
        repeat (5) @(posedge clk);

        knock();
        if (dut.nsc_active !== 1'b1) begin
            $display("ERROR: knock after sync did not unlock");
            fails = fails + 1;
        end
        read_clock(data);
        if (data !== SYNC_TIME) begin
            $display("ERROR: after sync the clock reads %016X, expected %016X", data, SYNC_TIME);
            fails = fails + 1;
        end else begin
            $display("[PASS] Post-sync read: %016X", data);
        end

        // 5. A RAM access between pattern bits is not a clock read: it must
        //    neither feed the matcher nor break it.
        bus_read(16'hD004);
        for (j = 0; j < 10; j = j + 1) bus_read(16'hD000 | PATTERN[j]);
        bus_read(16'h0030);                       // RAM read, mid-sequence
        for (j = 10; j < 64; j = j + 1) bus_read(16'hD000 | PATTERN[j]);
        if (dut.nsc_active !== 1'b1) begin
            $display("ERROR: a non-ROM cycle mid-knock broke the sequence");
            fails = fails + 1;
        end else begin
            $display("[PASS] Non-ROM cycle mid-knock is ignored");
        end
        read_clock(data);                         // drain and relock

        // 6. One wrong bit aborts the sequence.
        bus_read(16'hD004);
        for (j = 0; j < 64; j = j + 1)
            bus_read(16'hD000 | ((j == 20) ? ~PATTERN[j] : PATTERN[j]));
        if (dut.nsc_active !== 1'b0) begin
            $display("ERROR: NSC unlocked with bit 20 flipped");
            fails = fails + 1;
        end else begin
            $display("[PASS] A flipped bit aborts the knock");
        end

        // 7. An A2-low cycle after the knock is a write: D0 stays the ROM's.
        knock();
        bus_read(16'hD000);
        if (sample !== dut.rom[16'h1000]) begin
            $display("ERROR: A2-low read after the knock returned %02X, ROM has %02X",
                     sample, dut.rom[16'h1000]);
            fails = fails + 1;
        end else begin
            $display("[PASS] A2-low cycle after the knock leaves D0 to the ROM");
        end
        for (j = 0; j < 63; j = j + 1) bus_read(16'hD004);   // drain and relock

        // 8. The clock is under the CD ROM: $E000-$FFFF neither feeds it nor reads it.
        bus_read(16'hD004);
        for (j = 0; j < 64; j = j + 1) bus_read(16'hE000 | PATTERN[j]);
        if (dut.nsc_active !== 1'b0) begin
            $display("ERROR: a knock at $E000 unlocked the NSC");
            fails = fails + 1;
        end else begin
            $display("[PASS] A knock outside $C100-$DFFF does nothing");
        end

        // 9. A CPU reset leaves an open stream alone: the datasheet's RST bit ignores
        //    the pin, and nothing in a //e drives it.
        knock();
        rst = 1'b1; repeat (20) @(posedge clk); rst = 1'b0;
        repeat (20) @(posedge clk);
        if (dut.nsc_active !== 1'b1) begin
            $display("ERROR: a CPU reset closed the stream");
            fails = fails + 1;
        end else begin
            $display("[PASS] A CPU reset leaves the stream open");
        end
        read_clock(data);

        // 10. Setting the clock: 64 writes, and the time is the //e's at once.
        seq0 = dut.rtc_wr_seq;                    // step 7's A2-low cycle was a write too
        knock();
        for (j = 0; j < 64; j = j + 1) bus_read(16'hD000 | WR_TIME[j]);
        repeat (2) @(posedge clk);
        if (dut.rtc_bcd !== WR_TIME || dut.rtc_wr_seq !== seq0 + 8'd1) begin
            $display("ERROR: write gave %016X seq %0d", dut.rtc_bcd, dut.rtc_wr_seq);
            fails = fails + 1;
        end else begin
            $display("[PASS] 64 writes set the time and count it");
        end

        // Copper's send from before it heard is dropped; with the ack it lands.
        rtc_sync_data <= SYNC_TIME; rtc_sync_ack <= seq0; rtc_sync_stb <= 1'b1;
        @(posedge clk); rtc_sync_stb <= 1'b0;
        repeat (3) @(posedge clk);
        if (dut.rtc_bcd !== WR_TIME) begin
            $display("ERROR: a stale send overwrote the //e's time");
            fails = fails + 1;
        end else begin
            $display("[PASS] A stale send is dropped");
        end
        rtc_sync_ack <= seq0 + 8'd1; rtc_sync_stb <= 1'b1;
        @(posedge clk); rtc_sync_stb <= 1'b0;
        repeat (3) @(posedge clk);
        if (dut.rtc_bcd !== SYNC_TIME) begin
            $display("ERROR: an acknowledged send was dropped");
            fails = fails + 1;
        end else begin
            $display("[PASS] An acknowledged send lands");
        end

        // 11. Reading only leaves the time and the count alone.
        knock();
        read_clock(data);
        if (dut.rtc_wr_seq !== seq0 + 8'd1) begin
            $display("ERROR: a read counted as a write");
            fails = fails + 1;
        end else begin
            $display("[PASS] A read is not a write");
        end

        // 12. ProDOS driverless RTC auto-patch (Option C)
        // Enable Language Card RAM ($C08B twice)
        bus_read(16'hC08B);
        bus_read(16'hC08B);
        // SYNC_TIME is 64'h26_11_03_03_18_30_45_50
        // Year = 26, Mon = 11, Day = 3, Hr = 18, Min = 30
        // Expected ProDOS format:
        // $BF90: year * 2 + (mon >> 3) = 26*2 + 1 = 53 (8'h35)
        // $BF91: ((mon & 7) << 5) + day = (3 << 5) + 3 = 96 + 3 = 99 (8'h63)
        // $BF92: min = 30 (8'h1E)
        // $BF93: hr = 18 (8'h12)
        bus_write(16'hBF06, 8'h60); // ProDOS sets RTS on boot
        bus_read(16'hBF90);
        if (sample !== 8'h35) begin
            $display("ERROR: ProDOS $BF90 expected 0x35, got 0x%02X", sample);
            fails = fails + 1;
        end else begin
            $display("[PASS] ProDOS $BF90 auto-patch returned 0x35 (Year 26, Month 11)");
        end

        bus_read(16'hBF91);
        if (sample !== 8'h63) begin
            $display("ERROR: ProDOS $BF91 expected 0x63, got 0x%02X", sample);
            fails = fails + 1;
        end else begin
            $display("[PASS] ProDOS $BF91 auto-patch returned 0x63 (Month 11, Day 3)");
        end

        bus_read(16'hBF92);
        if (sample !== 8'h1E) begin
            $display("ERROR: ProDOS $BF92 expected 0x1E, got 0x%02X", sample);
            fails = fails + 1;
        end else begin
            $display("[PASS] ProDOS $BF92 auto-patch returned 0x1E (Minute 30)");
        end

        bus_read(16'hBF93);
        if (sample !== 8'h12) begin
            $display("ERROR: ProDOS $BF93 expected 0x12, got 0x%02X", sample);
            fails = fails + 1;
        end else begin
            $display("[PASS] ProDOS $BF93 auto-patch returned 0x12 (Hour 18)");
        end

        if (fails != 0) begin
            $display("=== %0d NO-SLOT CLOCK BUS FAILURES ===", fails);
            $finish;
        end
        $display("=== ALL NO-SLOT CLOCK BUS TESTS PASSED ===");
        $finish;
    end

endmodule

`default_nettype wire
