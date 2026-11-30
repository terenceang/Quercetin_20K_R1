// Q2e top: Apple //e on the external W65C02S, HDMI out.
// Port names are the ones Code/RTL/tools/gen_cst.py writes into src/q2e.cst.
//
// This is the board bring-up build (PRD Milestone 4): the CPU runs the //e
// ROM from BRAM; the RAM the CPU owns is the fitted SRAM U11 (language card
// plus the CPU-only main ranges), the main display windows are block RAM in
// a2_bus, and aux RAM is DDR3 (src/ddr3_port.v; PRD 18 decisions 29 and 35).
// The video reads the main windows through a2_bus's second port and aux from a
// DDR3 line buffer that ddr3_port fills in each line's blanking.
// Audio: $C030 speaker and a Mockingboard C in slot 4, on HDMI and the PCM5102A.
// HDMI video settings (mode, scanlines) come from Copper's 0x43 command; the OSD is a non-goal (PRD 19.2 item 10).
//
// Hold RESET for colour bars and a held CPU (display-only check).

module q2e (
    input  wire        clk14m,
    input  wire        clk27,

    // 65C02 bus and SRAM
    inout  wire [7:0]  d,
    inout  wire [15:0] a,
    inout  wire        rwb,
    input  wire        sync,
    output wire        phi2,
    output wire        resb,
    output wire        rdy,
    output wire        irqb,
    output wire        nmib,
    output wire        be,
    output wire        a16,
    output wire        sram_a12,
    output wire        sram_ce,
    output wire        sram_oe,
    output wire        sram_we,

    // Copper SPI link (q2e_protocol.vh; the dispatcher is further down)
    output wire        spi_cs,
    output wire        spi_mosi,
    output wire        spi_sck,
    input  wire        spi_miso,
    input  wire        copper_irq,

    // Disk II (rev2 Wing) and expansion bus
    output wire        phase0, phase1, phase2, phase3,
    output wire        wreq, enable1, enable2, wrdata, dii_bufoe,
    input  wire        rddata, wprot,
    output wire        exp_7m, exp_q3, exp_iostrobe_n, exp_phi0,
    input  wire        exp_inh_n,
    output wire        wing_tx,
    input  wire        wing_rx,
    output wire        wing_sda, wing_scl,

    // Front panel (1.5 V bank).  The LED pins are unused, pulled-down inputs:
    // DDR3 owns their I/O blocks (PRD 4.1.4, decision 28).
    input  wire        led_run, led_drv1, led_drv2, led_turbo,
    input  wire        sw_reset,
    input  wire        hpd_n,

    // HDMI and audio DAC
    output wire        tmds_d0_p, tmds_d0_n,
    output wire        tmds_d1_p, tmds_d1_n,
    output wire        tmds_d2_p, tmds_d2_n,
    output wire        tmds_clk_p, tmds_clk_n,
    output wire        i2s_bck, i2s_din, i2s_lrck,

    // SOM DDR3 (pins in src/ddr3.cst)
    inout  wire [15:0] DDR3_DQ,
    inout  wire [1:0]  DDR3_DQS, DDR3_DQS_n,
    output wire [13:0] DDR3_A,
    output wire [2:0]  DDR3_BA,
    output wire        DDR3_nCS, DDR3_nRAS, DDR3_nCAS, DDR3_nWE,
    output wire        DDR3_CK, DDR3_CK_n, DDR3_CKE, DDR3_nRESET, DDR3_ODT,
    output wire [1:0]  DDR3_DM
);
    // The protocol constants are `localparam`s, so the include has to be inside
    // the module: at file scope they are illegal (Icarus rejects them and the
    // top could not be elaborated).
    `include "src/q2e_protocol.vh"
    `include "src/vcfg_decode.vh"
    `include "src/q2e_cards_cfg.vh"

    // Which bitstream this is, for the firmware's pairing check.  The developer
    // build defines Q2E_DEBUG (src/q2e_developer.v) and replaces
    // src/debug_ctrl_none.v with the real debugger; the release build does not.
`ifdef Q2E_DEBUG
    localparam Q2E_IMAGE_IS_DEVELOPER = 1'b1;
