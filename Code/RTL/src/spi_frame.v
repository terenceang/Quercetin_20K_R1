// SPI link frame master (PRD 12; FPGA master, ESP32 slave, mode 0, MSB first),
// shared by src/q2e.v, src/selftest_link.v and src/cpu_min.v. Each time COPPER_IRQ
// is high (ESP32 buffer queued) it clocks one LEN-byte frame:
//   CS low, ~280 ns setup, LEN bytes at SCK = clk / (2 * half), ~280 ns, CS high,
//   then waits for IRQ low (the ESP32 transaction ended; 236 us timeout, so a
//   stuck IRQ never hangs the link) and GAP clk cycles.
// Client side: tx must be byte tidx of the frame (combinational); start pulses
// before byte 0 is loaded (latch per-frame values on it), rx_stb with rxd =
// MISO byte rx_i, done when CS goes high. half must not change mid-frame.
`default_nettype none

module spi_frame #(
    parameter LEN = 192,
    parameter GAP = 0
) (
    input  wire        clk,
    input  wire        irq,
    input  wire [7:0]  half,
    output reg         sck = 1'b0,
    output reg         mosi = 1'b0,
    output reg         cs_n = 1'b1,
    input  wire        miso,
    input  wire [7:0]  tx,
    output wire [12:0] tidx,
    output reg         start = 1'b0,
    output reg         rx_stb = 1'b0,
    output reg  [7:0]  rxd = 8'd0,
    output reg  [12:0] rx_i = 13'd0,
    output reg         done = 1'b0
);
    reg [1:0] irq_s = 2'b00;
    reg       miso_r = 1'b0;                  // sampled late in the SCK high phase

    localparam W_HI = 3'd0, SETUP = 3'd1, SHIFT = 3'd2, FIN = 3'd3, W_LO = 3'd4, PAUSE = 3'd5;
    reg [2:0]  st = W_HI;
    reg [15:0] cnt = 16'd0;
    reg [12:0] idx = 13'd0, nidx = 13'd0;       // the next byte to load, kept registered (MOSI path)
    reg [2:0]  bit_i = 3'd0;
    reg [7:0]  txb = 8'd0, rxb = 8'd0;
    reg [7:0]  tx_next = 8'd0;    wire [7:0] rx_byte = {rxb[6:0], miso_r};
    assign tidx = nidx;

    always @(posedge clk) begin
        irq_s  <= {irq_s[0], irq};
        miso_r <= miso;
        start  <= 1'b0;
        rx_stb <= 1'b0;
        done   <= 1'b0;
        cnt    <= cnt + 16'd1;
        case (st)
        W_HI: begin
            cnt <= 16'd0;
            if (irq_s[1]) begin
                start <= 1'b1;
                idx   <= 13'd0;
                nidx  <= 13'd0;
                bit_i <= 3'd0;
                cs_n  <= 1'b0;
                st    <= SETUP;
            end
        end
        SETUP: if (cnt == 16'd32) begin           // CS setup, first MOSI bit
            txb     <= tx;
            tx_next <= tx;
            mosi    <= tx[7];
            nidx <= 13'd1;
            cnt  <= 16'd0;
            st   <= SHIFT;
        end
        SHIFT: if (cnt == half - 16'd1) begin
            cnt <= 16'd0;
            if (!sck) begin
                sck <= 1'b1;
                if (bit_i == 3'd6) tx_next <= tx;
            end
            else begin
                sck   <= 1'b0;                    // slave shifts MISO on this edge
                rxb   <= rx_byte;
                bit_i <= bit_i + 3'd1;
                if (bit_i != 3'd7) begin
                    txb  <= {txb[6:0], 1'b0};
                    mosi <= txb[6];
                end else begin                    // byte done: hand it over, load the next
                    rx_stb <= 1'b1;
                    rxd    <= rx_byte;
                    rx_i   <= idx;
                    if (idx == LEN - 1) st <= FIN;
                    else begin
                        idx  <= nidx;
                        nidx <= nidx + 13'd1;
                        txb  <= tx_next;
                        mosi <= tx_next[7];
                    end
                end
            end
        end
        FIN: if (cnt == 16'd32) begin
            cs_n <= 1'b1;
            done <= 1'b1;
            cnt  <= 16'd0;
            st   <= W_LO;
        end
        W_LO: if (!irq_s[1] || cnt == 16'd27000) begin
            cnt <= 16'd0;
            st  <= PAUSE;
        end
        PAUSE: if (cnt >= GAP) st <= W_HI;
        default: st <= W_HI;
        endcase
    end
endmodule

`default_nettype wire
