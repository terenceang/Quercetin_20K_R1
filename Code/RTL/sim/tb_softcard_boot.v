`timescale 1ps / 1ps

//  tb_softcard_boot.v -- CP/M 2.2, from a real SoftCard boot disk, on the
//  whole machine: a2_bus + the Z80 SoftCard + a pin-level W65C02S + a model of
//  the DDR3 (aux RAM, language card and the floppy region).
//
//  This is the milestone's acceptance test (PRD 9): the //e boots the CP/M
//  disk in slot 6, the disk's own 6502 track-0 loader puts the CP/M image at
//  Apple $1000 and hands the bus over with a store to the card's $C5xx page,
//  and the Z80 runs CP/M until the "A>" prompt appears on the text screen.
//  Nothing about the card is simulated: the Z80's cycles are real injected
//  Apple cycles, the console output is the real ROM's COUT reached through the
//  $F000-$FFFF window, and the disk reads are the real Disk II card.
//
//  The disk is build/softcard_floppy.hex, which
//  tools/gen_softcard_floppy.mjs makes from a CP/M .dsk with the same
//  conversion the board applies to an uploaded image.  Without it the bench
//  SKIPs (run_sim.py), so a clean clone still passes.
//
//   node Code/RTL/tools/gen_softcard_floppy.mjs [cpm.dsk]
//   cd Code/RTL && iverilog -g2005 -o build/tb_softcard_boot.vvp \
//       sim/tb_softcard_boot.v sim/sram_model.v src/a2_bus.v src/machine_ram.v \
//       src/z80_softcard.v src/t80/*.v \
//       src/disk2/*.v src/mockingboard.v src/prodos_hd.v src/nsc_clock.v \
//       src/input_controller.v src/ddr3_port.v \
//       sim/cpu/cpu_65c02.v sim/cpu/ALU.v && vvp build/tb_softcard_boot.vvp
//
//  +speed=N runs the 6502 at N (default 0: the authentic 1.023 MHz -- the
//  SoftCard's own cycles are always 1.023 MHz whatever the machine speed is,
//  so a faster machine only shortens the disk's 6502 loader).
//  +ms=N is how much machine time to allow (default 8000).

module tb_softcard_boot;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg  rst = 1'b1, cpu_run = 1'b0;
    reg  [1:0] speed;
    wire [15:0] a;
    wire [7:0]  d, d_out;
    wire        d_oe, rwb, phi2, resb;
    wire        m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;

    // ---- the SoftCard, wired as q2e wires it ----
    wire        sc_hit;
    wire        z80_master, z80_req, z80_ack;
    wire [15:0] z80_addr;
    wire        z80_we;
    wire [7:0]  z80_wdata, z80_rdata;

    // ---- slot 6's DDR3 floppy region ----
    wire        dsk_go, dsk_we;
    wire [21:0] dsk_addr;
    wire [15:0] dsk_wdata;
    reg  [15:0] dsk_rdata = 16'h0000;
    reg         dsk_ack = 1'b0;

    reg         hold = 1'b0, sp_we = 1'b0;
    reg  [15:0] sp_a = 16'd0;
    reg  [7:0]  sp_d = 8'd0;

    // U11: the CPU-only main ranges and the language card (phase S2)
    wire        sram_ce, sram_oe, sram_we, sram_a12, sram_a16;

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
        .sc_hit(sc_hit),
        .z80_master(z80_master), .z80_req(z80_req), .z80_addr(z80_addr),
        .z80_we(z80_we), .z80_wdata(z80_wdata),
        .z80_ack(z80_ack), .z80_rdata(z80_rdata),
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
        .dsk_go(dsk_go), .dsk_addr(dsk_addr), .dsk_we(dsk_we), .dsk_wdata(dsk_wdata),
        .dsk_rdata(dsk_rdata), .dsk_ack(dsk_ack),
        .dsk_fl_wr(), .dsk_fl_wr_drv(), .dsk_fl_wr_blk(),
        .dsk_up_go(1'b0), .dsk_up_drv(1'b0), .dsk_up_addr(20'd0),
        .dsk_up_data(8'd0), .dsk_up_last(1'b0), .dsk_up_ro(1'b0),
        .dsk_up_bad(1'b0), .dsk_up_busy(), .dsk_up_done(), .dsk_head(),
        .dsk_dbg_flags(),
        .rtc_sync_stb(1'b0), .rtc_sync_data(64'd0), .rtc_sync_ack(8'd0),
        .rtc_bcd(), .rtc_wr_seq(),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16)
    );
    assign d = d_oe ? d_out : 8'bz;

    sram_model u_sram (
        .a(a), .d(d), .ce_n(sram_ce), .oe_n(sram_oe), .we_n(sram_we),
        .a12(sram_a12), .a16(sram_a16)
    );

    z80_softcard u_soft (
        .clk(clk), .rst(rst || !resb), .speed(2'd0),
        .cpu_hit(sc_hit),
        .master(z80_master), .req(z80_req), .addr(z80_addr),
        .we(z80_we), .wdata(z80_wdata),
        .ack(z80_ack), .rdata(z80_rdata)
    );

    // ------------------------------------------------------------ runtime
    // Icarus runs this machine at about 3.2 s of wall clock per millisecond of
    // machine time, so the boot is minutes of wall clock: the bench prints a
    // line every 100 ms and stops as soon as CP/M's prompt is up.
    // ---------------------------------------------------------- W65C02S
    // As tb_boot: Arlet's core is built for synchronous RAM, so at each PHI2
    // fall take D onto DI, let AB/WE/DO settle, then clock the core.  The pins
    // follow the W65C02S datasheet maxima at 3.3 V.
    wire [15:0] ab;
    wire [7:0]  dout;
    wire        we;
    reg  [7:0]  di_q = 8'h00, do_q = 8'h00;
    reg  [15:0] ab_q = 16'h0000;
    reg         we_q = 1'b0, core_clk = 1'b0;
    cpu_65c02 cpu (
        .clk(core_clk), .reset(~resb), .AB(ab), .DI(di_q), .DO(dout), .WE(we),
        .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1), .SYNC(),   // this model cannot show a real RDY stall (PRD 9.3)
        .debug_a(), .debug_x(), .debug_y(), .debug_s(), .debug_p(), .debug_pc(), .debug_ir()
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

    integer errors = 0;

    // ------------------------------------------- DDR3: aux RAM + LC
    reg [7:0] xm [0:131071];
    integer i, lat, m_cnt = 0, m_rd = 0, m_wr = 0;
    initial begin
        for (i = 0; i < 131072; i = i + 1) xm[i] = 8'h00;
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

    // ------------------------------------------- DDR3: the floppy region
    // The WOZ the generator made, one 16-bit word at a time.  dsk_addr[19] is
    // the drive and [18:0] the word in it; only one disk is loaded, and it is
    // the one the store serves.
    reg [15:0] fdisk [0:262143];
    integer f_cnt = 0, f_rd = 0, f_wr = 0, j;
    initial begin
        for (j = 0; j < 262144; j = j + 1) fdisk[j] = 16'h0000;
        $readmemh("build/softcard_floppy.hex", fdisk);
    end

    always @(posedge clk) begin
        dsk_ack <= 1'b0;
        if (dsk_go) begin
            if (f_cnt != 0) begin $display("FAIL: a floppy DDR3 request while one is out"); errors = errors + 1; end
            f_cnt <= 6;
        end else if (f_cnt != 0) begin
            f_cnt <= f_cnt - 1;
            if (f_cnt == 1) begin
                dsk_ack <= 1'b1;
                if (dsk_we) begin fdisk[dsk_addr[18:0]] <= dsk_wdata; f_wr = f_wr + 1; end
                else        begin dsk_rdata <= fdisk[dsk_addr[18:0]]; f_rd = f_rd + 1; end
            end
        end
    end

    // ----------------------------------------------------------- checks
    always @(*) if ((d_oe + cpu_drv) > 1 && !rst && !z80_master) begin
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

    // The handoff: a 6502 store into the card's $C5xx page, and the Z80's own
    // cycles from then on.  Nothing here may be a spurious handoff.
    integer hits = 0, z80_cycles = 0;
    reg     handoff = 1'b0;
    always @(posedge clk) begin
        if (sc_hit) begin
            hits = hits + 1;
            handoff <= 1'b1;
            if (hits <= 4) $display("   %0t: the 6502 stored to $C5xx -- bus handed to the Z80", $time);
        end
        if (z80_ack) z80_cycles = z80_cycles + 1;
    end

    // Text page 1, main and aux, as the //e lays it out
    function [15:0] row_addr(input integer r);
        row_addr = 16'h0400 + (r % 8) * 128 + (r / 8) * 40;
    endfunction

    // Phase S2: the text window is in block RAM at a compacted index.  Keep in
    // step with src/a2_bus.v (mem_idx).
    function [14:0] mem_idx;
        input [15:0] a;
        mem_idx = (a[15:13] == 3'b001 || a[15:13] == 3'b010)
                ? 15'd2048 + {1'b0, a[13:0] - 14'h2000}
                : {4'b0, a[10:0] - 11'h400};
    endfunction
    reg [8*40-1:0] line;
    integer r, c, prompt, cpm;
    reg [7:0] ch;
    task show_screen;
        begin
            for (r = 0; r < 24; r = r + 1) begin
                for (c = 0; c < 40; c = c + 1) begin
                    ch = dut.mem[mem_idx(row_addr(r) + c)] & 8'h7F;
                    if (ch < 8'h20) ch = ch + 8'h40;
                    line[8*(39-c) +: 8] = ch;
                end
                $display("|%s|", line);
            end
        end
    endtask

    // "A>" anywhere on either page, and "CP/M" anywhere: CP/M 2.2 clears the
    // screen, prints its banner and then the drive prompt.
    task scan_screen;
        begin
            prompt = 0; cpm = 0;
            for (r = 0; r < 24; r = r + 1) begin
                for (c = 0; c < 39; c = c + 1) begin
                    ch = dut.mem[mem_idx(row_addr(r) + c)] & 8'h7F;
                    if (ch == "A" && (dut.mem[mem_idx(row_addr(r) + c + 1)] & 8'h7F) == ">") prompt = 1;
                    if (ch == "C" && (dut.mem[mem_idx(row_addr(r) + c + 1)] & 8'h7F) == "P" &&
                        (dut.mem[mem_idx(row_addr(r) + c + 2)] & 8'h7F) == "/" &&
                        (dut.mem[mem_idx(row_addr(r) + c + 3)] & 8'h7F) == "M") cpm = 1;
                end
            end
        end
    endtask

    integer ms, elapsed_ms = 0;
    reg booted = 1'b0;
    initial begin
        if (!$value$plusargs("speed=%d", speed)) speed = 2'd0;
        if (!$value$plusargs("ms=%d", ms)) ms = 8000;
        #200000 rst = 1'b0;
        #1000000 cpu_run = 1'b1;
        // A disk in slot 6, drive 1, writable -- as sd_vol leaves it
        dut.u_slots.u_disk2_store.present  = 2'b01;
        dut.u_slots.u_disk2_store.writable = 2'b01;
        while (elapsed_ms < ms && !booted) begin
            #100000000000;                    // 100 ms of machine time
            elapsed_ms = elapsed_ms + 100;
            scan_screen;
            if (prompt) booted = 1'b1;
            $display("   %0d ms: %0d handoffs, %0d Z80 cycles, %0d floppy reads%s",
                     elapsed_ms, hits, z80_cycles, f_rd, prompt ? " -- A>" : "");
            $fflush;
        end
        $display("--- after %0d ms of machine time ---", elapsed_ms);
        show_screen;
        $display("   %0d handoffs, %0d Z80 cycles, %0d floppy reads", hits, z80_cycles, f_rd);
        if (hits == 0) begin
            $display("FAIL: the 6502 never handed the bus to the SoftCard ($C5xx)");
            errors = errors + 1;
        end
        if (!z80_cycles) begin
            $display("FAIL: the Z80 never ran a cycle");
            errors = errors + 1;
        end
        if (!cpm) begin
            $display("FAIL: no CP/M banner on the text screen");
            errors = errors + 1;
        end
        if (!prompt) begin
            $display("FAIL: CP/M did not reach the A> prompt");
            errors = errors + 1;
        end
        if (errors == 0) $display("PASS: CP/M 2.2 booted from slot 6 to the A> prompt (speed %0d)", speed);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
