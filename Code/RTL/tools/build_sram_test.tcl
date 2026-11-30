# SRAM functional test (src/sram_test.v): powershell -File Code/RTL/tools/build.ps1 -Top sram_test
# Fits the SRAM U11; parks the CPU (BE low).  Load to SRAM only, and read the
# verdict with tools/sram_test_read.py.
add_file -type verilog src/clk_gen.v
add_file -type verilog src/spi_frame.v
add_file -type verilog src/sram_ctrl.v
add_file -type verilog src/sram_check.v
add_file -type verilog src/sram_test.v
add_file -type cst src/sram_test.cst
add_file -type sdc src/sram_test.sdc
set_device -name GW2A-18C GW2A-LV18PG256C8/I7
set_option -top_module sram_test
set_option -output_base_name sram_test
set_option -include_path {src}
set_option -verilog_std v2001
set_option -use_sspi_as_gpio 1
set_option -loading_rate 250/10
run all
