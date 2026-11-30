// Standalone HDMI warning screen when Copper (ESP32-S3) has not responded.
//
// Zero BSRAM: uses a compact combinational 5x7 glyph table in LUTs (~300 LUTs)
// so it fits even in 100% BSRAM builds (e.g. q2e_developer).  Runs purely in
// clk_pixel (27 MHz) with 1-cycle registered rgb output, using x+1 lookahead
// to match hdmi_tx's same-cycle RGB sampling.
//
// Triggered by q2e.v when no Copper SPI handshake (Q2E_CMD_SYS_RUN) arrives
// within ~4.7 s of FPGA configuration, and clears immediately as soon as
// Copper speaks.

module copper_warn (
    input  wire        clk_pixel,
    input  wire [9:0]  x,
    input  wire [9:0]  y,
    input  wire        flash_clk,
    output reg  [23:0] rgb = 24'h000000
);
    // 1-pixel lookahead so registered rgb aligns with hdmi_tx's (x, y)
    wire [9:0] x1    = x + 10'd1;
    wire [5:0] col   = x1[9:4];     // 0..44 (45 cols of 16px across 720)
    wire [4:0] row   = y[8:4];      // 0..29 (30 rows of 16px across 480)
    wire [2:0] sub_x = x1[3:1];     // 0..7  (2x scaled)
    wire [2:0] sub_y = y[3:1];      // 0..7  (2x scaled)

    // Framed warning box: x = 48..671 (col 3..41), y = 96..383 (row 6..23)
    wire in_box    = (x1 >= 10'd48) && (x1 < 10'd672) && (y >= 10'd96) && (y < 10'd384);
    wire on_border = in_box && (
        (x1 < 10'd52) || (x1 >= 10'd668) || (y < 10'd100) || (y >= 10'd380)
    );
    wire in_header = in_box && !on_border && (y >= 10'd112) && (y < 10'd160);

    // 33-character text area centered inside the box: col 6..38 -> c = 0..32
    wire       in_text_x = (col >= 6'd6) && (col <= 6'd38);
    wire [5:0] c         = col - 6'd6;

    // 8 lines of 33 ASCII characters each (MSB = c=0, LSB = c=32)
    localparam [8*33-1:0] L0 = "  QUERCETIN //E 20K  -  WARNING  ";
    localparam [8*33-1:0] L1 = "  ESP32 (COPPER) NOT RESPONDING  ";
    localparam [8*33-1:0] L2 = "  NO SPI LINK FROM ESP32-S3 MCU  ";
    localparam [8*33-1:0] L3 = "  1. ESP32 MAY BE EMPTY/UNFLASHED";
    localparam [8*33-1:0] L4 = "  2. CONNECT USB-C & FLASH FW    ";
    localparam [8*33-1:0] L5 = "  3. CHECK 3.3V RAIL & SPI PINS  ";
    localparam [8*33-1:0] L6 = "  FPGA HDMI + 14.318MHZ CLK: OK  ";
    localparam [8*33-1:0] L7 = "  HOLD RESET FOR COLOR BARS      ";

    reg [7:0]  ch;
    reg [23:0] fg_col;
    wire [5:0] rev_c = 6'd32 - c;

    always @(*) begin
        ch     = 8'h20;
        fg_col = 24'hE0E0E0;
        if (in_text_x) begin
            case (row)
                5'd8:  begin ch = L0[rev_c*8 +: 8]; fg_col = flash_clk ? 24'hFFFFFF : 24'hFFE040; end
                5'd11: begin ch = L1[rev_c*8 +: 8]; fg_col = 24'hFFD040; end
                5'd13: begin ch = L2[rev_c*8 +: 8]; fg_col = 24'hFFFFFF; end
                5'd15: begin ch = L3[rev_c*8 +: 8]; fg_col = 24'hD0D0D8; end
                5'd16: begin ch = L4[rev_c*8 +: 8]; fg_col = 24'hD0D0D8; end
                5'd17: begin ch = L5[rev_c*8 +: 8]; fg_col = 24'hD0D0D8; end
                5'd20: begin ch = L6[rev_c*8 +: 8]; fg_col = 24'h60E890; end
                5'd21: begin ch = L7[rev_c*8 +: 8]; fg_col = 24'h80B8D8; end
                default: ch = 8'h20;
            endcase
        end
    end

    // Compact 5x7 font ROM for only the characters used above (0 BSRAM).
    // Returns 35 bits: row 0 in [34:30] .. row 6 in [4:0], MSB = left pixel.
    function [34:0] glyph5x7;
        input [7:0] a;
        begin
            case (a)
                "A": glyph5x7 = 35'b01110_10001_10001_11111_10001_10001_10001;
                "B": glyph5x7 = 35'b11110_10001_10001_11110_10001_10001_11110;
                "C": glyph5x7 = 35'b01110_10001_10000_10000_10000_10001_01110;
                "D": glyph5x7 = 35'b11100_10010_10001_10001_10001_10010_11100;
                "E": glyph5x7 = 35'b11111_10000_10000_11110_10000_10000_11111;
                "F": glyph5x7 = 35'b11111_10000_10000_11110_10000_10000_10000;
                "G": glyph5x7 = 35'b01110_10001_10000_10111_10001_10001_01110;
                "H": glyph5x7 = 35'b10001_10001_10001_11111_10001_10001_10001;
                "I": glyph5x7 = 35'b01110_00100_00100_00100_00100_00100_01110;
                "K": glyph5x7 = 35'b10001_10010_10100_11000_10100_10010_10001;
                "L": glyph5x7 = 35'b10000_10000_10000_10000_10000_10000_11111;
                "M": glyph5x7 = 35'b10001_11011_10101_10101_10001_10001_10001;
                "N": glyph5x7 = 35'b10001_11001_10101_10011_10001_10001_10001;
                "O": glyph5x7 = 35'b01110_10001_10001_10001_10001_10001_01110;
                "P": glyph5x7 = 35'b11110_10001_10001_11110_10000_10000_10000;
                "Q": glyph5x7 = 35'b01110_10001_10001_10001_10101_10010_01101;
                "R": glyph5x7 = 35'b11110_10001_10001_11110_10100_10010_10001;
                "S": glyph5x7 = 35'b01111_10000_10000_01110_00001_00001_11110;
                "T": glyph5x7 = 35'b11111_00100_00100_00100_00100_00100_00100;
                "U": glyph5x7 = 35'b10001_10001_10001_10001_10001_10001_01110;
                "V": glyph5x7 = 35'b10001_10001_10001_10001_10001_01010_00100;
                "W": glyph5x7 = 35'b10001_10001_10001_10101_10101_11011_10001;
                "Y": glyph5x7 = 35'b10001_10001_01010_00100_00100_00100_00100;
                "0": glyph5x7 = 35'b01110_10001_10011_10101_11001_10001_01110;
                "1": glyph5x7 = 35'b00100_01100_00100_00100_00100_00100_01110;
                "2": glyph5x7 = 35'b01110_10001_00001_00110_01000_10000_11111;
                "3": glyph5x7 = 35'b11110_00001_00001_01110_00001_00001_11110;
                "4": glyph5x7 = 35'b00010_00110_01010_10010_11111_00010_00010;
                "8": glyph5x7 = 35'b01110_10001_10001_01110_10001_10001_01110;
                "-": glyph5x7 = 35'b00000_00000_00000_11111_00000_00000_00000;
                "/": glyph5x7 = 35'b00001_00010_00010_00100_01000_01000_10000;
                "(": glyph5x7 = 35'b00010_00100_01000_01000_01000_00100_00010;
                ")": glyph5x7 = 35'b01000_00100_00010_00010_00010_00100_01000;
                ".": glyph5x7 = 35'b00000_00000_00000_00000_00000_01100_01100;
                ":": glyph5x7 = 35'b00000_01100_01100_00000_01100_01100_00000;
                "+": glyph5x7 = 35'b00000_00100_00100_11111_00100_00100_00000;
                "&": glyph5x7 = 35'b01100_10010_10100_01000_10101_10010_01101;
                default: glyph5x7 = 35'd0;
            endcase
        end
    endfunction

    wire [34:0] gbits = glyph5x7(ch);
    wire [4:0]  grow  = (sub_y < 3'd7) ? gbits[(3'd6 - sub_y)*5 +: 5] : 5'd0;
    wire        pix   = (sub_x >= 3'd1) && (sub_x <= 3'd5) && grow[3'd5 - sub_x];

    wire [23:0] border_col = flash_clk ? 24'hFF3030 : 24'hFFB000;
    wire [23:0] bg_col     = on_border ? border_col :
                             in_header ? 24'h601414 :
                             in_box    ? 24'h18121E :
                                         24'h0C0E16;

    always @(posedge clk_pixel) begin
        rgb <= pix ? fg_col : bg_col;
    end
endmodule
