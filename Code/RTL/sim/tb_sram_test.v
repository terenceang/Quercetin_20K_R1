// tb_sram_test: the full src/sram_test.v sequencer against an ideal behavioural
// SRAM.  The retention wait is shrunk with defparam so the sim runs in seconds.
// With a perfect part the test must come out clean; any error, fail bit or
// nonzero tally here is an RTL bug, not hardware.
`default_nettype none
`timescale 1ns/1ps

// Behavioural stand-ins for the Gowin primitives clk_gen instantiates (the
// real ones are simulation models in the Gowin install).  Both PLL stubs
// emit a free-running 114.545 MHz: the DUT's logic is cycle-counted, and the
// unused TMDS/pixel clocks do not matter in this tb.
module rPLL #(
    parameter FCLKIN = "14.318", parameter DEVICE = "GW2A-18C",
    parameter IDIV_SEL = 0, parameter FBDIV_SEL = 7, parameter ODIV_SEL = 8
) (input CLKIN, output CLKOUT, output LOCK, output CLKOUTP,
             output CLKOUTD, output CLKOUTD3, input RESET, input RESET_P,
             input CLKFB, input [5:0] FBDSEL, input [5:0] IDSEL,
             input [5:0] ODSEL, input [3:0] PSDA, input [3:0] DUTYDA,
             input [3:0] FDLY);
    reg c = 1'b0;
    always #4.365 c = ~c;              // 114.545 MHz
    assign {CLKOUT, LOCK, CLKOUTP, CLKOUTD, CLKOUTD3} = {c, 1'b1, 1'b0, 1'b0, 1'b0};
endmodule

module CLKDIV #(
    parameter DIV_MODE = "5", parameter GSREN = "false"
) (output CLKOUT, input HCLKIN, input RESETN, input CALIB);
    reg c = 1'b0;
    always #18.5 c = ~c;               // 27 MHz
    assign CLKOUT = c;
endmodule

module tb_sram_test;
    reg clk14m = 1'b0, clk27 = 1'b0;
    always #34.9 clk14m = ~clk14m;     // 14.318 MHz
    always #18.5 clk27 = ~clk27;       // 27 MHz

    wire        phi2, resb, be, a16, sram_a12, sram_ce, sram_oe, sram_we;
    wire [15:0] a;
    wire [7:0]  d;
    wire        spi_cs, spi_mosi, spi_sck;

    sram_test dut (
        .clk14m(clk14m), .clk27(clk27), .phi2(phi2), .resb(resb), .be(be),
        .a(a), .d(d), .a16(a16), .sram_a12(sram_a12), .sram_ce(sram_ce),
        .sram_oe(sram_oe), .sram_we(sram_we), .spi_cs(spi_cs),
        .spi_mosi(spi_mosi), .spi_sck(spi_sck),
        .spi_miso(1'b0), .copper_irq(1'b0)
    );
    defparam dut.RET_CYCLES = 24'd2000;

    // -------------------------------------------------- behavioural SRAM
    reg [7:0] mem [0:131071];
    wire [16:0] phys = {a16, sram_a12, a[15:13], a[11:0]};
    wire rd_active = (!sram_ce && !sram_oe);
    reg [7:0] q = 8'hzz;
    reg [16:0] a_q;
    always @(rd_active or phys) begin
        if (rd_active) begin
            a_q = phys;
            q <= #10 mem[a_q];
        end
    end
    assign d = rd_active ? q : 8'bz;
    always @(posedge sram_we) if (!sram_ce) mem[phys] <= #1 d;

    integer errors = 0;
    integer i;

    initial begin
        repeat (20) @(posedge clk14m);
        wait (dut.u_chk.done === 1'b1);
        repeat (20) @(posedge clk14m);

        if (dut.u_chk.fail !== 1'b0) begin
            errors = errors + 1;
            $display("FAIL: fail set, errors=%0d first exp=%02X act=%02X bad=%05X",
                     dut.u_chk.errors, dut.u_chk.exp_b, dut.u_chk.act_b, dut.u_chk.bad_addr);
        end
        if (dut.u_chk.errors !== 8'd0) begin
            errors = errors + 1;
            $display("FAIL: errors=%0d", dut.u_chk.errors);
        end
        for (i = 0; i < 8; i = i + 1)
            if (dut.u_chk.tally_p[8 * i +: 8] !== 8'd0) begin
                errors = errors + 1;
                $display("FAIL: tally[%0d]=%0d", i, dut.u_chk.tally_p[8 * i +: 8]);
            end

        if (errors == 0) $display("tb_sram_test: PASS");
        else $display("tb_sram_test: FAIL (%0d checks)", errors);
        $finish;
    end
endmodule

`default_nettype wire
