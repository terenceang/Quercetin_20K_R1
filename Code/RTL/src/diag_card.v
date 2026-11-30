// ============================================================================
//  diag_card.v -- the 1983 Apple //e Diagnostic Card (077-0026 / 077-0027)
//  as a bus device for the q2e_diag build.
//
//  This is the card model, not a ROM swap.  It behaves like the slot card the
//  ROM pair was written for:
//
//    * It owns $D000-$FFFF through an INH line.  While it owns a read, the
//      motherboard's ROM (or the language-card RAM, when that is selected) is
//      inhibited and the card drives the byte.  The machine's own screens,
//      switches and slots are untouched.
//    * It watches the language-card switches: while LC read-RAM is selected
//      (lc_read_ram = 1) the card steps aside, which is how the ROM tests the
//      machine's language-card RAM (the U11 routine does BIT $C08B/$C083 with
//      no command write).
//    * It has a control latch in the language-card switch space: a write of
//      $10 to $C080 pages the card out (system-board ROM visible), a write of
//      $08 pages it back in.  The standard language card ignores writes to
//      $C080, so the ROM uses the data byte as a private command.  The
//      checksum routine at $E401 does exactly this around its $C100-$FFFF
//      sum, and the reset prologue leaves the latch in.
//
//  The card also carries its two 2112A SRAMs (256 x 8 in total).  The VCFED
//  owner who traced the board found them selected by the slot's I/O select and
//  believed they hold a copy of the program while the card's ROMs are paged
//  out.  Neither ROM ever addresses a card-local register, so the array is
//  modelled here with its select/data ports but left unwired (slot_sel = 0)
//  until the card's decode is established from the board itself.  It cannot
//  affect the ROM's behaviour either way.
//
//  Installed only when src/q2e.v is built through src/q2e_diag.v (the
//  Q2E_DIAG macro becomes DIAG=1 on the a2_bus instance); the release and
//  developer builds pass 0 and compile this file out.
// ============================================================================
`default_nettype none

module diag_card (
    input  wire        clk,
    input  wire        rst,           // RESB low (any reset): the card re-arms
    input  wire [15:0] a,             // the registered bus cycle address
    input  wire        rd,            // the registered bus direction (1 = read)
    input  wire        lc_read_ram,   // the machine's language-card read state
    input  wire [7:0]  d_in,          // CPU write data (for the command latch)
    input  wire        cyc_end,       // high_last: the cycle is committing
    output wire [7:0]  d_out,         // card ROM data
    output wire        inh_n,         // low: the card owns this read
    output wire        paged,         // 1 while the card's ROMs are paged in (a2_bus)
    // Slot bus select lines from the motherboard backplane (slot-agnostic):
    //   dev_sel:  /DEVSEL ($C0n0-$C0nF) for the card's control latch
    //   slot_sel: /IOSEL  ($Cn00-$CnFF) for the two 2112A static RAMs (256 x 8)
    input  wire        dev_sel,
    input  wire        slot_sel,
    output wire [7:0]  sram_d,
    // ROM staging from Copper
    input  wire        stage_u11,
    input  wire        stage_u9,
    input  wire [12:0] stage_addr,
    input  wire [7:0]  stage_data
);

    // ---------------------------------------------------------------- ROM
    // U11 (077-0026): 4 KB at $D000-$DFFF.  The chip is an 8 KB part with only
    // the lower half populated; gen_roms takes the @0000-0FFF slice.
    // U9  (077-0027): 8 KB at $E000-$FFFF.
    reg [7:0] u11 [0:4095];
    reg [7:0] u9  [0:8191];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial begin
        $readmemh("roms/diag_u11.hex", u11);
        $readmemh("roms/diag_u9.hex",  u9);
    end
`endif

    reg [7:0] u11_q = 8'h00;
    reg [7:0] u9_q  = 8'h00;
    always @(posedge clk) begin
        if (stage_u11) u11[stage_addr[11:0]] <= stage_data;
        if (stage_u9)  u9[stage_addr]        <= stage_data;
        u11_q <= u11[a[11:0]];
        u9_q  <= u9[a[12:0]];
    end

    // ------------------------------------------------------- control latch
    // Reset -> in.  A write of $10 to the slot's DEVSEL ($C0n0-$C0nF) pages
    // the card out; $08 pages it back in.  (The same command is what the ROM
    // uses before and after each system-board ROM checksum.)
    reg card_in = 1'b1;
    wire cmd = cyc_end && !rd && dev_sel;
    always @(posedge clk) begin
        if (rst)              card_in <= 1'b1;
        else if (cmd) begin
            if (d_in == 8'h10)      card_in <= 1'b0;
            else if (d_in == 8'h08) card_in <= 1'b1;
        end
    end

    // ------------------------------------------------------------- window
    // The card covers $D000-$FFFF and yields to the machine's language-card
    // RAM whenever that is selected for reads.
    wire window = (a[15:12] == 4'hD) || (a[15:13] == 3'b111);
    wire owns   = card_in && !lc_read_ram && window && rd;

    assign inh_n  = !owns;
    assign paged  = card_in;
    assign d_out  = (a[15:13] == 3'b111) ? u9_q : u11_q;

    // --------------------------------------------------------- card SRAM
    // 256 x 8 (two 2112A).  Held for the literal card model; the bus select is
    // not established, so a2_bus ties slot_sel low and this cannot change the
    // ROM's behaviour.  When the decode is known, wire slot_sel and the base
    // address in a2_bus and the array becomes CPU-visible exactly as on the
    // board.
    reg [7:0] sram [0:255];
    reg [7:0] sram_q = 8'h00;
    always @(posedge clk) begin
        if (cyc_end && slot_sel && !rd)
            sram[a[7:0]] <= d_in;
        sram_q <= sram[a[7:0]];
    end
    assign sram_d = sram_q;

endmodule
`default_nettype wire