`else
    localparam Q2E_IMAGE_IS_DEVELOPER = 1'b0;
`endif

    // ------------------------------------------------------------ clocks
    wire clk_bus, bus_locked, clk_tmds, clk_pixel, pix_locked;
    clk_gen u_clk_gen (
        .clk14m(clk14m), .clk27(clk27),
        .clk_bus(clk_bus), .bus_locked(bus_locked),
        .clk_tmds(clk_tmds), .clk_pixel(clk_pixel), .pix_locked(pix_locked)
    );

    reg [1:0] bus_rst_s = 2'b11;
    always @(posedge clk_bus or negedge bus_locked)
        if (!bus_locked) bus_rst_s <= 2'b11;
        else             bus_rst_s <= {bus_rst_s[0], 1'b0};
    wire bus_rst = bus_rst_s[1];

    // ------------------------------------------------------------- reset
    // RESET key / SW_RESET debounce (9 ms), and the power-on reset that starts
    // the CPU's reset low for 2^22 ticks = 36.6 ms at 114.545 MHz (PRD >= 64 ms
    // is covered by the Copper handshake below, which holds it far longer).
    reg [22:0] por_cnt = 23'd0;
    wire       por_done = por_cnt[22];
    always @(posedge clk_bus)
        if (bus_rst)        por_cnt <= 23'd0;
        else if (!por_done) por_cnt <= por_cnt + 23'd1;

    // ---- Copper's boot handshake --------------------------------------
    // The CPU is held from configuration until Copper says the ROM, DDR3, the
    // mounted images and the RTC are ready (Q2E_CMD_SYS_RUN, b1 bit 0).  The
    // release is what a real //e's power-on reset does, so Copper owns it; a
    // failsafe releases the CPU if no firmware ever answers.  Before every
    // release the warm-start vector is cleared (below), so a release is a
    // genuine cold start.  See Documents/Guides/BOOT_SEQUENCE.md.
    reg         sys_run   = 1'b0;          // 1 = Copper released the CPU
    reg         sys_run_q = 1'b0;
    reg         sys_seen  = 1'b0;          // Copper has spoken: no more failsafe
    reg         no_copper = 1'b0;          // ~4.7 s with no Copper handshake -> HDMI warning
    reg         sys_set   = 1'b0, sys_clr = 1'b0;   // one-cycle requests from the dispatcher
    reg  [31:0] boot_cnt  = 32'd0;
    wire        boot_expired = boot_cnt[31] && !sys_seen;   // 18.7 s, until Copper first speaks
    always @(posedge clk_bus) begin
        if (bus_rst) begin
            sys_run   <= 1'b0;
            sys_run_q <= 1'b0;
            sys_seen  <= 1'b0;
            no_copper <= 1'b0;
            boot_cnt  <= 32'd0;
        end else begin
            sys_run_q <= sys_run;
            if (sys_set)      sys_run  <= 1'b1;
            else if (sys_clr) sys_run  <= 1'b0;
            if (sys_set || sys_clr) sys_seen <= 1'b1;
            if (!boot_cnt[31]) boot_cnt <= boot_cnt + 32'd1;
            no_copper <= (boot_cnt[31:29] != 3'd0) && !sys_seen;
        end
    end
    wire new_hold = sys_run_q && !sys_run;  // Copper asked to hold the CPU again

    // ---- cold-boot vector clear ----------------------------------------
    // $03F2-$03F4 hold the //e's warm-start vector: with it armed the ROM jumps
    // back into the old program instead of rescanning the slots, so a reset is
    // a warm start.  While the CPU is held, write zero over those three bytes
    // through the injected-cycle master the SoftCard already provides (the
    // Z-80 is reset while RESB is low, so the port is free).  The ROM's own
    // $03F2 test then fails and it cold-boots.
    localparam [2:0] CB_IDLE = 3'd0, CB_PARK = 3'd1, CB_ADDR = 3'd2,
                     CB_WAIT = 3'd3, CB_END  = 3'd4;
    reg        cb_master = 1'b0, cb_req = 1'b0, cb_we = 1'b0;
    reg [15:0] cb_addr = 16'h03F2;
    reg  [1:0] cb_i = 2'd0;
    reg  [2:0] cb_st = CB_IDLE;
    reg        cold_done = 1'b0;
    always @(posedge clk_bus) begin
        if (bus_rst || new_hold) begin
            cold_done <= 1'b0;
            cb_st     <= CB_IDLE;
            cb_master <= 1'b0;
            cb_req    <= 1'b0;
            cb_we     <= 1'b0;
            cb_i      <= 2'd0;
            cb_addr   <= 16'h03F2;
        end else case (cb_st)
            CB_IDLE:
                if (!resb && !cold_done) cb_st <= CB_PARK;
            CB_PARK:
                if (!dbg_phi2) begin               // take the bus on a PHI2 low
                    cb_master <= 1'b1;
                    cb_st     <= CB_ADDR;
                end
            CB_ADDR: begin
                cb_addr <= 16'h03F2 + {14'd0, cb_i};
                cb_we   <= 1'b1;
                cb_req  <= 1'b1;
                cb_st   <= CB_WAIT;
            end
            CB_WAIT:
                if (bus_ack) begin                 // the injected write ended
                    cb_req <= 1'b0;
                    if (cb_i == 2'd2) cb_st <= CB_END;
                    else begin cb_i <= cb_i + 2'd1; cb_st <= CB_ADDR; end
                end
            CB_END: begin
                cb_master <= 1'b0;
                cold_done <= 1'b1;
                cb_st     <= CB_IDLE;
            end
            default: cb_st <= CB_IDLE;
        endcase
    end

    // Held until the clear is done AND Copper has released it; the failsafe
    // releases the CPU even if either never happens.
    wire cpu_hold = !boot_expired && (!cold_done || !sys_run);
    // Release on a video frame boundary, as the IOU's power-on reset does.
    reg  vbl_q = 1'b0, run_ok = 1'b0;
    always @(posedge clk_bus) begin
        vbl_q <= vbl;
        if (bus_rst || cpu_hold) run_ok <= 1'b0;
        else if (vbl && !vbl_q)  run_ok <= 1'b1;
    end
    wire hold_cpu = cpu_hold || !run_ok;

    // Main RAM powers up random, like the //e's DRAM (BSRAM would be all $00).
    // Only the display windows can be filled now (phase S2): U11 is real SRAM,
    // so its ranges power up random on their own.
    // ponytail: fixed LFSR seed, so the same pattern every boot; aux keeps DDR3's contents.
    reg        ram_fill = 1'b1;
    reg [15:0] fill_cnt = 16'd0;
    reg [15:0] ram_lfsr = 16'hACE1;
    always @(posedge clk_bus) begin
        if (bus_rst) begin
            ram_fill <= 1'b1;
            fill_cnt <= 16'd0;
        end else if (fill_cnt == 16'hBFFF) begin
            ram_fill <= 1'b0;
        end else begin
            fill_cnt <= fill_cnt + 16'd1;
        end
        ram_lfsr <= {ram_lfsr[14:0], ram_lfsr[15] ^ ram_lfsr[13] ^ ram_lfsr[12] ^ ram_lfsr[10]};
    end

    reg [1:0]  btn_s = 2'b11;
    reg [19:0] btn_cnt = 20'd0;
    reg        btn_held = 1'b0;
    always @(posedge clk_bus) begin
        btn_s <= {btn_s[0], ~sw_reset};
        if (btn_s[1] == btn_held)  btn_cnt <= 20'd0;
        else if (&btn_cnt)         btn_held <= btn_s[1];
        else                       btn_cnt <= btn_cnt + 20'd1;
    end

    // ------------------------------------------- DDR3 interconnect & storage
    wire        ddr_ready, m_go, m_we, m_busy;
    wire [25:0] m_addr;
    wire [7:0]  rw_bank;
    wire [31:0] ddr_diag;
    wire [7:0]  m_wdata, m_rdata;

    wire        dsk_go, dsk_we, dsk_ack;
    wire [21:0] dsk_addr;
    wire [15:0] dsk_wdata, dsk_rdata;
    wire        dsk_fl_wr, dsk_fl_wr_drv;
    wire [10:0] dsk_fl_wr_blk;
    wire [7:0]  dsk_head;
    wire [7:0]  dsk_dbg_flags;

    wire        hd_go, hd_we, hd_ack;
    wire [1:0]  hd_be;
    wire [24:0] hd_addr;
    wire [15:0] hd_wdata, hd_rdata;
    wire        hd_wb_go, hd_wb_drv, hd_rb_go;
    wire [15:0] hd_wb_blk;

    wire        bus_hd_go, bus_hd_we, bus_hd_ack;
    wire [1:0]  bus_hd_be;
    wire [24:0] bus_hd_addr;
    wire [15:0] bus_hd_wdata;

    reg         spi_hd_go = 1'b0;
    reg         spi_hd_we = 1'b1;
    reg  [24:0] spi_hd_addr = 25'd0;
    reg  [15:0] spi_hd_wdata = 16'd0;
    reg         spi_hd_flush = 1'b0;

    // Registered (always equal to hd_sd_busy_reg || spi_hd_flush, see the end of the
    // SPI block): as a LUT it fanned out to ~60 mux bits and the placer parked it far
    // away, the clk_bus critical path in the gaming/gui builds.
    reg  hd_mux_sel = 1'b0;

    assign hd_go       = hd_mux_sel ? spi_hd_go    : bus_hd_go;
    assign hd_addr     = hd_mux_sel ? spi_hd_addr  : bus_hd_addr;
    assign hd_we       = hd_mux_sel ? spi_hd_we    : bus_hd_we;   // the SD side: whole words
    assign hd_be       = hd_mux_sel ? 2'b11        : bus_hd_be;
    assign hd_wdata    = hd_mux_sel ? spi_hd_wdata : bus_hd_wdata;
    // An HD chunk with the FB flag is splash framebuffer words, not a volume's.
    // Only while a chunk is written: the flags stay behind, and the HD write-back
    // read (0x39) also drives this port.
    wire   hd_fb       = spi_hd_flush && (spi_hd_flags & Q2E_HD_FLAG_FB) != 8'd0;
    wire        fb_fill_start;           // splash framebuffer lines: fb_video <-> ddr3_port
    wire [8:0]  fb_fill_line, fb_raddr;
    wire [31:0] fb_rdata;

    assign bus_hd_ack  = hd_mux_sel ? 1'b0 : hd_ack;
    wire   spi_hd_ack  = hd_mux_sel ? hd_ack : 1'b0;

    reg  [1:0]  hd_present_reg = 2'b00;
    reg  [1:0]  hd_ro_reg = 2'b00;
    reg  [15:0] hd_size0_reg = 16'd0;
    reg  [15:0] hd_size1_reg = 16'd0;
    reg         hd_sd_busy_reg = 1'b0;
    reg         hd_rb_ok_reg = 1'b1;

    reg         dsk_up_go = 1'b0;
    reg         dsk_up_drv = 1'b0;
    reg  [19:0] dsk_up_addr = 20'd0;
    reg  [7:0]  dsk_up_data = 8'd0;
    reg         dsk_up_last = 1'b0;
    reg         dsk_up_ro = 1'b0;
    reg         dsk_up_bad = 1'b0;
    wire        dsk_up_busy, dsk_up_done;

    // Copper reading a disk back (cmd 0x39): 16 words from DDR3 into ddr_rd_buf, which
    // the telemetry's data bytes then carry.  A slot 7 block only comes while Copper
    // is serving that block's write, so hd_sd_busy_reg already gives it the port.
    reg  [7:0]  ddr_rd_flags = 8'd0;
    reg  [23:0] ddr_rd_addr  = 24'd0;
    reg         ddr_rd_busy  = 1'b0;
    reg         ddr_rd_sel   = 1'b0;      // the data bytes are ddr_rd_buf, not the RAM capture
    reg  [3:0]  ddr_rd_i     = 4'd0;
    reg  [2:0]  ddr_rd_st    = 3'd0;
    reg  [15:0] ddr_rd_buf [0:15];
    reg         dsk_rb_go    = 1'b0;
    wire        dsk_rb_done;
    wire [15:0] dsk_rb_data;
    reg         blk_go       = 1'b0;
    reg  [25:0] blk_addr     = 26'd0;
    wire        blk_ack;
    wire [127:0] blk_rdata;
    reg  [127:0] blk_data_q  = 128'd0;
    reg  [2:0]  blk_copy_i   = 3'd0;
    reg  [1:0]  dsk_dirty    = 2'b00;     // written since Copper last cleared it
    reg         hd_wb_go_latched = 1'b0;

    wire [9:0]  pixel_x, pixel_y;
    wire [15:0] vram_addr, vid_fill_addr, cap_fill_addr;
    wire [7:0]  main_q, aux_q;
    wire [5:0]  vid_col, cap_col;
    wire        vid_fill_start, cap_fill_start, cap_line_busy, aux_fill_done;
    // A capture of aux RAM shares the display's line buffer.  The display's last line
    // uses it at v 431 and its next fill is at v 47, so a capture starts between those.
    wire        cap_window = (pixel_y >= 10'd434) || (pixel_y < 10'd40);
    wire        aux_fill_start = vid_fill_start | cap_fill_start;
    wire [15:0] aux_fill_addr  = cap_fill_start ? cap_fill_addr : vid_fill_addr;
    wire [5:0]  aux_col        = cap_line_busy ? cap_col : vid_col;

    // ---------------------------------------------------------- debugger
    // The run-control FSM (src/debug_ctrl.v) sits beside the bus the same way
    // the SoftCard does: it masters through a2_bus's injected-cycle path and
    // the dispatcher talks to it through the DBG_* command block.  RDY, NMIB
    // and the bus-master's BE/PHI2 gating are driven from its registers.
    wire        dbg_master, dbg_req, dbg_we, dbg_aux;
    wire [15:0] dbg_addr;
    wire [7:0]  dbg_wdata;
    wire        dbg_tramp_en, dbg_tramp_sel, dbg_go_w;
    wire [7:0]  dbg_tramp_byte;
    wire        dbg_phi2, dbg_ack, dbg_cmp_stb, dbg_rwb_q;
    wire        dbg_pin_ovr;
    wire [7:0]  dbg_pin_data;
    wire [15:0] dbg_a;
    wire [7:0]  dbg_rdata;
    wire        dbg_rdy_n, dbg_nmi_n;
    wire        dbg_st_parked, dbg_st_tramp, dbg_st_bp, dbg_st_trc;
    wire        dbg_st_halt, dbg_st_sync, dbg_st_act, dbg_st_en;
    wire [7:0]  dbg_pc_hi, dbg_pc_lo, dbg_regs_base;
    wire [63:0] dbg_regs_flat;
    wire [7:0]  dbg_peek_byte;
    wire [4:0]  dbg_peek_len;

    // Signals shared across debugger, softcard, SPI frame and bus capture
    wire        z80_master, z80_req;
    wire [15:0] z80_addr;
    wire        z80_we;
    wire [7:0]  z80_wdata;
    wire [7:0]  z80_rdata;
    // The injected-cycle master the bus sees: the SoftCard, or the cold-boot
    // vector clear while the CPU is held (the Z-80 is reset then, so the two
    // never overlap).
    wire        bus_master, bus_req, bus_we, bus_ack, vbl;
    wire [15:0] bus_addr;
    wire [7:0]  bus_wdata;

    wire [12:0] spi_tidx, spi_rx_i;
    wire        spi_start, spi_rx_stb, spi_done;
    wire [4:0]  cap_byte_idx = spi_tidx[5:0] - 6'd16;
    wire [7:0]  cap_byte_out;
    wire [7:0]  cap_dbg_flags, cap_dbg_val;
    reg         cap_req = 1'b0;
    reg  [15:0] cap_addr = 16'd0;
    reg         cap_aux = 1'b0;

    wire        sram_a16_i;

    wire [3:0]  dbg_peek_idx = cap_byte_idx[3:0] - Q2E_TEL_DBG_PEEK[3:0];
    // trace ring drain: one tick per SPI frame, the window's byte index for
    // the trace RAM, and the trace-layout window byte
    wire        dbg_last_stb, dbg_held_tap, dbg_trace_tel;
    wire [7:0]  dbg_trace_byte;
    // The trace data byte, assembled from registered copies only (design 6.1):
    // reads answer from d_pin_r through the debug pin override (d_pin_r is
    // the registered d_out copy that keeps pad loads off d_out), writes from
    // the pins, both sampled at io_last.  dbg_rwb_q is stable until the next
    // low tick, so it selects a tick later too.
    reg  [7:0]  dbg_d_rd = 8'h00, dbg_d_wr = 8'h00;
    always @(posedge clk_bus)
        if (dbg_last_stb) begin
            dbg_d_rd <= dbg_pin_ovr ? dbg_pin_data : d_pin_r;
            dbg_d_wr <= d;
        end
    wire [7:0]  dbg_d_tap_w = dbg_rwb_q ? dbg_d_rd : dbg_d_wr;
    reg         dbg_cmd_stb = 1'b0;
    reg  [7:0]  dbg_cmd_op  = 8'h00;
    reg  [7:0]  dbg_b1 = 8'h00, dbg_b2 = 8'h00, dbg_b3 = 8'h00, dbg_b4 = 8'h00;
    reg  [63:0] dbg_poke_data = 64'd0;
    reg         dbg_tel_sel = 1'b0;    // the telemetry capture window shows the debug stream
    reg  [7:0]  dbg_win_q = 8'h00;
    reg  [7:0]  dbg_seq = 8'h00;       // DBG command sequence, for acking a frame
    always @(posedge clk_bus)
        if (dbg_cmd_stb) dbg_seq <= dbg_seq + 8'd1;

    debug_ctrl u_dbg (
        .clk(clk_bus), .rst(bus_rst || !resb), .sync(sync), .alt_master(z80_master),
        .cmd_stb(dbg_cmd_stb), .cmd_op(dbg_cmd_op),
        .cmd_b1(dbg_b1), .cmd_b2(dbg_b2), .cmd_b3(dbg_b3), .cmd_b4(dbg_b4),
        .cmd_poke_data(dbg_poke_data),
        .cmp_stb(dbg_cmp_stb), .cmp_a(dbg_a), .cmp_rwb(dbg_rwb_q), .dbg_phi2(dbg_phi2),
        .dbg_last_stb(dbg_last_stb), .dbg_d(dbg_d_tap_w), .dbg_held(dbg_held_tap),
        .bus_ack(dbg_ack), .bus_rdata(dbg_rdata),
        .dbg_master(dbg_master), .dbg_req(dbg_req), .dbg_addr(dbg_addr),
        .dbg_we(dbg_we), .dbg_wdata(dbg_wdata), .dbg_aux(dbg_aux),
        .tramp_en(dbg_tramp_en), .tramp_sel(dbg_tramp_sel), .tramp_byte(dbg_tramp_byte),
        .dbg_go(dbg_go_w),
        .rdy_n(dbg_rdy_n), .nmi_n(dbg_nmi_n),
        .st_parked(dbg_st_parked), .st_tramp_wait(dbg_st_tramp),
        .st_bp_hit(dbg_st_bp), .st_trace_arm(dbg_st_trc),
        .st_rdy_n(dbg_st_halt), .st_sync_q(dbg_st_sync),
        .st_cpu_active(dbg_st_act), .st_dbg_en(dbg_st_en),
        .pc_hi(dbg_pc_hi), .pc_lo(dbg_pc_lo), .regs_base(dbg_regs_base),
        .regs_flat(dbg_regs_flat), .peek_idx(dbg_peek_idx),
        .peek_byte(dbg_peek_byte), .peek_len(dbg_peek_len),
        .frame_tick(spi_start), .win_idx(cap_byte_idx),
        .trace_tel(dbg_trace_tel), .trace_byte(dbg_trace_byte)
    );

    // the debug-mode telemetry window (indices from CAP_DATA_START, q2e_protocol.vh)
    always @(posedge clk_bus) begin
        case (cap_byte_idx)
            Q2E_TEL_DBG_STATUS:      dbg_win_q <= {dbg_st_parked, dbg_st_tramp, dbg_st_bp, dbg_st_trc,
                                                   dbg_st_halt, dbg_st_sync, dbg_st_act, dbg_st_en};
            Q2E_TEL_DBG_PC_HI:       dbg_win_q <= dbg_pc_hi;
            Q2E_TEL_DBG_PC_LO:       dbg_win_q <= dbg_pc_lo;
            Q2E_TEL_DBG_REGS_BASE:   dbg_win_q <= dbg_regs_base;
            Q2E_TEL_DBG_REGS + 6'd0: dbg_win_q <= dbg_regs_flat[7:0];
            Q2E_TEL_DBG_REGS + 6'd1: dbg_win_q <= dbg_regs_flat[15:8];
            Q2E_TEL_DBG_REGS + 6'd2: dbg_win_q <= dbg_regs_flat[23:16];
            Q2E_TEL_DBG_REGS + 6'd3: dbg_win_q <= dbg_regs_flat[31:24];
            Q2E_TEL_DBG_REGS + 6'd4: dbg_win_q <= dbg_regs_flat[39:32];
            Q2E_TEL_DBG_REGS + 6'd5: dbg_win_q <= dbg_regs_flat[47:40];
            Q2E_TEL_DBG_REGS + 6'd6: dbg_win_q <= dbg_regs_flat[55:48];
            Q2E_TEL_DBG_REGS + 6'd7: dbg_win_q <= dbg_regs_flat[63:56];
            // the 16 peek bytes come from debug_ctrl's distributed RAM, one
            // byte per telemetry slot (registered read)
            Q2E_TEL_DBG_PEEK_LEN:    dbg_win_q <= {3'b000, dbg_peek_len};
            Q2E_TEL_DBG_TRACE_ARM:   dbg_win_q <= {7'b0000000, dbg_st_trc};
            Q2E_TEL_DBG_SEQ:         dbg_win_q <= dbg_seq;
            default: begin
                if (cap_byte_idx >= Q2E_TEL_DBG_PEEK && cap_byte_idx <= Q2E_TEL_DBG_PEEK + 6'd15)
                    dbg_win_q <= dbg_peek_byte;
                else
                    dbg_win_q <= 8'h00;
            end
        endcase
    end

    wire        pcpi_go, pcpi_we, pcpi_ack;
    wire [15:0] pcpi_addr;
    wire [7:0]  pcpi_wdata, pcpi_rdata;

    ddr3_port u_ddr (
        .clk27(clk27), .clk(clk_bus), .ready(ddr_ready),
        .go(m_go), .we(m_we), .addr(m_addr), .wdata(m_wdata), .busy(m_busy), .rdata(m_rdata),
        .vclk(clk_pixel), .fill_start(aux_fill_start), .fill_addr(aux_fill_addr),
        .vcol(aux_col), .vdata(aux_q), .fill_done(aux_fill_done),
        .dsk_go(dsk_go), .dsk_addr(dsk_addr), .dsk_we(dsk_we), .dsk_wdata(dsk_wdata),
        .dsk_rdata(dsk_rdata), .dsk_ack(dsk_ack),
        .hd_go(hd_go), .hd_addr(hd_addr), .hd_we(hd_we), .hd_be(hd_be),
        .hd_wdata(hd_wdata), .hd_rdata(hd_rdata), .hd_ack(hd_ack), .hd_fb(hd_fb),
        .fb_fill_start(fb_fill_start), .fb_fill_line(fb_fill_line),
        .fb_raddr(fb_raddr), .fb_rdata(fb_rdata),
        .blk_go(blk_go), .blk_addr(blk_addr), .blk_rdata(blk_rdata), .blk_ack(blk_ack),
        .pcpi_go(pcpi_go), .pcpi_addr(pcpi_addr), .pcpi_we(pcpi_we),
        .pcpi_wdata(pcpi_wdata), .pcpi_rdata(pcpi_rdata), .pcpi_ack(pcpi_ack),
        .diag(ddr_diag),
        .DDR3_DQ(DDR3_DQ), .DDR3_DQS(DDR3_DQS), .DDR3_DQS_n(DDR3_DQS_n), .DDR3_A(DDR3_A),
        .DDR3_BA(DDR3_BA), .DDR3_nCS(DDR3_nCS), .DDR3_nRAS(DDR3_nRAS), .DDR3_nCAS(DDR3_nCAS),
        .DDR3_nWE(DDR3_nWE), .DDR3_CK(DDR3_CK), .DDR3_CK_n(DDR3_CK_n), .DDR3_CKE(DDR3_CKE),
        .DDR3_nRESET(DDR3_nRESET), .DDR3_ODT(DDR3_ODT), .DDR3_DM(DDR3_DM)
    );

    // -------------------------------------------------------- 65C02 bus
    wire [7:0] d_out;
    wire       d_oe;
    wire       text_mode, mixed_mode, page2, hires_mode, col80, altchar, dhires, store80, spkr;
    wire       mb_ce_psg;
    wire [15:0] mb_left, mb_right;
    wire signed [15:0] dsk_audio;

    wire        key_stb;
    wire [7:0]  key_byte;
    wire        kbd_strobe_sig;
    wire [7:0]  kbd_data_sig;
    wire        akd_sig;

    // Slot DMA / Bus-Master channel (e.g. Z-80 SoftCard inside a2_slots)
    wire        sc_hit;
    wire        slot_nmi;

    // What the bus actually sees: the SoftCard's master, or the cold-boot
    // clear (which writes $03F2-$03F4 = 0 while the CPU is held).
    assign bus_master = z80_master | cb_master;
    assign bus_req    = cb_master ? cb_req   : z80_req;
    assign bus_addr   = cb_master ? cb_addr  : z80_addr;
    assign bus_we     = cb_master ? cb_we    : z80_we;
    assign bus_wdata  = cb_master ? 8'h00    : z80_wdata;

    // The floppy readback word: ddr_rd_addr + ddr_rd_i is registered every
    // clk (the input_controller paddle-multiply pattern) so the adder does
    // not sit in the port path into disk2_store's dsk_addr decode -- the
    // audit's clk_bus paths 9/11.  disk2_store only samples rb_word after
    // dsk_rb_go rises, so a registered copy is always in time.
    reg  [18:0] dsk_rb_word_q = 19'd0;
    always @(posedge clk_bus)
        dsk_rb_word_q <= ddr_rd_addr[18:0] + {15'd0, ddr_rd_i};

    reg         splash_we = 1'b0;
    reg  [15:0] splash_addr = 16'd0;
    reg  [7:0]  splash_data = 8'd0;
    reg  [5:0]  splash_left = 6'd0;
    reg         rom_stage_we = 1'b0;
    reg  [7:0]  rom_stage_id = 8'd0;
    reg  [15:0] rom_stage_addr = 16'd0;
    reg  [7:0]  rom_stage_data = 8'd0;
    reg  [5:0]  rom_stage_left = 6'd0;
    reg         splash_gfx = 1'b0;   // show mixed hi-res until the CPU runs (soft switches need the CPU)
    reg         fb_on = 1'b0;        // show the 720 x 480 splash framebuffer until the CPU runs
    reg         pal_we = 1'b0;       // splash palette write (0x46)
    reg  [7:0]  pal_idx = 8'd0;
    reg         pal_ld  = 1'b0;
    reg  [23:0] pal_rgb = 24'd0;
    reg  [1:0]  pal_ch = 2'd0;       // which of r, g, b the next byte is
    reg  [5:0]  pal_left = 6'd0;     // entries still to come in this frame
    // HDMI video setting (0x43). Set only at configuration and by Copper: no reset
    // term, so Ctrl-Reset keeps the picture. Decoded on the clk_pixel side, after the
    // synchroniser: clk_bus has no slack to spare, clk_pixel has ~17 ns.
    reg  [4:0]  vcfg = 5'd0;
    reg  [2:0]  acfg = Q2E_ACFG_DEFAULT[2:0];
    // CPU speed (0x49).  Like vcfg/acfg: set only by Copper, no reset term, so
    // Ctrl-Reset keeps the machine speed.  Default 1.023 MHz, so an image that
    // is never told otherwise behaves exactly as before.
    reg  [1:0]  spd_cfg = Q2E_SPD_1M[1:0];
    reg         slow_disk = 1'b1;
    // RamWorks III size (0x4A).  Default 16 MB (full 256 banks).
    // Decoded in its own tiny block so the main spi_cmd priority chain is untouched.
    reg  [2:0]  ram_cfg = Q2E_RAM_16M[2:0];
    always @(posedge clk_bus)
        if (rx_stb_d && rx_idx_d == 6'd1 && spi_cmd == Q2E_CMD_RAM_CFG)
            ram_cfg <= rx_byte_d[2:0];
    reg         rtc_sync_stb = 1'b0;
    reg  [63:0] rtc_sync_data = 64'd0;
    reg  [7:0]  rtc_sync_ack = 8'd0;
    wire [63:0] rtc_bcd;
    wire [7:0]  rtc_wr_seq;

    // Super Serial Card (slot 1): Copper's byte pipe and the modem lines
    wire        ssc_tx_empty, ssc_attn, ssc_rx_full;
    wire        slot_irq;
    wire [7:0]  ssc_win_data, ssc_status, ssc_cmd, ssc_ctrl;
    wire [5:0]  ssc_win_count;
    reg         ssc_rx_push = 1'b0, ssc_attn_ack = 1'b0, ssc_win_load = 1'b0;
    reg  [7:0]  ssc_rx_data = 8'h00;
    reg  [7:0]  ssc_tx_count = 8'h00;
    reg         ssc_dcd = 1'b0, ssc_dsr = 1'b1;   // a modem's DSR is high from power-up
    reg         ssc_tel_sel = 1'b0;   // the telemetry window shows the 0x61 answer
    wire [5:0]  ssc_win_off  = spi_tidx[5:0] - Q2E_TEL_OFF_CAP_DATA_START;
    wire [5:0]  ssc_win_idx6 = ssc_win_off - Q2E_SSC_WIN_DATA;
    wire [4:0]  ssc_win_idx  = ssc_win_idx6[4:0];
    wire [7:0]  ssc_win_byte =
        (ssc_win_off == Q2E_SSC_WIN_COUNT)  ? {2'b00, ssc_win_count} :
        (ssc_win_off == Q2E_SSC_WIN_STATUS) ? ssc_status :
        (ssc_win_off == Q2E_SSC_WIN_CMD)    ? ssc_cmd :
        (ssc_win_off == Q2E_SSC_WIN_CTRL)   ? ssc_ctrl :
                                              ssc_win_data;

    wire        prn_has_data;
    wire [7:0]  prn_win_data;
    wire [4:0]  prn_win_count;
    reg         prn_win_load = 1'b0;
    reg         prn_tel_sel  = 1'b0;
    wire [5:0]  prn_win_off  = spi_tidx[5:0] - Q2E_TEL_OFF_CAP_DATA_START;
    wire [4:0]  prn_win_idx  = (prn_win_off > 6'd0) ? (prn_win_off[4:0] - 5'd1) : 5'd0;
    wire [7:0]  prn_win_byte = (prn_win_off == 6'd0) ? {3'b000, prn_win_count} : prn_win_data;

    reg cpu_run_q = 1'b0;
    always @(posedge clk_bus) cpu_run_q <= por_done && !btn_held && ddr_ready;

    a2_bus u_bus (
        .clk(clk_bus), .rst(bus_rst),
        .cpu_run(cpu_run_q),
        .hold_cpu(hold_cpu),
        .vbl(vbl),
        .splash_we(splash_we || ram_fill),
        .splash_addr(ram_fill ? fill_cnt : splash_addr),
        .splash_data(ram_fill ? ram_lfsr[7:0] : splash_data),
        .rom_stage_we(rom_stage_we),
        .rom_stage_id(rom_stage_id),
        .rom_stage_addr(rom_stage_addr),
        .rom_stage_data(rom_stage_data),
        .speed({slow_disk, spd_cfg}),       // Q2E_CMD_SPEED_CFG: {slow while the drive runs, rate}
        .rw_cfg(ram_cfg),                   // Q2E_CMD_RAM_CFG: RamWorks III size (0=64KB..6=16MB)
        .a_in(a), .d_in(d), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
        .phi2(phi2), .resb(resb),
        .sc_hit(sc_hit),
        .z80_master(bus_master), .z80_req(bus_req), .z80_addr(bus_addr),
        .z80_we(bus_we), .z80_wdata(bus_wdata),
        .z80_ack(bus_ack), .z80_rdata(z80_rdata),
        .key_stb(key_stb), .key_byte(key_byte),
        .kbd_strobe_out(kbd_strobe_sig), .kbd_data_out(kbd_data_sig), .akd_out(akd_sig),
        .cap_req(cap_req), .cap_addr(cap_addr), .cap_byte_idx(cap_byte_idx),
        .cap_byte_out(cap_byte_out),
        .cap_dbg_flags(cap_dbg_flags), .cap_dbg_val(cap_dbg_val),
        .cap_aux(cap_aux), .cap_window(cap_window), .cap_fill_start(cap_fill_start),
        .fill_done(aux_fill_done),
        .cap_fill_addr(cap_fill_addr), .cap_line_busy(cap_line_busy), .cap_col(cap_col),
        .cap_aux_data(aux_q),
        .vclk(clk_pixel), .vaddr(vram_addr), .vdata(main_q),
        .m_go(m_go), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .m_busy(m_busy), .m_rdata(m_rdata), .rw_bank(rw_bank),
        .text_mode(text_mode), .mixed_mode(mixed_mode), .page2(page2),
        .hires_mode(hires_mode), .col80(col80), .altchar(altchar),
        .dhires(dhires), .store80(store80), .spkr(spkr),
        .mb_ce_psg(mb_ce_psg), .mb_left(mb_left), .mb_right(mb_right),
        .dsk_audio(dsk_audio),
        .hd_present(hd_present_reg),
        .hd_ro(hd_ro_reg),
        .hd_size0(hd_size0_reg),
        .hd_size1(hd_size1_reg),
        .hd_go(bus_hd_go),
        .hd_addr(bus_hd_addr),
        .hd_we(bus_hd_we),
        .hd_be(bus_hd_be),
        .hd_wdata(bus_hd_wdata),
        .hd_rdata(hd_rdata),
        .hd_ack(bus_hd_ack),
        .hd_wb_go(hd_wb_go),
        .hd_wb_drv(hd_wb_drv),
        .hd_wb_blk(hd_wb_blk),
        .hd_rb_go(hd_rb_go),
        .hd_rb_ok(hd_rb_ok_reg),
        .hd_sd_busy(hd_sd_busy_reg),
        .hd_port_busy(hd_mux_sel),
        .dsk_go(dsk_go),
        .dsk_addr(dsk_addr),
        .dsk_we(dsk_we),
        .dsk_wdata(dsk_wdata),
        .dsk_rdata(dsk_rdata),
        .dsk_ack(dsk_ack),
        .pcpi_go(pcpi_go),
        .pcpi_addr(pcpi_addr),
        .pcpi_we(pcpi_we),
        .pcpi_wdata(pcpi_wdata),
        .pcpi_rdata(pcpi_rdata),
        .pcpi_ack(pcpi_ack),
        .dsk_fl_wr(dsk_fl_wr),
        .dsk_fl_wr_drv(dsk_fl_wr_drv),
        .dsk_fl_wr_blk(dsk_fl_wr_blk),
        .dsk_up_go(dsk_up_go),
        .dsk_up_drv(dsk_up_drv),
        .dsk_up_addr(dsk_up_addr),
        .dsk_up_data(dsk_up_data),
        .dsk_up_last(dsk_up_last),
        .dsk_up_ro(dsk_up_ro),
        .dsk_up_bad(dsk_up_bad),
        .dsk_up_busy(dsk_up_busy),
        .dsk_rb_go(dsk_rb_go),
        .dsk_rb_drive(ddr_rd_flags[0]),
        .dsk_rb_word(dsk_rb_word_q),
        .dsk_rb_done(dsk_rb_done),
        .dsk_rb_data(dsk_rb_data),
        .dsk_up_done(dsk_up_done),
        .dsk_head(dsk_head),
        .dsk_dbg_flags(dsk_dbg_flags),
        .dbg_master(dbg_master),
        .dbg_req(dbg_req),
        .dbg_addr(dbg_addr),
        .dbg_we(dbg_we),
        .dbg_wdata(dbg_wdata),
        .dbg_aux(dbg_aux),
        .dbg_tramp_sel(dbg_tramp_sel),
        .dbg_tramp_byte(dbg_tramp_byte),
        .dbg_go(dbg_go_w),
        .dbg_phi2(dbg_phi2),
        .dbg_ack(dbg_ack),
        .dbg_rdata(dbg_rdata),
        .dbg_cmp_stb(dbg_cmp_stb),
        .dbg_a(dbg_a),
        .dbg_rwb(dbg_rwb_q),
        .dbg_last_stb(dbg_last_stb),
        .dbg_held(dbg_held_tap),
        .dbg_pin_ovr(dbg_pin_ovr),
        .dbg_pin_data(dbg_pin_data),
        .rtc_sync_stb(rtc_sync_stb),
        .rtc_sync_data(rtc_sync_data),
        .rtc_sync_ack(rtc_sync_ack),
        .rtc_bcd(rtc_bcd),
        .rtc_wr_seq(rtc_wr_seq),
        .ssc_rx_push(ssc_rx_push),
        .ssc_rx_data(ssc_rx_data),
        .ssc_rx_full(ssc_rx_full),
        .ssc_dcd(ssc_dcd),
        .ssc_dsr(ssc_dsr),
        .ssc_attn_ack(ssc_attn_ack),
        .ssc_win_load(ssc_win_load),
        .ssc_win_idx(ssc_win_idx),
        .ssc_win_data(ssc_win_data),
        .ssc_win_count(ssc_win_count),
        .ssc_status(ssc_status),
        .ssc_cmd(ssc_cmd),
        .ssc_ctrl(ssc_ctrl),
        .ssc_tx_empty(ssc_tx_empty),
        .ssc_attn(ssc_attn),
        .prn_has_data(prn_has_data),
        .prn_win_load(prn_win_load),
        .prn_win_idx(prn_win_idx),
        .prn_win_data(prn_win_data),
        .prn_win_count(prn_win_count),
        .slot_irq(slot_irq),
        .slot_nmi(slot_nmi),
        .slot_dma_master(z80_master),
        .slot_dma_req(z80_req),
        .slot_dma_addr(z80_addr),
        .slot_dma_we(z80_we),
        .slot_dma_wdata(z80_wdata),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16_i)
    );

    // Debugger overrides (trampoline /  / DMA write data) ride the PIN
    // mux only, so the timing-critical d_out chain keeps its pre-debug shape.
    // The pin driver gets its own registered copy of d_out: otherwise d_out's
    // placement is pulled toward the die edge by the pad loads and the
    // SoftCard's rdata_q (which also reads d_out) loses its routing.  One
    // clk_bus tick of extra read latency is harmless at <= 1.023 MHz (the CPU
    // samples at the PHI2 fall, ~480 ns later) and the Z-80's internal
    // z80_rdata path stays on d_out.
    reg [7:0] d_pin_r = 8'h00;
    always @(posedge clk_bus) d_pin_r <= d_out;
    assign d       = d_oe ? (dbg_pin_ovr ? dbg_pin_data : d_pin_r) : 8'bz;
    // Bus-master cycles (Z80 SoftCard) put the Z80's address on the bus, so the
    // SRAM, the slots and the expansion connector all see it; otherwise the CPU
    // drives A and the FPGA must stay off it.
    // Debug DMA drives A too: U11's address pins are wired to the CPU bus
    // (machine_ram.v header), and BE low has floated the 65C02, so without
    // this the part would see a floating address.
    assign a       = bus_master ? bus_addr :        // SoftCard, or the cold-boot vector clear
                     dbg_master ? dbg_addr : 16'bz;
    // The debugger's injected cycles drive RWB; the SoftCard leaves it
    // floating (U11 is strobed by the FPGA either way), but a DMA cycle's
    // direction belongs on the bus for anything that decodes it.
    assign rwb     = dbg_master ? !dbg_we : 1'bz;
    // U11 holds the language-card RAM (src/a2_bus.v -> src/machine_ram.v)
    assign a16     = sram_a16_i;
    assign be      = bus_master ? 1'b0 :             // SoftCard or cold-boot clear: float the 65C02
                     dbg_master ? 1'b0 :             // debug DMA: float the 65C02 (design 4.3)
                     bus_locked ? 1'b1 : 1'bz;   // 10k pull-up on the board; see parked outputs
    // RDY is the debugger's halt line now: released (high) while running,
    // asserted low by debug_ctrl for halt/step/watchpoint.  The SoftCard
    // constraint below still stands: debug_ctrl refuses every halt and DMA
    // while z80_master, so RDY can never clamp a SoftCard handoff's store to
    // $C500 (low at the PHI2 fall that ends the 6502's store to $C500 stalls
    // that cycle, so the store repeats on resume and restarts the Z80 forever).
    assign rdy     = dbg_rdy_n;             // open drain: released when high
    assign irqb    = !slot_irq;             // open drain: every card's IRQ, ORed in a2_slots
    assign nmib    = dbg_nmi_n & ~slot_nmi;

    // video_generator latches its byte 2 clocks after it presents the address
    reg [7:0] vram_data, aux_data;
    always @(posedge clk_pixel) begin
        vram_data <= main_q;
        aux_data  <= aux_q;
    end

    reg [7:0] char_rom [0:4095];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/apple2e_char.hex", char_rom);
`endif
    wire [11:0] char_rom_addr;
    reg  [7:0]  char_rom_data;
    always @(posedge clk_bus) begin
        if (rom_stage_we && (rom_stage_id == Q2E_ROM_ID_CHAR))
            char_rom[rom_stage_addr[11:0]] <= rom_stage_data;
    end
    always @(posedge clk_pixel) char_rom_data <= char_rom[char_rom_addr];

    // ------------------------------------------------------------- video
    reg [7:0] hdmi_rst_cnt = 8'd0;
    wire      hdmi_rst_n = hdmi_rst_cnt[7];
    always @(posedge clk_pixel or negedge pix_locked)
        if (!pix_locked)      hdmi_rst_cnt <= 8'd0;
        else if (!hdmi_rst_n) hdmi_rst_cnt <= hdmi_rst_cnt + 8'd1;

    // Soft switches are levels from clk_bus: two flops each. vcfg (bits 13:9) is
    // outside the splash mux, so the splash shows the chosen video mode too. It is
    // quasi-static: a change can show one pixel of a mixed setting.
    reg [13:0] sw_s1, sw_s2;
    always @(posedge clk_pixel) begin
        sw_s1 <= {vcfg, splash_gfx ? {btn_held, 8'b01010000}
                                   : {btn_held, text_mode, mixed_mode, page2, hires_mode, col80, altchar, dhires, store80}};
        sw_s2 <= sw_s1;
    end
    wire v_bars = sw_s2[8];
    wire v_text = sw_s2[7], v_mixed = sw_s2[6], v_page2 = sw_s2[5], v_hires = sw_s2[4];
    wire v_col80 = sw_s2[3], v_altchar = sw_s2[2], v_dhires = sw_s2[1], v_store80 = sw_s2[0];
    reg  [4:0] vdec = 5'd0;                       // {scanl, mon_mode, color_tv}
    always @(posedge clk_pixel) vdec <= vcfg_decode(sw_s2[13:9]);
    wire       v_color_tv = vdec[0];
    wire [1:0] v_mon_mode = vdec[2:1];
    wire [1:0] v_scanl    = vdec[4:3];

    reg  [3:0] flash_frames = 4'd0;
    reg        flash_clk = 1'b0;
    always @(posedge clk_pixel)
        if (pixel_x == 10'd0 && pixel_y == 10'd0) begin
            flash_frames <= flash_frames + 4'd1;
            if (flash_frames == 4'd15) flash_clk <= ~flash_clk;
        end

    wire [7:0] vid_r, vid_g, vid_b;
    video_generator u_video (
        .clk_pixel(clk_pixel), .reset(~hdmi_rst_n), .flash_clk(flash_clk),
        .h_cnt(pixel_x + 10'd1), .v_cnt(pixel_y),
        .text_mode(v_text), .mixed_mode(v_mixed), .page2(v_page2), .hires_mode(v_hires),
        .col80(v_col80), .dhires(v_dhires), .altchar(v_altchar), .store80(v_store80),
        .color_tv(v_color_tv), .scanlines(v_scanl), .mon_mode(v_mon_mode),   // 0x43 setting
        .vram_addr(vram_addr), .vram_data(vram_data), .aux_data(aux_data),
        .aux_col(vid_col), .aux_fill_addr(vid_fill_addr), .aux_fill_start(vid_fill_start),
        .char_rom_addr(char_rom_addr), .char_rom_data(char_rom_data),
        .red(vid_r), .green(vid_g), .blue(vid_b)
    );

    // The splash framebuffer (fb_video.v): fb_on is a level from clk_bus.
    reg  [1:0]  fb_on_s = 2'd0;
    always @(posedge clk_pixel) fb_on_s <= {fb_on_s[0], fb_on};
    wire        v_fb = fb_on_s[1];
    wire [23:0] fb_rgb;
    fb_video u_fb (
        .clk_pixel(clk_pixel), .on(v_fb), .pixel_x(pixel_x), .pixel_y(pixel_y),
        .fill_start(fb_fill_start), .fill_line(fb_fill_line),
        .raddr(fb_raddr), .rdata(fb_rdata),
        .clk_bus(clk_bus), .pal_we(pal_we), .pal_idx(pal_idx), .pal_rgb(pal_rgb),
        .rgb(fb_rgb)
    );

    wire [23:0] bar_rgb;
    colorbar_gen u_colorbar (
        .clk_pixel(clk_pixel), .reset(~hdmi_rst_n), .x(pixel_x), .y(pixel_y), .rgb(bar_rgb)
    );

    // Standalone HDMI warning when Copper (ESP32) never answers (~4.7 s after boot).
    reg  [1:0]  no_copper_s = 2'd0;
    always @(posedge clk_pixel) no_copper_s <= {no_copper_s[0], no_copper};
    wire        v_warn = no_copper_s[1];
    wire [23:0] warn_rgb;
    copper_warn u_copper_warn (
        .clk_pixel(clk_pixel), .x(pixel_x), .y(pixel_y), .flash_clk(flash_clk),
        .rgb(warn_rgb)
    );

    // ------------------------------------------------------- HDMI audio
    // ponytail: fixed gains; PRD 7.3's volumes have no control surface (OSD is a non-goal).
    wire signed [15:0] mix_l, mix_r;
    reg         aud_tgl = 1'b0, aud_valid = 1'b0;
    reg  [15:0] aud_l = 16'd0, aud_r = 16'd0;
    wire        aud_stb, i2s_bck_w, i2s_lrck_w, i2s_din_w;

    audio_mix u_audio_mix (
        .clk(clk_bus), .ce(mb_ce_psg), .spkr(spkr),
        .mb_left(mb_left), .mb_right(mb_right),
        .dsk_audio(acfg[0] ? dsk_audio : 16'sd0),
        .sample_tgl(aud_tgl), .left(mix_l), .right(mix_r)
    );

    reg [2:0] acfg_p1 = 3'b111, acfg_p2 = 3'b111;
    always @(posedge clk_pixel) begin
        acfg_p1 <= acfg;
        acfg_p2 <= acfg_p1;
    end

    // mix_l/r change only just after aud_tgl flips, so they are 20 us stable here.
    // The crossing is clk_bus -> clk_pixel through one register, with no synchroniser
    // and by design: aud_tgl is this domain's own request, and the bus side cannot
    // touch mix until 2-3 bus clocks after it, so the value is long settled when this
    // samples it.  audio_mix.v uses a proper 3-flop chain on aud_tgl in the other
    // direction; that is the only edge that needs one.  Adding flops here would only
    // delay the sample and shift the audio against the video.
    always @(posedge clk_pixel) begin
        aud_valid <= aud_stb;
        if (aud_stb) begin
            aud_l   <= mix_l;
            aud_r   <= mix_r;
            aud_tgl <= ~aud_tgl;
        end
    end

    i2s_tx u_i2s (
        .clk(clk_pixel), .l(acfg_p2[1] ? aud_l : 16'd0), .r(acfg_p2[1] ? aud_r : 16'd0), .stb(aud_stb),
        .bck(i2s_bck_w), .lrck(i2s_lrck_w), .din(i2s_din_w)
    );

    wire [29:0] tmds;
    hdmi_tx #(.RGB_QUANT(2'b10)) u_hdmi (
        .clk_pixel(clk_pixel), .rst_n(hdmi_rst_n),
        .pixel_x(pixel_x), .pixel_y(pixel_y),
        .video_rgb(v_bars ? bar_rgb : v_fb ? fb_rgb : v_warn ? warn_rgb : {vid_r, vid_g, vid_b}),
        .audio_valid(aud_valid),
        .audio_l(acfg_p2[2] ? aud_l : 16'd0),
        .audio_r(acfg_p2[2] ? aud_r : 16'd0),
        .tmds(tmds)
    );

    wire [39:0] sym = {10'b0000011111, tmds};   // lane 3: the TMDS clock
    wire [3:0]  ser;
    genvar lane;
    generate
        for (lane = 0; lane < 4; lane = lane + 1) begin : g_tmds_lane
            OSER10 #(.GSREN("false"), .LSREN("true")) u_ser (
                .D0(sym[10*lane+0]), .D1(sym[10*lane+1]), .D2(sym[10*lane+2]),
                .D3(sym[10*lane+3]), .D4(sym[10*lane+4]), .D5(sym[10*lane+5]),
                .D6(sym[10*lane+6]), .D7(sym[10*lane+7]), .D8(sym[10*lane+8]),
                .D9(sym[10*lane+9]),
                .PCLK(clk_pixel), .FCLK(clk_tmds), .RESET(~hdmi_rst_n), .Q(ser[lane])
            );
        end
    endgenerate
    TLVDS_OBUF u_tmds_d0 (.I(ser[0]), .O(tmds_d0_p), .OB(tmds_d0_n));
    TLVDS_OBUF u_tmds_d1 (.I(ser[1]), .O(tmds_d1_p), .OB(tmds_d1_n));
    TLVDS_OBUF u_tmds_d2 (.I(ser[2]), .O(tmds_d2_p), .OB(tmds_d2_n));
    TLVDS_OBUF u_tmds_clk(.I(ser[3]), .O(tmds_clk_p), .OB(tmds_clk_n));

    // ----------------------------------------------------- Copper SPI link
    wire        spi_cs_w, spi_mosi_w, spi_sck_w;
    wire [7:0]  spi_rxd;
    reg         spi_key_stb = 1'b0;
    reg  [7:0]  spi_key_byte = 8'h00;

    assign key_stb  = spi_key_stb;
    assign key_byte = spi_key_byte;

    reg [7:0]  spi_cmd = 8'd0;
    reg        spi_hd_drv = 1'b0;
    reg [15:0] spi_hd_blk = 16'd0;
    reg [7:0]  spi_hd_word_off = 8'd0;
    reg [7:0]  spi_hd_word_cnt = 8'd0;
    reg [7:0]  spi_hd_flags = 8'd0;
    reg [15:0] spi_hd_buf [0:31];
    reg [7:0]  spi_hd_flush_i = 8'd0;
    reg [1:0]  spi_hd_flush_st = 2'd0;

    reg        hd_rb_go_latched = 1'b0;
    reg        hd_rb_drv_latched = 1'b0;
    reg [15:0] hd_rb_blk_latched = 16'd0;

    reg [19:0] dsk_up_base = 20'd0;
    reg [7:0]  dsk_up_cnt = 8'd0;
    reg [7:0]  dsk_up_flags = 8'd0;
    reg [7:0]  dsk_buf [0:63];
    reg        dsk_flush = 1'b0;
    reg [7:0]  dsk_flush_len = 8'd0;
    reg [7:0]  dsk_flush_i = 8'd0;
    reg [1:0]  dsk_flush_st = 2'd0;

    // Per-block floppy dirty bitmap (4,096 bits = 2 drives x 2,048 blocks = 256 x 16-bit)
    // Single-port distributed RAM (0 BSRAMs) so profiles at 46/46 BSRAM can use it.
    (* syn_ramstyle = "distributed" *) reg [15:0] dsk_dirty_map [0:255];
    reg        dmap_wr_pend = 1'b0;
    reg [7:0]  dmap_wr_addr = 8'd0;
    reg [3:0]  dmap_wr_bit  = 4'd0;
    reg        dmap_wr_st   = 1'b0;
    reg [15:0] dmap_rd_q    = 16'd0;
    reg        dmap_clr_busy = 1'b0;
    reg        dmap_clr_drv  = 1'b0;
    reg [6:0]  dmap_clr_idx  = 7'd0;

    wire       dmap_rd_active = ddr_rd_busy && ((ddr_rd_flags & Q2E_DDR_RD_DIRTY_MAP) != 8'd0);
    wire [7:0] dmap_addr = dmap_clr_busy  ? {dmap_clr_drv, dmap_clr_idx} :
                           dmap_rd_active ? {ddr_rd_flags[0], ddr_rd_addr[6:0] + {3'd0, ddr_rd_i}} :
                                            dmap_wr_addr;
    wire       dmap_we   = dmap_clr_busy ||
                           (dmap_rd_active && ddr_rd_st == 3'd5) ||
                           (!dmap_rd_active && dmap_wr_pend && dmap_wr_st);
    wire [15:0] dmap_wdata = (dmap_clr_busy || dmap_rd_active) ? 16'd0 :
                             (dmap_rd_q | (16'd1 << dmap_wr_bit));
    always @(posedge clk_bus) begin
        if (dmap_we) dsk_dirty_map[dmap_addr] <= dmap_wdata;
        dmap_rd_q <= dsk_dirty_map[dmap_addr];
    end

    /* The SPI receive event, one clk_bus later, its index cut to the 6 bits a
     * 64-byte frame uses.
     *
     * The command dispatcher compares the index against ~40 constants in the same
     * cycle, producing about twenty clock-enables (hd_*_reg, rtc_sync_data, dsk_buf,
     * spi_hd_buf, splash_*, cap_addr).  That decode was the clk_bus critical path in
     * PnR: "spi_frame/<reg> -> *_s0/CE", repeatedly about -1.4 ns.
     *
     * One clk_bus of delay is 8.7 ns against a 279 ns SPI byte (SCK is clk_bus/4)
     * and spi_done lands 32 clk_bus after the last byte, so nothing reorders.
     * Registering stb, rxd and the index together keeps them aligned; a partial
     * pipeline would not.
     */
    reg        rx_stb_d  = 1'b0;
    reg [7:0]  rx_byte_d = 8'd0;
    reg [5:0]  rx_idx_d  = 6'd0;
    always @(posedge clk_bus) begin
        rx_stb_d  <= spi_rx_stb;
        rx_byte_d <= spi_rxd;
        rx_idx_d  <= spi_rx_i[5:0];
    end

    reg nx_busy, nx_flush, nx_rd_hd;   // blocking shadows, only for hd_mux_sel
    always @(posedge clk_bus) begin
        nx_busy  = hd_sd_busy_reg;   // hd_mux_sel: the next values, as assigned below
        nx_flush = spi_hd_flush;
        nx_rd_hd = ddr_rd_busy &&
                   ((ddr_rd_flags & (Q2E_DDR_RD_DIRTY_MAP | Q2E_DDR_RD_FLOPPY)) == 8'd0) &&
                   (ddr_rd_addr[2:0] != 3'd0);
        spi_key_stb  <= 1'b0;
        ssc_rx_push  <= 1'b0;
        ssc_win_load <= 1'b0;
        ssc_attn_ack <= 1'b0;
        prn_win_load <= 1'b0;
        sys_set      <= 1'b0;
        sys_clr      <= 1'b0;
        rtc_sync_stb <= 1'b0;
        dsk_up_bad   <= 1'b0;
        splash_we    <= 1'b0;
        rom_stage_we <= 1'b0;
        dbg_cmd_stb <= 1'b0;
        if (splash_we)    splash_addr    <= splash_addr + 16'd1;
        if (rom_stage_we) rom_stage_addr <= rom_stage_addr + 16'd1;
        if (resb)      splash_gfx  <= 1'b0;
        if (resb)      fb_on       <= 1'b0;
        pal_we <= 1'b0;
        if (pal_we) pal_idx <= pal_idx + 8'd1;
        pal_ld <= 1'b0;                         // registered decode: relieves the SPI-cmd -> pal_idx path
        if (pal_ld) pal_idx <= rx_byte_d;       // rx_byte_d is held for many clocks between SPI bytes
        cap_req     <= 1'b0;

        // Buffered ProDOS HD block chunk writer into DDR3 Region 4
        if (spi_hd_flush) begin
            case (spi_hd_flush_st)
                2'd0: begin
                    // Wait if an unaligned HD readback word is currently in flight
                    if (ddr_ready && !(ddr_rd_busy && ddr_rd_st == 3'd1 &&
                                       ((ddr_rd_flags & Q2E_DDR_RD_FLOPPY) == 8'd0))) begin
                        spi_hd_go       <= 1'b1;
                        spi_hd_we       <= 1'b1;
                        spi_hd_addr     <= {spi_hd_drv, spi_hd_blk, (spi_hd_word_off + spi_hd_flush_i)};
                        spi_hd_wdata    <= spi_hd_buf[spi_hd_flush_i[4:0]];
                        spi_hd_flush_st <= 2'd1;
                    end
                end
                2'd1: begin
                    spi_hd_go <= 1'b0;
                    if (spi_hd_ack) begin
                        if (spi_hd_flush_i + 8'd1 >= spi_hd_word_cnt) begin
                            spi_hd_flush <= 1'b0; nx_flush = 1'b0;
                            if (spi_hd_flags & Q2E_HD_FLAG_LAST) begin
                                hd_sd_busy_reg   <= 1'b0; nx_busy = 1'b0;
                                hd_rb_ok_reg     <= (spi_hd_flags & Q2E_HD_FLAG_ERR) == 8'd0;
                                hd_rb_go_latched <= 1'b0;
                            end
                        end else begin
                            spi_hd_flush_i  <= spi_hd_flush_i + 8'd1;
                            spi_hd_flush_st <= 2'd0;
                        end
                    end
                end
                default: begin spi_hd_flush <= 1'b0; nx_flush = 1'b0; end
            endcase
        end else begin
            spi_hd_go <= 1'b0;
        end

        // ProDOS HD block read trigger latch
        if (hd_rb_go) begin
            hd_rb_go_latched  <= 1'b1;
            hd_rb_drv_latched <= hd_wb_drv;
            hd_rb_blk_latched <= hd_wb_blk;
            hd_sd_busy_reg    <= 1'b1; nx_busy = 1'b1;
            hd_rb_ok_reg      <= 1'b0;
        end

        // ProDOS HD block write: Copper reads it back (0x39) and answers with 0x38
        if (hd_wb_go) begin
            hd_wb_go_latched  <= 1'b1;
            hd_rb_drv_latched <= hd_wb_drv;
            hd_rb_blk_latched <= hd_wb_blk;
            hd_sd_busy_reg    <= 1'b1; nx_busy = 1'b1;
            hd_rb_ok_reg      <= 1'b0;
        end

        // 16 words of a disk, for Copper
        if (ddr_rd_busy) begin
            case (ddr_rd_st)
                3'd0: begin
                    if (ddr_rd_flags & Q2E_DDR_RD_DIRTY_MAP) begin
                        ddr_rd_st <= 3'd5;
                    end else if (ddr_rd_flags & Q2E_DDR_RD_FLOPPY) begin
                        dsk_rb_go <= 1'b1;
                        ddr_rd_st <= 3'd1;
                    end else if (ddr_rd_addr[2:0] == 3'd0) begin
                        // Aligned: one BL8 burst per 8 words instead of 16 ops.
                        blk_go   <= 1'b1;
                        blk_addr <= {1'b1, ddr_rd_flags[0], ddr_rd_addr} +
                                    (ddr_rd_i[3] ? 26'd8 : 26'd0);
                        ddr_rd_st <= 3'd3;
                    end else if (!spi_hd_flush && ddr_ready) begin
                        spi_hd_go   <= 1'b1;
                        spi_hd_we   <= 1'b0;
                        spi_hd_addr <= {ddr_rd_flags[0], ddr_rd_addr} + {21'd0, ddr_rd_i};
                        ddr_rd_st <= 3'd1;
                    end
                end
                3'd1: begin
                    if ((ddr_rd_flags & Q2E_DDR_RD_FLOPPY) == 8'd0)
                        spi_hd_go <= 1'b0;
                    if ((ddr_rd_flags & Q2E_DDR_RD_FLOPPY) ? dsk_rb_done : spi_hd_ack) begin
                        ddr_rd_buf[ddr_rd_i] <= (ddr_rd_flags & Q2E_DDR_RD_FLOPPY) ? dsk_rb_data : hd_rdata;
                        dsk_rb_go <= 1'b0;
                        ddr_rd_st <= 3'd2;
                    end
                end
                3'd3: begin
                    blk_go <= 1'b0;
                    if (blk_ack) begin
                        // Latch the burst first: the eight writes below must not
                        // hang off blk_ack (that was the clk_bus critical path).
                        blk_data_q <= blk_rdata;
                        blk_copy_i <= 3'd0;
                        ddr_rd_st  <= 3'd4;
                    end
                end
                3'd4: begin
                    ddr_rd_buf[ddr_rd_i + blk_copy_i] <= blk_data_q[16*blk_copy_i +: 16];
                    if (blk_copy_i == 3'd7) begin
                        if (ddr_rd_i == 4'd8) begin
                            ddr_rd_busy <= 1'b0;
                            spi_hd_we   <= 1'b1;
                        end else begin
                            ddr_rd_i  <= 4'd8;
                            ddr_rd_st <= 3'd0;
                        end
                    end else
                        blk_copy_i <= blk_copy_i + 3'd1;
                end
                3'd5: begin
                    ddr_rd_buf[ddr_rd_i] <= dmap_rd_q;
                    if (ddr_rd_i == 4'd15) begin
                        ddr_rd_busy <= 1'b0; nx_rd_hd = 1'b0;
                        spi_hd_we   <= 1'b1;
                    end else begin
                        ddr_rd_i  <= ddr_rd_i + 4'd1;
                        ddr_rd_st <= 3'd0;
                    end
                end
                default: if (!dsk_rb_done) begin      // the store has seen go drop
                    ddr_rd_i  <= ddr_rd_i + 4'd1;
                    ddr_rd_st <= 3'd0;
                    if (ddr_rd_i == 4'd15) begin
                        ddr_rd_busy <= 1'b0; nx_rd_hd = 1'b0;
                        spi_hd_we   <= 1'b1;
                    end
                end
            endcase
        end

        // Buffered DDR3 chunk writer with 4-phase handshake
        if (dsk_flush) begin
            case (dsk_flush_st)
                2'd0: begin
                    if (!dsk_up_busy) begin
                        dsk_up_go    <= 1'b1;
                        dsk_up_addr  <= dsk_up_base + dsk_flush_i;
                        dsk_up_data  <= dsk_buf[dsk_flush_i[5:0]];
                        dsk_up_last  <= (dsk_flush_i == dsk_flush_len - 8'd1) &&
                                        (dsk_up_flags & Q2E_DSK_UP_FLAG_LAST) != 8'd0;
                        dsk_up_ro    <= (dsk_up_flags & Q2E_DSK_UP_FLAG_RO) != 8'd0;
                        dsk_up_bad   <= (dsk_up_flags & Q2E_DSK_UP_FLAG_BAD) != 8'd0;
                        dsk_flush_st <= 2'd1;
                    end
                end
                2'd1: begin
                    if (dsk_up_done) begin
                        dsk_up_go <= 1'b0;
                        if (dsk_flush_i + 8'd1 >= dsk_flush_len) begin
                            dsk_flush <= 1'b0;
                        end else begin
                            dsk_flush_i  <= dsk_flush_i + 8'd1;
                            dsk_flush_st <= 2'd0;
                        end
                    end
                end
                default: dsk_flush <= 1'b0;
            endcase
        end else begin
            dsk_up_go <= 1'b0;
        end

        if (dmap_clr_busy) begin
            if (dmap_clr_idx == 7'd127) dmap_clr_busy <= 1'b0;
            else dmap_clr_idx <= dmap_clr_idx + 7'd1;
        end else if (dmap_wr_pend && !dmap_rd_active) begin
            if (!dmap_wr_st) begin
                dmap_wr_st <= 1'b1;
            end else begin
                dmap_wr_pend <= 1'b0;
                dmap_wr_st   <= 1'b0;
            end
        end

        if (dsk_fl_wr) begin
            dsk_dirty[dsk_fl_wr_drv] <= 1'b1;
            dmap_wr_pend <= 1'b1;
            dmap_wr_st   <= 1'b0;
            dmap_wr_addr <= {dsk_fl_wr_drv, dsk_fl_wr_blk[10:4]};
            dmap_wr_bit  <= dsk_fl_wr_blk[3:0];
        end

        if (spi_start) begin
            spi_cmd <= 8'd0;
            ssc_tel_sel <= 1'b0;      // the window only shows an answer for its own frame
            prn_tel_sel <= 1'b0;
        end else if (spi_done) begin
            if (spi_cmd == Q2E_CMD_WOZ_CHUNK && dsk_up_cnt > 8'd0) begin
                dsk_flush     <= 1'b1;
                dsk_flush_len <= dsk_up_cnt;
                dsk_flush_i   <= 8'd0;
                dsk_flush_st  <= 2'd0;
                if ((dsk_up_flags & (Q2E_DSK_UP_FLAG_LAST | Q2E_DSK_UP_FLAG_BAD)) != 8'd0) begin
                    dmap_clr_busy <= 1'b1;
                    dmap_clr_drv  <= dsk_up_drv;
                    dmap_clr_idx  <= 7'd0;
                    dsk_dirty[dsk_up_drv] <= 1'b0;
                end
            end else if (spi_cmd == Q2E_CMD_HD_CHUNK && spi_hd_word_cnt > 8'd0) begin
                spi_hd_flush     <= 1'b1; nx_flush = 1'b1;
                spi_hd_flush_i   <= 8'd0;
                spi_hd_flush_st  <= 2'd0;
            end else if (spi_cmd == Q2E_CMD_HD_CHUNK && (spi_hd_flags & Q2E_HD_FLAG_LAST)) begin
                // no data: the answer to a write, or to a read that failed
                hd_sd_busy_reg   <= 1'b0; nx_busy = 1'b0;
                hd_rb_ok_reg     <= (spi_hd_flags & Q2E_HD_FLAG_ERR) == 8'd0;
                hd_rb_go_latched <= 1'b0;
                hd_wb_go_latched <= 1'b0;
            end else if (spi_cmd == Q2E_CMD_DDR_READ) begin
                if (ddr_rd_flags & Q2E_DDR_RD_CLEAR_DIRTY) begin
                    dsk_dirty[ddr_rd_flags[0]] <= 1'b0;
                end else begin
                    ddr_rd_busy <= 1'b1;
                    nx_rd_hd     = ((ddr_rd_flags & (Q2E_DDR_RD_DIRTY_MAP | Q2E_DDR_RD_FLOPPY)) == 8'd0) &&
                                   (ddr_rd_addr[2:0] != 3'd0);
                    ddr_rd_sel  <= 1'b1;
                    dbg_tel_sel <= 1'b0;    // the window belongs to the DDR readback now
                    ddr_rd_i    <= 4'd0;
                    ddr_rd_st   <= 3'd0;
                end
            end
        end else if (rx_stb_d) begin
            if (rx_idx_d == 6'd0) begin
                spi_cmd <= rx_byte_d;
                // a DBG command re-points the telemetry capture window at the
                // debug stream (last window-winner wins, like ddr_rd_sel)
                if (rx_byte_d >= Q2E_CMD_DBG_HALT && rx_byte_d <= Q2E_CMD_DBG_REGS) begin
`ifdef Q2E_DEBUG
                    // The developer image (src/q2e_developer.v) has a debug
                    // stream to show; the release image (src/q2e.v alone) has
                    // none, so it stays on the RAM capture even if a DBG
                    // command arrives.
                    dbg_tel_sel <= 1'b1;
`endif
                    ddr_rd_sel  <= 1'b0;
                end
                // an SSC register read answers in this same frame's window
                if (rx_byte_d == Q2E_CMD_SSC_RX) ssc_tel_sel <= 1'b1;
                // a printer read answers in this same frame's window
                if (rx_byte_d == Q2E_CMD_PRN_READ) prn_tel_sel <= 1'b1;
            end else if (spi_cmd >= Q2E_CMD_KEY_MIN && spi_cmd <= Q2E_CMD_KEY_MAX) begin
                if (rx_idx_d <= spi_cmd) begin
                    spi_key_stb  <= 1'b1;
                    spi_key_byte <= rx_byte_d;
                end
            end else if (spi_cmd == Q2E_CMD_DISK_CTRL) begin
                case (rx_idx_d)
                    // Bytes 1-2 (floppy present, writable) are ignored: a floppy's are the
                    // disk store's own, set by its upload (0x30 flags).
                    6'd3: begin
                        hd_present_reg <= rx_byte_d[1:0];
                        hd_ro_reg      <= rx_byte_d[3:2];
                    end
                    6'd4: hd_size0_reg[7:0] <= rx_byte_d;
                    6'd5: hd_size0_reg[15:8]<= rx_byte_d;
                    6'd6: hd_size1_reg[7:0] <= rx_byte_d;
                    6'd7: hd_size1_reg[15:8]<= rx_byte_d;
                    default: ;
                endcase
            end else if (spi_cmd == Q2E_CMD_RTC_SYNC) begin
                case (rx_idx_d)
                    6'd1: rtc_sync_data[7:0]   <= rx_byte_d; // hundredths
                    6'd2: rtc_sync_data[15:8]  <= rx_byte_d; // seconds
                    6'd3: rtc_sync_data[23:16] <= rx_byte_d; // minutes
                    6'd4: rtc_sync_data[31:24] <= rx_byte_d; // hours
                    6'd5: rtc_sync_data[39:32] <= rx_byte_d; // dow
                    6'd6: rtc_sync_data[47:40] <= rx_byte_d; // day
                    6'd7: rtc_sync_data[55:48] <= rx_byte_d; // month
                    6'd8: rtc_sync_data[63:56] <= rx_byte_d; // year
                    6'd9: begin
                        rtc_sync_ack <= rx_byte_d;         // the last write Copper took in
                        rtc_sync_stb <= 1'b1;
                    end
                    default: ;
                endcase
            end else if (spi_cmd == Q2E_CMD_DDR_READ) begin
                case (rx_idx_d)
                    6'd1: ddr_rd_flags       <= rx_byte_d;
                    6'd2: ddr_rd_addr[7:0]   <= rx_byte_d;
                    6'd3: ddr_rd_addr[15:8]  <= rx_byte_d;
                    6'd4: ddr_rd_addr[23:16] <= rx_byte_d;
                    default: ;
                endcase
            end else if (spi_cmd == Q2E_CMD_WOZ_CHUNK) begin
                case (rx_idx_d)
                    6'd1: dsk_up_drv            <= rx_byte_d[0];
                    6'd2: dsk_up_base[7:0]      <= rx_byte_d;
                    6'd3: dsk_up_base[15:8]     <= rx_byte_d;
                    6'd4: dsk_up_base[19:16]    <= rx_byte_d[3:0];
                    6'd5: dsk_up_cnt            <= rx_byte_d;
                    6'd6: dsk_up_flags          <= rx_byte_d;
                    default: dsk_buf[rx_idx_d - 6'd7] <= rx_byte_d;   // 7..63
                endcase
            end else if (spi_cmd == Q2E_CMD_HD_CHUNK) begin
                case (rx_idx_d)
                    6'd1: spi_hd_drv            <= rx_byte_d[0];
                    6'd2: spi_hd_blk[7:0]       <= rx_byte_d;
                    6'd3: spi_hd_blk[15:8]      <= rx_byte_d;
                    6'd4: spi_hd_word_off       <= rx_byte_d;
                    6'd5: spi_hd_word_cnt       <= rx_byte_d;
                    6'd6: spi_hd_flags          <= rx_byte_d;
                    6'd7: ;
                    default: begin                                     // 8..63: words, low byte first
                        if (!rx_idx_d[0]) spi_hd_buf[rx_idx_d[5:1] - 5'd4][7:0]  <= rx_byte_d;
                        else              spi_hd_buf[rx_idx_d[5:1] - 5'd4][15:8] <= rx_byte_d;
                    end
                endcase
            end else if (spi_cmd == Q2E_CMD_SPLASH_MODE) begin    // boot splash: hi-res on
                if (rx_idx_d == 6'd1 && !resb) splash_gfx <= rx_byte_d[0];
            end else if (spi_cmd == Q2E_CMD_FB_CTRL) begin        // boot splash: framebuffer on
                if (rx_idx_d == 6'd1 && !resb) fb_on <= rx_byte_d[0];
            end else if (spi_cmd == Q2E_CMD_FB_PAL) begin         // b1 first index, b2 count, then r,g,b
                case (rx_idx_d)
                    6'd1: pal_ld   <= 1'b1;
                    6'd2: begin pal_left <= rx_byte_d[5:0]; pal_ch <= 2'd0; end
                    default: if (pal_left != 6'd0) begin
                        case (pal_ch)
                            2'd0: begin pal_rgb[23:16] <= rx_byte_d; pal_ch <= 2'd1; end
                            2'd1: begin pal_rgb[15:8]  <= rx_byte_d; pal_ch <= 2'd2; end
                            default: begin
                                pal_rgb[7:0] <= rx_byte_d;
                                pal_ch       <= 2'd0;
                                pal_left     <= pal_left - 6'd1;
                                pal_we       <= 1'b1;
                            end
                        endcase
                    end
                endcase
            end else if (spi_cmd == Q2E_CMD_VIDEO_CFG) begin      // HDMI video setting: no resb guard
                if (rx_idx_d == 6'd1) vcfg <= rx_byte_d[4:0];
            end else if (spi_cmd == Q2E_CMD_AUDIO_CFG) begin      // Audio setting: no resb guard
                if (rx_idx_d == 6'd1) acfg <= rx_byte_d[2:0];
            end else if (spi_cmd == Q2E_CMD_SPEED_CFG) begin      // CPU speed: no resb guard
                if (rx_idx_d == 6'd1) begin
                    spd_cfg   <= rx_byte_d[1:0];
                    slow_disk <= rx_byte_d[2];
                end
            end else if (spi_cmd == Q2E_CMD_SYS_RUN) begin        // Copper's boot handshake
                if (rx_idx_d == 6'd1) begin
                    sys_set <=  rx_byte_d[0];
                    sys_clr <= !rx_byte_d[0];
                end
            end else if (spi_cmd == Q2E_CMD_SPLASH_DATA) begin    // boot splash: addr, count, bytes
                case (rx_idx_d)
                    6'd1: splash_addr[7:0]  <= rx_byte_d;
                    6'd2: splash_addr[15:8] <= rx_byte_d;
                    6'd3: splash_left       <= rx_byte_d[5:0];
                    default: if (splash_left != 6'd0) begin
                        splash_we   <= 1'b1;
                        splash_data <= rx_byte_d;
                        splash_left <= splash_left - 6'd1;
                    end
                endcase
            end else if (spi_cmd == Q2E_CMD_ROM_STAGING) begin    // Dynamic ROM staging: id, addr lo/hi, count, bytes
                case (rx_idx_d)
                    6'd1: rom_stage_id         <= rx_byte_d;
                    6'd2: rom_stage_addr[7:0]  <= rx_byte_d;
                    6'd3: rom_stage_addr[15:8] <= rx_byte_d;
                    6'd4: rom_stage_left       <= rx_byte_d[5:0];
                    default: if (rom_stage_left != 6'd0) begin
                        rom_stage_we   <= 1'b1;
                        rom_stage_data <= rx_byte_d;
                        rom_stage_left <= rom_stage_left - 6'd1;
                    end
                endcase
            end else if (spi_cmd == Q2E_CMD_VRAM_CAP) begin
                case (rx_idx_d)
                    6'd1: cap_addr[7:0]  <= rx_byte_d;
                    6'd2: cap_addr[15:8] <= rx_byte_d;
                    6'd3: begin
                        cap_req <= 1'b1;
                        cap_aux <= rx_byte_d[0];
                        ddr_rd_sel <= 1'b0;
                        dbg_tel_sel <= 1'b0;
                    end
                    default: ;
                endcase
            end else if (spi_cmd == Q2E_CMD_SSC_TX) begin
                // b1 = count, b2..b31 = bytes for the card's receive FIFO
                case (rx_idx_d)
                    6'd1: ssc_tx_count <= rx_byte_d;
                    default: if (rx_idx_d >= 6'd2 && (rx_idx_d - 6'd1) <= ssc_tx_count) begin
                        ssc_rx_push <= 1'b1;
                        ssc_rx_data <= rx_byte_d;
                    end
                endcase
            end else if (spi_cmd == Q2E_CMD_SSC_RX) begin
                // b1 (unused) lands the read: snapshot the transmit FIFO into
                // the window and clear the card's attention latch.
                if (rx_idx_d == 6'd1) begin
                    ssc_win_load <= 1'b1;
                    ssc_attn_ack <= 1'b1;
                end
            end else if (spi_cmd == Q2E_CMD_PRN_READ) begin
                // b1 (unused) lands the read: copy printer FIFO into the telemetry window
                if (rx_idx_d == 6'd1) begin
                    prn_win_load <= 1'b1;
                end
            end else if (spi_cmd == Q2E_CMD_SSC_LINE) begin
                if (rx_idx_d == 6'd1) begin
                    ssc_dcd <= rx_byte_d[0];
                    ssc_dsr <= rx_byte_d[1];
                end
            end else if (spi_cmd >= Q2E_CMD_DBG_HALT && spi_cmd <= Q2E_CMD_DBG_REGS) begin
                // Debugger commands (design 5.1): latch the payload, stroke the
                // FSM when each command's last byte lands.  One clk_bus of
                // delay is nothing against a 279 ns SPI byte.  Kept LAST in the
                // dispatcher chain: no other branch matches $50-$58, and every
                // earlier branch keeps its pre-debug logic depth.
                case (rx_idx_d)
                    6'd1: begin
                        dbg_b1 <= rx_byte_d;
                        if (spi_cmd == Q2E_CMD_DBG_HALT || spi_cmd == Q2E_CMD_DBG_CONT ||
                            spi_cmd == Q2E_CMD_DBG_STEP || spi_cmd == Q2E_CMD_DBG_BP_CLR ||
                            spi_cmd == Q2E_CMD_DBG_TRACE || spi_cmd == Q2E_CMD_DBG_REGS) begin
                            dbg_cmd_op  <= spi_cmd;
                            dbg_cmd_stb <= 1'b1;
                        end
                    end
                    6'd2: dbg_b2 <= rx_byte_d;
                    6'd3: dbg_b3 <= rx_byte_d;
                    6'd4: begin
                        dbg_b4 <= rx_byte_d;
                        if (spi_cmd == Q2E_CMD_DBG_BP_SET || spi_cmd == Q2E_CMD_DBG_PEEK) begin
                            dbg_cmd_op  <= spi_cmd;
                            dbg_cmd_stb <= 1'b1;
                        end
                    end
                    default: ;
                endcase
                if (rx_idx_d >= 6'd5 && rx_idx_d <= 6'd12)
                    dbg_poke_data[{rx_idx_d[2:0] - 3'd5, 3'b000} +: 8] <= rx_byte_d;
                if (rx_idx_d == 6'd12 && spi_cmd == Q2E_CMD_DBG_POKE) begin
                    dbg_cmd_op  <= spi_cmd;
                    dbg_cmd_stb <= 1'b1;
                end
            end
        end
        hd_mux_sel <= nx_busy || nx_flush || nx_rd_hd;
    end

    reg [7:0] ddr_rd_byte_q = 8'h00;
    reg [7:0] spi_tx_byte = 8'h00;
    always @(posedge clk_bus) begin
        ddr_rd_byte_q <= cap_byte_idx[0] ? ddr_rd_buf[cap_byte_idx[4:1]][15:8] : ddr_rd_buf[cap_byte_idx[4:1]][7:0];
        case (spi_tidx[5:0])
            Q2E_TEL_OFF_MAGIC:      spi_tx_byte <= Q2E_SPI_MAGIC_BYTE;
            Q2E_TEL_OFF_STATUS:     spi_tx_byte <= {kbd_strobe_sig, akd_sig, resb, phi2,
                                                      1'b1, slow_disk, spd_cfg};
            //                     bit7 Q2E_TEL_ST_KBD_STROBE .. bit4 Q2E_TEL_ST_PHI2,
            //                     bit3 Q2E_TEL_ST_SPD_PRESENT (this image has 0x49),
            //                     bit2 Q2E_TEL_ST_SLOW_DISK, bits1..0 Q2E_TEL_ST_SPD_MASK
            Q2E_TEL_OFF_LAST_KEY:   spi_tx_byte <= kbd_data_sig;
            Q2E_TEL_OFF_VIDEO_MODE: spi_tx_byte <= {text_mode, mixed_mode, page2, hires_mode, col80, altchar, dhires, store80};
            //                     bit7 Q2E_TEL_VID_TEXT .. bit0 Q2E_TEL_VID_80STORE
            Q2E_TEL_OFF_DSK_HEAD:   spi_tx_byte <= dsk_head;
            // Pairing fields, revision 1: byte 5 bit 1 is which bitstream this is,
            // byte 10 bit 6 says the image carries the fields at all.  The firmware
            // compares them on the first frame so a release/developer mix-up is
            // named instead of looking like a hardware fault.
            //
            // Timing note: clk_bus has ~0.15 MHz of margin after this (114.702
            // against 114.546), so an unrelated edit nearby can tip the gate.
            // A two-bit revision FIELD in byte 5, tried first, cost 10 % -- the
            // placer re-rolled the design, not the logic.  If build.ps1 fails on
            // clk_bus, that is the design's margin, not these two constants.
            Q2E_TEL_OFF_DISK_FLAGS: spi_tx_byte <= {dsk_dirty[1], dsk_dirty[0], hd_wb_go_latched, hd_rb_drv_latched, hd_rb_go_latched, 1'b1, Q2E_IMAGE_IS_DEVELOPER, ddr_rd_busy};
            //                     bit7 Q2E_TEL_FLAG_DSK_DIRTY1 .. bit0 Q2E_TEL_FLAG_DDR_RD_BUSY,
            //                     bit2 Q2E_TEL_FLAG_FB_PRESENT, bit1 Q2E_TEL_FLAG_IMAGE_DEVELOPER
            Q2E_TEL_OFF_FL_WR_BLK_LO: spi_tx_byte <= dsk_fl_wr_blk[7:0];
            Q2E_TEL_OFF_FL_WR_BLK_HI: spi_tx_byte <= {acfg[2], 1'b1, 1'b1, (spi_hd_flush || dsk_flush), 1'b0, dsk_fl_wr_blk[10:8]};
            Q2E_TEL_OFF_HD_RB_BLK_LO: spi_tx_byte <= hd_rb_blk_latched[7:0];
            Q2E_TEL_OFF_HD_RB_BLK_HI: spi_tx_byte <= hd_rb_blk_latched[15:8];
            Q2E_TEL_OFF_SYS_FLAGS:  spi_tx_byte <= {ddr_ready, 1'b1, 1'b1, vcfg};
            //                      bit7 Q2E_TEL_SYS_DDR_READY, bit6 Q2E_TEL_SYS_VERSIONED,
            //                      bit5 Q2E_TEL_SYS_VCFG_PRESENT,
            //                      bits 4..0 Q2E_TEL_SYS_VCFG_MASK
            Q2E_TEL_OFF_DSK_DBG_FLAGS: spi_tx_byte <= {dsk_dbg_flags[7:3], 1'b1, acfg[1:0]};
            // The boot-state probe: this byte was hardwired 0 (a2_bus keeps
            // dbg_tidx off the critical path).  It costs nothing here and it is
            // the only view of Copper's boot handshake without a debugger:
            // {cb_st[2:0], cb_master, cold_done, sys_run, boot_expired, bus_ack}.
            // `disks` prints it as tidx=NN.
            Q2E_TEL_OFF_DSK_DBG_TIDX:  spi_tx_byte <= {cb_st[2:0], cb_master, cold_done,
                                                        sys_run, boot_expired, bus_ack};
            Q2E_TEL_OFF_CAP_DBG_FLAGS: spi_tx_byte <= {cap_dbg_flags[7:4], dbg_tel_sel,
                                                       ssc_attn, !ssc_tx_empty, Q2E_ACTIVE_CARDS_MASK[0]};
            //                      bits 2..0: Q2E_TEL_CAPF_SSC_ATTN/TX/PRESENT
            Q2E_TEL_OFF_CAP_ACK:    spi_tx_byte <= 8'h40;
            Q2E_TEL_OFF_CAP_DBG_VAL: spi_tx_byte <= cap_dbg_val;
            Q2E_TEL_OFF_DDR_DIAG_LO:  spi_tx_byte <= ddr_diag[7:0];
            Q2E_TEL_OFF_DDR_DIAG_MID: spi_tx_byte <= ddr_diag[15:8];
            Q2E_TEL_OFF_DDR_DIAG_HI:  spi_tx_byte <= ddr_diag[23:16];
            Q2E_TEL_OFF_MEM_STAT:     spi_tx_byte <= {m_busy, m_go, m_we, rw_bank[3:0], m_addr[16]};
            Q2E_TEL_OFF_MEM_ADDR_HI:  spi_tx_byte <= m_addr[15:8];
            Q2E_TEL_OFF_MEM_ADDR_LO:  spi_tx_byte <= m_addr[7:0];
            Q2E_TEL_OFF_RTC_WR_SEQ,
            Q2E_TEL_OFF_RTC_WR_SEQ2:  spi_tx_byte <= rtc_wr_seq;
            Q2E_TEL_OFF_RTC_TIME + 6'd0: spi_tx_byte <= rtc_bcd[7:0];
            Q2E_TEL_OFF_RTC_TIME + 6'd1: spi_tx_byte <= rtc_bcd[15:8];
            Q2E_TEL_OFF_RTC_TIME + 6'd2: spi_tx_byte <= rtc_bcd[23:16];
            Q2E_TEL_OFF_RTC_TIME + 6'd3: spi_tx_byte <= rtc_bcd[31:24];
            Q2E_TEL_OFF_RTC_TIME + 6'd4: spi_tx_byte <= rtc_bcd[39:32];
            Q2E_TEL_OFF_RTC_TIME + 6'd5: spi_tx_byte <= rtc_bcd[47:40];
            Q2E_TEL_OFF_RTC_TIME + 6'd6: spi_tx_byte <= rtc_bcd[55:48];
            Q2E_TEL_OFF_RTC_TIME + 6'd7: spi_tx_byte <= rtc_bcd[63:56];
            default: begin
                if (spi_tidx[5:0] >= Q2E_TEL_OFF_CAP_DATA_START && spi_tidx[5:0] <= Q2E_TEL_OFF_CAP_DATA_END)
                    spi_tx_byte <= ssc_tel_sel ? ssc_win_byte :
                                   prn_tel_sel ? prn_win_byte :
                                   dbg_tel_sel ? (dbg_trace_tel ? dbg_trace_byte : dbg_win_q) :
                                   !ddr_rd_sel ? cap_byte_out : ddr_rd_byte_q;
                else
                    spi_tx_byte <= 8'h00;
            end
        endcase
    end

    spi_frame #(.LEN(Q2E_SPI_FRAME_LEN)) u_spi_frame (
        .clk(clk_bus),
        .irq(copper_irq),
        .half(8'd2),                   // 114.545 MHz / 4 = 28.6 MHz SCK
        .sck(spi_sck_w),
        .mosi(spi_mosi_w),
        .cs_n(spi_cs_w),
        .miso(spi_miso),
        .tx(spi_tx_byte),
        .tidx(spi_tidx),
        .start(spi_start),
        .rx_stb(spi_rx_stb),
        .rxd(spi_rxd),
        .rx_i(spi_rx_i),
        .done(spi_done)
    );

    // Parked outputs.  Dock-safe: these drive only once the bus PLL has locked, i.e. on
    // the mainboard with its 14.31818 MHz oscillator.  Flashed in the Tang Dock (no clock
    // on C12) they stay high-Z, because there J12 is a ULPI data line and C7/E9/T5 are DIP
    // switches; the bus pins already idle (D never driven, PHI2 and RESB low) since their
    // whole domain has no clock.
    wire on_board = bus_locked;
    assign spi_cs   = on_board ? spi_cs_w : 1'bz;
    assign spi_mosi = on_board ? spi_mosi_w : 1'bz;
    assign spi_sck  = on_board ? spi_sck_w : 1'bz;
    // Disk II and Wing pins are rev2 (no Wing on rev1): left floating
    assign {phase0, phase1, phase2, phase3, wreq, enable1, enable2, wrdata, dii_bufoe} = 9'bz;
    assign {exp_7m, exp_q3, exp_phi0} = on_board ? 3'b000 : 3'bz;
    assign exp_iostrobe_n = on_board ? 1'b1 : 1'bz;
    assign wing_tx  = on_board ? 1'b1 : 1'bz;
    assign wing_sda = 1'b1;                   // open drain: released
    assign wing_scl = 1'b1;
    assign {i2s_bck, i2s_din, i2s_lrck} = on_board ? {i2s_bck_w, i2s_din_w, i2s_lrck_w} : 3'bz;

endmodule
