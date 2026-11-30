// sram_test.v - bench tool: the functional SRAM check (src/sram_check.v) with
// SPI-frame reporting, so tools/sram_test_run.py can read the verdict from the
// console `frame` dump.  Run with the CPU FITTED: the check parks the 65C02
// the way the SoftCard bus-master mode does (BE low, RESB low, PHI2 low) and
// then the FPGA owns the bus.  Unlike selftest_sig_gen, this is the U11 driver
// that IS allowed once the part is soldered in.
//
// Frame bytes (LEN 64; the console `frame` command prints them as four
// RX_FRAME: lines, tools/sram_test_read.py decodes).  Byte 0 is the protocol
// magic Q2E_SPI_MAGIC_BYTE - without it the ESP32 drops every frame.  The
// payload sits at 16-23 and 46-55, telemetry bytes nothing services passively
// (48-53 is the DDR-diag block; 54/63 are the RTC write-sequence pair, which a
// stray coincidence would pair into an RTC write).  One field per byte:
//   16-23 per-data-bit error tally   46 expected   47 actual   48 5A magic
//   49 fail   50 done   51 stage   52 errors   53-55 first bad physical addr
//   56 PLL locked   57 first-error latch fired
`default_nettype none

module sram_test #(
    parameter [23:0] RET_CYCLES = 24'hFFFFFF   // sim shrinks the retention wait
) (
    input  wire        clk14m,
    input  wire        clk27,
    output wire        phi2,
    output wire        resb,
    output wire        be,
    output wire [15:0] a,
    inout  wire [7:0]  d,
    output wire        a16,
    output wire        sram_a12,
    output wire        sram_ce,
    output wire        sram_oe,
    output wire        sram_we,
    output wire        spi_cs,
    output wire        spi_mosi,
    output wire        spi_sck,
    input  wire        spi_miso,
    input  wire        copper_irq
);
    // Park the CPU and hold the bus quiet while nothing else drives it: the
    // check floats the CPU itself (BE low) while it is busy.
    assign phi2 = 1'b0;
    assign resb = 1'b0;

    wire clk, locked;
    clk_gen u_clk_gen (.clk14m(clk14m), .clk27(clk27), .clk_bus(clk), .bus_locked(locked),
                       .clk_tmds(), .clk_pixel(), .pix_locked());

    wire        chk_busy, chk_fail, chk_done;
    wire [2:0]  chk_stage;
    wire [7:0]  chk_errors, chk_exp, chk_act;
    wire [16:0] chk_bad;
    wire [63:0] chk_tally;

    sram_check #(.RET_CYCLES(RET_CYCLES)) u_chk (
        .clk(clk), .rst_n(locked), .run(locked),
        .a_bus(a), .d_bus(d), .be(be),
        .a16(a16), .sram_a12(sram_a12), .sram_ce(sram_ce),
        .sram_oe(sram_oe), .sram_we(sram_we),
        .busy(chk_busy), .stage(chk_stage), .done(chk_done), .fail(chk_fail),
        .errors(chk_errors), .tally_p(chk_tally),
        .bad_addr(chk_bad), .exp_b(chk_exp), .act_b(chk_act)
    );

    // ------------------------------------------------------------- reporting
    wire        start;
    wire [12:0] tidx;
    reg [79:0]  snap = 80'd0;
    always @(posedge clk) if (start)
        snap <= {{7'b0, chk_bad[16]}, chk_bad[15:8], chk_bad[7:0],        // 55, 54, 53
                 chk_errors,                                              // 52
                 {5'b0, chk_stage},                                        // 51
                 {7'b0, chk_done},                                        // 50
                 {7'b0, chk_fail},                                        // 49
                 8'h5A,                                                   // 48
                 chk_act, chk_exp};                                       // 47, 46
    reg [7:0] tx;
    always @* begin
        tx = 8'h00;
        if (tidx[5:0] == 6'd0) tx = 8'hA2;                 // Q2E_SPI_MAGIC_BYTE
        if (tidx[5:0] >= 6'd16 && tidx[5:0] <= 6'd23)
            tx = chk_tally[8 * (tidx[5:0] - 6'd16) +: 8];
        if (tidx[5:0] >= 6'd46 && tidx[5:0] <= 6'd55)
            tx = snap[8 * (tidx[5:0] - 6'd46) +: 8];
        if (tidx[5:0] == 6'd56) tx = {7'b0, locked};
        if (tidx[5:0] == 6'd57) tx = {7'b0, chk_done};
    end
    spi_frame #(.LEN(64)) u_spi (
        .clk(clk), .irq(copper_irq), .half(8'd2), .sck(spi_sck), .mosi(spi_mosi),
        .cs_n(spi_cs), .miso(spi_miso), .tx(tx), .tidx(tidx), .start(start),
        .rx_stb(), .rxd(), .rx_i(), .done());
endmodule

`default_nettype wire
