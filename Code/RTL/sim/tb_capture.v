// tb_capture: the RAM capture port (a2_bus, the Q2E_CMD_VRAM_CAP path).
//
// The bench writes a known ramp into a display-window block of `mem` through
// the splash port (the CPU is held, so the splash is the only writer), then
// pulses cap_req and reads the 32 bytes back through cap_byte_out, which is
// what q2e.v's SPI window shifts to the ESP32.
//
// A capture must return mem[cap_addr + 0 .. cap_addr + 31].  Anything that
// returns a single byte repeated 32 times is the defect the bench found: the
// firmware `mem` command then reports the first byte of every 32-byte request.
//
//   cd Code/RTL && python sim/run_sim.py tb_capture
`timescale 1ps / 1ps

module tb_capture;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    // clk_pixel on the board is ~25 MHz against clk_bus at 114 MHz, and the
    // video address sweeps while the capture runs.  Both matter to the read
    // port, so the bench reproduces them instead of tying vclk to clk.
    reg vclk = 1'b0;
    reg [1:0] vdiv = 2'd0;
    always @(posedge clk) begin
        vdiv <= vdiv + 2'd1;
        if (vdiv == 2'd1) vclk <= ~vclk;
    end
    reg [15:0] vaddr = 16'h0400;
    always @(posedge vclk) vaddr <= (vaddr[15:10] == 6'b000001) ? vaddr + 16'd1 : 16'h0400;

    reg  rst = 1'b1;
    reg  cpu_run = 1'b0;                     // held: RESB low, the splash may write
    reg  [1:0] speed = 2'd0;
    reg        splash_we = 1'b0;
    reg  [15:0] splash_addr = 16'h0000;
    reg  [7:0]  splash_data = 8'h00;

    reg        cap_req = 1'b0;
    reg  [15:0] cap_addr = 16'h0000;
    reg  [4:0]  cap_byte_idx = 5'd0;
    wire [7:0]  cap_byte_out, cap_dbg_flags, cap_dbg_val;
    wire [7:0]  vdata;

    wire [15:0] a;
    wire [7:0]  d, d_out;
    wire        rwb;
    assign a = 16'h0000;
    assign d = 8'h00;
    assign rwb = 1'b1;
    wire        d_oe, phi2, resb;
    wire        sram_ce, sram_oe, sram_we, sram_a12, sram_a16;

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(splash_we), .splash_addr(splash_addr), .splash_data(splash_data),
        .clk(clk), .rst(rst), .cpu_run(cpu_run), .speed(speed),
        .a_in(a), .d_in(d), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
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
        .dbg_pin_ovr(), .dbg_pin_data(),
        .key_stb(1'b0), .key_byte(8'h00),
        .kbd_strobe_out(), .kbd_data_out(), .akd_out(),
        .cap_req(cap_req), .cap_addr(cap_addr), .cap_byte_idx(cap_byte_idx),
        .cap_byte_out(cap_byte_out), .cap_dbg_flags(cap_dbg_flags), .cap_dbg_val(cap_dbg_val),
        .cap_aux(1'b0), .cap_window(1'b0), .cap_fill_start(),
        .fill_done(1'b0),
        .cap_fill_addr(), .cap_line_busy(), .cap_col(),
        .cap_aux_data(8'h00),
        .vclk(vclk), .vaddr(vaddr), .vdata(vdata),
        .m_go(), .m_we(), .m_addr(), .m_wdata(), .m_busy(1'b0), .m_rdata(8'h00),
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
        .dsk_up_data(8'h00), .dsk_up_last(1'b0), .dsk_up_ro(1'b0),
        .dsk_up_bad(1'b0), .dsk_up_busy(), .dsk_up_done(), .dsk_head(),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16)
    );

    integer i;
    reg [7:0] got [0:31];
    integer fails = 0;

    task splash_write(input [15:0] a_, input [7:0] d_);
        begin
            @(posedge clk); splash_addr <= a_; splash_data <= d_; splash_we <= 1'b0;
            @(posedge clk);                    // splash_idx / splash_ok register here
            @(posedge clk); splash_we <= 1'b1; // the write happens on this edge
            @(posedge clk); splash_we <= 1'b0;
            @(posedge clk);
        end
    endtask

    task capture(input [15:0] a_);
        begin
            @(posedge clk); cap_addr <= a_; cap_req <= 1'b1;
            @(posedge clk); cap_req <= 1'b0;
            repeat (600) @(posedge clk);
            for (i = 0; i < 32; i = i + 1) begin
                cap_byte_idx = i[4:0];
                @(posedge clk);          // cap_byte_out is a clk_bus register
                #1 got[i] = cap_byte_out;
            end
        end
    endtask

    initial begin
        repeat (10) @(posedge clk);
        rst = 1'b0;
        repeat (5) @(posedge clk);
        if (resb !== 1'b0) begin
            $display("FATAL: resb is not low with cpu_run=0 (resb=%b)", resb);
            $finish;
        end

        // A ramp at $06E0 (text page 2, well inside the window).
        // 33 bytes: the second capture starts at $06E1 and needs $0700 too.
        for (i = 0; i < 33; i = i + 1) splash_write(16'h06E0 + i[15:0], 8'hC0 + i[7:0]);

        capture(16'h06E0);
        $display("capture $06E0:");
        for (i = 0; i < 32; i = i + 1) $write("%02X ", got[i]);
        $display("");
        for (i = 0; i < 32; i = i + 1)
            if (got[i] !== 8'hC0 + i[7:0]) fails = fails + 1;

        // And a second, unaligned start, so an off-by-one shows up too.
        capture(16'h06E1);
        $display("capture $06E1:");
        for (i = 0; i < 32; i = i + 1) $write("%02X ", got[i]);
        $display("");
        for (i = 0; i < 32; i = i + 1)
            if (got[i] !== 8'hC1 + i[7:0]) fails = fails + 1;

        if (fails == 0) $display("PASS: the capture port returns mem[addr+0..31]");
        else            $display("FAIL: %0d/64 bytes wrong", fails);
        $finish;
    end
endmodule
