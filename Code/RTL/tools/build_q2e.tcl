# Q2e synthesis TCL script - generated for profile 'pcpi'
# vendor IP first
add_file -type verilog src/ddr3_memory_interface/ddr3_memory_interface.v
add_file -type verilog src/clk_gen.v
add_file -type verilog src/ddr3_port.v
add_file -type verilog src/input_controller.v
add_file -type verilog src/spi_frame.v
add_file -type verilog src/machine_ram.v
add_file -type verilog src/nsc_clock.v
add_file -type verilog src/a2_slots.v
add_file -type verilog src/a2_bus.v
add_file -type verilog src/debug_ctrl_none.v
add_file -type verilog src/ssc.v
add_file -type verilog src/grappler.v
add_file -type verilog src/pcpi_applicard.v
add_file -type verilog src/t80/tv80s.v
add_file -type verilog src/t80/tv80_core.v
add_file -type verilog src/t80/tv80_alu.v
add_file -type verilog src/t80/tv80_mcode.v
add_file -type verilog src/t80/tv80_reg.v
add_file -type verilog src/audio_mix.v
add_file -type verilog src/prodos_hd.v
add_file -type verilog src/disk2/disk2_card.v
add_file -type verilog src/disk2/disk2_sound.v
add_file -type verilog src/disk2/disk2_store.v
add_file -type verilog src/video_generator.v
add_file -type verilog src/fb_video.v
add_file -type verilog src/colorbar_gen.v
add_file -type verilog src/copper_warn.v
add_file -type verilog src/hdmi/hdmi_tmds_encoder.v
add_file -type verilog src/hdmi/hdmi_packet_ecc.v
add_file -type verilog src/hdmi/hdmi_packets.v
add_file -type verilog src/hdmi/hdmi_data_island.v
add_file -type verilog src/hdmi/hdmi_island_scheduler.v
add_file -type verilog src/hdmi/hdmi_tx.v
add_file -type verilog src/q2e.v
add_file -type cst src/q2e.cst
add_file -type sdc src/q2e.sdc
set_device -name GW2A-18C GW2A-LV18PG256C8/I7
set_option -top_module q2e
set_option -output_base_name q2e_pcpi
set_option -verilog_std v2001
set_option -loading_rate 250/10
set_option -place_option 1
set_option -route_option 0
run all
