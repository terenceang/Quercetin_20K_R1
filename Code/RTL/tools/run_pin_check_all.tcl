add_file -type verilog src/pin_check_all_top.v
add_file -type cst src/pin_check_all.cst
set_device -name GW2A-18C GW2A-LV18PG256C8/I7
set_option -top_module pin_check_top
set_option -output_base_name pin_check_all
run all
