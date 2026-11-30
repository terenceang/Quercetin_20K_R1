// Q2e selftest timing constraints (PRD 2.2.4.2).
create_clock -name clk14m -period 69.841 [get_ports {clk14m}]
create_clock -name clk27  -period 37.037 [get_ports {clk27}]
create_generated_clock -name clk_bus  -source [get_ports {clk14m}] -multiply_by 8 [get_pins {u_clk_gen/pll_bus/CLKOUT}]
create_generated_clock -name clk_tmds -source [get_ports {clk27}]  -multiply_by 5 [get_pins {u_clk_gen/pll_tmds/CLKOUT}]
create_generated_clock -name clk_pixel -source [get_pins {u_clk_gen/pll_tmds/CLKOUT}] -master_clock clk_tmds -divide_by 5 [get_pins {u_clk_gen/clkdiv_pixel/CLKOUT}]

# DDR3 IP user (x1) and memory (x4) clocks, async to each other and to clk27 as in
# Sipeed's DDR-test ddr3.sdc; the IP synchronises its own crossings.
create_clock -name ddr_x1 -period 10.044 [get_nets {u_ddr/mclk}]
create_clock -name ddr_x4 -period 2.511  [get_nets {u_ddr/ddr_memory_clk}]

set_clock_groups -asynchronous -group [get_clocks {clk14m clk_bus}] -group [get_clocks {clk27 clk_tmds clk_pixel}] -group [get_clocks {ddr_x1}] -group [get_clocks {ddr_x4}]

set_false_path -to [get_pins {g_tmds_lane[0].u_ser/RESET g_tmds_lane[1].u_ser/RESET g_tmds_lane[2].u_ser/RESET g_tmds_lane[3].u_ser/RESET}]
