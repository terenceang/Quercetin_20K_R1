// Self-test SPI link (src/spi_frame.v; PRD 12): one LEN-byte frame each time
// COPPER_IRQ is high. ESP32 side: Code/Firmware/src/selftest.c.
//   MOSI (FPGA -> ESP32): 0 'Q', 1 seq, 2 status, 3 {sram_fail, sram_done,
//       MISO pattern errors[5:0]} (saturating, counted at the end of each
//       frame), 4 {video stage, CPU test: reset vector read, done, program OK,
//       address lines OK}, 5 check = A5 ^ bytes 1..4 ^ bytes 6..13, 6..12 CPU
//       test detail (src/cpu_test.v dbg, low byte first), 13 SOM SD status, 14..LEN-1 seq + i.
//       Bytes 1..13 are latched once per frame; the ESP32 uses bytes 2-13
//       only from a frame whose check and pattern are right.
//   MISO (ESP32 -> FPGA): 0 command, then
//       1 = screen row: 1 row, 2..91 characters, 92..181 colours (0..3)
//       2 = pattern: 1 base, 2..LEN-1 base + i (counted in byte 3 above)
//       anything else: ignored
// SCK = clk / 4 (clk_bus 114.545 MHz: 28.6 MHz, the Rev 1 bench limit).
`default_nettype none

module selftest_link #(
    parameter LEN = 192
) (
    input  wire        clk,
    output wire        sck,
    output wire        mosi,
    output wire        cs_n,
    input  wire        miso,
    input  wire        irq,
    input  wire [7:0]  status,
    input  wire [3:0]  stage,
    input  wire [3:0]  cpu,               // src/cpu_test.v: {vec, done, prog_ok, addr_ok}
    input  wire [55:0] cpu_dbg,           // src/cpu_test.v: dbg
    input  wire [7:0]  som_sd,            // src/som_sd_test.v: SOM MicroSD status
    input  wire        sram_fail,         // src/sram_check.v: a read mismatched
    input  wire        sram_done,         // src/sram_check.v: the check completed
    output reg         we_chr = 1'b0,
    output reg         we_attr = 1'b0,
    output reg  [11:0] waddr = 12'd0,
    output reg  [7:0]  wdata = 8'd0
);
    reg  [7:0]  seq = 8'd0, perr = 8'd0, cmd = 8'd0, arg = 8'd0;
    reg         bad = 1'b0;
    wire [12:0] tidx, rx_i;
    wire [7:0]  rxd;
    wire        start, rx_stb, done;
    wire [7:0]  i = tidx[7:0];
    reg  [103:0] hdr = 104'd0;             // bytes 1..13, latched at frame start
    wire [7:0]  dx = cpu_dbg[7:0] ^ cpu_dbg[15:8] ^ cpu_dbg[23:16] ^ cpu_dbg[31:24] ^ cpu_dbg[39:32] ^ cpu_dbg[47:40] ^ cpu_dbg[55:48];
    wire [7:0]  perr_b = {sram_fail, sram_done, perr[5:0]};   // byte 3
    wire [7:0]  tx_comb = (i == 8'd0) ? 8'h51 : (i <= 8'd13) ? hdr[(i - 8'd1) * 8 +: 8] : seq + i;
    reg  [7:0]  tx = 8'h51;
    always @(posedge clk) tx <= tx_comb;

    spi_frame #(.LEN(LEN)) u_frame (
        .clk(clk), .irq(irq), .half(8'd2), .sck(sck), .mosi(mosi), .cs_n(cs_n), .miso(miso),
        .tx(tx), .tidx(tidx), .start(start), .rx_stb(rx_stb), .rxd(rxd), .rx_i(rx_i), .done(done)
    );

    wire [7:0] ri  = rx_i[7:0];
    wire [6:0] col = (ri < 8'd92) ? ri[6:0] - 7'd2 : ri[6:0] - 7'd92;   // mod 128

    always @(posedge clk) begin
        we_chr  <= 1'b0;
        we_attr <= 1'b0;
        if (start) begin
            hdr <= {som_sd, cpu_dbg, 8'hA5 ^ seq ^ status ^ perr_b ^ {stage, cpu} ^ dx ^ som_sd, {stage, cpu}, perr_b, status, seq};
            bad   <= 1'b0;
        end
        if (rx_stb) begin
            if (ri == 8'd0) cmd <= rxd;
            if (ri == 8'd1) arg <= rxd;
            if (cmd == 8'd1 && ri >= 8'd2 && ri < 8'd182 && arg < 8'd30) begin
                waddr   <= {arg[4:0], col};
                wdata   <= rxd;
                we_chr  <= ri < 8'd92;
                we_attr <= ri >= 8'd92;
            end
            if (cmd == 8'd2 && ri >= 8'd2 && rxd != arg + ri) bad <= 1'b1;
        end
        if (done) begin
            if (cmd == 8'd2 && bad && perr[5:0] != 6'h3F) perr <= perr + 8'd1;
            seq <= seq + 8'd1;
        end
    end
endmodule

`default_nettype wire
