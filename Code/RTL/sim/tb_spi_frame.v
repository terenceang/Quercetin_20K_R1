// ============================================================================
//  tb_spi_frame.v -- the Copper SPI link's frame master.
//
//  src/spi_frame.v had no testbench: the only exercise was tb_full_system
//  letting the link run at a length the production build never uses, with
//  nothing decoded.  This one drives a real LEN-byte frame in both directions
//  and checks the four things a client depends on:
//
//    * CS goes low, exactly LEN bytes are clocked, CS goes high again
//    * MOSI carries tx[byte] MSB first  (tx is combinational on tidx, as the
//      module's contract says)
//    * rx_stb fires once per byte with rx_i = 0..LEN-1 and rxd = the MISO byte
//    * done pulses after the last byte, and tidx walks 0..LEN-1
//
//  LEN is the production 64 (q2e.v).  `half` is shortened to 4 clk so the
//  simulation is quick; the module is parameterised in clocks.
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_spi_frame;

    localparam LEN  = 64;
    localparam HALF = 4;

    reg clk = 1'b0;
    reg irq = 1'b0;
    reg miso = 1'b0;

    wire [7:0] half = HALF;

    wire [7:0]  tx;
    wire [12:0] tidx;
    wire        sck, mosi, cs_n, start, rx_stb, done;
    wire [7:0]  rxd;
    wire [12:0] rx_i;

    reg [7:0] tx_mem   [0:LEN-1];
    reg [7:0] miso_mem [0:LEN-1];

    assign tx = tx_mem[tidx];

    spi_frame #(.LEN(LEN), .GAP(4)) dut (
        .clk(clk), .irq(irq), .half(half),
        .sck(sck), .mosi(mosi), .cs_n(cs_n), .miso(miso),
        .tx(tx), .tidx(tidx),
        .start(start), .rx_stb(rx_stb), .rxd(rxd), .rx_i(rx_i), .done(done)
    );

    always #5 clk = ~clk;                    // 100 MHz, comfortably > 2 * HALF

    integer errors = 0;
    integer rx_seen = 0;
    integer mosi_bits = 0;
    reg [7:0] mosi_sh = 8'd0;
    integer i;
    integer bitn = 0;
    reg done_seen = 1'b0;

    task fail(input [255:0] what);
        begin
            $display("FAIL: %0s", what);
            errors = errors + 1;
        end
    endtask

    // ---- slave (the ESP32 side): shift out its byte on the falling edge ----
    always @(negedge cs_n) begin
        bitn = 0;
        miso = miso_mem[0][7];
    end

    always @(negedge sck) begin
        if (!cs_n) begin
            bitn = bitn + 1;
            if (bitn < LEN * 8) miso = miso_mem[bitn / 8][7 - (bitn % 8)];
        end
    end

    // ---- master MOSI: sample on the rising edge, one byte at a time ----
    always @(posedge sck) begin
        if (!cs_n) begin
            mosi_sh = {mosi_sh[6:0], mosi};
            mosi_bits = mosi_bits + 1;
            if (mosi_bits % 8 == 0)
                if (mosi_sh !== tx_mem[(mosi_bits / 8) - 1]) begin
                    $display("FAIL: MOSI byte %0d is %02X, want %02X",
                             (mosi_bits / 8) - 1, mosi_sh, tx_mem[(mosi_bits / 8) - 1]);
                    errors = errors + 1;
                end
        end
    end

    // ---- master RX: rx_stb must carry the MISO byte at its own index ----
    always @(posedge clk) begin
        if (rx_stb) begin
            if (rx_i !== rx_seen[12:0]) begin
                $display("FAIL: rx_i is %0d at byte %0d", rx_i, rx_seen);
                errors = errors + 1;
            end
            if (rxd !== miso_mem[rx_seen]) begin
                $display("FAIL: rxd byte %0d is %02X, want %02X",
                         rx_seen, rxd, miso_mem[rx_seen]);
                errors = errors + 1;
            end
            rx_seen = rx_seen + 1;
        end
        if (done) done_seen = 1'b1;
    end

    initial begin
        for (i = 0; i < LEN; i = i + 1) begin
            tx_mem[i]   = (i * 7 + 8'hA5) & 8'hFF;      // a pattern, not a ramp
            miso_mem[i] = (i * 13 + 8'h3C) & 8'hFF;     // and a different one
        end
        done_seen = 1'b0;

        // Not before irq: CS must stay released.
        #200;
        if (!cs_n) fail("CS asserted with no IRQ");

        irq = 1'b1;
        // One frame: ~64 bytes * 8 bits * 2 * HALF clk = 4096 clk = 41 us.
        #60000;
        irq = 1'b0;
        #2000;

        if (rx_seen != LEN) begin
            $display("FAIL: %0d of %0d reverse bytes", rx_seen, LEN);
            errors = errors + 1;
        end
        if (mosi_bits != LEN * 8) begin
            $display("FAIL: %0d of %0d forward bits", mosi_bits, LEN * 8);
            errors = errors + 1;
        end
        if (!cs_n) fail("CS still low after the frame");
        if (!done_seen) fail("done never pulsed");

        if (errors == 0)
            $display("PASS: spi_frame -- %0d-byte frame round-tripped both ways at half=%0d",
                     LEN, HALF);
        else
            $display("FAIL: spi_frame -- %0d error(s)", errors);

        $finish;
    end

endmodule

`default_nettype wire
