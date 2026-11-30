// Microsoft Z-80 SoftCard, slot 5 (PRD 9) -- the classic 1980 Apple II card,
// not the Apple /// variant.
//
// The real card is ROM-less: a Z80 that masters the Apple bus through a
// four-window address translation, and a CPU switch at the card's base address
// $Cn00.  A 6502 *store* to $C500 hands the bus to the Z80 (the CP/M boot
// disk's slot scanner finds the card that way, and the loader starts it the
// same way); any Z80 memory access that translates to $C500 -- i.e. $E500 in
// the Z80's I/O window -- hands it back, with the Z80 frozen mid-instruction
// until the next handoff.  The Z80 cold-starts at $0000 on the first handoff
// and resumes, not resets, after that.  CP/M boots entirely from the disk's
// track-0 6502 loader, so the card carries no ROM and no RAM (PRD 9.6's
// 0 BRAM is literal).
//
// Rev 1 has no SRAM (PRD 18.2 decisions 27 and 29), so the Z80 never drives
// the physical pins: a2_bus muxes it in as the source of the cycle decode and
// runs every Z80 memory access as one injected Apple cycle through the normal
// path (soft switches, keyboard, slot 6, LC banking, DDR3 hold).  The 65C02
// is parked between handoffs by freezing PHI2 low (it is fully static); a2_bus
// holds BE low while the Z80 owns the bus; RDY stays high (see q2e.v).
//
// The TV80 runs on clk_bus behind a clock enable: 2.045 MHz (clk_bus/56, the
// authentic 14.31818 MHz / 7), or /32 and /16 at speed 1 and 2, and wait_n
// stretches T3 until the injected Apple cycle has landed.  Z80 I/O cycles
// (IN/OUT) reach nothing: the SoftCard maps all I/O through the memory
// translation, and authentic SoftCard CP/M never executes an IN or OUT.
//
// The map and the switch semantics follow the SoftCard manual, the table in
// The Old New Thing (2025-11-04) and the behavioural model in
// github.com/BrentRector/apple-ii-orchard (softcard_emu/switch.py).
`default_nettype none

module z80_softcard #(
    parameter [3:0] SLOT = 4'd5
) (
    input  wire        clk,         // clk_bus
    input  wire        rst,         // machine reset (RESB domain)
    input  wire [1:0]  speed,       // 0: 2.045 MHz, 1: 3.58, 2: 7.16 (Z80 rate)

    input  wire        cpu_hit,     // a 6502 cycle that wrote $C500 ended

    output wire        master,      // the Z80 owns the Apple bus
    output wire        req,         // this Z80 access wants an Apple cycle
    output wire [15:0] addr,        // the Apple address, translated
    output wire        we,
    output wire [7:0]  wdata,
    input  wire        ack,         // the injected cycle ended (rdata valid)
    input  wire [7:0]  rdata
);
    // ------------------------------------------------- the four-window map
    // Z80 $0000-$AFFF -> Apple $1000-$BFFF (TPA),  $B000-$DFFF -> $D000-$FFFF
    // (LC/ROM),      $E000-$EFFF -> $C000-$CFFF (I/O), $F000-$FFFF -> $0000-$0FFF
    function [15:0] xlate(input [15:0] z);
        if      (z < 16'hB000) xlate = z + 16'h1000;
        else if (z < 16'hE000) xlate = z + 16'h2000;
        else if (z < 16'hF000) xlate = z - 16'h2000;
        else                   xlate = z - 16'hF000;
    endfunction

    // ------------------------------------------------------- TV80 wiring
    wire [15:0] zA;
    wire [7:0]  zdi, zdout;
    wire        m1_n, mreq_n, iorq_n, rd_n, wr_n, rfsh_n, halt_n, busak_n;

    reg  started = 1'b0;               // the first handoff released the reset
    wire t80_reset_n = !rst && started;

    // The Z80 clock: clk_bus divided by 56, 32 or 16
    reg  [5:0] div = 6'd0;
    always @(posedge clk) begin
        if (rst) div <= 6'd0;
        else if (div >= (speed == 2'd1 ? 6'd31 : speed == 2'd2 ? 6'd15 : 6'd55))
            div <= 6'd0;
        else
            div <= div + 6'd1;
    end
    // The core only steps while it owns the bus; between handoffs it is frozen
    // mid-instruction, as the real card left it with the bus taken away.
    wire z80_cen = master_q && started && (div == 6'd0);

    wire        mem_req  = !mreq_n && rfsh_n;      // a real access, not refresh
    wire [15:0] xa       = xlate(zA);
    wire        page_hit = mem_req && !wr_n && (xa[15:8] == {4'hC, SLOT});   // any write to $En00-$EnFF

    // ------------------------------------------------------ the CPU switch
    reg  master_q   = 1'b0;
    reg  page_latch = 1'b0;             // this access already handed the bus off
    assign master = master_q;

    always @(posedge clk) begin
        if (rst) begin
            master_q   <= 1'b0;
            started    <= 1'b0;
            page_latch <= 1'b0;
        end else if (cpu_hit && !master_q) begin
            master_q <= 1'b1;           // 6502 -> Z80; first time releases reset
            started  <= 1'b1;
        end else if (master_q && page_hit && !page_latch) begin
            master_q   <= 1'b0;         // Z80 -> 6502, mid-access
            page_latch <= 1'b1;
        end else if (page_latch && !mem_req) begin
            page_latch <= 1'b0;         // the trigger access is finished
        end
    end

    // The trigger page's own access is consumed by the handoff: on the real
    // card the cycle is taken away before it lands, and when the Z80 resumes
    // it finishes against nothing (a read of the floating bus, a write that
    // reaches no device).  It is acked here without an Apple cycle.
    reg  served = 1'b0;                 // this access already got its cycle
    wire need   = mem_req && !page_latch && !served;
    // Wait for the direction as well as the request: with T2Write the write
    // strobe lands a clock after /MREQ, and the latched direction has to be
    // right.  /WAIT is held from the request itself, so the core cannot step
    // past T2 while any of this settles.
    wire dir_known = !rd_n || !wr_n;
    // ...and for the core to have stepped once: dout is a register loaded at
    // the end of the first T state, so at the edge /MREQ appears it is still
    // the previous cycle's byte.  `stepped` marks the clock enable that
    // follows, which is the edge that also loads dout.
    reg  stepped = 1'b0;
    always @(posedge clk) begin
        if (rst || !mem_req) stepped <= 1'b0;
        else if (z80_cen)    stepped <= 1'b1;
    end
    wire want = master_q && need && dir_known && stepped && !page_hit;

    // ------------------------------------------------- the injected cycle
    reg         cyc = 1'b0;             // an Apple cycle is running for it
    reg         want_d = 1'b0;          // want, one clock later
    reg  [15:0] areq  = 16'h0000;
    reg         wereq = 1'b0;
    reg  [7:0]  dreq  = 8'h00;

    // The request appears at the T2 entry edge, but the core has not finished
    // putting the cycle up yet: /WR is a clock behind /MREQ, and dout is
    // registered on the same edge.  /WAIT holds the core from the request
    // itself, so the cycle can start a clock later with everything settled --
    // and A, which the core only moves on the T4 edge, is still the address.
    always @(posedge clk) begin
        if (rst) begin
            cyc    <= 1'b0;
            served <= 1'b0;
            want_d <= 1'b0;
        end else begin
            want_d <= want && !cyc;
            if (want_d) begin
                cyc    <= 1'b1;         // latched stable for the whole cycle
                served <= 1'b1;
                areq   <= xa;
                wereq  <= !wr_n;
                dreq   <= zdout;
            end else if (ack)
                cyc <= 1'b0;
            if (!mem_req) served <= 1'b0;   // the core moved on
        end
    end

    // req is the registered cycle, so addr/we/wdata are always in step with it
    assign req   = cyc;                 // a2_bus freezes the bus between these
    assign addr  = areq;
    assign we    = wereq;
    assign wdata = dreq;

    // Read data, registered here so the core's ~16 ns datapath does not hang off
    // a2_bus's d_out in a single clk_bus cycle. It is taken the clock after the
    // ack -- the earliest edge the old unregistered path could be sampled -- and
    // /WAIT is held SETTLE more clocks, so rdata_q is stable for >= 3 clocks
    // before any cen edge can read it. q2e.sdc gives rdata_q -> core a 3-cycle
    // multicycle on the strength of that.
    localparam [1:0] SETTLE = 2'd3;
    reg       ack_d   = 1'b0;
    reg [1:0] settle  = 2'd0;
    reg [7:0] rdata_q = 8'hFF;
    always @(posedge clk) begin
        ack_d <= ack && !rst;
        if (ack_d) rdata_q <= rdata;
        if (rst)        settle <= 2'd0;
        else if (ack)   settle <= SETTLE;
        else if (settle != 2'd0) settle <= settle - 2'd1;
    end

    // /WAIT holds the core in T2 from the moment it asks for the bus until the
    // injected Apple cycle has landed and its data has settled; a consumed
    // (handoff) access releases it at once, so the core finishes that access
    // against the floating bus.
    wire wait_n = !(cyc || need || settle != 2'd0);
    assign zdi  = page_latch ? 8'hFF : rdata_q;

    tv80s u_cpu (
        .reset_n(t80_reset_n), .clk(clk), .cen(z80_cen),
        .wait_n(wait_n), .int_n(1'b1), .nmi_n(1'b1), .busrq_n(1'b1),
        .m1_n(m1_n), .mreq_n(mreq_n), .iorq_n(iorq_n), .rd_n(rd_n), .wr_n(wr_n),
        .rfsh_n(rfsh_n), .halt_n(halt_n), .busak_n(busak_n),
        .A(zA), .di(zdi), .dout(zdout)
    );

    // synthesis translate_off
    wire unused = &{1'b0, iorq_n, m1_n, halt_n, busak_n};
    // synthesis translate_on
endmodule

`default_nettype wire
