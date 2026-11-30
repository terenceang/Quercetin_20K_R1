// 90 x 30 text screen over hdmi_tx's 720 x 480 raster: 8 x 16 cells (the
// 8 x 8 font with each row doubled), white / green / red / yellow on dark
// blue, colour bars scrolling in the bottom 32 lines. The boot contents come from
// src/selftest_chr.hex / selftest_attr.hex (tools/gen_selftest_rom.py);
// the write port (any clock) changes a cell at row * 128 + column.
// hdmi_tx wants rgb for (x, y) in the same cycle, and the cell RAM and
// font ROM each take a cycle, so the fetch runs two pixels ahead.
module text_screen (
    input  wire        clk_pixel,
    input  wire [9:0]  x, y,
    output reg  [23:0] rgb,
    input  wire        wclk,
    input  wire        we_chr, we_attr,
    input  wire [11:0] waddr,
    input  wire [7:0]  wdata
);
    reg [7:0] chr  [0:4095];
    reg [1:0] attr [0:4095];
    reg [7:0] font [0:1023];
    initial begin
        $readmemh("src/selftest_chr.hex", chr);
        $readmemh("src/selftest_attr.hex", attr);
        $readmemh("src/font8x8.hex", font);
    end

    always @(posedge wclk) begin
        if (we_chr)  chr[waddr]  <= wdata;
        if (we_attr) attr[waddr] <= wdata[1:0];
    end

    wire [9:0] xa = x + 10'd2;                    // pixel two cycles from now
    reg  [7:0] c;
    reg  [1:0] a1, a2;
    reg  [2:0] fr;
    reg  [7:0] bits;
    always @(posedge clk_pixel) begin
        c    <= chr[{y[8:4], xa[9:3]}];           // cycle 1: cell
        a1   <= attr[{y[8:4], xa[9:3]}];
        fr   <= y[3:1];
        bits <= font[{c[6:0], fr}];               // cycle 2: glyph row
        a2   <= a1;
    end

    wire on = bits[x[2:0]];
    wire [23:0] fg = (a2 == 2'd1) ? 24'h40FF40 : (a2 == 2'd2) ? 24'hFF4040 :
                     (a2 == 2'd3) ? 24'hFFE040 : 24'hE0E0E0;
    // Bars scroll 2 pixels per frame (one lap in 6 s): a live picture, not a frozen one.
    reg  [9:0] scroll = 10'd0;
    always @(posedge clk_pixel)
        if (x == 10'd0 && y == 10'd480) scroll <= (scroll >= 10'd718) ? 10'd0 : scroll + 10'd2;
    wire [10:0] xs = x + scroll;
    wire [2:0] bar = ((xs >= 11'd720) ? xs - 11'd720 : xs) / 11'd90;   // 8 bars across 720
    always @(*) begin
        if (y >= 10'd448)
            rgb = {bar[2] ? 8'hC0 : 8'h00, bar[1] ? 8'hC0 : 8'h00, bar[0] ? 8'hC0 : 8'h00};
        else
            rgb = on ? fg : 24'h101848;
    end
endmodule
