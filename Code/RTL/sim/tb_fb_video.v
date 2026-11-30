// tb_fb_video: the splash framebuffer's pixel path against hdmi_tx's raster.
//
// pixel_x/pixel_y count exactly as hdmi_tx's (hcnt - 2 over 858 x 525, so
// ..855, 1022, 1023, 0..).  The line buffer stands in for ddr3_port's: a
// fetch request fills its half at once with line L's pixels (the fetch itself
// is tb_ddr3_port's), and reads are registered as the block RAM's are.  Checks:
//   - every active pixel of two frames is the palette colour of its own byte
//     (alignment: no pixel early, late or from the wrong line);
//   - lines 0..479 are each requested once a frame, during the line before;
//   - nothing is requested while the framebuffer is off.
`default_nettype none
`timescale 1ns/1ps

module tb_fb_video;
    reg clk = 1'b0;                      // pixel clock; clk_bus runs separately
    always #18.5 clk = ~clk;
    reg clk_bus = 1'b0;
    always #4.365 clk_bus = ~clk_bus;

    reg [9:0] hcnt = 10'd0, vcnt = 10'd0;
    always @(posedge clk) begin
        if (hcnt == 10'd857) begin
            hcnt <= 10'd0;
            vcnt <= (vcnt == 10'd524) ? 10'd0 : vcnt + 10'd1;
        end else hcnt <= hcnt + 10'd1;
    end
    wire [9:0] pixel_x = hcnt - 10'd2;
    wire [9:0] pixel_y = vcnt;

    reg         on = 1'b0;
    wire        fill_start;
    wire [8:0]  fill_line, raddr;
    reg  [31:0] rdata = 32'd0;
    reg         pal_we = 1'b0;
    reg  [7:0]  pal_idx = 8'd0;
    reg  [23:0] pal_rgb = 24'd0;
    wire [23:0] rgb;

    fb_video dut (
        .clk_pixel(clk), .on(on), .pixel_x(pixel_x), .pixel_y(pixel_y),
        .fill_start(fill_start), .fill_line(fill_line), .raddr(raddr), .rdata(rdata),
        .clk_bus(clk_bus), .pal_we(pal_we), .pal_idx(pal_idx), .pal_rgb(pal_rgb),
        .rgb(rgb)
    );

    // The pixel at (x, y), and the palette's colour for byte b: both one-to-one
    // enough that a shifted pixel or line shows.
    function [7:0] pix(input integer x, input integer y);
        pix = (x * 7 + y * 13) & 8'hFF;
    endfunction
    function [23:0] col(input [7:0] b);
        col = {b, ~b, b ^ 8'h3C};
    endfunction

    // The two-line buffer
    reg [31:0] lb [0:511];
    integer i, k;
    always @(posedge clk) rdata <= lb[raddr];

    integer errors = 0, fills = 0, frame_fills = 0;
    reg [9:0] seen [0:479];              // requests per line this frame
    reg [8:0] last_line = 9'd0;
    always @(posedge clk) if (fill_start) begin
        fills = fills + 1;
        frame_fills = frame_fills + 1;
        if (!on) begin errors = errors + 1; $display("FAIL: fetch while off"); end
        // requested during the line before (line 0: during line 524)
        if (fill_line != ((pixel_y == 10'd524) ? 9'd0 : pixel_y[8:0] + 9'd1)) begin
            errors = errors + 1;
            $display("FAIL: line %0d requested during line %0d", fill_line, pixel_y);
        end
        seen[fill_line] = seen[fill_line] + 1;
        for (k = 0; k < 180; k = k + 1)
            lb[{fill_line[0], k[7:0]}] = {pix(4*k+3, fill_line), pix(4*k+2, fill_line),
                                          pix(4*k+1, fill_line), pix(4*k,   fill_line)};
    end

    // Compare every active pixel once the first full frame has been fetched.
    reg checking = 1'b0;
    integer checked = 0, bad = 0;
    always @(posedge clk) begin
        #1;                              // pixel_x, pixel_y and rgb after the edge, together
        if (checking && pixel_x < 10'd720 && pixel_y < 10'd480) begin
        if (rgb !== col(pix(pixel_x, pixel_y))) begin
            bad = bad + 1;
            if (bad < 6)
                $display("FAIL: (%0d,%0d) = %06X, want %06X", pixel_x, pixel_y,
                         rgb, col(pix(pixel_x, pixel_y)));
        end
        checked = checked + 1;
        end
    end

    initial begin
        for (i = 0; i < 512; i = i + 1) lb[i] = 32'd0;
        for (i = 0; i < 480; i = i + 1) seen[i] = 0;
        // palette, from clk_bus
        for (i = 0; i < 256; i = i + 1) begin
            @(posedge clk_bus);
            pal_we <= 1'b1; pal_idx <= i[7:0]; pal_rgb <= col(i[7:0]);
        end
        @(posedge clk_bus); pal_we <= 1'b0;

        // off for a frame: no fetches
        wait (vcnt == 10'd1); wait (vcnt == 10'd0);
        if (fills != 0) begin errors = errors + 1; $display("FAIL: %0d fetches while off", fills); end

        // on from mid-frame; the first whole frame primes the buffer
        wait (vcnt == 10'd200);
        on = 1'b1;
        wait (vcnt == 10'd524); wait (vcnt == 10'd0);     // line 0's fetch came during 524
        checking = 1'b1;
        frame_fills = 0;
        for (i = 0; i < 480; i = i + 1) seen[i] = 0;
        wait (vcnt == 10'd523);                            // this frame's 480 lines are out
        checking = 1'b0;
        for (i = 0; i < 480; i = i + 1)
            if (seen[i] != ((i == 0) ? 0 : 1)) begin       // line 0's request belongs to the frame before
                errors = errors + 1;
                $display("FAIL: line %0d requested %0d times in a frame", i, seen[i]);
            end
        if (checked != 720 * 480) begin
            errors = errors + 1;
            $display("FAIL: checked %0d pixels, want %0d", checked, 720 * 480);
        end
        errors = errors + bad;
        if (errors == 0) $display("tb_fb_video: PASS (%0d pixels, %0d fetches)", checked, frame_fills);
        else             $display("tb_fb_video: FAIL (%0d)", errors);
        $finish;
    end
endmodule
`default_nettype wire
