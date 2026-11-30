// Q2e clocks (PRD 2.2.4.2).
//   clk14m (14.31818 MHz, ball C12) -> rPLL x8 -> clk_bus 114.545 MHz: the
//     Apple //e bus domain (PHI2, SRAM strobes, soft switches).
//   clk27 (27 MHz SOM oscillator, ball H11) -> rPLL x5 -> clk_tmds 135 MHz
//     -> CLKDIV /5 -> clk_pixel 27 MHz.  clk_pixel must come from clk_tmds
//     through CLKDIV, never from the crystal: OSER10 needs PCLK and FCLK from
//     one divider (observed on hardware in the sibling apple2e_TP20K project).
// The DDR3 PLL (PLLL0) comes with the DDR3 controller.

module clk_gen (
    input  wire clk14m,
    input  wire clk27,
    output wire clk_bus,      // 114.545 MHz
    output wire bus_locked,
    output wire clk_tmds,     // 135 MHz
    output wire clk_pixel,    // 27 MHz
    output wire pix_locked
);
    // 14.31818 x 8 = 114.545 MHz, VCO = 114.545 x 8 = 916 MHz
    rPLL #(
        .FCLKIN("14.318"), .DEVICE("GW2A-18C"),
        .IDIV_SEL(0), .FBDIV_SEL(7), .ODIV_SEL(8)
    ) pll_bus (
        .CLKIN(clk14m), .CLKOUT(clk_bus), .LOCK(bus_locked),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    // 27 x 5 = 135 MHz, VCO = 540 MHz
    rPLL #(
        .FCLKIN("27"), .DEVICE("GW2A-18C"),
        .IDIV_SEL(0), .FBDIV_SEL(4), .ODIV_SEL(4)
    ) pll_tmds (
        .CLKIN(clk27), .CLKOUT(clk_tmds), .LOCK(pix_locked),
        .CLKOUTP(), .CLKOUTD(), .CLKOUTD3(),
        .RESET(1'b0), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    CLKDIV #(.DIV_MODE("5"), .GSREN("false")) clkdiv_pixel (
        .CLKOUT(clk_pixel), .HCLKIN(clk_tmds), .RESETN(pix_locked), .CALIB(1'b0)
    );
endmodule
