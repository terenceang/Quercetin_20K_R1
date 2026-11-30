// tb_machine_ram: does a language-card write reach U11 and read back through the
// real bus, and (phase S2) does the same hold for the CPU-only main ranges while
// the display windows stay in a2_bus's block RAM?  The bench acts as the W65C02S
// (drives A/RWB through both phases, drives D on writes, samples it on reads);
// a2_bus and machine_ram do the rest.
// Fast on purpose: ~2 ms of simulated time, so it can be iterated on.
`default_nettype none
`timescale 1ns/1ps

module tb_machine_ram;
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

    // U11
    reg [7:0] smem [0:131071];
    wire [16:0] sphys = {sram_a16, a[15:13], sram_a12, a[11:0]};
    wire sram_rd = !sram_ce && !sram_oe;
    assign d = sram_rd ? smem[sphys] : 8'bz;
    always @(posedge sram_we) if (!sram_ce) smem[sphys] <= d;
    always @(negedge sram_ce) $display("  CE low @%0t a12=%b a16=%b we=%b phys=%05X",
                                       $time, sram_a12, sram_a16, sram_we, sphys);
    always @(posedge sram_we) $display("  WE rise @%0t ce=%b d=%02X phys=%05X",
                                       $time, sram_ce, d, sphys);
    always @(posedge dut.sram_req) $display("  req @%0t we_q=%b a12=%b a16=%b rd_q=%b",
                                            $time, dut.sram_we_q, dut.sram_a12_q, dut.sram_a16_q, dut.rd_q);
    assign d = d_oe ? d_out : 8'bz;          // the FPGA's side of the bus

    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    wire        m_busy = 1'b0;
    wire [7:0]  m_rdata = 8'h00;

    // DDR3 writes are counted: an aux-range write must reach it, not U11.
    integer ddr_wr = 0;
    always @(posedge clk) if (m_go && dut.m_we) ddr_wr = ddr_wr + 1;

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

    integer errors = 0;
    integer i;

    // One bus cycle: hold A/RWB, drive or sample D inside the high phase.
    task bus;
        input        wr;
        input [15:0] addr;
        input [7:0]  wdat;
        output [7:0] rdat;
        begin
            // Called at a fall: set this cycle's address, then run it.
            a_pin <= addr;
            rw_pin <= !wr;
            @(posedge phi2);
            if (wr) begin
                do_q <= wdat; cpu_drv <= 1'b1;
                @(negedge phi2);
                cpu_drv <= 1'b0;
                rdat = 8'h00;
            end else begin
                @(negedge phi2);              // the FPGA latches d_out at high_last
                #1;                           // one delta past the edge's updates
                rdat = d;
                $display("  R %04X got %02X  sram_rdata=%02X d_out=%02X ram_q=%b sram_q=%b ddr_q=%b mem_q=%02X",
                         addr, rdat, dut.sram_rdata, d_out, dut.ram_q, dut.sram_q, dut.ddr_q, dut.mem_q);
            end
        end
    endtask

    reg [7:0] v, w;

    initial begin
        for (i = 0; i < 131072; i = i + 1) smem[i] = 8'h00;
        repeat (20) @(posedge clk);
        rst = 1'b0;
        wait (resb === 1'b1);
        repeat (10) @(posedge clk);
        @(negedge phi2);                     // start on a fall: one bus() = one cycle

        // Enable the language card for read+write: read $C083 twice.
        bus(1'b0, 16'hC083, 8'h00, v);
        $display("after C083 #1: lc_read=%b lc_write=%b pre=%b", dut.lc_read_ram, dut.lc_write_ram, dut.lc_pre_write);
        bus(1'b0, 16'hC083, 8'h00, v);
        $display("after C083 #2: lc_read=%b lc_write=%b pre=%b", dut.lc_read_ram, dut.lc_write_ram, dut.lc_pre_write);

        // Write and read back through the CPU bus.
        bus(1'b1, 16'hD000, 8'hA5, v);
        bus(1'b0, 16'hD000, 8'h00, v);
        if (v !== 8'hA5) begin
            errors = errors + 1;
            $display("FAIL: $D000 read %02X, want A5", v);
        end
        bus(1'b1, 16'hE123, 8'h5A, v);
        bus(1'b0, 16'hE123, 8'h00, v);
        if (v !== 8'h5A) begin
            errors = errors + 1;
            $display("FAIL: $E123 read %02X, want 5A (remap: A12=1 -> $F123?)", v);
        end

        // The bytes must be in U11 at the physical address the DDR3 word uses:
        // {bank=1, A15..13, A12 remapped, A11..0}.
        if (smem[17'h1D000] !== 8'hA5) begin
            errors = errors + 1;
            $display("FAIL: U11 $1D000 = %02X, want A5", smem[17'h1D000]);
        end
        if (smem[17'h1E123] !== 8'h5A) begin
            errors = errors + 1;
            $display("FAIL: U11 $1E123 = %02X, want 5A", smem[17'h1E123]);
        end

        // ---- phase S2: the CPU-only main ranges are in U11 too, at
        // {bank=1, A[15:13], A12, A[11:0]} = 0x10000 + the CPU address.
        bus(1'b1, 16'h0300, 8'h11, v);
        bus(1'b0, 16'h0300, 8'h00, v);
        if (v !== 8'h11) begin errors = errors + 1; $display("FAIL: $0300 read %02X, want 11", v); end
        if (smem[17'h10300] !== 8'h11) begin
            errors = errors + 1;
            $display("FAIL: U11 $10300 = %02X, want 11", smem[17'h10300]);
        end
        bus(1'b1, 16'h8000, 8'h22, v);
        bus(1'b0, 16'h8000, 8'h00, v);
        if (v !== 8'h22) begin errors = errors + 1; $display("FAIL: $8000 read %02X, want 22", v); end
        if (smem[17'h18000] !== 8'h22) begin
            errors = errors + 1;
            $display("FAIL: U11 $18000 = %02X, want 22", smem[17'h18000]);
        end
        bus(1'b1, 16'hBFFF, 8'h33, v);
        bus(1'b0, 16'hBFFF, 8'h00, v);
        if (v !== 8'h33) begin errors = errors + 1; $display("FAIL: $BFFF read %02X, want 33", v); end
        if (smem[17'h1BFFF] !== 8'h33) begin
            errors = errors + 1;
            $display("FAIL: U11 $1BFFF = %02X, want 33", smem[17'h1BFFF]);
        end

        // ---- the display windows stay in block RAM (mem_idx: text 0..2047,
        // hi-res 2048..18431) and never touch U11.
        bus(1'b1, 16'h0400, 8'h44, v);
        bus(1'b0, 16'h0400, 8'h00, v);
        if (v !== 8'h44) begin errors = errors + 1; $display("FAIL: text $0400 read %02X, want 44", v); end
        if (dut.mem[15'd0] !== 8'h44) begin
            errors = errors + 1;
            $display("FAIL: block RAM 0 = %02X, want 44", dut.mem[15'd0]);
        end
        if (smem[17'h10400] !== 8'h00) begin
            errors = errors + 1;
            $display("FAIL: text $0400 leaked into U11 ($10400)");
        end
        bus(1'b1, 16'h5FFF, 8'h55, v);
        bus(1'b0, 16'h5FFF, 8'h00, v);
        if (v !== 8'h55) begin errors = errors + 1; $display("FAIL: hi-res $5FFF read %02X, want 55", v); end
        if (dut.mem[15'd18431] !== 8'h55) begin
            errors = errors + 1;
            $display("FAIL: block RAM 18431 = %02X, want 55", dut.mem[15'd18431]);
        end
        if (smem[17'h15FFF] !== 8'h00) begin
            errors = errors + 1;
            $display("FAIL: hi-res $5FFF leaked into U11 ($15FFF)");
        end

        // ---- aux non-window RAM is U11 bank 0; only aux windows stay in DDR3
        // (the video reads those through the line buffer).
        bus(1'b1, 16'hC005, 8'h00, v);          // RAMWRT = 1
        ddr_wr = 0;
        bus(1'b1, 16'h0300, 8'h99, v);          // aux $0300 -> U11 0x00300
        if (smem[17'h10300] !== 8'h11) begin
            errors = errors + 1;
            $display("FAIL: aux write to $0300 disturbed main U11");
        end
        if (smem[17'h00300] !== 8'h99) begin
            errors = errors + 1;
            $display("FAIL: aux write to $0300 did not reach U11 bank 0 (got %02X)", smem[17'h00300]);
        end
        if (ddr_wr != 0) begin
            errors = errors + 1;
            $display("FAIL: aux non-window write reached DDR3");
        end
        bus(1'b1, 16'hC003, 8'h00, v);          // RAMRD = 1
        bus(1'b0, 16'h0300, 8'h00, v);
        if (v !== 8'h99) begin
            errors = errors + 1;
            $display("FAIL: aux $0300 read %02X, want 99", v);
        end
        ddr_wr = 0;
        bus(1'b1, 16'h0400, 8'hAA, v);          // aux window -> DDR3
        if (ddr_wr == 0) begin
            errors = errors + 1;
            $display("FAIL: aux window write did not reach DDR3");
        end
        if (dut.mem[15'd0] !== 8'h44) begin
            errors = errors + 1;
            $display("FAIL: aux window write clobbered main block RAM");
        end
        bus(1'b1, 16'hC004, 8'h00, v);          // RAMWRT = 0
        bus(1'b1, 16'hC002, 8'h00, v);          // RAMRD = 0

        // ---- same test at 7.16 MHz turbo: the write strobe must still fit the
        // 8-cycle PHI2-high phase (this is what tb_boot caught at S1).
        speed = 2'd2;
        repeat (4) @(negedge phi2);
        bus(1'b1, 16'hE200, 8'hC3, v);
        bus(1'b0, 16'hE200, 8'h00, v);
        if (v !== 8'hC3) begin
            errors = errors + 1;
            $display("FAIL: turbo $E200 read %02X, want C3", v);
        end
        if (smem[17'h1E200] !== 8'hC3) begin
            errors = errors + 1;
            $display("FAIL: turbo U11 $1E200 = %02X, want C3", smem[17'h1E200]);
        end

        // ---- and the S2 ranges at turbo: a main CPU-only access and a window.
        bus(1'b1, 16'h0300, 8'hCC, v);
        bus(1'b0, 16'h0300, 8'h00, v);
        if (v !== 8'hCC) begin errors = errors + 1; $display("FAIL: turbo $0300 read %02X, want CC", v); end
        if (smem[17'h10300] !== 8'hCC) begin
            errors = errors + 1;
            $display("FAIL: turbo U11 $10300 = %02X, want CC", smem[17'h10300]);
        end
        bus(1'b1, 16'h0400, 8'hDD, v);
        bus(1'b0, 16'h0400, 8'h00, v);
        if (v !== 8'hDD) begin errors = errors + 1; $display("FAIL: turbo text $0400 read %02X, want DD", v); end
        if (dut.mem[15'd0] !== 8'hDD) begin
            errors = errors + 1;
            $display("FAIL: turbo block RAM 0 = %02X, want DD", dut.mem[15'd0]);
        end

        if (errors == 0) $display("tb_machine_ram: PASS");
        else $display("tb_machine_ram: FAIL (%0d)", errors);
        $finish;
    end
endmodule

`default_nettype wire
