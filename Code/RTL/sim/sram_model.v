// sram_model.v - behavioural model of the fitted U11 (IS61WV1288EEBLL-10,
// 128K x 8), as the board wires it (PRD 2.2.2.1): the address pins are the CPU
// bus A0-A15 plus the FPGA's A12 remap and A16 bank, and the data pins are the
// shared CPU data bus.  One byte per physical word, reads combinationally while
// CE#/OE# are both low, latches on the WE# rising edge.
//
// Since phase S2 the CPU-only main ranges live here too, so a bench that
// instantiates src/a2_bus.v needs this model or the zero page and the stack
// read as z and nothing boots.
`timescale 1ps / 1ps

module sram_model (
    input  wire [15:0] a,
    inout  wire [7:0]  d,
    input  wire        ce_n,
    input  wire        oe_n,
    input  wire        we_n,
    input  wire        a12,
    input  wire        a16
);
    reg [7:0] mem [0:131071];

    // A16 from a2_bus is the bank: 1 = main, 0 = aux / language card.
    wire [16:0] phys = {a16, a[15:13], a12, a[11:0]};
    wire        rd   = !ce_n && !oe_n;

    integer i;
    initial for (i = 0; i < 131072; i = i + 1) mem[i] = 8'h00;

    assign d = rd ? mem[phys] : 8'bz;
    always @(posedge we_n) if (!ce_n) mem[phys] <= d;
endmodule
