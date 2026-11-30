// tb_floating_bus: the //e floating bus must be the byte the *Apple* video
// scanner fetched in this cycle, not the HDMI scanner's last fetch.
//
// The bench drives the bus as the CPU (the tb_mmu pattern), forces the scanner
// to a known (V, H), and reads $C0B0 (empty slot 3).  The expected byte is
// computed from the //e scanner equations and read straight out of the main
// display RAM model, so any address/mode/page error shows up as a mismatch.
`default_nettype none
`timescale 1ns/1ps

module tb_floating_bus;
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

    // DDR3: one outstanding command, a few clocks; the floating bus never
    // reads it, but the port has to answer.
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;
    reg  [3:0]  m_cnt = 4'd0;
    always @(posedge clk)
        if (m_go && !m_busy) begin
            m_busy <= 1'b1;
            m_cnt  <= 4'd4;
        end else if (m_busy) begin
            if (m_cnt == 4'd0) m_busy <= 1'b0;
            else               m_cnt  <= m_cnt - 4'd1;
        end

    // The FPGA's side of the data bus (the U11 model is not needed here:
    // nothing in this bench touches the SRAM ranges).
    assign d = d_oe ? d_out : 8'bz;

    a2_bus dut (
        .clk(clk), .rst(rst), .cpu_run(1'b1), .hold_cpu(1'b0), .speed(speed),
        .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'h00),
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
        .dbg_pin_ovr(), .dbg_pin_data(),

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
        input cond;
        input [255:0] what;
        begin
            if (!cond) begin
                errors = errors + 1;
                $display("FAIL: %0s", what);
            end
        end
    endtask

    // ---- main display RAM (the compacted block RAM inside a2_bus) ----
    function [14:0] mem_idx;
        input [15:0] a;
        begin
            if (a >= 16'h0400 && a < 16'h0C00)
                mem_idx = a[14:0] - 15'h0400;
            else
                mem_idx = 15'd2048 + {1'b0, a[13:0] - 14'h2000};
        end
    endfunction

    task poke;
        input [15:0] addr;
        input [7:0]  val;
        begin
            dut.mem[mem_idx(addr)] = val;
        end
    endtask

    function [7:0] peek;
        input [15:0] addr;
        begin
            peek = dut.mem[mem_idx(addr)];
        end
    endfunction

    // The //e scanner equations: V is the line (0..261), H the column (0..63).
    // H 40..63 naturally reads the screen holes / following row.
    function [15:0] scan_addr;
        input [8:0]  v;
        input [5:0]  h;
        input        text;
        input        hgr;
        input        pg2;
        reg [6:0] rgo;
        reg [9:0] roff;
        reg [15:0] base;
        begin
            rgo  = (v[7:6] == 2'd1) ? 7'd40 :
                   (v[7:6] == 2'd2) ? 7'd80 : 7'd0;
            roff = {v[5:3], 7'd0} + {3'd0, rgo};
            if (hgr) begin
                base = pg2 ? 16'h4000 : 16'h2000;
                scan_addr = base + {3'd0, v[2:0], 10'd0} + {6'd0, roff} + {10'd0, h};
            end else begin
                base = pg2 ? 16'h0800 : 16'h0400;
                scan_addr = base + {6'd0, roff} + {10'd0, h};
            end
        end
    endfunction

    // Force the scanner to (V, H), read $C0B0 in the same cycle, compare.
    task scan_read;
        input [8:0]  v;
        input [5:0]  h;
        input        text;
        input        hgr;
        input        pg2;
        output [7:0] r;
        begin
            @(negedge phi2);
            force dut.sc_line = v;
            force dut.sc_col  = h;
            bus(1'b0, 16'hC0B0, 8'h00, r);
            release dut.sc_line;
            release dut.sc_col;
        end
    endtask

    reg [7:0] v;
    reg [7:0] got;
    reg [15:0] ea;

    initial begin
        for (i = 0; i < 18432; i = i + 1)
            dut.mem[i] = (i[7:0] ^ (i[11:8] << 4)) + 8'h01;   // non-zero everywhere

        repeat (20) @(posedge clk);
        rst = 1'b0;
        wait (resb === 1'b1);
        repeat (10) @(posedge clk);
        @(negedge phi2);

        // ---- text page 1, visible column
        ea  = scan_addr(9'd100, 6'd10, 1'b1, 1'b0, 1'b0);
        got = 8'h00;
        scan_read(9'd100, 6'd10, 1'b1, 1'b0, 1'b0, got);
        check(got === peek(ea), "text p1 visible column");

        // ---- text page 1, HBlank (H 45 reads the holes/following row)
        ea  = scan_addr(9'd100, 6'd45, 1'b1, 1'b0, 1'b0);
        scan_read(9'd100, 6'd45, 1'b1, 1'b0, 1'b0, got);
        check(got === peek(ea), "text p1 HBlank column 45");

        // ---- text page 2
        bus(1'b1, 16'hC055, 8'h00, v);          // PAGE2 on
        ea = scan_addr(9'd50, 6'd39, 1'b1, 1'b0, 1'b1);
        scan_read(9'd50, 6'd39, 1'b1, 1'b0, 1'b1, got);
        check(got === peek(ea), "text p2 column 39");
        bus(1'b1, 16'hC054, 8'h00, v);          // PAGE2 off

        // ---- lo-res: same addressing as text
        bus(1'b1, 16'hC050, 8'h00, v);          // TEXT off -> graphics
        bus(1'b1, 16'hC056, 8'h00, v);          // HIRES off -> lo-res
        ea = scan_addr(9'd100, 6'd10, 1'b0, 1'b0, 1'b0);
        scan_read(9'd100, 6'd10, 1'b0, 1'b0, 1'b0, got);
        check(got === peek(ea), "lo-res column 10");

        // ---- hi-res page 1
        bus(1'b1, 16'hC057, 8'h00, v);          // HIRES on
        ea = scan_addr(9'd100, 6'd7, 1'b0, 1'b1, 1'b0);
        scan_read(9'd100, 6'd7, 1'b0, 1'b1, 1'b0, got);
        check(got === peek(ea), "hi-res p1 column 7");

        // ---- hi-res page 2
        bus(1'b1, 16'hC055, 8'h00, v);          // PAGE2 on
        ea = scan_addr(9'd100, 6'd7, 1'b0, 1'b1, 1'b1);
        scan_read(9'd100, 6'd7, 1'b0, 1'b1, 1'b1, got);
        check(got === peek(ea), "hi-res p2 column 7");
        bus(1'b1, 16'hC054, 8'h00, v);          // PAGE2 off

        // ---- VBL: the scanner keeps fetching through lines 192..261
        bus(1'b1, 16'hC051, 8'h00, v);          // TEXT on
        ea = scan_addr(9'd200, 6'd5, 1'b1, 1'b0, 1'b0);
        scan_read(9'd200, 6'd5, 1'b1, 1'b0, 1'b0, got);
        check(got === peek(ea), "text VBL line 200");

        // ---- 80-column text: the main byte is the same text address
        bus(1'b1, 16'hC00D, 8'h00, v);          // 80COL on
        ea = scan_addr(9'd100, 6'd10, 1'b1, 1'b0, 1'b0);
        scan_read(9'd100, 6'd10, 1'b1, 1'b0, 1'b0, got);
        check(got === peek(ea), "80-column text main byte");

        // ---- double hi-res: main byte is the HGR address
        bus(1'b1, 16'hC050, 8'h00, v);          // TEXT off
        bus(1'b1, 16'hC057, 8'h00, v);          // HIRES on
        bus(1'b1, 16'hC05E, 8'h00, v);          // AN3 off -> DHIRES
        ea = scan_addr(9'd100, 6'd7, 1'b0, 1'b1, 1'b0);
        scan_read(9'd100, 6'd7, 1'b0, 1'b1, 1'b0, got);
        check(got === peek(ea), "double hi-res main byte");

        // ---- an empty slot must not look constant (MECC double-read check)
        @(negedge phi2);
        force dut.sc_line = 9'd100; force dut.sc_col = 6'd0;
        bus(1'b0, 16'hC0B0, 8'h00, got);
        release dut.sc_line; release dut.sc_col;
        @(negedge phi2);
        force dut.sc_line = 9'd100; force dut.sc_col = 6'd20;
        bus(1'b0, 16'hC0B0, 8'h00, v);
        release dut.sc_line; release dut.sc_col;
        check(got !== v, "empty slot read the same byte at two columns");

        // ---- $C019 VBL follows the scanner
        force dut.sc_line = 9'd200; force dut.sc_col = 6'd0;
        bus(1'b0, 16'hC019, 8'h00, got);
        release dut.sc_line; release dut.sc_col;
        check(got[7] === 1'b0, "$C019 bit 7 not 0 in VBL");
        force dut.sc_line = 9'd100; force dut.sc_col = 6'd0;
        bus(1'b0, 16'hC019, 8'h00, got);
        release dut.sc_line; release dut.sc_col;
        check(got[7] === 1'b1, "$C019 bit 7 not 1 outside VBL");

        if (errors == 0) $display("tb_floating_bus: PASS");
        else             $display("tb_floating_bus: FAIL (%0d)", errors);
        $finish;
    end
endmodule

`default_nettype wire
