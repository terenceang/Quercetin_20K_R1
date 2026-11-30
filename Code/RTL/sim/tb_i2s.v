// i2s_test check: decode DIN like the PCM5102A (sample on BCK rising, MSB one
// BCK after the LRCK edge) and compare with the tone generator.
//   iverilog -o tb_i2s.vvp sim/tb_i2s.v src/i2s_test.v && vvp tb_i2s.vvp
`timescale 1ns/1ps
module tb_i2s;
    reg clk = 0;
    always #18.5 clk = ~clk;
    wire bck, lrck, din;
    i2s_test dut (.clk(clk), .bck(bck), .lrck(lrck), .din(din));

    reg [5:0]  n = 0;                    // BCKs since the last LRCK edge
    reg        lr_prev = 0;
    reg [15:0] w = 0;
    integer    nl = 0, nr = 0, bad = 0, frames = 0;
    always @(posedge bck) begin
        if (lrck != lr_prev) n = 0; else n = n + 1;
        lr_prev = lrck;
        if (n >= 1 && n <= 16) w = {w[14:0], din};
        if (n == 16) begin
            if (frames > 0 && w != 16'd4096 && w != 16'hF000) bad = bad + 1;   // frame 0 is the reset value
            if (lrck == 0) nl = nl + (w == 16'd4096); else nr = nr + (w == 16'd4096);
            if (lrck == 1) frames = frames + 1;
        end
    end
    initial begin
        #(64 * 9 * 37.037 * 212);         // 212 frames: 2 left periods, 4 right periods
        $display("frames %0d, bad words %0d, left high %0d, right high %0d", frames, bad, nl, nr);
        if (bad == 0 && frames > 200 && nl > 100 && nl < 112 && nr > 100 && nr < 112) $display("PASS");
        else $display("FAIL");
        $finish;
    end
endmodule
