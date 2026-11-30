// CPU bring-up diagnostic: only clk_bus is used.
create_clock -name clk14m -period 69.841 [get_ports {clk14m}]
create_clock -name clk27  -period 37.037 [get_ports {clk27}]
create_generated_clock -name clk_bus -source [get_ports {clk14m}] -multiply_by 8 [get_pins {u_clk_gen/pll_bus/CLKOUT}]
