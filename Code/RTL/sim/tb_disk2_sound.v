// tb_disk2_sound: src/disk2/disk2_sound.v makes a sound for each trigger and
// goes quiet again.  Silence -> step tick -> silence -> track-0 thump (louder
// than the tick) -> silence -> motor hum while the motor is on.
`timescale 1ns/1ps

module tb_disk2_sound;
    reg clk = 1'b0;
    always #4 clk = ~clk;

    reg  reset = 1'b1, ce = 1'b0, step_hit = 1'b0, trk0_hit = 1'b0, motor_on = 1'b0;
    wire signed [15:0] audio;

    disk2_sound dut (.clk(clk), .reset(reset), .ce(ce), .step_hit(step_hit),
                     .trk0_hit(trk0_hit), .motor_on(motor_on), .audio_out(audio));

    // ce: one clk in eight (the real ratio is 1 in 112; only the count matters)
    reg [2:0] div = 3'd0;
    always @(posedge clk) begin div <= div + 3'd1; ce <= (div == 3'd7); end

    integer errors = 0, peak, i;
    task check(input [319:0] name, input cond);
        begin
            if (cond) $display("PASS %0s", name);
            else begin $display("FAIL %0s", name); errors = errors + 1; end
        end
    endtask
    // loudest |sample| over n ce ticks
    task listen(input integer n);
        begin
            peak = 0;
            for (i = 0; i < n * 8; i = i + 1) begin
                @(posedge clk);
                if (audio > peak) peak = audio; else if (-audio > peak) peak = -audio;
            end
        end
    endtask

    integer step_peak;
    initial begin
        repeat (4) @(posedge clk);
        reset = 1'b0;
        listen(2000);
        check("silent with nothing happening", peak == 0);

        @(negedge clk); step_hit = 1'b1; @(negedge clk); step_hit = 1'b0;   // one clk, between ce ticks
        listen(3000);
        step_peak = peak;
        check("a head step makes a tick", peak > 500);
        listen(2500);                      // ticks 3000-5500: ~3-5.4 ms at 1.023 MHz
        check("the tick still rings past 4 ms", peak > 100);
        listen(4500);                      // the envelope ends by ~8 ms, then the filter drains
        listen(1000);
        check("the tick dies away", peak < 8);

        @(negedge clk); trk0_hit = 1'b1; @(negedge clk); trk0_hit = 1'b0;
        listen(6000);
        check("the track-0 stop is louder than a step", peak > step_peak);
        listen(8000);                      // ticks 6000-14000
        check("the thump still rings past 12 ms", peak > 100);
        listen(4000);                      // the envelope ends by ~16 ms
        listen(1000);
        check("the thump dies away", peak < 8);

        motor_on = 1'b1;
        listen(300000);                    // the hum fades in over ~255 * 1024 ticks
        check("the motor hums", peak > 100);
        check("the hum is quieter than a step", peak < step_peak);

        if (errors == 0) $display("TB_DISK2_SOUND: PASS");
        else             $display("TB_DISK2_SOUND: FAIL (%0d)", errors);
        $finish;
    end
endmodule
