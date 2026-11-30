// CPU bring-up diagnostic: the smallest image that starts the physical W65C02S.
// NOP generator: reads return $EA, so the CPU vectors to $EAEA and walks the
// address bus.  PHI2 is 1.023 MHz; RESB is low 40 ms in every second with PHI2
// running.  BE, RDY, IRQB and NMIB are inputs here, so these are real pin levels.
//
// Results go out in the q2e SPI frame (normal firmware `capture` logs it):
//   48-49 last address     50 {rwb, sync, irqb, rdy, nmib, be, resb, 0}
//   51 resets   52 reset vector fetches   53-55 SYNC pulses since reset
//   56-57 address changes since reset     58 writes     59 PHI2 cycles
//   60 $5A      61 {rdy, be, irqb, nmib seen low since reset, 0000}
// Healthy: vectors follows resets, SYNC about 500k per second, address moving.
`default_nettype none

module cpu_min (
    input  wire        clk14m,
    input  wire        clk27,
    input  wire [15:0] a,
    inout  wire [7:0]  d,
    input  wire        rwb, sync, rdy, be, irqb, nmib,
    output reg         phi2 = 1'b0,
    output reg         resb = 1'b0,
    output wire        spi_cs, spi_mosi, spi_sck,
    input  wire        spi_miso, copper_irq
);
    wire clk, locked;
    clk_gen u_clk_gen (.clk14m(clk14m), .clk27(clk27), .clk_bus(clk), .bus_locked(locked),
                       .clk_tmds(), .clk_pixel(), .pix_locked());

    localparam [26:0] PERIOD = 27'd114_545_000, LOW = 27'd4_581_800;   // 1 s, 40 ms

    reg [5:0]  cnt = 6'd0;
    reg [26:0] t = 27'd0;
    reg        rd_q = 1'b1, d_oe = 1'b0;
    reg [15:0] a_q = 16'd0, a_chg = 16'd0;
    reg [23:0] syncs = 24'd0;
    reg [7:0]  resets = 8'd0, vecs = 8'd0, wrs = 8'd0, phis = 8'd0;
    reg [3:0]  low = 4'd0;
    wire       last = (cnt == 6'd55);
    assign d = d_oe ? 8'hEA : 8'bz;

    always @(posedge clk) if (locked) begin
        cnt <= last ? 6'd0 : cnt + 6'd1;
        if (last) phi2 <= !phi2;
        t    <= (t == PERIOD - 1'b1) ? 27'd0 : t + 1'b1;
        resb <= (t >= LOW);
        if (phi2 && cnt == 6'd0) d_oe <= rd_q;
        if (!phi2 && cnt == 6'd1) d_oe <= 1'b0;
        low <= (t == 27'd0) ? 4'd0 : low | ~{rdy, be, irqb, nmib};
        if (t == 27'd0) begin
            resets <= resets + 1'b1;
            syncs  <= 24'd0;
            a_chg  <= 16'd0;
        end else if (!phi2 && last) begin            // address valid: end of the low phase
            a_q   <= a;
            rd_q  <= rwb;
            phis  <= phis + 1'b1;
            if (a != a_q) a_chg <= a_chg + 1'b1;
            if (resb && sync) syncs <= syncs + 1'b1;
            if (resb && !rwb) wrs <= wrs + 1'b1;
            if (resb && rwb && a == 16'hFFFC) vecs <= vecs + 1'b1;
        end
    end

    wire        start;
    wire [12:0] tidx;
    reg  [95:0] snap = 96'd0;
    always @(posedge clk) if (start)
        snap <= {low, 4'd0, 8'h5A, phis, wrs, a_chg[15:8], a_chg[7:0], syncs[23:16], syncs[15:8], syncs[7:0],
                 vecs, resets, rwb, sync, irqb, rdy, nmib, be, resb, 1'b0} ;
    reg [7:0] tx;
    always @* begin
        tx = 8'h00;
        if (tidx[5:0] == 6'd0) tx = 8'hA2;
        if (tidx[5:0] == 6'd1) tx = {2'b00, resb, phi2, 4'b0000};
        if (tidx[5:0] == 6'd48) tx = a_q[7:0];
        if (tidx[5:0] == 6'd49) tx = a_q[15:8];
        if (tidx[5:0] >= 6'd50 && tidx[5:0] <= 6'd61) tx = snap[8 * (tidx[5:0] - 6'd50) +: 8];
    end
    spi_frame #(.LEN(64)) u_spi (
        .clk(clk), .irq(copper_irq), .half(8'd2), .sck(spi_sck), .mosi(spi_mosi), .cs_n(spi_cs),
        .miso(spi_miso), .tx(tx), .tidx(tidx), .start(start),
        .rx_stb(), .rxd(), .rx_i(), .done());
endmodule

`default_nettype wire
