// ============================================================================
//  tb_tmds_encoder.v -- the HDMI TMDS symbol encoder, against the spec text.
//
//  src/hdmi/hdmi_tmds_encoder.v is ~200 lines of spec transcription; this is
//  the checker its header claims.  It does not re-state the module: the control
//  and TERC4 symbols below are typed from HDMI 1.4a Tables 5-23 and 5-31, and
//  the video period is checked by decoding the emitted symbol back with the
//  inverse of the encode.
//
//  Checks
//    1. control symbols C0..C3          (HDMI 1.4a Table 5-23)
//    2. TERC4 nibbles 0..15             (Table 5-31)
//    3. the video guard band            (5.2.2.1)
//    4. every one of the 256 video bytes decodes back to itself
//    5. 2000 pseudo-random bytes decode back, and the running disparity the
//       decoder derives from the emitted symbols stays bounded
//
//  The module has a two-stage register, so a symbol on `tmds` at cycle N was
//  encoded from `video_data` at cycle N-2.  One pixel per clock -- holding a
//  byte for several clocks advances the disparity accumulator several times and
//  makes the run meaningless.
// ============================================================================
`timescale 1ns/1ps
`default_nettype none
`include "src/hdmi/hdmi_defs.vh"

module tb_tmds_encoder;

    reg clk_pixel = 1'b0;
    reg rst_n = 1'b0;
    reg [7:0] video_data = 8'd0;
    reg [2:0] mode = `TMDS_VIDEO;
    reg [3:0] data_island_data = 4'd0;
    reg [1:0] control_data = 2'b00;
    wire [9:0] tmds;

    hdmi_tmds_encoder #(.CN(0)) dut (
        .clk_pixel(clk_pixel), .rst_n(rst_n), .mode(mode),
        .video_data(video_data), .data_island_data(data_island_data),
        .control_data(control_data), .tmds(tmds)
    );

    always #5 clk_pixel = ~clk_pixel;        // 100 MHz is plenty

    integer errors = 0;
    integer i, k, ones, run, run_max;
    reg [9:0] sym;
    reg [7:0] back, qm;

    task fail(input [8*72-1:0] what, input [31:0] got, input [31:0] want);
        begin
            $display("FAIL: %0s: got %0d (%b), want %0d (%b)", what, got, got, want, want);
            errors = errors + 1;
        end
    endtask

    // 3 clocks for the non-video modes; those do not use the accumulator.
    task settle;
        begin
            @(posedge clk_pixel);
            @(posedge clk_pixel);
            @(posedge clk_pixel);
        end
    endtask

    // ---- the encode's inverse: DVI 1.0 Figure 6-3 ------------------------
    // q_out[9] is the inversion flag and q_out[8] the chain polarity, so
    //   q_m[7:0] = inv8 ? ~q_out[7:0] : q_out[7:0]
    //   d[0]     = q_m[0]
    //   d[i]     = ~(q_m[i] ^ q_m[i-1] ^ q_m[8])   (chain is XNOR when bit 8 = 0)
    task decode_symbol(input [9:0] s, output [7:0] v);
        reg [7:0] q;
        begin
            q = s[9] ? ~s[7:0] : s[7:0];
            v[0] = q[0];
            for (k = 1; k < 8; k = k + 1)
                v[k] = ~(q[k] ^ q[k-1] ^ s[8]);
        end
    endtask

    function [3:0] popc(input [9:0] s);
        integer j;
        begin
            popc = 4'd0;
            for (j = 0; j < 10; j = j + 1) popc = popc + s[j];
        end
    endfunction

    // ---- one video pixel per clock, checked two stages later --------------
    reg [7:0] vid_d1 = 8'd0, vid_d2 = 8'd0;
    reg [7:0] vid_seq [0:2255];        // 256 + 2000 inputs
    reg       vid_en = 1'b0;
    integer   vid_i = 0;
    integer   vid_warm = 0;             // 2-stage pipe: the first symbols are still the guard band

    always @(posedge clk_pixel) begin
        if (!rst_n) begin
            vid_d1 <= 8'd0;
            vid_d2 <= 8'd0;
        end else begin
            vid_d1 <= video_data;
            vid_d2 <= vid_d1;
            // vid_d2 (read pre-update) is the byte now leaving the 2-stage pipe,
            // so it is the input of the symbol on `tmds` this clock.
            if (vid_en && vid_warm > 2) begin
                decode_symbol(tmds, back);
                if (back !== vid_d2) begin
                    $display("FAIL: pixel %0d: symbol %b decodes to %02X, want %02X",
                             vid_i, tmds, back, vid_d2);
                    errors = errors + 1;
                end
                ones = popc(tmds);
                run  = run + (ones - 5);
                if (run > run_max) run_max = run;
                if (-run > run_max) run_max = -run;
            end else if (vid_en) begin
                vid_warm <= vid_warm + 1;
            end
        end
    end

    // The stimulus: one byte per clock, no gaps.
    always @(negedge clk_pixel) begin
        if (vid_en) begin
            if (vid_i <= 2255) begin
                video_data <= vid_seq[vid_i];
                vid_i <= vid_i + 1;
            end
        end
    end

    integer seed = 32'h1234_5678;

    initial begin
        run = 0; run_max = 0;
        for (i = 0; i < 256; i = i + 1) vid_seq[i] = i[7:0];
        for (i = 256; i <= 2255; i = i + 1) vid_seq[i] = $random(seed);

        #50 rst_n = 1'b1;
        #20;

        // ---- 1. control symbols (HDMI 1.4a Table 5-23) ----
        mode = `TMDS_CTRL;
        for (i = 0; i < 4; i = i + 1) begin
            control_data = i[1:0];
            settle;
            case (i)
                0: if (tmds !== 10'b1101010100) fail("ctrl C0", tmds, 10'b1101010100);
                1: if (tmds !== 10'b0010101011) fail("ctrl C1", tmds, 10'b0010101011);
                2: if (tmds !== 10'b0101010100) fail("ctrl C2", tmds, 10'b0101010100);
                default: if (tmds !== 10'b1010101011) fail("ctrl C3", tmds, 10'b1010101011);
            endcase
        end

        // ---- 2. TERC4 nibbles (Table 5-31) ----
        mode = `TMDS_TERC4;
        for (i = 0; i < 16; i = i + 1) begin
            data_island_data = i[3:0];
            settle;
            case (i)
                0:  if (tmds !== 10'b1010011100) fail("TERC4 0", tmds, 10'b1010011100);
                1:  if (tmds !== 10'b1001100011) fail("TERC4 1", tmds, 10'b1001100011);
                2:  if (tmds !== 10'b1011100100) fail("TERC4 2", tmds, 10'b1011100100);
                3:  if (tmds !== 10'b1011100010) fail("TERC4 3", tmds, 10'b1011100010);
                4:  if (tmds !== 10'b0101110001) fail("TERC4 4", tmds, 10'b0101110001);
                5:  if (tmds !== 10'b0100011110) fail("TERC4 5", tmds, 10'b0100011110);
                6:  if (tmds !== 10'b0110001110) fail("TERC4 6", tmds, 10'b0110001110);
                7:  if (tmds !== 10'b0100111100) fail("TERC4 7", tmds, 10'b0100111100);
                8:  if (tmds !== 10'b1011001100) fail("TERC4 8", tmds, 10'b1011001100);
                9:  if (tmds !== 10'b0100111001) fail("TERC4 9", tmds, 10'b0100111001);
                10: if (tmds !== 10'b0110011100) fail("TERC4 A", tmds, 10'b0110011100);
                11: if (tmds !== 10'b1011000110) fail("TERC4 B", tmds, 10'b1011000110);
                12: if (tmds !== 10'b1010001110) fail("TERC4 C", tmds, 10'b1010001110);
                13: if (tmds !== 10'b1001110001) fail("TERC4 D", tmds, 10'b1001110001);
                14: if (tmds !== 10'b0101100011) fail("TERC4 E", tmds, 10'b0101100011);
                default: if (tmds !== 10'b1011000011) fail("TERC4 F", tmds, 10'b1011000011);
            endcase
        end

        // ---- 3. video guard band (HDMI 1.4a 5.2.2.1) ----
        mode = `TMDS_VGB;
        settle;
        if (tmds !== 10'b1011001100) fail("video guard band", tmds, 10'b1011001100);

        // ---- 4/5. the video period, one pixel per clock ----
        mode = `TMDS_VIDEO;
        vid_en = 1'b1;
        // 2256 pixels, plus the 2-stage pipeline drain.
        #(10 * (2256 + 8));
        vid_en = 1'b0;
        #100;

        $display("INFO: worse running disparity seen from the emitted symbols: %0d", run_max);
        $display("INFO: %0d pixels checked", vid_i);

        // The module keeps its running disparity in a 5-bit signed register and
        // documents reachable states of -7..+7.  If the accumulator ever wrapped
        // the polarity choice would invert and the stream would stop balancing,
        // so "it stayed inside the register" is the invariant worth guarding.
        if (run_max > 15) begin
            $display("FAIL: the running disparity reached %0d -- the accumulator wrapped", run_max);
            errors = errors + 1;
        end

        if (errors == 0)
            $display("PASS: tmds_encoder -- control, TERC4, guard band, and 2256 video symbols");
        else
            $display("FAIL: tmds_encoder -- %0d error(s)", errors);

        $finish;
    end

endmodule

`default_nettype wire
