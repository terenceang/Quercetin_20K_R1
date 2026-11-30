# Self-test + CPU-socket signal generator, ONLY with U12 and U11 empty:
#   powershell -File Code/RTL/tools/build.ps1 -Top selftest_sig_gen
# Self-test bitstream (Documents/Guides/SELFTEST.md): powershell -File Code/RTL/tools/build.ps1 -Top selftest
# vendor IP first: the other files set `default_nettype none
add_file -type verilog src/ddr3_memory_interface/ddr3_memory_interface.v
add_file -type verilog src/clk_gen.v
add_file -type verilog src/hdmi/hdmi_tmds_encoder.v
add_file -type verilog src/hdmi/hdmi_packet_ecc.v
add_file -type verilog src/hdmi/hdmi_packets.v
add_file -type verilog src/hdmi/hdmi_data_island.v
add_file -type verilog src/hdmi/hdmi_island_scheduler.v
add_file -type verilog src/hdmi/hdmi_tx.v
add_file -type verilog src/colorbar_gen.v
add_file -type verilog src/i2s_test.v
add_file -type verilog src/text_screen.v
add_file -type verilog src/selftest_video.v
add_file -type verilog src/ddr3_tester.v
add_file -type verilog src/spi_frame.v
add_file -type verilog src/selftest_link.v
add_file -type verilog src/cpu_siggen.v
add_file -type verilog src/som_sd_test.v
add_file -type verilog src/selftest_sig_gen.v
add_file -type cst src/selftest_sig_gen.cst
add_file -type sdc src/selftest.sdc
set_device -name GW2A-18C GW2A-LV18PG256C8/I7
set_option -top_module selftest
set_option -output_base_name selftest_sig_gen
set_option -include_path {src}
set_option -verilog_std v2001
set_option -use_sspi_as_gpio 1
# Flash-to-SRAM boot at 250/10 = 25 MHz (default 250/100 = 2.5): the ROM contents make this a
# 7.3 Mbit bitstream, 2.9 s to boot at 2.5 MHz and past the ESP32 FPGA_DONE wait.
set_option -loading_rate 250/10
set_option -place_option 3
set_option -route_option 2
run all
