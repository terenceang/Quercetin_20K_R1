// Generated pin-only stub: keeps every constrained port alive so place and route checks the CST.
module pin_check_top(
  input sync,
  input clk14m,
  input spi_miso,
  input copper_irq,
  input rddata,
  input wprot,
  input exp_inh_n,
  input wing_rx,
  input sw_reset,
  input spare_3v3_3,
  input spare_3v3_4,
  input spare_3v3_5,
  input spare_3v3_6,
  input spare_3v3_7,
  input fpga_dbg_rx,
  input fpga_dbg_tx,
  input spare_1v5_0,
  input spare_1v5_1,
  input hpd_n,
  input clk27,
  output a16,
  output sram_a12,
  output sram_ce,
  output sram_oe,
  output sram_we,
  output phi2,
  output resb,
  output rdy,
  output irqb,
  output nmib,
  output be,
  output spi_cs,
  output spi_mosi,
  output spi_sck,
  output phase0,
  output phase1,
  output phase2,
  output phase3,
  output wreq,
  output enable1,
  output enable2,
  output wrdata,
  output dii_bufoe,
  output exp_7m,
  output exp_q3,
  output exp_iostrobe_n,
  output wing_tx,
  output led_run,
  output led_drv1,
  output led_drv2,
  output led_turbo,
  output tmds_d0_p,
  output tmds_d0_n,
  output tmds_d1_p,
  output tmds_d1_n,
  output tmds_d2_p,
  output tmds_d2_n,
  output tmds_clk_p,
  output tmds_clk_n,
  output i2s_bck,
  output i2s_din,
  output i2s_lrck,
  output wing_sda,
  output wing_scl,
  output exp_phi0,
  inout [7:0] d,
  inout [15:0] a,
  inout rwb
);
reg [255:0] r;
wire x = ^{sync, clk14m, spi_miso, copper_irq, rddata, wprot, exp_inh_n, wing_rx, sw_reset, spare_3v3_3, spare_3v3_4, spare_3v3_5, spare_3v3_6, spare_3v3_7, fpga_dbg_rx, fpga_dbg_tx, spare_1v5_0, spare_1v5_1, hpd_n, clk27, d, a, rwb};
always @(posedge clk14m) r <= {r[254:0], x};
assign a16 = r[0];
assign sram_a12 = r[1];
assign sram_ce = r[2];
assign sram_oe = r[3];
assign sram_we = r[4];
assign phi2 = r[5];
assign resb = r[6];
assign rdy = r[7];
assign irqb = r[8];
assign nmib = r[9];
assign be = r[10];
assign spi_cs = r[11];
assign spi_mosi = r[12];
assign spi_sck = r[13];
assign phase0 = r[14];
assign phase1 = r[15];
assign phase2 = r[16];
assign phase3 = r[17];
assign wreq = r[18];
assign enable1 = r[19];
assign enable2 = r[20];
assign wrdata = r[21];
assign dii_bufoe = r[22];
assign exp_7m = r[23];
assign exp_q3 = r[24];
assign exp_iostrobe_n = r[25];
assign wing_tx = r[26];
assign led_run = r[27];
assign led_drv1 = r[28];
assign led_drv2 = r[29];
assign led_turbo = r[30];
TLVDS_OBUF u_tmds_d0(.I(r[31]), .O(tmds_d0_p), .OB(tmds_d0_n));
TLVDS_OBUF u_tmds_d1(.I(r[32]), .O(tmds_d1_p), .OB(tmds_d1_n));
TLVDS_OBUF u_tmds_d2(.I(r[33]), .O(tmds_d2_p), .OB(tmds_d2_n));
TLVDS_OBUF u_tmds_clk(.I(r[34]), .O(tmds_clk_p), .OB(tmds_clk_n));
assign i2s_bck = r[35];
assign i2s_din = r[36];
assign i2s_lrck = r[37];
assign wing_sda = r[38];
assign wing_scl = r[39];
assign exp_phi0 = r[40];
assign d = r[41] ? r[49:42] : 8'bz;
assign a = r[50] ? r[66:51] : 16'bz;
assign rwb = r[67] ? r[68] : 1'bz;
endmodule
