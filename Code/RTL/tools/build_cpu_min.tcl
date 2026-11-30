# CPU bring-up diagnostic (src/cpu_min.v): powershell -File Code/RTL/tools/build.ps1 -Top cpu_min
add_file -type verilog src/clk_gen.v
add_file -type verilog src/spi_frame.v
add_file -type verilog src/cpu_min.v
add_file -type cst src/cpu_min.cst
add_file -type sdc src/cpu_min.sdc
set_device -name GW2A-18C GW2A-LV18PG256C8/I7
set_option -top_module cpu_min
set_option -output_base_name cpu_min
set_option -verilog_std v2001
set_option -use_sspi_as_gpio 1
set_option -loading_rate 250/10
run all
