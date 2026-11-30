// Stereo mix of the $C030 speaker and the Mockingboard, and the 48 kHz outputs
// (PRD 7.1, 7.3, 7.6).  audio_mix runs on clk_bus at the 1.023 MHz sound clock;
// i2s_tx runs on the 27 MHz HDMI clock and owns the 48 kHz strobe.
`default_nettype none

// Each channel: speaker + AY/Mockingboard, DC removed (the real outputs are AC
// coupled), then averaged over a 48 kHz period so tones above 24 kHz do not
// alias back in.  mb_* is signed: the Mockingboard adds the SSI-263 and Votrax
// SC-01 speech (signed) to the AY mix (0..24576) before this point.
// Each sample_tgl edge publishes one sample; left and right are then stable for
// a whole 20 us, so the 27 MHz side can take them on its next strobe.
module audio_mix #(
    parameter integer SPKR_AMP = 8191,  // balance against an AY voice (8192 peak)
    parameter integer SPKR_LP  = 5,     // cone: 2^-5 at 1.023 MHz = 5.1 kHz (PRD ~4.8)
    parameter integer DC_HP    = 13     // 2^-13 at 1.023 MHz = 20 Hz
) (
    input  wire               clk,
    input  wire               ce,
    input  wire               spkr,
    input  wire        [15:0] mb_left,
    input  wire        [15:0] mb_right,
    input  wire signed [15:0] dsk_audio,
    input  wire               sample_tgl,
    output reg  signed [15:0] left = 16'sd0,
    output reg  signed [15:0] right = 16'sd0
);
    // Cone: y += (x - y) / 2^SPKR_LP, in SPKR_LP fraction bits
    reg signed [15+SPKR_LP:0] cone = 0;
    wire signed [15+SPKR_LP:0] cone_x = spkr ? (SPKR_AMP << SPKR_LP) : 0;
    wire signed [15:0] cone_out = cone >>> SPKR_LP;

    // DC: dc += x - dc / 2^DC_HP, in DC_HP fraction bits; the output is x - dc
    reg signed [16:0] in_l = 17'sd0, in_r = 17'sd0;
    reg signed [16+DC_HP:0] dc_l = 0, dc_r = 0;
    wire signed [16:0] hp_l = in_l - (dc_l >>> DC_HP);
    wire signed [16:0] hp_r = in_r - (dc_r >>> DC_HP);

    // 27 MHz / 48 kHz is 21.3 sound clocks, 21 or 22 in a period and never fewer
    // than 21.  Summing the first 21 of each keeps the gain constant.
    reg [2:0]  tgl_s = 3'b000;
    wire       publish = tgl_s[2] ^ tgl_s[1];
    reg [4:0]  n = 5'd0;
    reg signed [20:0] acc_l = 21'sd0, acc_r = 21'sd0;

    // Hardware DSP multiplier for exact 1/21 averaging decimation (65536 / 21 = 3121)
    (* syn_dspstyle = "dsp" *) wire signed [36:0] dsp_mult_l = acc_l * $signed(17'd3121);
    (* syn_dspstyle = "dsp" *) wire signed [36:0] dsp_mult_r = acc_r * $signed(17'd3121);
    wire signed [20:0] dec_l = dsp_mult_l >>> 16;
    wire signed [20:0] dec_r = dsp_mult_r >>> 16;

    always @(posedge clk) begin
        tgl_s <= {tgl_s[1:0], sample_tgl};
        if (ce) begin
            cone <= cone + ((cone_x - cone) >>> SPKR_LP);
            in_l <= $signed(mb_left)  + cone_out + dsk_audio;
            in_r <= $signed(mb_right) + cone_out + dsk_audio;
            dc_l <= dc_l + hp_l;
            dc_r <= dc_r + hp_r;
        end
        if (publish) begin
            left  <= (dec_l > 21'sd32767) ? 16'sd32767 : (dec_l < -21'sd32768) ? -16'sd32768 : dec_l[15:0];
            right <= (dec_r > 21'sd32767) ? 16'sd32767 : (dec_r < -21'sd32768) ? -16'sd32768 : dec_r[15:0];
            acc_l <= 21'sd0;
            acc_r <= 21'sd0;
            n     <= 5'd0;
        end else if (ce && n != 5'd21) begin
            acc_l <= acc_l + hp_l;
            acc_r <= acc_r + hp_r;
            n     <= n + 5'd1;
        end
    end
endmodule

// PCM5102A (U19, PRD 7.6): standard I2S as src/i2s_test.v, 16 bits in a 64-BCK
// frame.  BCK = 3.072 MHz, as half periods at 27 MHz * 256 / 1125 = 6.144 MHz,
// exact on average with 37 ns of edge jitter (bench-check against the DAC's PLL).
// stb is one tick per frame, 48.000 kHz exactly, and also strobes HDMI audio; a
// sample presented on stb goes out in the next frame.
module i2s_tx (
    input  wire        clk,
    input  wire [15:0] l,
    input  wire [15:0] r,
    output reg         stb = 1'b0,
    output reg         bck = 1'b0,
    output reg         lrck = 1'b0,
    output reg         din = 1'b0
);
    reg [10:0] acc = 11'd0;
    reg [5:0]  slot = 6'd0;
    reg [63:0] sh = 64'd0;
    wire       half = (acc >= 11'd869);     // 1125 - 256
    wire [5:0] ns = slot + 6'd1;

    always @(posedge clk) begin
        acc <= half ? acc - 11'd869 : acc + 11'd256;
        stb <= 1'b0;
        if (half) begin
            bck <= ~bck;
            if (bck) begin                  // falling: next slot
                slot <= ns;
                lrck <= ns[5];
                if (ns == 6'd0) begin
                    sh  <= {l, 16'd0, r, 16'd0};
                    din <= 1'b0;
                    stb <= 1'b1;
                end else begin
                    din <= sh[63];
                    sh  <= {sh[62:0], 1'b0};
                end
            end
        end
    end
endmodule

`default_nettype wire
