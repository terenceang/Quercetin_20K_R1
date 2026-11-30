// ============================================================================
//  ddr3_defs.vh -- the DDR3 PHY facts shared by its two users.
//
//  src/ddr3_port.v (the Q2e memory system) and src/ddr3_tester.v (the
//  self-test) each instantiate Gowin's DDR3 Memory Interface IP with the same
//  clock plan and the same address packing.  Those two things decide whether
//  the part runs DDR3-800, so they live here rather than in two files tied
//  together only by a comment.
//
//  The hierarchy stays in each file on purpose: src/q2e.sdc and
//  src/selftest.sdc name the clocks as u_ddr/mclk and u_ddr/ddr_memory_clk.
// ============================================================================
`ifndef DDR3_DEFS_VH
`define DDR3_DEFS_VH

// 27 MHz * 59 / 4 = 398.25 MHz (DDR3-800).  rPLL parameter list, for
//   rPLL #(`DDR3_PLL_PARAMS) u_ddr_pll ( ... );
`define DDR3_PLL_PARAMS \
    .FCLKIN("27"), .DEVICE("GW2A-18C"), \
    .IDIV_SEL(3), .FBDIV_SEL(58), .ODIV_SEL(2), \
    .CLKFB_SEL("internal"), \
    .DYN_IDIV_SEL("false"), .DYN_FBDIV_SEL("false"), .DYN_ODIV_SEL("false"), \
    .DYN_DA_EN("false")

// Gowin DDR3 IP address: {rank, bank[2:0], row[13:0], col[9:0]} built from a
// 26-bit word address.  A macro, not a function, so it expands to the same
// concatenation the synthesizer already optimised.  Pass a simple identifier.
`define DDR3_IP_ADDR(a) {1'b0, a[25:23], 1'b0, a[22:3], 3'b000}

`endif
