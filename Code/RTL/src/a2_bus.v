// Apple //e bus for the external W65C02S (PRD 2.2.1-2.2.2, 2.2.4.3, 6.3).
// One domain, clk = clk_bus (114.545 MHz, 8 ticks per 14M dot), apart from the
// video's read port on the main RAM.
//
// Memory, with U11 fitted (PRD 18 decisions 29 and 35, phases S1/S2): the RAM
// the CPU owns is in the fitted SRAM U11 (src/machine_ram.v) - the language
// card $D000-$FFFF and the CPU-only main ranges $0000-$03FF, $0C00-$1FFF and
// $6000-$BFFF.  Only the two main display windows stay in block RAM here, the
// 2 KB text page pair $0400-$0BFF and the 16 KB hi-res pair $2000-$5FFF,
// because the video needs a read port the CPU cannot see; they are indexed by a
// compacted address, not by the CPU address (mem_idx below).  Aux RAM
// $0000-$BFFF, its display windows included, stays in DDR3 through
// src/ddr3_port.v (byte address {main, physical}: aux 0xxxx, main 1xxxx).
// A DDR3 cycle starts its read at the address decode, or its write 6 ticks
// into the high phase (tMDS 40 ns), and holds PHI2 high until it is done (the
// W65C02S is fully static).  At 1.023 MHz that is ~0.3 us of a 0.98 us cycle,
// so it does not hold; in turbo it stretches every aux cycle.  A U11 cycle
// never holds PHI2: it is a plain SRAM access, timed in src/machine_ram.v.
// ponytail: a held 1 MHz cycle (DDR3 refresh) puts the CPU a few ticks behind
// the video scanner; add a catch-up if anything ever counts cycles that finely.
//
// PHI2 is a register here, so every bus event is a tick count from a PHI2
// edge.  A cycle is a low phase then a high phase of `half` ticks each:
//   1.023 MHz: 56/56, the 65th cycle of a line 64/64 (912 dots a line)
//   3.58 MHz:  16/16          7.16 MHz: 8/8
// The speed is taken only when a cycle starts (PHI2 falls), so no phase is
// ever cut short (2.2.4.3 item 3).  In turbo, a cycle whose address is
// $C000-$CFFF is stretched to a 56/56 Apple-speed cycle by lengthening its
// low phase (item 4).
//
// The last low tick decodes the address (stable: tADS <= 40 ns, and that tick
// is >= 61 ns after the fall).  From there:
//   rise + 1      the FPGA drives D for every read (1-tick dead band)
//   fall          the cycle's side effects: RAM write, soft switches
//   fall + 2      the FPGA releases D (tDHR >= 10 ns)
//
// Z-80 SoftCard (slot 5): while z80_master the Z80 is the source of the
// decode above (A/rd/din mux at the top of the cycle-decode section), the
// phi2 pin is held low to park the 65C02, and the cycle machinery only runs
// for z80_req cycles -- between them the counter freezes, so no phantom
// cycles re-trigger side effects.  Everything else (soft switches, slots,
// DDR3 hold, d_out) serves injected Z80 cycles unchanged.
`default_nettype none

module a2_bus (
    input  wire        clk,
    input  wire        rst,           // clocks not up: everything idle
    input  wire        cpu_run,       // 0 holds RESB low and resets the soft switches
    input  wire        hold_cpu,      // 1 holds RESB low only: the boot splash waits for Copper
    input  wire        splash_we,     // write main RAM while RESB is low (boot splash)
    input  wire [15:0] splash_addr,
    input  wire [7:0]  splash_data,
    input  wire        rom_stage_we,  // ROM write from Copper (sent before the CPU is released)
    input  wire [7:0]  rom_stage_id,
    input  wire [15:0] rom_stage_addr,
    input  wire [7:0]  rom_stage_data,
    input  wire [2:0]  speed,         // [1:0] rate: 0: 1.023 MHz, 1: 3.58 MHz, 2: 7.16 MHz
                                      // [2]   slow: hold 1.023 MHz while the Disk II motor runs
    input  wire [2:0]  rw_cfg,        // RamWorks III size (Q2E_RAM_*: 0=64KB..6=16MB)

    // CPU bus pins
    input  wire [15:0] a_in,
    input  wire [7:0]  d_in,
    output reg  [7:0]  d_out = 8'h00,
    output reg         d_oe = 1'b0,
    input  wire        rwb,
    output wire        phi2,          // the pin: gated low while the Z80 owns the bus
    output reg         resb = 1'b0,

    // Z-80 SoftCard (slot 5).  The Z80 masters the *internal* bus: its cycles
    // are injected into the decode below as if they were 6502 cycles.
    output wire        sc_hit,        // a 6502 cycle that wrote $C500 ended
    input  wire        z80_master,    // the Z80 owns the bus (6502 parked)
    input  wire        z80_req,       // this Z80 access wants an Apple cycle
    input  wire [15:0] z80_addr,      // the translated Apple address
    input  wire        z80_we,
    input  wire [7:0]  z80_wdata,
    output wire        z80_ack,       // the injected cycle ended (rdata valid)
    output wire [7:0]  z80_rdata,

    // Debugger (src/debug_ctrl.v, design 4.1-4.3): a second injected-cycle
    // master on the Z-80 pattern.  dbg_master parks the CPU (BE low, PHI2 pin
    // low here) and runs DMA peek/poke cycles through the ordinary decode;
    // tramp_sel/tramp_byte serve the trampoline page and the redirected
    // $FFFA in the d_out mux; dbg_go is the $C040 soft switch's bit 7.  The
    // cmp_* taps are the cycle decode's registered address/direction plus a
    // one-tick-per-cycle strobe -- the breakpoint compares and the (deferred)
    // trace ring consume registers only, never the live pins.
    input  wire        dbg_master,
    input  wire        dbg_req,
    input  wire [15:0] dbg_addr,
    input  wire        dbg_we,
    input  wire [7:0]  dbg_wdata,
    input  wire        dbg_aux,       // aux override for the injected cycle
    input  wire        dbg_tramp_sel, // cmp_a is in the trampoline page / vector
    input  wire [7:0]  dbg_tramp_byte,
    input  wire        dbg_go,
    output wire        dbg_phi2,      // phi2_q: debug_ctrl parks on the low phase
    output wire        dbg_ack,       // the injected cycle ended (rdata valid)
    output reg  [7:0]  dbg_rdata = 8'h00,
    output wire        dbg_cmp_stb,   // PHI2 high, cnt==6: the decode has settled
    output wire [15:0] dbg_a,         // the cycle decode's registered address
    output wire        dbg_rwb,       // the registered cycle direction (1 = read)
    output wire        dbg_last_stb,  // io_last: the cycle's data byte is settled
    output wire        dbg_held,      // the cycle was a DDR3-held (stretched) one
    // Debugger PIN overrides (trampoline / $C040 / DMA write data).  They are
    // applied at q2e's pin mux, NOT inside d_out: the d_out chain is timing
    // critical and the overrides only ever need to reach the CPU's pins.
    output wire        dbg_pin_ovr,
    output wire [7:0]  dbg_pin_data,

    // Keyboard / stream input port
    input  wire        key_stb,       // byte strobe from SPI/stream
    input  wire [7:0]  key_byte,      // byte data
    output wire        kbd_strobe_out,// bit 7 of kbd_data
    output wire [7:0]  kbd_data_out,  // current kbd register
    output wire        akd_out,       // any key down

    // VRAM / RAM Capture port
    input  wire        cap_req,
    input  wire [15:0] cap_addr,
    input  wire [4:0]  cap_byte_idx,
    output wire [7:0]  cap_byte_out,
    output wire [7:0]  cap_dbg_flags,
    output wire [7:0]  cap_dbg_val,
    // Aux RAM lives in the DDR3: its 32 bytes come through the display's line buffer
    input  wire        cap_aux,
    input  wire        cap_window,       // vclk: the line buffer is free for a while
    input  wire        fill_done,        // vclk: a video fill completed (ddr3_port toggle)
    output reg         cap_fill_start = 1'b0,
    output wire [15:0] cap_fill_addr,
    output wire        cap_line_busy,
    output wire [5:0]  cap_col,
    input  wire [7:0]  cap_aux_data,

    // Main RAM video read port (clk_pixel)
    input  wire        vclk,
    input  wire [15:0] vaddr,
    output reg  [7:0]  vdata = 8'h00,

    // Aux RAM and language card (src/ddr3_port.v)
    output reg         m_go = 1'b0,
    output reg         m_we = 1'b0,
    output reg  [25:0] m_addr = 26'd0,
    output reg  [7:0]  m_wdata = 8'h00,
    output reg  [7:0]  rw_bank = 8'd0,   // RAMWorks bank (16 MB: 0..255)
    // U11 pins: the language-card RAM lives in the fitted SRAM (src/machine_ram.v)
    output wire        sram_ce,
    output wire        sram_oe,
    output wire        sram_we,
    output wire        sram_a12,
    output wire        sram_a16,
    input  wire        m_busy,
    input  wire [7:0]  m_rdata,

    // Video soft switches
    output reg         text_mode = 1'b1,
    output reg         mixed_mode = 1'b0,
    output reg         page2 = 1'b0,
    output reg         hires_mode = 1'b0,
    output reg         col80 = 1'b0,
    output reg         altchar = 1'b0,
    output reg         dhires = 1'b0,
    output reg         store80 = 1'b0,
    output reg         spkr = 1'b0,       // toggles on every $C03x access

    // Mockingboard C (Slot 4)
    output reg        mb_ce_psg = 1'b0,  // 1.0227 MHz PSG clock enable (AY + SSI)
    output wire [15:0] mb_left,
    output wire [15:0] mb_right,
    output wire signed [15:0] dsk_audio,

    // ProDOS Hard Disk port (Slot 7)
    input  wire [1:0]  hd_present,
    input  wire [1:0]  hd_ro,
    input  wire [15:0] hd_size0,
    input  wire [15:0] hd_size1,
    output wire        hd_go,
    output wire [24:0] hd_addr,
    output wire        hd_we,
    output wire [1:0]  hd_be,
    output wire [15:0] hd_wdata,
    input  wire [15:0] hd_rdata,
    input  wire        hd_ack,
    output wire        hd_wb_go,
    output wire        hd_wb_drv,
    output wire [15:0] hd_wb_blk,
    output wire        hd_rb_go,
    input  wire        hd_rb_ok,
    input  wire        hd_sd_busy,
    input  wire        hd_port_busy,   // the DDR3 HD port belongs to the SD side

    // Disk II Floppy port (Slot 6)
    output wire        dsk_go,
    output wire [21:0] dsk_addr,
    output wire        dsk_we,
    output wire [15:0] dsk_wdata,
    input  wire [15:0] dsk_rdata,
    input  wire        dsk_ack,

    // PCPI Appli-Card DDR3 port (64 KB Z-80 RAM in Region 2)
    output wire        pcpi_go,
    output wire [15:0] pcpi_addr,
    output wire        pcpi_we,
    output wire [7:0]  pcpi_wdata,
    input  wire [7:0]  pcpi_rdata,
    input  wire        pcpi_ack,
    output wire        dsk_fl_wr,
    output wire        dsk_fl_wr_drv,
    output wire [10:0] dsk_fl_wr_blk,
    input  wire        dsk_up_go,
    input  wire        dsk_up_drv,
    input  wire [19:0] dsk_up_addr,
    input  wire [7:0]  dsk_up_data,
    input  wire        dsk_up_last,
    input  wire        dsk_up_ro,
    input  wire        dsk_up_bad,
    output wire        dsk_up_busy,
    input  wire        dsk_rb_go,
    input  wire        dsk_rb_drive,
    input  wire [18:0] dsk_rb_word,
    output wire        dsk_rb_done,
    output wire [15:0] dsk_rb_data,
    output wire        dsk_up_done,
    output wire [7:0]  dsk_head,
    output wire [7:0]  dsk_dbg_flags,

    // RTC synchronization port (ESP32 Copper OP_RTC_SYNC 0x25)
    input  wire        rtc_sync_stb,
    input  wire [63:0] rtc_sync_data,
    input  wire [7:0]  rtc_sync_ack,
    output wire [63:0] rtc_bcd,
    output wire [7:0]  rtc_wr_seq,
    output wire        vbl,            // video field: high for the vertical blank (60 Hz frame tick)

    // Super Serial Card (slot 1, $C090-$C09F): 6551 ACIA + FIFOs bridged to
    // Copper (PRD 15.2).  The modem's byte pipe and status lines.
    input  wire        ssc_rx_push,
    input  wire [7:0]  ssc_rx_data,
    output wire        ssc_rx_full,
    input  wire        ssc_dcd,
    input  wire        ssc_dsr,
    input  wire        ssc_attn_ack,
    input  wire        ssc_win_load,
    input  wire [4:0]  ssc_win_idx,
    output wire [7:0]  ssc_win_data,
    output wire [5:0]  ssc_win_count,
    output wire [7:0]  ssc_status,
    output wire [7:0]  ssc_cmd,
    output wire [7:0]  ssc_ctrl,
    output wire        ssc_tx_empty,
    output wire        ssc_attn,
    output wire        prn_has_data,
    input  wire        prn_win_load,
    input  wire [4:0]  prn_win_idx,
    output wire [7:0]  prn_win_data,
    output wire [4:0]  prn_win_count,
    output wire        slot_irq,        // every card's IRQ, ORed: the IRQB pin's one source
    output wire        slot_nmi,        // every card's NMI, ORed: NMIB backplane line
    output wire        slot_dma_master,
    output wire        slot_dma_req,
    output wire [15:0] slot_dma_addr,
    output wire        slot_dma_we,
    output wire [7:0]  slot_dma_wdata
);
    // ---------------------------------------------------------------- PHI2
    // phi2_q is the cycle phase register; the phi2 *pin* is held low while the
    // Z80 owns the bus, parking the fully-static 65C02 between instructions.
    reg  phi2_q = 1'b0;
    assign phi2 = (z80_master || dbg_master) ? 1'b0 : phi2_q;
    assign dbg_phi2 = phi2_q;
    reg [6:0] cnt = 7'd0;
    reg [6:0] half = 7'd56;
    reg [6:0] line_cyc = 7'd0;   // 0..64 at 1.023 MHz
    reg [1:0] spd = 2'd0;        // the speed of the current cycle
    reg       stretched = 1'b0;

    // Turbo (Q2E_CMD_SPEED_CFG, PRD 6 FR1.1).  The machine rate is only ever
    // taken at a cycle boundary, so no PHI2 phase is cut short.  With slow_disk
    // set the machine also drops to 1.023 MHz for every cycle in which the Disk
    // II motor is on, and for about a second after it stops: the boot ROM's
    // nibble loop and RWTS count cycles, so they keep Apple timing in turbo.
    // disk_tail counts the free-running 1.023 MHz scanner ticks (defined below),
    // which are the same length at every machine speed.
    wire       slow_disk = speed[2];
    wire [1:0] rate      = speed[1:0];
    reg  [9:0] disk_tail = 10'd0;
    wire       disk_busy;

    reg  ddr_q = 1'b0;            // this cycle goes to DDR3
    reg  [2:0] m_tail = 3'b000;   // m_rdata -> d_out -> d_pin_r -> 2 ticks setup before PHI2 fall
    always @(posedge clk) m_tail <= {m_tail[1:0], m_go | m_busy};
    wire hold      = ddr_q && (m_go || m_busy || m_tail != 3'b000);

    reg  last_q    = 1'b0;
    wire low_last  = !phi2_q && last_q;
    wire high_last =  phi2_q && last_q && !hold;
    // One-tick-later cycle end for the 1 MHz-class consumers (Disk II step, NSC
    // bus cycle).  high_last is combinational from hold (DDR3 busy), and the
    // ddr_q -> hold -> high_last -> disk2_store/NSC paths are the clk_bus long
    // pole; an 8.7 ns shift is invisible to a 4 us disk bit cell or a ROM read.
    reg  cycle_end = 1'b0;
    always @(posedge clk) cycle_end <= high_last;
    wire io_last   =  phi2_q && last_q;             // Local I/O is non-DDR3, unaffected by hold
    wire io_page   = (A[15:12] == 4'hC);
    wire stretch   = low_last && spd != 2'd0 && !stretched && io_page;

    wire [6:0] line_nxt = (line_cyc == 7'd64) ? 7'd0 : line_cyc + 7'd1;

    // The SoftCard's bus cycles always run at the 1.023 MHz cycle shape: the
    // Z80's /WAIT is tied to the Apple cycle, so a faster machine speed would
    // just run the Z80 past the disk controller's timing.  disk_busy does the
    // same for the Disk II while its motor runs (see above).
    wire [1:0] cyc_spd = (z80_master || dbg_master || disk_busy) ? 2'd0 : rate;

    always @(posedge clk) begin
        if (rst) begin
            phi2_q <= 1'b0; cnt <= 7'd0; half <= 7'd56; line_cyc <= 7'd0;
            spd <= 2'd0; stretched <= 1'b0; last_q <= 1'b0;
        end else if (stretch) begin
            stretched <= 1'b1;
            half      <= 7'd56;
            cnt       <= cnt + 7'd1;
            last_q    <= 1'b0;
        end else if (((z80_master && !z80_req) || (dbg_master && !dbg_req)) && !phi2_q) begin
            cnt    <= 7'd0;              // idle: no Z80/debug access to serve
            last_q <= 1'b0;
        end else if (low_last) begin
            phi2_q <= 1'b1;
            cnt    <= 7'd0;
            last_q <= 1'b0;
        end else if (high_last) begin
            phi2_q     <= 1'b0;
            cnt        <= 7'd0;
            last_q     <= 1'b0;
            spd        <= cyc_spd;
            stretched  <= 1'b0;
            line_cyc   <= line_nxt;
            half       <= (cyc_spd == 2'd1) ? 7'd16 :
                          (cyc_spd == 2'd2) ? 7'd8  :
                          (line_nxt == 7'd64) ? 7'd64 : 7'd56;
        end else if (phi2_q && last_q)
            ;   // held high for DDR3
        else begin
            cnt    <= cnt + 7'd1;
            last_q <= (cnt == half - 7'd2);
            // At 7.16 MHz (half=8), a U11 SRAM read needs 1 extra tick (half=9) so
            // d_pin_r is stable for 2 full clk_bus ticks (17.5 ns) before PHI2 falls.
            // Checked at cnt==0 from registered sram_q/rd_q to stay off the low_last path.
            if (phi2_q && cnt == 7'd0 && spd == 2'd2 && !stretched && sram_q && rd_q)
                half <= 7'd9;
        end
    end

    // ------------------------------------------------- 1 MHz video scanner
    // Apple beam position for $C019 (and later the floating bus): 65 cycles a
    // line (the 65th 16 dots long), 262 lines.
    reg [6:0] sc_tick = 7'd0;
    reg [6:0] sc_col = 7'd0;
    reg [8:0] sc_line = 9'd0;
    always @(posedge clk)
        if (sc_tick == ((sc_col == 7'd64) ? 7'd127 : 7'd111)) begin
            sc_tick <= 7'd0;
            if (sc_col == 7'd64) begin
                sc_col  <= 7'd0;
                sc_line <= (sc_line == 9'd261) ? 9'd0 : sc_line + 9'd1;
            end else
                sc_col <= sc_col + 7'd1;
        end else
            sc_tick <= sc_tick + 7'd1;
    wire vbl_i = (sc_line >= 9'd192);
    assign vbl = vbl_i;
    wire ce_1m = (sc_tick == 7'd0);

    // Disk auto-slow tail (see the header of the speed block above).  Reloading
    // while the motor runs means the count only starts when it stops.
    always @(posedge clk)
        if (!slow_disk) disk_tail <= 10'd0;
        else if (dsk_dbg_flags[4]) disk_tail <= 10'd1023;
        else if (ce_1m && disk_tail != 10'd0) disk_tail <= disk_tail - 10'd1;
    assign disk_busy = slow_disk && (dsk_dbg_flags[4] || disk_tail != 10'd0);

    // --------------------------------------------------- PSG clock (AY + SSI)
    // The card ties the AY and SSI-263 clock pins to the CPU clock, so run them
    // at exactly PHI0's rate: 14.31818 MHz / 14 = 1.022727 MHz = 112 clk_bus
    // ticks, in every machine speed.  (The scanner tick above averages
    // 1.0205 MHz because its 65th cycle runs long; using it sat ~0.2% flat in
    // AY pitch.)
    reg [6:0] psg_div = 7'd0;
    wire ce_psg = (psg_div == 7'd111);
    always @(posedge clk) begin
        psg_div   <= ce_psg ? 7'd0 : psg_div + 7'd1;
        mb_ce_psg <= ce_psg;
    end

    // -------------------------------------------------------- soft switches
    reg lc_bank2 = 1'b0, lc_read_ram = 1'b0, lc_write_ram = 1'b0, lc_pre_write = 1'b0;
    reg intcxrom = 1'b0, slotc3rom = 1'b0, intc8rom = 1'b0;
    reg ramrd = 1'b0, ramwrt = 1'b0, altzp = 1'b0, ioudis = 1'b0;

    // --------------------------------------------- cycle decode (last low tick)
    // The SoftCard's Z80 injects its cycles here, at the source: everything
    // below (RAM routing, soft switches, slots, DDR3 hold) then serves Z80
    // cycles exactly as it serves the 6502's.
    wire [15:0] A      = dbg_master ? dbg_addr :
                         z80_master ? z80_addr : a_in;
    wire        rd     = dbg_master ? !dbg_we :
                         z80_master ? !z80_we   : rwb;
    wire [7:0]  din    = dbg_master ? dbg_wdata :
                         z80_master ? z80_wdata : d_in;
    wire        hi_mem = (A[15:12] == 4'hD) || (A[15:13] == 3'b111);   // $D000-$FFFF
    wire        lo_ram = (A[15:14] != 2'b11);                           // $0000-$BFFF
    wire        zp     = (A[15:9] == 7'd0);                             // $0000-$01FF
    wire        txt    = (A[15:10] == 6'b000001);                       // $0400-$07FF
    wire        hgr    = (A[15:13] == 3'b001);                          // $2000-$3FFF
    // 80STORE makes PAGE2 the bank selector for text page 1, and for hires page 1
    // when HIRES is on.  In those windows PAGE2 overrides RAMRD/RAMWRT in BOTH
    // directions: PAGE2=0 must force main even when RAMRD/RAMWRT says aux.
    wire        page2_ovr = store80 && (txt || (hires_mode && hgr));
    wire        aux    = dbg_master ? dbg_aux :
                         (zp || hi_mem) ? altzp :
                         page2_ovr      ? page2 :
                         rd             ? ramrd : ramwrt;
    wire        ram    = lo_ram || (hi_mem && (rd ? lc_read_ram : lc_write_ram));
    wire        a12    = A[12] ^ ((A[15:12] == 4'hD) && !lc_bank2);

    // Which RAM answers this cycle: the two display windows in block RAM, and
    // everything else the CPU owns in U11.  Main windows are block RAM; aux
    // windows are DDR3 (the video reads them through the line buffer), and all
    // other low RAM - main and aux - is the CPU-only SRAM.  `sram_sel` must be
    // the truth for the cycle, latched like ram_q/ddr_q, and it is also what
    // gates CE# so the part stays off the bus on every other cycle.
    function win;                    // a main display window (block RAM)
        input [15:0] a;
        win = (a[15:10] == 6'b000001) || (a[15:10] == 6'b000010) ||   // text  $0400-$0BFF
              (a[15:13] == 3'b001)    || (a[15:13] == 3'b010);        // hi-res $2000-$5FFF
    endfunction
    // The block RAM's own address: text 0..2047, then hi-res 2048..18431.
    // Only meaningful for a window address; the capture port can be handed
    // anything, and a read outside a window returns 0 instead (see vdata).
    function [14:0] mem_idx;
        input [15:0] a;
        mem_idx = (a[15:13] == 3'b001 || a[15:13] == 3'b010)
                ? 15'd2048 + {1'b0, a[13:0] - 14'h2000}
                : {4'b0, a[10:0] - 11'h400};
    endfunction

    // -------------------------------------------- floating bus: Apple scanner
    // The //e's floating bus is the byte the *Apple* video scanner fetched in
    // this cycle, not the HDMI scanner's last fetch.  The scanner runs at the
    // CPU cycle rate (sc_col 0..64, sc_line 0..261), so its address is the
    // text/lo-res or hi-res address for the current mode and page, with
    // H = sc_col & 0x3F.  H 40..63 reads the screen holes / following row, as
    // the machine does; V 192..261 keeps fetching through VBL.
    //
    // The fetch uses the main RAM's CPU port during PHI2 low (PHI1), when the
    // CPU does not use it, and is latched before low_last so the CPU's own
    // read is untouched.  The address is registered so the BRAM address/CE
    // cone does not grow a combinational scanner mux (the top clk_bus path).
    wire [7:0]  scan_v      = sc_line[7:0];
    wire [5:0]  scan_h      = sc_col[5:0];
    wire [2:0]  scan_glyph  = scan_v[2:0];              // line within the 8-line block
    wire [1:0]  scan_vgroup = scan_v[7:6];              // 64-line group
    wire [6:0]  scan_rgo    = (scan_vgroup == 2'd1) ? 7'd40 :
                              (scan_vgroup == 2'd2) ? 7'd80 : 7'd0;
    wire [9:0]  scan_roff   = {scan_v[5:3], 7'd0} + {3'd0, scan_rgo};
    wire        scan_text   = text_mode || (mixed_mode && (sc_line >= 9'd160));
    wire        scan_hgr    = hires_mode && !scan_text;
    wire        scan_pg2    = page2 && !store80;
    wire [15:0] scan_base   = scan_hgr ? (scan_pg2 ? 16'h4000 : 16'h2000)
                                       : (scan_pg2 ? 16'h0800 : 16'h0400);
    wire [15:0] scan_addr   = scan_hgr
                            ? (scan_base + {3'd0, scan_glyph, 10'd0} + {6'd0, scan_roff} + {10'd0, scan_h})
                            : (scan_base + {6'd0, scan_roff} + {10'd0, scan_h});
    wire [14:0] scan_idx    = mem_idx(scan_addr);
    reg  [14:0] scan_idx_q  = 15'd0;
    always @(posedge clk) scan_idx_q <= scan_idx;

    // Fetch tick relative to the PHI2 phase, so it exists at 1.023 MHz (56)
    // and in turbo (16 -> 4, 8 -> 1): set the address, let the BRAM read
    // settle, latch the byte, then hand the port back before low_last.
    wire [6:0]  fetch_t     = (half >= 7'd56) ? 7'd8 : (half >= 7'd16) ? 7'd4 : 7'd1;
    // The select and latch are registered so the BRAM address/CE cone sees a
    // flop, not a 7-bit comparator.  The unregistered version missed timing
    // (104.0 MHz against 114.546 on q2e_developer, 11 levels).
    reg         scan_sel_q   = 1'b0;
    reg         scan_latch_q = 1'b0;
    always @(posedge clk) begin
        scan_sel_q   <= !phi2_q && !z80_master && !dbg_master && resb &&
                        (cnt >= fetch_t) && (cnt <= fetch_t + 7'd2);
        scan_latch_q <= scan_sel_q && (cnt == fetch_t + 7'd2);
    end

    wire        win_a    = win(A);
    // U11 holds every CPU-only low-RAM cycle; only the display windows leave it
    // (main -> block RAM, aux -> DDR3 for the video's line buffer).  RAMWorks
    // banks 1..255 are CPU-only DDR3: all aux RAM and the aux language card.
    reg         rw_nonzero = 1'b0;
    wire        rw_aux   = aux && rw_nonzero;
    wire        sram_sel = ram && (!lo_ram || !win_a) && !rw_aux;
    wire        ddr      = ram && aux && ((lo_ram && win_a) || rw_nonzero);

    reg  [15:0] a_q = 16'h0000;
    reg         rd_q = 1'b1, ram_q = 1'b0;
    reg         sram_q = 1'b0, sram_we_q = 1'b0, sram_a12_q = 1'b0, sram_a16_q = 1'b0;
    reg         z80_wr_d = 1'b0;   // driving the Z80's write data onto D for U11
    reg         dbg_wr_d = 1'b0;   // ... and the debugger DMA's write data likewise

    // The DDR3 address one tick later, built from the registered cycle.  The
    // live A -> decode -> adder -> m_addr path was the clk_bus critical path
    // (SoftCard address -> DDR3); at 1.023 MHz the read still has ~480 ns of
    // high phase after the one-tick delay.
    wire [16:0] cpu_phys_q = {sram_a16_q, a_q[15:13], sram_a12_q, a_q[11:0]};
    wire        rw_aux_q   = !sram_a16_q && rw_nonzero;
    // RAMWorks aux: the bank is bits 23:16 and the aux address is bits 15:0.
    // cpu_phys_q[16] is 0 for aux, so rw_base + phys has no carry out of bit 15
    // and is just an OR.  The 17-bit carry chain was the release critical path.
    wire [25:0] cpu_ddr_q  = rw_aux_q
                           ? (26'h1000000 | {2'd0, rw_bank, 16'd0} | {10'd0, cpu_phys_q[15:0]})
                           : {9'd0, cpu_phys_q};

    // U11: the language card and the CPU-only main ranges.  The part sees the
    // bus address; only A12 (language-card remap) and A16 (bank) come from us.
    // Registered on low_last so sram_req fires at phi2_q && cnt==0 directly from
    // a flop (breaks the cnt -> u_sram/sram_we critical path).
    reg         sram_req = 1'b0;
    wire [7:0]  sram_rdata;
    wire        sram_ack;

    always @(posedge clk) begin
        m_go     <= 1'b0;
        sram_req <= 1'b0;
        if (rst) begin
            d_oe <= 1'b0; ram_q <= 1'b0; ddr_q <= 1'b0;
            sram_q <= 1'b0; z80_wr_d <= 1'b0; dbg_wr_d <= 1'b0;
        end else begin
            if (low_last && !stretch) begin
                a_q    <= A;
                rd_q   <= rd;
                ram_q  <= ram;
                ddr_q  <= ddr;
                sram_q    <= sram_sel;
                sram_req  <= sram_sel;
                sram_we_q <= !rd;
                sram_a12_q <= a12;
                sram_a16_q <= !aux;
            end
            if (phi2_q && cnt == 7'd0) begin
                m_addr <= cpu_ddr_q;
                m_we   <= !rd_q;
                if (ddr_q && rd_q) m_go <= 1'b1;
            end
            if (phi2_q && cnt == 7'd6 && ddr_q && !rd_q) begin
                m_wdata <= din;
                m_go    <= 1'b1;
            end
            // FPGA read data on D from rise + 1 to fall + 2.  For a U11 read the
            // part drives D until OE# is released 4 cycles in, so we take the bus
            // after that; for a Z80 write the FPGA is the source (the CPU floats).
            if (phi2_q && cnt == 7'd0)
                d_oe <= rd_q && !z80_master && !sram_q;
            if (phi2_q && cnt == ((half > 7'd12) ? 7'd8 : 7'd6) && sram_q && rd_q && !z80_master)
                d_oe <= 1'b1;
            if (phi2_q && cnt == 7'd1 && z80_master && sram_q && !rd_q) begin
                d_oe  <= 1'b1;               // d_out is driven with z80_wdata by the
                z80_wr_d <= 1'b1;            // d_out block below (one driver only)
            end
            if (phi2_q && cnt == 7'd1 && dbg_master && sram_q && !rd_q) begin
                d_oe    <= 1'b1;             // same for a debug DMA write to U11
                dbg_wr_d <= 1'b1;
            end
            if (!phi2_q && cnt == 7'd1) begin
                d_oe     <= 1'b0;
                z80_wr_d <= 1'b0;
                dbg_wr_d <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------- U11 language card
    machine_ram u_sram (
        .clk(clk), .rst(rst), .half(half),
        .req(sram_req), .we(sram_we_q),
        .a12(sram_a12_q), .a16(sram_a16_q),
        .d_in(d_in),
        .rdata(sram_rdata), .ack(sram_ack),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16)
    );

    // ----------------------------------------------------------- main RAM
    // The two display windows only: 2 KB text ($0400-$0BFF) then 16 KB hi-res
    // ($2000-$5FFF), 18 KB in 9 blocks; port B is the video's.  The CPU-only
    // main ranges are in U11, so any CPU write that reaches here is a window
    // write by definition.
    reg [7:0] mem [0:18431];
    // synthesis translate_off
    integer i;
    initial for (i = 0; i < 18432; i = i + 1) mem[i] = 8'h00;
    // synthesis translate_on
    reg [7:0] mem_q = 8'h00;

    wire mem_we = high_last && ram_q && !ddr_q && !sram_q && !rd_q;
    // The splash and the power-up random fill can only reach block RAM, so an
    // address outside the windows is dropped: U11's bus belongs to the CPU.
    // The splash address arrives in an earlier SPI frame than its data byte,
    // so the compacted index and the window check are registered once rather
    // than sitting in the BRAM address/CE cone (the top clk_bus path).  The
    // write itself still happens on the data byte's splash_we pulse.
    reg [14:0] splash_idx    = 15'd0;
    reg        splash_ok     = 1'b0;
    reg        splash        = 1'b0;
    reg  [7:0] splash_data_q = 8'h00;
    reg [14:0] a_mem_idx_q   = 15'd0 /* synthesis syn_preserve = 1 */;
    always @(posedge clk) begin
        splash_idx    <= mem_idx(splash_addr);
        splash_ok     <= win(splash_addr);
        splash        <= splash_we && !resb && splash_ok;
        splash_data_q <= splash_data;
        a_mem_idx_q   <= mem_idx(a_q);
    end
    wire [14:0] mem_a  = scan_sel_q ? scan_idx_q :
                         splash ? splash_idx : a_mem_idx_q;
    reg [7:0] mem_q2 = 8'h00;
    always @(posedge clk) begin
        if (mem_we || splash) mem[mem_a] <= splash ? splash_data_q : din;
        else                  mem_q      <= mem[mem_a];
        mem_q2 <= mem_q;
    end

    // The scanner byte, latched one tick after the BRAM read (fetch_t sets the
    // address, fetch_t+1 loads mem_q, fetch_t+2 registers the latch and
    // fetch_t+3 loads float_q).
    reg [7:0] float_q = 8'h00;
    always @(posedge clk)
        if (scan_latch_q)
            float_q <= mem_q;

    // ---------------------------------------------------- VRAM / RAM Capture (Port B)
    reg [7:0]  cap_buf [0:31];
    reg [15:0] cap_addr_lat = 16'd0;
    reg        cap_reading = 1'b0;
    reg [5:0]  cap_step = 6'd0;
    reg        cap_done_pix = 1'b0;
    reg [7:0]  cap_val0 = 8'h00;

    // Cross cap_req from clk to vclk domain via toggle
    reg cap_req_toggle = 1'b0;
    always @(posedge clk) begin
        if (rst)
            cap_req_toggle <= 1'b0;
        else if (cap_req)
            cap_req_toggle <= ~cap_req_toggle;
    end

    // Async-assert, sync-deassert reset synchronizer into vclk domain
    reg [1:0] vclk_rst_sync = 2'b11;
    always @(posedge vclk or posedge rst) begin
        if (rst) vclk_rst_sync <= 2'b11;
        else     vclk_rst_sync <= {vclk_rst_sync[0], 1'b0};
    end
    wire vclk_rst = vclk_rst_sync[1];

    // Track whether cap_window has ever been driven high (real HDMI timing vs
    // unit testbenches that tie cap_window=0). When driven, Main captures also
    // wait for cap_window so Port B reads never glitch active HDMI video.
    reg cap_win_seen = 1'b0;
    always @(posedge vclk) begin
        if (vclk_rst)        cap_win_seen <= 1'b0;
        else if (cap_window) cap_win_seen <= 1'b1;
    end

    reg [2:0] cap_req_sync = 3'b000;
    always @(posedge vclk) begin
        if (vclk_rst)
            cap_req_sync <= 3'b000;
        else
            cap_req_sync <= {cap_req_sync[1:0], cap_req_toggle};
    end
    wire cap_start = (cap_req_sync[2] ^ cap_req_sync[1]);

    // fill_done is a toggle from the DDR3 clock.  Latch its synchronised level
    // when a capture fill starts and wait for that level to change; the fixed
    // counter stays as a timeout in case an edge is ever missed.
    reg [2:0] cap_fill_sync = 3'b000;
    always @(posedge vclk) begin
        if (vclk_rst) cap_fill_sync <= 3'b000;
        else          cap_fill_sync <= {cap_fill_sync[1:0], fill_done};
    end

    reg        cap_from_aux = 1'b0, cap_fill_wait = 1'b0;
    reg        cap_filling = 1'b0;
    reg        cap_fill_ref = 1'b0;        // fill_done level when this fill began
    reg [10:0] cap_wait = 11'd0;           // fallback: ~76 us if the edge is missed
    assign cap_fill_addr = cap_addr_lat;
    assign cap_col       = {1'b0, cap_step[4:0]};
    assign cap_line_busy = cap_from_aux && (cap_filling || cap_reading);

    wire [15:0] vaddr_mux = cap_reading ? (cap_addr_lat + {10'd0, cap_step[4:0]}) : vaddr;

    always @(posedge vclk) begin
        // Only the windows are in block RAM.  A capture of a CPU-only range
        // reads 0: the FPGA cannot reach U11 while the CPU owns its address
        // pins, and the firmware's `mem` command says so (Code/Firmware README).
        vdata <= win(vaddr_mux) ? mem[mem_idx(vaddr_mux)] : 8'h00;
        if (vclk_rst) begin
            cap_reading  <= 1'b0;
            cap_step     <= 6'd0;
            cap_done_pix <= 1'b0;
            cap_val0     <= 8'h00;
            cap_from_aux  <= 1'b0;
            cap_fill_wait <= 1'b0;
            cap_filling   <= 1'b0;
            cap_fill_start <= 1'b0;
        end else begin
            cap_done_pix <= 1'b0;
            cap_fill_start <= 1'b0;
            if (cap_start) begin
                cap_addr_lat  <= cap_addr;
                cap_from_aux  <= cap_aux;
                cap_fill_wait <= cap_aux || cap_win_seen;
                cap_reading   <= !cap_aux && !cap_win_seen;
                cap_step      <= 6'd0;
            end else if (cap_fill_wait) begin
                if (cap_window) begin
                    cap_fill_wait  <= 1'b0;
                    if (cap_from_aux) begin
                        cap_filling    <= 1'b1;
                        cap_fill_start <= 1'b1;
                        cap_wait       <= 11'd0;
                        cap_fill_ref   <= cap_fill_sync[2];
                    end else begin
                        cap_reading    <= 1'b1;
                    end
                end
            end else if (cap_filling) begin
                cap_wait <= cap_wait + 11'd1;
                if (cap_fill_sync[2] != cap_fill_ref || &cap_wait) begin
                    cap_filling <= 1'b0;
                    cap_reading <= 1'b1;
                end
            end else if (cap_reading) begin
                cap_step <= cap_step + 6'd1;
                if (cap_step > 6'd0) begin
                    cap_buf[cap_step - 6'd1] <= cap_from_aux ? cap_aux_data : vdata;
                end
                if (cap_step == 6'd1) begin
                    cap_val0 <= vdata;
                end
                if (cap_step == 6'd32) begin
                    cap_reading  <= 1'b0;
                    cap_done_pix <= 1'b1;
                end
            end
        end
    end

    // Copper polls this toggle against cap_req_toggle in telemetry byte 13
    reg cap_done_toggle = 1'b0;
    always @(posedge vclk) begin
        if (vclk_rst)
            cap_done_toggle <= 1'b0;
        else if (cap_done_pix)
            cap_done_toggle <= ~cap_done_toggle;
    end

    // Synchronize vclk capture status signals to clk (clk_bus) domain for telemetry
    reg [1:0] cap_done_sync = 2'b00;
    reg [1:0] cap_reading_sync = 2'b00;
    reg [1:0] cap_done_pix_sync = 2'b00;
    always @(posedge clk) begin
        if (rst) begin
            cap_done_sync     <= 2'b00;
            cap_reading_sync  <= 2'b00;
            cap_done_pix_sync <= 2'b00;
        end else begin
            cap_done_sync     <= {cap_done_sync[0], cap_done_toggle};
            cap_reading_sync  <= {cap_reading_sync[0], cap_reading};
            cap_done_pix_sync <= {cap_done_pix_sync[0], cap_done_pix};
        end
    end

    assign cap_byte_out = cap_buf[cap_byte_idx];
    assign cap_dbg_flags = {cap_req_toggle, cap_done_sync[1], cap_reading_sync[1], cap_done_pix_sync[1], 4'b0000};
    assign cap_dbg_val   = cap_val0;

    // ------------------------------------------------------------- ROM
    // 16 KB system ROM at $C000-$FFFF ($C100-$CFFF is the internal slot ROM).
    `include "src/q2e_protocol.vh"
    reg [7:0] rom [0:16383];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/apple2e_rom.hex", rom);
