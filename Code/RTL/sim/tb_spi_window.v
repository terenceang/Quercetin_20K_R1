// tb_spi_window: does the frame carry tx(k) in byte k?
//
// The FPGA telemetry frame is 64 bytes; the capture window is bytes 16..47 and
// its content is a function of the transmit index (spi_tidx).  If the framing
// shifts or repeats, every capture returns the same byte even though cap_buf
// holds 32 distinct ones.  This bench drives tx with a value that encodes its
// own index and checks the MOSI byte of each position.
`timescale 1ps / 1ps

module tb_spi_window;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg         irq = 1'b1;
    reg  [7:0]  half = 8'd2;                 // SCK = clk/4
    wire        sck, mosi, cs_n;
    reg         miso = 1'b0;
    wire [7:0]  tx;
    wire [12:0] tidx;
    wire        start, rx_stb, done;
    wire [7:0]  rxd;
    wire [12:0] rx_i;

    // tx(k) = k for every index, so byte k of the frame must be k.
    assign tx = tidx[7:0];

    spi_frame #(.LEN(64), .GAP(0)) u (
        .clk(clk), .irq(irq), .half(half),
        .sck(sck), .mosi(mosi), .cs_n(cs_n), .miso(miso),
        .tx(tx), .tidx(tidx), .start(start), .rx_stb(rx_stb),
        .rxd(rxd), .rx_i(rx_i), .done(done)
    );

    integer n = 0, i, fails = 0;
    reg [7:0] got [0:63];
    reg [7:0] sh;

    // SPI mode 0: sample MOSI on the rising edge of SCK, MSB first.
    always @(posedge sck) begin
        if (n < 64) begin
            got[n] = {got[n][6:0], mosi};
        end
    end

    // Count whole bytes: the 8th rising edge completes a byte.
    integer bitcnt = 0;
    always @(posedge sck) begin
        bitcnt = bitcnt + 1;
        if (bitcnt == 8) begin
            bitcnt = 0;
            n = n + 1;
        end
    end

    initial begin
        repeat (20) @(posedge clk);
        wait (cs_n == 1'b0);
        @(posedge done);
        @(posedge clk);
        $display("bytes shifted: %0d", n);
        for (i = 0; i < 64; i = i + 1) $write("%02X ", got[i]);
        $display("");
        $display("expected     :");
        for (i = 0; i < 64; i = i + 1) $write("%02X ", i[7:0]);
        $display("");
        for (i = 0; i < 64; i = i + 1)
            if (got[i] !== i[7:0]) begin
                if (fails < 8) $display("  byte %0d: got %02X want %02X", i, got[i], i[7:0]);
                fails = fails + 1;
            end
        if (fails == 0) $display("PASS: byte k carries tx(k)");
        else            $display("FAIL: %0d/64 bytes mismatched", fails);
        $finish;
    end
endmodule
