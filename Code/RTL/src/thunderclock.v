// ============================================================================
// thunderclock.v - Thunderclock Plus clock card (Slot 2)
// Part of Project Quercetin //e 20K (Q2e)
//
// The card's hardware, per its manual (chapter V and the RDTIME listing, appendix
// E): one control register over a uPD1990C, which holds the time as 40 bits that
// can only be shifted in and out.
//
//   $C0A0 write  bit 0 data in, 1 shift clock, 2 strobe, 5-3 command, 6 interrupts on
//   $C0Ax read   bit 7 data out, bit 5 interrupt asserted (mirrors, as on the card)
//   $C0A8 read   clears the interrupt
//
// Commands, taken on the strobe's rise: 0 hold, 1 shift, 2 time set, 3 time read,
// 4-7 interrupt rate 64, 256, 2048, 4096 Hz.
//
// The chip is virtual: its time is nsc_clock's copy, and a time set goes to Copper
// the same way a No-Slot Clock write does, so neither clock can disagree with the
// other.  The card's SET/PROTECT switch is fixed at SET.
//
// The card's own 2 KB firmware (roms/thunderclock_plus.hex, supplied, see its README)
// answers $C200-$C2FF from its first page and $C800-$CFFF whole, as MAME maps it.
// a2_slots decides when: like every real card it is hidden while the internal CX ROM
// owns $C100-$CFFF (INTXROM on), as that ROM jumps into $C2xx as its own code and
// answering there hangs the power-up slot scan.  ProDOS still finds the card, because
// the scan toggles INTXROM off to read each slot's ID bytes.
//
// Slot 2 is unclaimed by the enhanced //e internal CX ROM; nothing else on the board
// uses it (slot 4 = Mockingboard, 6 = Disk II, 7 = ProDOS HD).
// ============================================================================

`default_nettype none

module thunderclock (
    input  wire        clk,
    input  wire        rst,        // the RESET key turns interrupts off (manual, chapter V)
    input  wire [15:0] a,          // CPU address (registered to the cycle); a2_bus decodes the pages
    input  wire        io_read,    // one pulse per cycle in $C0A0-$C0AF
    input  wire        io_write,
    input  wire [7:0]  d_in,
    input  wire [63:0] bcd,        // nsc_clock time: {yr,mon,day,dow,hr,min,sec,hsec}
    output wire [7:0]  rom_data,
    output wire [7:0]  io_data,
    output reg         irq = 1'b0,
    output reg         set_stb = 1'b0,
    output wire [63:0] set_data,
    input  wire        stage_we,   // ROM staging from Copper
    input  wire [10:0] stage_addr,
    input  wire [7:0]  stage_data
);

    reg [7:0] rom [0:2047];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/thunderclock_plus.hex", rom);
`endif
    reg [7:0] rom_q = 8'h00;
    always @(posedge clk) begin
        if (stage_we) rom[stage_addr] <= stage_data;
        rom_q <= rom[(a[15:11] == 5'b11001) ? a[10:0] : {3'b000, a[7:0]}];
    end
    assign rom_data = rom_q;

    // The No-Slot Clock's hours can be 12-hour (bit 7, bit 5 = PM); this chip's are 24.
    function [7:0] hours24(input [7:0] h);
        if (!h[7])                  hours24 = {2'b00, h[5:0]};
        else if (h[4:0] == 5'h12)   hours24 = h[5] ? 8'h12 : 8'h00;
        else if (!h[5])             hours24 = {3'b000, h[4:0]};
        else if (h[4])              hours24 = 8'h22 + h[3:0];  // 10, 11 PM
        else if (h[3])              hours24 = 8'h20 + h[0];    // 8, 9 PM
        else                        hours24 = 8'h12 + h[3:0];  // 1 to 7 PM
    endfunction

    // The chip's month is binary and its day of week counts from 0.
    wire [3:0]  mon_bcd  = bcd[51:48];
    wire [3:0]  mon_bin  = bcd[52] ? mon_bcd + 4'd10 : mon_bcd;
    wire [3:0]  dow_0    = bcd[35:32] - 4'd1;
    wire [39:0] chip_now = {mon_bin, dow_0, bcd[47:40], hours24(bcd[31:24]), bcd[23:8]};

    reg [39:0] sr = 40'd0;
    reg [2:0]  cmd = 3'd0;
    reg [1:0]  rate = 2'd0;
    reg        irq_on = 1'b0, clk_q = 1'b0, stb_q = 1'b0;

    // A time set keeps the year, which this chip does not have.
    wire [7:0] set_mon = (sr[39:36] >= 4'd10) ? {4'd1, sr[39:36] - 4'd10} : {4'd0, sr[39:36]};
    assign set_data = {bcd[63:56], set_mon, sr[31:24], 4'd0, sr[35:32] + 4'd1, sr[23:0], 8'h00};

    // The chip's data out: the shift register's end, or the time's 1 Hz square wave.
    wire data_out = (cmd == 3'd1 || cmd == 3'd2) ? sr[0] : (bcd[7:4] < 4'd5);
    assign io_data = {data_out, 1'b0, irq, 5'd0};

    // The interrupt timer: a nominal 32768 Hz, then the chip's divide-downs.
    // ponytail: 100 ppm slow; an accumulator if a program ever times against it.
    reg [11:0] div = 12'd0;
    reg [8:0]  tp  = 9'd0;
    wire       tick_32k = (div == 12'd3495);
    wire       tp_edge  = tick_32k && ((rate == 2'd0) ? &tp[8:0] :
                                       (rate == 2'd1) ? &tp[6:0] :
                                       (rate == 2'd2) ? &tp[3:0] : &tp[2:0]);

    always @(posedge clk) begin
        div <= tick_32k ? 12'd0 : div + 12'd1;
        if (tick_32k) tp <= tp + 9'd1;
        set_stb <= 1'b0;

        if (rst) begin
            irq_on <= 1'b0;
            irq    <= 1'b0;
        end else begin
            if (tp_edge && irq_on) irq <= 1'b1;
            if (io_read && a[3]) irq <= 1'b0;
            if (io_write && a[3:0] == 4'd0) begin
                irq_on <= d_in[6];
                if (!d_in[6]) irq <= 1'b0;
            end
        end

        if (io_write && a[3:0] == 4'd0) begin
            clk_q   <= d_in[1];
            stb_q   <= d_in[2];
            if (d_in[1] && !clk_q && cmd == 3'd1) sr <= {d_in[0], sr[39:1]};
            if (d_in[2] && !stb_q) begin
                cmd <= d_in[5:3];
                if (d_in[5:3] == 3'd2) set_stb <= 1'b1;
                if (d_in[5:3] == 3'd3) sr <= chip_now;
                if (d_in[5])           rate <= d_in[4:3];
            end
        end
    end

endmodule

`default_nettype wire
