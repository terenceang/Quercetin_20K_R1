// Boot splash framebuffer: 720 x 480, 8 bits a pixel through a 256-entry RGB
// palette, shown instead of the //e picture while Copper holds the CPU.
//
// The pixels live in DDR3 (ddr3_port.v, Region 3).  Each line is fetched into
// one half of a two-line buffer during the line before it: at pixel_x 0 of
// line v this asks for line v+1 (line 0 during the last blanking line, 524),
// so a fetch has a whole line, 31.8 us, for its 45 bursts, and never touches
// the half on screen.
//
// Timing against hdmi_tx: video_rgb is the colour of (pixel_x, pixel_y) in the
// same cycle.  pixel_x runs ..855, 1022, 1023, 0.. with pixel_y already on the
// new line at 1022, so reading at pixel_x + 2 (10-bit wrap) gives two stages,
// line buffer then palette, that land on the pixel exactly.
`default_nettype none

module fb_video (
    input  wire        clk_pixel,
    input  wire        on,             // level, clk_pixel domain
    input  wire [9:0]  pixel_x,
    input  wire [9:0]  pixel_y,

    // to ddr3_port
    output reg         fill_start = 1'b0,
    output reg  [8:0]  fill_line = 9'd0,
    output wire [8:0]  raddr,
    input  wire [31:0] rdata,          // registered: pixels {x+3, x+2, x+1, x} of raddr, one clock later

    // palette writes, clk_bus domain (only while the splash is being drawn)
    input  wire        clk_bus,
    input  wire        pal_we,
    input  wire [7:0]  pal_idx,
    input  wire [23:0] pal_rgb,

    output wire [23:0] rgb
);
    wire [9:0] lx = pixel_x + 10'd2;
    assign raddr = {pixel_y[0], lx[9:2]};

    // Ask for the next line at the start of each line.
    wire [9:0] next = (pixel_y == 10'd524) ? 10'd0 : pixel_y + 10'd1;
    always @(posedge clk_pixel) begin
        fill_start <= on && (pixel_x == 10'd0) && (next < 10'd480);
        fill_line  <= next[8:0];
    end

    reg [1:0] sel = 2'd0;               // which of rdata's four pixels
    always @(posedge clk_pixel) sel <= lx[1:0];
    wire [7:0] idx = rdata[{sel, 3'd0} +: 8];

    // The palette: one block RAM, written from clk_bus while the splash is drawn
    // and read here.  A write landing on a pixel being read shows that one pixel
    // wrong for one frame; nothing else depends on it.
    reg [23:0] pal [0:255];
    always @(posedge clk_bus) if (pal_we) pal[pal_idx] <= pal_rgb;
    reg [23:0] pal_q = 24'd0;
    always @(posedge clk_pixel) pal_q <= pal[idx];
    assign rgb = pal_q;
endmodule
`default_nettype wire
