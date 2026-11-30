// machine_ram.v - the CPU-only half of the //e's RAM, held in the fitted SRAM
// U11 (IS61WV1288EEBLL-10, 128K x 8).
//
// The board wires U11's A0-A15 straight to the CPU address bus (PRD 2.2.2.1), and
// the FPGA drives only A12 (the language-card remap) and A16 (the main/aux bank).
// So this block is a bus *participant*, not an address master: it asserts
// CE#/OE#/WE# for the cycles the bus routes here and samples D on reads.  It must
// never drive A or D itself.
//
// Rev 1 phase S1 put the language card $D000-$FFFF (both banks, 32 KB) here;
// phase S2 added the main CPU-only ranges $0000-$03FF, $0C00-$1FFF and
// $6000-$BFFF.  The ranges are chosen by src/a2_bus.v, which knows which cycles
// are RAM, and which the video needs in its own block-RAM window; anything not
// routed here leaves CE# high, so the part stays off the bus.  The physical
// word is {bank A16, A[15:13], A12 remapped, A[11:0]}: main RAM sits at
// 0x10000+addr and the language card at 0x1D000-0x1FFFF.
//
// Timing (clk = clk_bus, 114.545 MHz; PHI2 high is 56 cycles at 1.023 MHz):
//   req rises at the PHI2 rise.  CE#/OE# go low with the address (stable since
//   the CPU drove it through the low phase), the read data is sampled 4 cycles
//   (35 ns) later - well inside the 10 ns access - and OE# is released one cycle
//   after the sample so the FPGA can take the bus for d_out.  A write pulses
//   WE# from cycle 30 to 44, late enough that the CPU's write data is certainly
//   valid and 11 cycles before PHI2 falls.
`default_nettype none

module machine_ram (
    input  wire        clk,
    input  wire        rst,
    input  wire [6:0]  half,     // clk cycles per PHI2 phase: 56 at 1.023 MHz, 8 at 7.16
    input  wire        req,      // one cycle at the PHI2 rise starts the access
    input  wire        we,
    input  wire        a12,      // A12 after the language-card remap
    input  wire        a16,      // bank: 0 = main, 1 = aux
    input  wire [7:0]  d_in,     // the shared CPU data bus (pins), sampled on reads
    output reg  [7:0]  rdata,
    output reg         ack,      // one cycle: rdata valid (reads); the write ended
    output reg         sram_ce,
    output reg         sram_oe,
    output reg         sram_we,
    output reg         sram_a12,
    output reg         sram_a16
);
    reg [5:0] t    = 6'd0;
    reg       busy = 1'b0;
    reg       wr   = 1'b0;

    // The write strobe is timed from the END of the high phase so it exists at
    // turbo (half = 8) as well as at 1.023 MHz (half = 56).  Latched on req so
    // the 7-bit subtractors are never on the sram_we/sram_ce critical path.
    reg [5:0] w0_q = 6'd46;   // WE# falls
    reg [5:0] w1_q = 6'd52;   // WE# rises (latch)
    reg [5:0] w2_q = 6'd53;   // CE# rises (deselect)
    wire [6:0] w0_nx = (half > 7'd20) ? (half - 7'd10) : 7'd2;
    wire [6:0] w1_nx = (half > 7'd20) ? (half - 7'd4)  : 7'd5;
    wire [6:0] w2_nx = (half > 7'd20) ? (half - 7'd3)  : 7'd6;

    always @(posedge clk) begin
        ack <= 1'b0;
        if (rst) begin
            t        <= 6'd0;
            busy     <= 1'b0;
            wr       <= 1'b0;
            w0_q     <= 6'd46;
            w1_q     <= 6'd52;
            w2_q     <= 6'd53;
            sram_ce  <= 1'b1;
            sram_oe  <= 1'b1;
            sram_we  <= 1'b1;
            sram_a12 <= 1'b0;
            sram_a16 <= 1'b0;
        end else if (!busy) begin
            if (req) begin
                busy     <= 1'b1;
                wr       <= we;
                t        <= 6'd0;
                w0_q     <= w0_nx[5:0];
                w1_q     <= w1_nx[5:0];
                w2_q     <= w2_nx[5:0];
                sram_a12 <= a12;
                sram_a16 <= a16;
                sram_ce  <= 1'b0;
                sram_oe  <= we;        // reads: OE# low from here
                sram_we  <= 1'b1;
            end
        end else begin
            t <= t + 6'd1;
            if (t == 6'd3 && !wr) begin
                rdata   <= d_in;       // 35 ns after the address: inside 10 ns access
                sram_oe <= 1'b1;
                ack     <= 1'b1;
            end
            if (t == w0_q && wr) sram_we <= 1'b0;
            if (t == w1_q) begin
                sram_we <= 1'b1;          // the part latches on this rise, CE# still low
                if (wr) ack <= 1'b1;
            end
            if (t == w2_q) begin
                sram_ce <= 1'b1;          // ... and only now deselect
                busy <= 1'b0;
            end
        end
    end
endmodule

`default_nettype wire
