// I2S test tones for the PCM5102A U19 (PRD 3.5): 16-bit stereo, standard
// I2S (MSB one BCK after the LRCK edge, data changes on BCK falling), 64 BCK
// per frame. Bench clocking: BCK = 27 MHz / 9 = 3.0 MHz, fs = 46.875 kHz
// (the DAC's PLL runs from BCK; production uses 3.072 MHz / 48 kHz).
// Left: square ~442 Hz, right: square ~884 Hz, both -18 dBFS.
module i2s_test (
    input  wire clk,                    // 27 MHz
    output reg  bck = 1'b0,
    output reg  lrck = 1'b0,
    output reg  din = 1'b0
);
    reg [3:0]  div = 4'd0;
    reg [5:0]  slot = 6'd0;
    reg [63:0] sh = 64'd0;
    reg [6:0]  pl = 7'd0, pr = 7'd0;    // tone phase, in samples
    wire signed [15:0] l = (pl < 7'd53) ? 16'sd4096 : -16'sd4096;   // 106 samples
    wire signed [15:0] r = (pr < 7'd27) ? 16'sd4096 : -16'sd4096;   //  53 samples

    // slot = the bit on DIN now (0..31 left, 32..63 right); I2S puts bit
    // n of the frame (MSB first) in slot n+1, and slot 0 carries the old
    // frame's last bit, which is padding (0).
    wire [5:0] ns = slot + 6'd1;
    always @(posedge clk) begin
        div <= (div == 4'd8) ? 4'd0 : div + 4'd1;
        if (div == 4'd5) bck <= 1'b1;   // rising: DAC samples DIN
        if (div == 4'd0) begin          // falling: next slot
            bck  <= 1'b0;
            slot <= ns;
            lrck <= ns[5];
            if (ns == 6'd0) begin
                sh  <= {l, 16'd0, r, 16'd0};
                din <= 1'b0;
                pl  <= (pl == 7'd105) ? 7'd0 : pl + 7'd1;
                pr  <= (pr == 7'd52) ? 7'd0 : pr + 7'd1;
            end else begin
                din <= sh[63];
                sh  <= {sh[62:0], 1'b0};
            end
        end
    end
endmodule