`endif
    reg [7:0] rom_q = 8'h00;
    always @(posedge clk) begin
        if (rom_stage_we && (rom_stage_id == Q2E_ROM_ID_SYS))
            rom[rom_stage_addr[13:0]] <= rom_stage_data;
        rom_q <= rom[a_q[13:0]];
    end

    // --------------------------------------------- input / keyboard controller
    wire       kbd_in_bit;
    wire       akd, kbd_reset_req;

    // Two resets.  cpu_rst: the machine is not up (DDR3 not ready, RESET button); the
    // keyboard takes the RESET key itself, so it cannot be reset by RESB.  resb_rst: every
    // RESB low, which is what a real card's /RESET sees.  Copper loads disks with RESB low,
    // so the disk store must stay on cpu_rst.
    // Registered so downstream async-reset consumers (e.g. input_controller) cannot glitch.
    reg  cpu_rst  = 1'b1;
    always @(posedge clk) cpu_rst <= rst || !cpu_run;
    wire resb_rst = rst || !resb;

    wire        mouse_event_stb;
    wire [7:0]  mouse_dx;
    wire [7:0]  mouse_dy;
    wire        mouse_btn0;
    wire        mouse_btn1;

    input_controller u_kbd (
        .clk(clk),
        .reset(cpu_rst),
        .ce_1m(ce_1m),
        .byte_valid(key_stb),
        .byte_in(key_byte),
        .io_addr(a_q[7:0]),
        .io_read(io_last && rd_q && (a_q[15:8] == 8'hC0)),
        .io_write(io_last && !rd_q && (a_q[15:8] == 8'hC0)),
        .in_bit(kbd_in_bit),
        .kbd_data_out(kbd_data_out),
        .key_strobe(kbd_strobe_out),
        .akd_out(akd),
        .kbd_reset(kbd_reset_req),
        .mouse_event_stb(mouse_event_stb),
        .mouse_dx(mouse_dx),
        .mouse_dy(mouse_dy),
        .mouse_btn0(mouse_btn0),
        .mouse_btn1(mouse_btn1)
    );
    assign akd_out = akd;

    // ------------------------------------------------ Modular Slot Interconnect
    wire [7:0] slot_dout;
    wire       slot_dout_oe;
    wire       slot_inh_n;
    reg  [7:0] slot_dout_q    = 8'h00 /* synthesis syn_preserve = 1 */;
    reg        slot_dout_oe_q = 1'b0  /* synthesis syn_preserve = 1 */;
    reg        slot_inh_n_q   = 1'b1  /* synthesis syn_preserve = 1 */;
    always @(posedge clk) begin
        slot_dout_q    <= slot_dout;
        slot_dout_oe_q <= slot_dout_oe;
        slot_inh_n_q   <= slot_inh_n;
    end
    wire       page_c0 = (a_q[15:8] == 8'hC0);
    wire        card_set_stb;    // a clock card (Thunderclock) set the time
    wire [63:0] card_set_data;

    reg vbl_last = 1'b0;
    always @(posedge clk) vbl_last <= vbl_i;
    wire vbl_strobe = vbl_i && !vbl_last;

    a2_slots u_slots (
        .clk(clk),
        .rst(rst),
        .cpu_rst(cpu_rst),
        .resb_rst(resb_rst),
        .high_last(high_last),
        .low_last(low_last),
        .io_last(io_last),
        .cycle_end(cycle_end),
        .ce_1m(ce_1m),
        .ce_psg(ce_psg),
        .spd(spd),
        .a_q_in(a_q),
        .din(din),
        .rd_q(rd_q),
        .intcxrom(intcxrom),
        .intc8rom(intc8rom),
        .slotc3rom(slotc3rom),
        .slot_dout(slot_dout),
        .slot_dout_oe(slot_dout_oe),
        .slot_irq(slot_irq),
        .slot_nmi(slot_nmi),
        .slot_inh_n(slot_inh_n),
        .slot_dma_master(slot_dma_master),
        .slot_dma_req(slot_dma_req),
        .slot_dma_addr(slot_dma_addr),
        .slot_dma_we(slot_dma_we),
        .slot_dma_wdata(slot_dma_wdata),
        .slot_dma_ack(z80_ack),
        .slot_dma_rdata(z80_rdata),
        .rtc_bcd(rtc_bcd),
        .card_set_stb(card_set_stb),
        .card_set_data(card_set_data),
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
        .mb_left(mb_left),
        .mb_right(mb_right),
        .dsk_audio(dsk_audio),
        .sc_hit(sc_hit),
        .dsk_dbg_flags(dsk_dbg_flags),
        .dsk_head(dsk_head),
        .dsk_fl_wr(dsk_fl_wr),
        .dsk_fl_wr_drv(dsk_fl_wr_drv),
        .dsk_fl_wr_blk(dsk_fl_wr_blk),
        .dsk_up_go(dsk_up_go),
        .dsk_up_drv(dsk_up_drv),
        .dsk_up_addr(dsk_up_addr),
        .dsk_up_data(dsk_up_data),
        .dsk_up_last(dsk_up_last),
        .dsk_rb_go(dsk_rb_go),
        .dsk_rb_drive(dsk_rb_drive),
        .dsk_rb_word(dsk_rb_word),
        .dsk_rb_done(dsk_rb_done),
        .dsk_rb_data(dsk_rb_data),
        .dsk_up_ro(dsk_up_ro),
        .dsk_up_bad(dsk_up_bad),
        .dsk_up_busy(dsk_up_busy),
        .dsk_up_done(dsk_up_done),
        .dsk_go(dsk_go),
        .dsk_addr(dsk_addr),
        .dsk_we(dsk_we),
        .dsk_wdata(dsk_wdata),
        .dsk_rdata(dsk_rdata),
        .dsk_ack(dsk_ack),
        .hd_present(hd_present),
        .hd_ro(hd_ro),
        .hd_size0(hd_size0),
        .hd_size1(hd_size1),
        .hd_go(hd_go),
        .hd_addr(hd_addr),
        .hd_we(hd_we),
        .hd_be(hd_be),
        .hd_wdata(hd_wdata),
        .hd_rdata(hd_rdata),
        .hd_ack(hd_ack),
        .hd_wb_go(hd_wb_go),
        .hd_wb_drv(hd_wb_drv),
        .hd_wb_blk(hd_wb_blk),
        .hd_rb_go(hd_rb_go),
        .hd_rb_ok(hd_rb_ok),
        .hd_sd_busy(hd_sd_busy),
        .hd_port_busy(hd_port_busy),
        .lc_read_ram(lc_read_ram),
        .rom_stage_we(rom_stage_we),
        .rom_stage_id(rom_stage_id),
        .rom_stage_addr(rom_stage_addr),
        .rom_stage_data(rom_stage_data),
        .vbl_strobe(vbl_strobe),
        .mouse_event_stb(mouse_event_stb),
        .mouse_dx(mouse_dx),
        .mouse_dy(mouse_dy),
        .mouse_btn0(mouse_btn0),
        .mouse_btn1(mouse_btn1),
        .pcpi_go(pcpi_go),
        .pcpi_addr(pcpi_addr),
        .pcpi_we(pcpi_we),
        .pcpi_wdata(pcpi_wdata),
        .pcpi_rdata(pcpi_rdata),
        .pcpi_ack(pcpi_ack)
    );

    reg z80_cyc = 1'b0;                 // the cycle in flight belongs to the Z80
    always @(posedge clk) begin
        if (rst)                                 z80_cyc <= 1'b0;
        else if (low_last && !stretch && z80_master) z80_cyc <= 1'b1;
        else if (high_last)                      z80_cyc <= 1'b0;
    end
    assign z80_ack   = high_last && z80_cyc;   // DDR3 hold already delays high_last
    assign z80_rdata = d_out;

    // The debug DMA's injected cycles, on the same pattern (design 4.3).  The
    // read data is d_out at the cycle's high_last: U11/window/ROM data has
    // settled there and a DDR3 read holds high_last until it has.
    reg dbg_cyc = 1'b0;
    always @(posedge clk) begin
        if (rst)                                dbg_cyc <= 1'b0;
        else if (low_last && !stretch && dbg_master) dbg_cyc <= 1'b1;
        else if (high_last)                     dbg_cyc <= 1'b0;
    end
    // The ack lands one tick AFTER the cycle's last tick: d_out for this cycle
    // is latched on the last tick itself, so sampling there would return the
    // previous byte.  One tick later d_out holds this cycle's byte and the bus
    // is idle (nothing re-latches until the next dbg_req).
    reg dbg_ack_q = 1'b0;
    // the overrides win for the capture too (a peek of $C040 / the trampoline
    // / a DMA-written byte must read back what the CPU would see)
    wire dbg_go_sel = page_c0 && (a_q[7:0] == 8'h40);
    wire [7:0] dbg_pin_data_w = dbg_wr_d     ? dbg_wdata :
                                dbg_go_sel   ? {dbg_go, 7'b0000000} :
                                dbg_tramp_byte;
    wire dbg_pin_ovr_w = dbg_wr_d | dbg_go_sel | dbg_tramp_sel;
    assign dbg_pin_ovr  = dbg_pin_ovr_w;
    assign dbg_pin_data = dbg_pin_data_w;
    always @(posedge clk) begin
        dbg_ack_q <= high_last && dbg_cyc;
        // capture the PIN bus: it already carries whichever source answered
        // (U11, window, ROM, DDR3, or the debugger override), so this adds
        // nothing to the d_out chain's fan-out.
        dbg_rdata <= d_in;
    end
    assign dbg_ack = dbg_ack_q;

    // Registered cycle taps for the debugger (design 6.1): the strobe runs at
    // cnt==6, ~52 ns after the fall, so the SYNC pin (tADS <= 40 ns) is valid
    // and the compare has ~48 ticks of setup before RDY must be seen at the
    // PHI2 fall that ends the matched fetch.
    assign dbg_cmp_stb = phi2_q && (cnt == 7'd6);
    assign dbg_a       = a_q;
    assign dbg_rwb     = rd_q;

    // Trace taps (design 4.1's ring): dbg_last_stb marks high_last (once per
    // CPU cycle, even on DDR3-held cycles) and dbg_held latches whether hold
    // stretched this cycle.
    // The cycle's data byte is assembled in q2e (dbg_d) from d_pin_r -- the
    // registered pin-drive copy that already keeps the pad load off d_out --
    // plus the pins for writes: tapping d_out directly here cost the whole
    // d_out family ~1.3 ns of routing (design 6.1's rule, learned the hard
    // way during the ring bring-up).
    reg held_cyc = 1'b0;
    always @(posedge clk) begin
        if (rst || low_last)               held_cyc <= 1'b0;
        else if (phi2_q && last_q && hold) held_cyc <= 1'b1;
    end
    assign dbg_last_stb = high_last;
    assign dbg_held     = held_cyc;

    // ---------------------------------------------------- FPGA read data
    reg sw_bit;
    always @(*) begin
        case (a_q[3:0])
            4'h0: sw_bit = akd;             // $C010: any key down
            4'h1: sw_bit = lc_bank2;
            4'h2: sw_bit = lc_read_ram;
            4'h3: sw_bit = ramrd;
            4'h4: sw_bit = ramwrt;
            4'h5: sw_bit = intcxrom;
            4'h6: sw_bit = altzp;
            4'h7: sw_bit = slotc3rom;
            4'h8: sw_bit = store80;
            4'h9: sw_bit = ~vbl;            // RDVBLBAR
            4'hA: sw_bit = text_mode;
            4'hB: sw_bit = mixed_mode;
            4'hC: sw_bit = page2;
            4'hD: sw_bit = hires_mode;
            4'hE: sw_bit = altchar;
            4'hF: sw_bit = col80;
        endcase
    end

    // The floating bus byte is `float_q`, latched in the scanner block above:
    // nothing drives an empty slot, so it reads as the byte the Apple video
    // scanner fetched in this cycle.  Software tells an empty slot from a card
    // by that byte changing (MECC's Computer Inspector reads each $Cn page
    // twice), so a constant reads as an unknown card; beam-sync code now sees
    // the real raster fetch.

    wire int_cx = intcxrom ||
                  (a_q[15:8] == 8'hC3 && !slotc3rom) ||
                  (a_q[15:11] == 5'b11001 && intc8rom);

    // --------------------------------------------------- No-Slot Clock (DS1216)
    // The board's only clock (slot 2 is empty).  ProDOS has no driver for it built
    // in: a boot disk needs NS.CLOCK.SYSTEM, or CLOCK.SYSTEM, to date files.
    // nsc_clock always holds rtc_bcd (Copper's time, which every clock option reads); only
    // the NSC option lets it see ROM reads, so the other profiles have no phantom socket.
    wire nsc_active;
    wire nsc_data_bit;
    // The clock sits under the CD ROM, $C100-$DFFF.  A slot card's cycles are not reads of it.
    wire in_cd_rom = (a_q[15:13] != 3'b111);
`ifdef Q2E_CLOCK_NSC
    wire rom_read = rd_q && !ram_q && !page_c0 && !slot_dout_oe_q && in_cd_rom &&
                    ((a_q[15:12] == 4'hC) ? int_cx : 1'b1);
`else
    wire rom_read = 1'b0;
`endif

    nsc_clock u_nsc (
        .clk(clk),
        .bus_cycle_end(high_last),
        .a(a_q),
        .rom_read(rom_read),
        .rtc_sync_stb(rtc_sync_stb),
        .rtc_sync_data(rtc_sync_data),
        .rtc_sync_ack(rtc_sync_ack),
        .card_set_stb(card_set_stb),
        .card_set_data(card_set_data),
        .rtc_wr_seq(rtc_wr_seq),
        .nsc_active(nsc_active),
        .nsc_data_bit(nsc_data_bit),
        .rtc_bcd(rtc_bcd)
    );

    wire [7:0] nsc_rom_data = (nsc_active && a_q[2] && in_cd_rom) ? {rom_q[7:1], nsc_data_bit} : rom_q;

    // --------------------------------------------- ProDOS Driverless RTC Patch
`ifdef Q2E_CLOCK_PRODOS_CLK_PATCH
    // Pre-registers ProDOS date/time bitfields from rtc_bcd (updated every clk,
    // zero timing penalty on d_out):
    // $BF90: YYYYYYYM  (Year 0..99 bits 6..0, Month bit 3)
    // $BF91: MMMDDDDD  (Month bits 2..0, Day 1..31 bits 4..0)
    // $BF92: 00MMMMMM  (Minute 0..59 bits 5..0)
    // $BF93: 000HHHHH  (Hour 0..23 bits 4..0)
    wire [6:0] p_yr  = rtc_bcd[63:60] * 4'd10 + rtc_bcd[59:56];
    wire [3:0] p_mo  = rtc_bcd[55:52] * 4'd10 + rtc_bcd[51:48];
    wire [4:0] p_da  = rtc_bcd[47:44] * 4'd10 + rtc_bcd[43:40];
    wire [4:0] p_hr  = rtc_bcd[31:28] * 4'd10 + rtc_bcd[27:24];
    wire [5:0] p_mi  = rtc_bcd[23:20] * 4'd10 + rtc_bcd[19:16];

    reg [7:0] prodos_date_lo = 8'h00;
    reg [7:0] prodos_date_hi = 8'h00;
    reg [7:0] prodos_time_lo = 8'h00;
    reg [7:0] prodos_time_hi = 8'h00;

    always @(posedge clk) begin
        prodos_date_lo <= {p_yr[6:0], p_mo[3]};
        prodos_date_hi <= {p_mo[2:0], p_da[4:0]};
        prodos_time_lo <= {2'b00, p_mi[5:0]};
        prodos_time_hi <= {3'b000, p_hr[4:0]};
    end

    wire rtc_valid = (rtc_bcd[63:56] != 8'h00);

    reg prodos_detected = 1'b0;
    always @(posedge clk) begin
        if (resb_rst) begin
            prodos_detected <= 1'b0;
        end else if (high_last) begin
            if (a_q == 16'hBF06) begin
                if (!rd_q && d_in == 8'h60)
                    prodos_detected <= 1'b1;
                else if (!rd_q && d_in == 8'h4C) // Custom driver installs JMP: disarm
                    prodos_detected <= 1'b0;
            end
        end
    end

    // ProDOS's global page is main RAM: with RAMRD on, $BF90 reads aux memory instead.
    wire is_prodos_clock = prodos_detected && rtc_valid && !ramrd &&
                           (a_q[15:8] == 8'hBF) && (a_q[7:2] == 6'b100100); // $BF90-$BF93
`else
    wire is_prodos_clock = 1'b0;
    wire [7:0] prodos_date_lo = 8'h00;
    wire [7:0] prodos_date_hi = 8'h00;
    wire [7:0] prodos_time_lo = 8'h00;
    wire [7:0] prodos_time_hi = 8'h00;
`endif

    reg [7:0] prodos_dout_q = 8'h00;
    reg [7:0] misc_dout_q   = 8'h00;
    always @(posedge clk) begin
        case (a_q[1:0])
            2'b00: prodos_dout_q <= prodos_date_lo;
            2'b01: prodos_dout_q <= prodos_date_hi;
            2'b10: prodos_dout_q <= prodos_time_lo;
            2'b11: prodos_dout_q <= prodos_time_hi;
        endcase
        if (page_c0)
            misc_dout_q <= (a_q[7:4] == 4'h0)   ? kbd_data_out :
                           (a_q[7:4] == 4'h1)   ? {sw_bit, kbd_data_out[6:0]} :
                           (a_q[7:4] == 4'h6)   ? {kbd_in_bit, float_q[6:0]} :
                           (a_q[7:0] == 8'h7E)  ? {ioudis, float_q[6:0]} :
                           (a_q[7:0] == 8'h7F)  ? {dhires, float_q[6:0]} : float_q;
        else if (a_q[15:12] == 4'hC)
            misc_dout_q <= int_cx ? nsc_rom_data : float_q;
        else
            misc_dout_q <= nsc_rom_data;
    end

    always @(posedge clk)
        if (is_prodos_clock && rd_q)
            d_out <= prodos_dout_q;
        else if (!slot_inh_n_q && slot_dout_oe_q)
            d_out <= slot_dout_q;              // Card asserted /INH: overrides RAM/ROM
        else if (sram_q && rd_q)
            d_out <= sram_rdata;             // U11 read: the part supplied it
        else if (z80_wr_d)
            d_out <= z80_wdata;              // a Z80 write to U11: we are the source
        else if (ram_q)
            d_out <= ddr_q ? m_rdata : mem_q2;
        else if (slot_dout_oe_q)
            d_out <= slot_dout_q;              // Modular slot card supplied it
        else
            d_out <= misc_dout_q;

    // -------------------------------------------- end of cycle (PHI2 falls)
    wire [15:0] ea = a_q;

    always @(posedge clk) begin
        if (resb_rst) begin
            text_mode <= 1'b1; mixed_mode <= 1'b0; page2 <= 1'b0; hires_mode <= 1'b0;
            dhires <= 1'b0; ioudis <= 1'b1; altchar <= 1'b0; col80 <= 1'b0; store80 <= 1'b0;
            lc_bank2 <= 1'b1; lc_read_ram <= 1'b0; lc_write_ram <= 1'b0; lc_pre_write <= 1'b0;
            intcxrom <= 1'b0; slotc3rom <= 1'b0; intc8rom <= 1'b0;
            ramrd <= 1'b0; ramwrt <= 1'b0; altzp <= 1'b0;
        end else if (high_last) begin
            if (ea[15:8] == 8'hC3 && !slotc3rom)
                intc8rom <= 1'b1;
            else if (ea == 16'hCFFF) begin
                intc8rom <= 1'b0;
            end

            if (page_c0) begin
                if (ea[7:4] == 4'h3)
                    spkr <= ~spkr;

                if (ea[7:4] == 4'h5)
                    case (ea[3:1])
                        3'd0: text_mode  <= ea[0];
                        3'd1: mixed_mode <= ea[0];
                        3'd2: page2      <= ea[0];
                        3'd3: hires_mode <= ea[0];
                        3'd7: if (ioudis) dhires <= ~ea[0];   // AN3: $C05E on, $C05F off (gated by IOUDIS)
                        default: ;
                    endcase

                if (!rd_q && ea[7:4] == 4'h0)
                    case (ea[3:1])
                        3'd0: store80   <= ea[0];
                        3'd1: ramrd     <= ea[0];
                        3'd2: ramwrt    <= ea[0];
                        3'd3: intcxrom  <= ea[0];
                        3'd4: altzp     <= ea[0];
                        3'd5: slotc3rom <= ea[0];
                        3'd6: col80     <= ea[0];
                        3'd7: altchar   <= ea[0];
                    endcase

                // Language card: two reads in a row of an odd switch enable
                // writes; an even switch write-protects; a write in between
                // starts the count again.
                if (ea[7:4] == 4'h8) begin
                    lc_bank2    <= ~ea[3];
                    lc_read_ram <= ~(ea[1] ^ ea[0]);
                    if (rd_q && ea[0]) begin
                        if (lc_pre_write) lc_write_ram <= 1'b1;
                        lc_pre_write <= 1'b1;
                    end else begin
                        lc_pre_write <= 1'b0;
                        if (!ea[0]) lc_write_ram <= 1'b0;
                    end
                end

                if (!rd_q && ea[7:1] == 7'b0111111)   // $C07E set / $C07F clear
                    ioudis <= ~ea[0];
            end
        end
    end

    // RAMWorks bank latch: $C073 (the patent also maps $C071/$C075/$C077).
    // Bank count is masked by rw_cfg (Q2E_CMD_RAM_CFG: 64 KB .. 16 MB) so
    // Apple II software sees the configured RamWorks III size via bank wrapping.
    // Zero on power-up, deliberately NOT cleared by RESET (real RAMWorks and
    // the AE manual both say a reset keeps the selected bank).
    reg [7:0] rw_mask = 8'hFF;
    always @(posedge clk)
        case (rw_cfg)
            3'd0:    rw_mask <= 8'h00;   //  64 KB (stock 80-col Aux, 1 bank)
            3'd1:    rw_mask <= 8'h03;   // 256 KB (4 banks)
            3'd2:    rw_mask <= 8'h07;   // 512 KB (8 banks)
            3'd3:    rw_mask <= 8'h0F;   //   1 MB (16 banks)
            3'd4:    rw_mask <= 8'h3F;   //   4 MB (64 banks)
            3'd5:    rw_mask <= 8'h7F;   //   8 MB (128 banks)
            default: rw_mask <= 8'hFF;   //  16 MB (256 banks; default if unconnected)
        endcase

    wire [7:0] rw_bank_nx = (high_last && page_c0 && !rd_q &&
                             (ea[7:0] == 8'h71 || ea[7:0] == 8'h73 ||
                              ea[7:0] == 8'h75 || ea[7:0] == 8'h77))
                            ? (din & rw_mask) : (rw_bank & rw_mask);

    always @(posedge clk) begin
        if (rst) begin
            rw_bank    <= 8'd0;
            rw_nonzero <= 1'b0;
        end else begin
            rw_bank    <= rw_bank_nx;
            rw_nonzero <= (rw_bank_nx != 8'd0);
        end
    end

    // ---------------------------------------------------------------- RESB
    // Gate resb edges onto the middle of PHI2 low (!phi2_q && cnt == 2) so
    // RESB has generous setup/hold relative to both PHI2 falling and PHI2
    // rising at all speeds, and never aborts a write cycle mid-PHI2-high.
    // When Z80/debug owns the bus, PHI2 is parked low and cnt is frozen at 0,
    // so allow assertion there too.
    wire resb_want = !hold_cpu && !kbd_reset_req;
    always @(posedge clk) begin
        if (rst || !cpu_run)
            resb <= 1'b0;
        else if ((!phi2_q && cnt == 7'd2) || (!resb_want && (z80_master || dbg_master)))
            resb <= resb_want;
    end
endmodule

`default_nettype wire
