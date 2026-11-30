// SRAM functional test (src/sram_test.v): one clock tree, no DDR3, no HDMI
// (the TMDS PLL and pixel divider are unused and synthesised away).
create_clock -name clk14m -period 69.841 [get_ports {clk14m}]
create_clock -name clk27  -period 37.037 [get_ports {clk27}]
create_generated_clock -name clk_bus -source [get_ports {clk14m}] -multiply_by 8 [get_pins {u_clk_gen/pll_bus/CLKOUT}]
set_clock_groups -asynchronous -group [get_clocks {clk14m clk_bus}] -group [get_clocks {clk27}]
