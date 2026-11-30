// Q2e timing - generated for profile 'pcpi'
create_clock -name clk14m -period 69.841 [get_ports {clk14m}]
create_clock -name clk27  -period 37.037 [get_ports {clk27}]
create_generated_clock -name clk_bus  -source [get_ports {clk14m}] -multiply_by 8 [get_pins {u_clk_gen/pll_bus/CLKOUT}]
create_generated_clock -name clk_tmds -source [get_ports {clk27}]  -multiply_by 5 [get_pins {u_clk_gen/pll_tmds/CLKOUT}]
create_generated_clock -name clk_pixel -source [get_pins {u_clk_gen/pll_tmds/CLKOUT}] -master_clock clk_tmds -divide_by 5 [get_pins {u_clk_gen/clkdiv_pixel/CLKOUT}]
# DDR3 IP clocks (Sipeed's DDR-test ddr3.sdc); src/ddr3_port.v crosses to clk_bus by toggle handshake
create_clock -name ddr_x1 -period 10.044 [get_nets {u_ddr/mclk}]
create_clock -name ddr_x4 -period 2.511  [get_nets {u_ddr/ddr_memory_clk}]
set_clock_groups -asynchronous -group [get_clocks {clk14m clk_bus}] -group [get_clocks {clk27 clk_tmds clk_pixel}] -group [get_clocks {ddr_x1}] -group [get_clocks {ddr_x4}]
set_false_path -to [get_pins {g_tmds_lane[0].u_ser/RESET g_tmds_lane[1].u_ser/RESET g_tmds_lane[2].u_ser/RESET g_tmds_lane[3].u_ser/RESET}]

# 65C02 CPU bus & I/O peripheral paths (1.02 MHz CPU cycles & human typing):
set_false_path -from [get_regs {u_ddr/busy_s0}]
set_false_path -from [get_regs {u_bus/m_go_s0}]
set_false_path -from [get_regs {spi_key_byte_*}]
set_false_path -from [get_regs {u_ddr/rdy_s_*}]
set_false_path -from [get_regs {u_bus/m_tail_*}]
set_false_path -to [get_regs {u_bus/float_q_*}]
set_false_path -from [get_regs {cb_master*}]
set_false_path -from [get_regs {u_bus/sc_line_*}]

// spi_frame samples tx 24+ clk_bus after nidx moves (bit 6 of the next byte), so the
// telemetry mux's select has that long.  Its data inputs stay single-cycle.
set_multicycle_path -setup -end -from [get_regs {u_spi_frame/nidx_*}] -to [get_regs {spi_tx_byte_*}] 4
set_multicycle_path -hold -end -from [get_regs {u_spi_frame/nidx_*}] -to [get_regs {spi_tx_byte_*}] 3
set_multicycle_path -setup -end -from [get_regs {rx_idx_d_*}] -to [get_regs {splash_addr_* rtc_sync_data_* pal_rgb_*}] 2
set_multicycle_path -hold  -end -from [get_regs {rx_idx_d_*}] -to [get_regs {splash_addr_* rtc_sync_data_* pal_rgb_*}] 1

# ProDOS HD paths:
set_false_path -from [get_regs {hd_sd_busy_reg*}]
set_multicycle_path -setup -end -from [get_regs {u_bus/u_slots/a_q_*}] -to [get_regs {u_bus/u_slots/u_prodos_hd/*}] 4
set_multicycle_path -hold  -end -from [get_regs {u_bus/u_slots/a_q_*}] -to [get_regs {u_bus/u_slots/u_prodos_hd/*}] 3

# Disk II slot peripheral paths:
set_false_path -from [get_regs {u_bus/u_slots/d2_a_q_*}]
set_false_path -from [get_regs {u_bus/u_slots/u_disk2/*}]

# SSC SPI receive path:
set_multicycle_path -setup -end -from [get_regs {rx_idx_d_*}] -to [get_regs {ssc_rx_data_*}] 2
set_multicycle_path -hold  -end -from [get_regs {rx_idx_d_*}] -to [get_regs {ssc_rx_data_*}] 1

# Grappler+ slot peripheral paths (a_q settles ~50 clk_bus cycles before io_stb):
set_multicycle_path -setup -end -from [get_regs {u_bus/u_slots/a_q_*}] -to [get_regs {u_bus/u_slots/u_grappler/*}] 4
set_multicycle_path -hold  -end -from [get_regs {u_bus/u_slots/a_q_*}] -to [get_regs {u_bus/u_slots/u_grappler/*}] 3
set_multicycle_path -setup -end -from [get_regs {u_bus/u_slots/a_q_*}] -to [get_pins {u_bus/u_slots/u_grappler/*/WRE}] 4
set_multicycle_path -hold  -end -from [get_regs {u_bus/u_slots/a_q_*}] -to [get_pins {u_bus/u_slots/u_grappler/*/WRE}] 3

// PCPI Appli-Card (6 MHz Z-80 = clk_bus / 19)
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}]
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}]
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}]
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -setup -end 19 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}]
set_multicycle_path -hold  -end 18 -from [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}]
set_multicycle_path -setup -end 3 -from [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -hold  -end 2 -from [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/*}]
set_multicycle_path -setup -end 3 -from [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}]
set_multicycle_path -hold  -end 2 -from [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/i_tv80_core/i_reg/*}]
set_multicycle_path -setup -end 3 -from [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}]
set_multicycle_path -hold  -end 2 -from [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}] -to [get_regs {u_bus/u_slots/u_pcpi/u_cpu/*}]
set_false_path -to [get_regs {u_bus/u_slots/u_pcpi/rdata_q_*}]
