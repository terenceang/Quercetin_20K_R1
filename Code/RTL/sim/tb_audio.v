// Mockingboard registers and sound, the mixer, and the I2S stream.
// Timing is counted in sound clocks (ce); the register tests run ce fast to keep
// the sim short, the audio tests at the real 112 ticks.
`timescale 1ps / 1ps
module tb_audio;
    reg clk = 0, pclk = 0;
    always #4365  clk  = ~clk;     // 114.545 MHz
    always #18518 pclk = ~pclk;    // 27 MHz

    integer ce_div = 4, ce_n = 0;
    reg ce = 0;
    always @(posedge clk) begin
        ce_n <= (ce_n >= ce_div - 1) ? 0 : ce_n + 1;
        ce   <= (ce_n == 0);
    end

    reg        rst = 1, bus = 0, rd = 1, spkr = 0;
    reg  [7:0] a = 0, di = 0;
    wire [7:0] dout;
    wire       irq;
    wire [15:0] left, right;
    mockingboard dut (.clk(clk), .rst(rst), .ce_phi2(ce), .ce_psg(ce), .bus(bus), .rd(rd),
        .a(a), .di(di), .dout(dout), .irq(irq), .left(left), .right(right));

    wire stb, bck, lrck, din;
    reg  tgl = 0, valid = 0;
    reg  [15:0] pl = 0, pr = 0;
    wire signed [15:0] mix_l, mix_r;
    audio_mix u_mix (.clk(clk), .ce(ce), .spkr(spkr), .mb_left(left), .mb_right(right),
        .dsk_audio(16'sd0), .sample_tgl(tgl), .left(mix_l), .right(mix_r));
    always @(posedge pclk) begin
        valid <= stb;
        if (stb) begin pl <= mix_l; pr <= mix_r; tgl <= ~tgl; end
    end
    i2s_tx u_i2s (.clk(pclk), .l(pl), .r(pr), .stb(stb), .bck(bck), .lrck(lrck), .din(din));

    defparam dut.u_sc01.CLK_DIV = 128;

    integer errors = 0;
    task check(input integer got, input integer want, input [8*24-1:0] what);
        if (got !== want) begin
            $display("FAIL %0s: got %0d want %0d", what, got, want);
            errors = errors + 1;
        end
    endtask

    task bus_cyc(input r, input [7:0] ad, input [7:0] w);
        begin
            @(negedge clk); a = ad; di = w; rd = r; bus = 1;
            @(negedge clk); bus = 0; rd = 1;
        end
    endtask
    task wr(input [7:0] ad, input [7:0] w); bus_cyc(0, ad, w); endtask
    reg [7:0] rv;
    task rdb(input [7:0] ad);
        begin
            @(negedge clk); a = ad; rd = 1; #1 rv = dout; bus = 1;
            @(negedge clk); bus = 0;
        end
    endtask
    task wait_ce(input integer n);
        repeat (n) @(posedge ce);
    endtask
    // irq is a register after the flags, one more tick behind the bus cycle
    task settle;
        begin repeat (2) @(posedge clk); #1; end
    endtask
    // T1 moves by about n between two reads about n sound clocks apart
    task t1_runs(input [8*24-1:0] what);
        begin
            rdb(8'h04); c1 = rv; repeat (10 * ce_div) @(posedge clk); rdb(8'h04);
            c2 = (c1 - rv) & 255;
            if (c2 < 10 || c2 > 11) begin $display("FAIL %0s: moved %0d", what, c2); errors = errors + 1; end
        end
    endtask

    // AY register write through VIA at `base`: latch, inactive, write, inactive
    task ay(input [7:0] base, input [7:0] r, input [7:0] v);
        begin
            wr(base + 1, r); wr(base, 8'h07); wr(base, 8'h04);
            wr(base + 1, v); wr(base, 8'h06); wr(base, 8'h04);
        end
    endtask
    task ports(input [7:0] base);
        begin wr(base + 2, 8'h07); wr(base + 3, 8'hFF); wr(base, 8'h04); end
    endtask

    // Sound clocks from one change of `left` to the next
    integer t0, ce_total = 0, half;
    always @(posedge ce) ce_total = ce_total + 1;
    task left_half;
        reg [15:0] l0;
        begin
            l0 = left; while (left == l0) @(posedge clk);
            t0 = ce_total;
            l0 = left; while (left == l0) @(posedge clk);
            half = ce_total - t0;
        end
    endtask

    // I2S decode, as tb_i2s / the PCM5102A
    reg [5:0]  n = 0;
    reg        lr_prev = 0;
    reg [15:0] w = 0, dec_l = 0, dec_r = 0;
    integer    frames = 0, i2s_bad = 0;
    always @(posedge bck) begin
        if (lrck != lr_prev) n = 0; else n = n + 1;
        lr_prev = lrck;
        if (n >= 1 && n <= 16) w = {w[14:0], din};
        if (n == 16) begin
            if (!lrck) dec_l = w;
            else begin dec_r = w; frames = frames + 1; end
        end
    end
    // Each frame must carry what the frame before it presented
    reg [15:0] pl_q = 0, pr_q = 0;
    integer last_frames = 0;
    always @(posedge pclk) if (stb) begin
        if (frames > 2 && frames != last_frames && (dec_l !== pl_q || dec_r !== pr_q))
            i2s_bad = i2s_bad + 1;
        last_frames = frames;
        pl_q <= pl; pr_q <= pr;
    end

    integer i, k, s, c1, c2;
    integer dac_expect [0:15];
    reg [3:0] want_env;
    integer lmin, lmax, rmin, rmax;
    time    t_a;
    integer f_a;

    function [3:0] env_model(input [3:0] sh, input integer step);
        // step 0..15 is the first ramp; later steps follow the datasheet table
        reg up;
        integer p, c;
        begin
            up = sh[2];
            if (step < 16) p = up ? step : 15 - step;
            else if (!sh[3] || sh[0]) begin
                // holds: at 15 when C=1 and Att^Alt, else at 0
                p = (sh[3] && (sh[2] ^ sh[1])) ? 15 : 0;
            end else begin
                c = (step / 16);
                if (sh[1] && c[0]) up = !up;
                p = step % 16;
                p = up ? p : 15 - p;
            end
            env_model = p;
        end
    endfunction

    initial begin
        // The measured AY-3-8910 ladder (Westcott, MAME ay8910.cpp), normalized
        // to 8192 at level 15: written out here so the test does not read the
        // RTL's own table back as its expectation.
        dac_expect[0] =    0; dac_expect[1] =   86; dac_expect[2] =  126; dac_expect[3] =  177;
        dac_expect[4] =  257; dac_expect[5] =  377; dac_expect[6] =  520; dac_expect[7] =  869;
        dac_expect[8] = 1080; dac_expect[9] = 1772; dac_expect[10] = 2435; dac_expect[11] = 3201;
        dac_expect[12] = 4202; dac_expect[13] = 5219; dac_expect[14] = 6706; dac_expect[15] = 8192;

        repeat (20) @(posedge clk);
        @(negedge clk) rst = 0;

        // ---------------------------------------------------------- 6522
        t1_runs("T1 runs from reset");

        wr(8'h03, 8'h5A); rdb(8'h03); check(rv, 8'h5A, "VIA0 DDRA");
        rdb(8'h83); check(rv, 8'h00, "VIA1 DDRA separate");
        rdb(8'h13); check(rv, 8'h5A, "A6:4 ignored (mirror)");
        wr(8'h03, 8'h00);

        rdb(8'h0E); check(rv, 8'h80, "IER reads bit7 set");
        wr(8'h0E, 8'hC0); rdb(8'h0E); check(rv, 8'hC0, "IER set");
        wr(8'h0E, 8'h40); rdb(8'h0E); check(rv, 8'h80, "IER clear");

        // T1 one-shot: flag once only, N + 2 clocks later, reload continues
        wr(8'h0B, 8'h00); wr(8'h0E, 8'hC0); wr(8'h04, 8'd20); wr(8'h05, 8'h00);
        t0 = ce_total;
        while (!irq) @(posedge clk);
        if (ce_total - t0 < 21 || ce_total - t0 > 22) begin
            $display("FAIL T1 one-shot delay %0d", ce_total - t0); errors = errors + 1;
        end
        rdb(8'h0D); check(rv, 8'hC0, "IFR T1 + any");
        rdb(8'h04); settle; check(irq, 0, "T1C-L read clears");
        wait_ce(60); check(irq, 0, "one-shot fires once");

        // T1 free-run: N + 2 period
        wr(8'h0B, 8'h40); wr(8'h04, 8'd98); wr(8'h05, 8'h00);
        for (i = 0; i < 3; i = i + 1) begin
            while (!irq) @(posedge clk);
            t0 = ce_total;
            rdb(8'h04); settle;
            while (!irq) @(posedge clk);
            check(ce_total - t0, 100, "T1 free-run period");
            rdb(8'h04); settle;
        end
        wr(8'h0B, 8'h00); wr(8'h0E, 8'h40);
        wait_ce(4); rdb(8'h04);

        // T2 one-shot
        wr(8'h0E, 8'hA0); wr(8'h08, 8'd30); wr(8'h09, 8'h00);
        while (!irq) @(posedge clk);
        rdb(8'h0D); check(rv, 8'hA0, "IFR T2 + any");
        wr(8'h0D, 8'h20); settle; check(irq, 0, "IFR write clears");
        wr(8'h0E, 8'h20);

        // Reset clears control, not the timers
        @(negedge clk) rst = 1; @(negedge clk) rst = 0;
        rdb(8'h0E); check(rv, 8'h80, "reset clears IER");
        t1_runs("T1 survives reset");

        // ---------------------------------------------------- AY registers
        ports(8'h00); ports(8'h80);
        ay(8'h00, 8'd1, 8'hFF);
        wr(8'h03, 8'h00); wr(8'h01, 8'h01); wr(8'h03, 8'hFF);   // ORA = R1 for the latch
        wr(8'h00, 8'h07); wr(8'h00, 8'h04);
        wr(8'h03, 8'h00); wr(8'h00, 8'h05); rdb(8'h01);
        check(rv, 8'h0F, "R1 masks to 4 bits");
        wr(8'h00, 8'h04); rdb(8'h01); check(rv, 8'hFF, "AY inactive: bus high");
        wr(8'h03, 8'hFF);

        // Bad chip address deselects: this write must not land
        ay(8'h00, 8'h18, 8'h0A);                                // R8 with A7:4 = 1
        rdb(8'h00);
        ay(8'h00, 8'd7, 8'h3E);
        wait_ce(64); check(left, 0, "bad address ignored");

        // Function 6 straight from 7, no inactive: ignored (GH#320)
        wr(8'h01, 8'd8); wr(8'h00, 8'h07); wr(8'h01, 8'h0F); wr(8'h00, 8'h06);
        wr(8'h00, 8'h04);
        wait_ce(64); check(left, 0, "write needs inactive first");

        // ---------------------------------------------------------- tones
        ay(8'h00, 8'd0, 8'd100); ay(8'h00, 8'd1, 8'd0); ay(8'h00, 8'd8, 8'd15);
        left_half; left_half; check(half, 800, "TP 100: half = 8 TP");
        ay(8'h00, 8'd0, 8'd1);
        wait_ce(1000); left_half; left_half; check(half, 8, "TP 1");
        ay(8'h00, 8'd0, 8'd0);
        wait_ce(1000); left_half; left_half; check(half, 8, "TP 0 acts as 1");
        check(right, 0, "AY 1 silent");

        // Fixed level with tone and noise off: the sample-playback path
        ay(8'h00, 8'd7, 8'h3F);
        for (i = 0; i < 16; i = i + 1) begin
            ay(8'h00, 8'd8, i);
            wait_ce(2); repeat (4) @(posedge clk);
            check(left, dac_expect[i], "DAC table");
        end
        check(dut.u_ay0.amp(15), 8192, "DAC peak");

        // Noise: both states, roughly balanced
        ay(8'h00, 8'd6, 8'd1); ay(8'h00, 8'd7, 8'h37); ay(8'h00, 8'd8, 8'd15);
        c1 = 0;
        for (i = 0; i < 4000; i = i + 1) begin wait_ce(16); if (left != 0) c1 = c1 + 1; end
        if (c1 < 1700 || c1 > 2300) begin $display("FAIL noise balance %0d/4000", c1); errors = errors + 1; end

        // Envelope: all 16 shapes against the datasheet table, 40 steps each
        ay(8'h00, 8'd7, 8'h3F); ay(8'h00, 8'd8, 8'h10);
        ay(8'h00, 8'd11, 8'd2); ay(8'h00, 8'd12, 8'd0);
        for (s = 0; s < 16; s = s + 1) begin
            wr(8'h01, 8'd13); wr(8'h00, 8'h07); wr(8'h00, 8'h04);
            wr(8'h01, s);     wr(8'h00, 8'h06); wr(8'h00, 8'h04);
            @(posedge clk); @(posedge clk);
            // Sample mid-step, EP = 2 at clock / 16: a step every 32 sound clocks
            wait_ce(16);
            for (k = 0; k < 40; k = k + 1) begin
                want_env = env_model(s, k);
                if (dut.u_ay0.env_out !== want_env) begin
                    $display("FAIL env shape %0d step %0d: got %0d want %0d", s, k, dut.u_ay0.env_out, want_env);
                    errors = errors + 1;
                end
                wait_ce(32);
            end
        end

        // PB2 low resets the AY
        wr(8'h00, 8'h00); wr(8'h00, 8'h04); wait_ce(4); repeat (4) @(posedge clk);
        check(left, 0, "PB2 reset silences");

        // ------------------------------------------------------- SSI-263
        // $C440: chip 0, CA1 of VIA 1.  Falling edge flags IF1.  Its mirror write
        // also lands on VIA 0, as on the card.  Timing per AppleWin: DUR = reg 0
        // bits 7:6 (0x00 disables A/!R only), RATE = reg 2 bits 7:4, one rate
        // unit is 4095 clocks, phoneme = (16 - RATE) x (4 - DUR) units.
        wr(8'h8E, 8'h82);                  // VIA 1: CA1 interrupt on
        wr(8'h41, 8'h7B);                  // inflection I10..I3 for ~118 Hz
        wr(8'h42, 8'hF8);                  // RATE = 15 (one unit) + I11
        wr(8'h40, 8'hC0);                  // DUR 3 + phoneme, CTL still 1 (standby)
        wr(8'h43, 8'h70);                  // CTL 1 to 0: out of standby, phoneme runs
        rdb(8'h8D); check(rv & 8'h02, 0, "A/R not yet");
        check(irq, 0, "no speech IRQ yet");
        t0 = ce_total;
        while (!irq && ce_total - t0 < 5000) @(posedge clk);
        check(irq, 1, "phoneme end raises IRQ");
        if (ce_total - t0 < 4090 || ce_total - t0 > 4110) begin
            $display("FAIL phoneme length %0d", ce_total - t0); errors = errors + 1;
        end
        rdb(8'h8D); check(rv, 8'h82, "IFR CA1 + any");
        wr(8'h40, 8'hC1);                  // next phoneme: A/R released, replay starts
        rdb(8'h81);                        // reading ORA clears the flag
        settle; check(irq, 0, "IRQ cleared by ORA read");
        t0 = ce_total;                     // it repeats: A/R returns on completion
        while (!irq && ce_total - t0 < 5000) @(posedge clk);
        check(irq, 1, "phoneme repeats with A/R");
        wr(8'h8F, 8'h00);                  // ORA without handshake: no clear
        settle; check(irq, 1, "ORA_NO_HS write keeps CA1");
        wr(8'h81, 8'h00);                  // R6522: an ORA write clears CA1 too
        settle; check(irq, 0, "IRQ cleared by ORA write");
        wr(8'h43, 8'hF0);                  // standby releases A/R
        wr(8'h8D, 8'h02);                  // clear the CA1 flag (IFR write 1 to clear)
        settle; check(irq, 0, "CTL=1 releases A/R");
        wr(8'h40, 8'h00);                  // DUR 0: A/!R disabled
        wr(8'h43, 8'h70);                  // out of standby: plays, stays silent
        wait_ce(6000); check(irq, 0, "DUR 0: A/!R off");
        wr(8'h43, 8'hF0);                  // CTL back to 1
        wr(8'h8E, 8'h02);

        // ---- the phone ROM drives the voice: a vowel sounds, a pause is
        // silent, a fricative sounds, and CTL=1 cuts it off.
        // Measure the chip's own output: `left` also carries the 20 Hz DC
        // blocker's tail, and one pitch period has to elapse before a vowel's
        // peak means anything, so the pitch is run at the datasheet ceiling.
        wr(8'h44, 8'hE9);                  // filter frequency off its power-on $FF
        wr(8'h41, 8'hFF);                  // inflection: top of the range
        wr(8'h42, 8'h08);                  // RATE 0, I11: ~400 Hz, 2.5 ms period
        wr(8'h40, 8'hE8);                  // DUR 3, phoneme 8 (A)
        wr(8'h43, 8'h0F);                  // CTL 0, amplitude 15
        wait_ce(5000);                     // let the filters charge
        begin : speech_wait
            integer k;
            reg heard;
            reg signed [15:0] pk;
            heard = 0;
            pk = 0;
            for (k = 0; k < 320000; k = k + 1) begin
                @(posedge clk);
                if ($signed(left) != 0) heard = 1;
                if (dut.u_ssi0.audio > pk) pk = dut.u_ssi0.audio;
            end
            $display("SSI vowel (A) peak %0d of 32767", pk);
            if (!heard) begin
                $display("FAIL SSI vowel does not reach the mix");
                errors = errors + 1;
            end
            // The fixed-point model (Code/RTL/tools/model_ssi263.py) puts a level-15
            // vowel's band output at ~51, x15x8: a truncation in the formant
            // multiply or the output gain would land far outside this.
            if (pk < 3000 || pk > 11000) begin
                $display("FAIL SSI vowel peak %0d, expected ~6100", pk);
                errors = errors + 1;
            end
        end
        wr(8'h44, 8'hFF);                  // filter clock out of band: silent
        wait_ce(40);
        check(dut.u_ssi0.audio, 0, "FF=$FF silences");
        wr(8'h44, 8'hE9);
        wr(8'h43, 8'hF0);                  // power-down silences it
        wait_ce(40);
        check(left, 0, "CTL=1 silences the speech");

        // PA (0x00) is the ROM's only row with both amplitudes zero.  The
        // filters ring out over a few ms, as the chip's do, so let the tail
        // decay before measuring.
        wr(8'h40, 8'hC0);                  // DUR 3, phoneme 0 (PA)
        wr(8'h43, 8'h0F);
        wait_ce(6000);
        begin : pause_wait
            integer k;
            reg signed [15:0] pk;
            pk = 0;
            for (k = 0; k < 20000; k = k + 1) begin
                @(posedge clk);
                if (dut.u_ssi0.audio > pk) pk = dut.u_ssi0.audio;
            end
            if (pk != 0) begin
                $display("FAIL PA (phoneme 0) should be silent, peak %0d", pk);
                errors = errors + 1;
            end
        end
        wr(8'h43, 8'hF0);

        // S (0x30) is unvoiced: it must sound from the fricative branch alone.
        wr(8'h40, 8'hF0);                  // DUR 3, phoneme 0x30 (S)
        wr(8'h43, 8'h0F);
        wait_ce(500);
        begin : fric_wait
            integer k;
            reg signed [15:0] pk;
            pk = 0;
            for (k = 0; k < 20000; k = k + 1) begin
                @(posedge clk);
                if (dut.u_ssi0.audio > pk) pk = dut.u_ssi0.audio;
            end
            $display("SSI fricative (S) peak %0d of 32767", pk);
            if (pk < 500) begin
                $display("FAIL SSI fricative is silent (phoneme 0x30, S)");
                errors = errors + 1;
            end
        end
        wr(8'h43, 8'hF0);                  // power-down silences it
        wait_ce(40);
        check(left, 0, "CTL=1 silences the fricative");

        // ---- !PD/!RST is not wired on the card, so a machine reset leaves the
        // phoneme running (the AYs do reset: PB2 plus the diode-OR /RESET).
        // Checked on the handshake, not the audio: if the chip had been reset,
        // CTL would be 1 and the phoneme would never finish.
        wr(8'h42, 8'hF8);                  // RATE 15: a 4095-clock phoneme
        wr(8'h40, 8'hE8);                  // DUR 3, phoneme 8 (A)
        wr(8'h43, 8'h0F);                  // CTL 0, amplitude 15: it is running
        wait_ce(200);
        @(negedge clk) rst = 1;
        @(negedge clk) rst = 0;
        wr(8'h8E, 8'h82);                  // the VIA did reset: re-enable CA1
        begin : speech_reset
            integer k;
            k = 0;
            while (!irq && k < 24000) begin
                @(posedge clk);
                k = k + 1;
            end
            if (!irq) begin
                $display("FAIL SSI speech must survive a machine reset");
                errors = errors + 1;
            end
        end
        wr(8'h8D, 8'h02);                  // clear the CA1 flag
        settle;
        wr(8'h43, 8'hF0);                  // power-down silences it
        wait_ce(40);
        check(left, 0, "CTL=1 silences it after the reset");
        // $C420 is chip 1, on VIA 0
        rdb(8'h0D); check(rv & 8'h02, 0, "chip 1 idle");

        // ---------------------------------------------------- Votrax SC-01
        // VIA 0 port B + CB2 strobe, A/R on CB1.  The sample divider is cut
        // (defparam above) so a phoneme is ~300k clocks, not 7M.
        ports(8'h00);
        ay(8'h00, 8'd7, 8'h3F); ay(8'h00, 8'd8, 8'd15);
        wr(8'h02, 8'hFF);                  // DDRB: all eight phoneme pins out
        wr(8'h0C, 8'hB0);                  // PCR: CB2 pulse, CB1 rising edge
        wr(8'h0E, 8'h90);                  // IER: CB1
        wr(8'h00, 8'h00);                  // phoneme 0 (EH3); as AY control, a reset
        settle;
        check(dut.u_ay0.vol_a, 15, "SC-01 write spares AY 0");
        rdb(8'h0D); check(rv & 8'h10, 0, "SC-01 busy: no CB1 yet");
        begin : sc01_wait
            integer k;
            reg signed [15:0] pk;
            pk = 0;
            k = 0;
            while (!irq && k < 1000000) begin
                @(posedge clk);
                k = k + 1;
                if (dut.u_sc01.audio > pk) pk = dut.u_sc01.audio;
            end
            $display("SC-01 phoneme 0: %0d clocks, peak %0d of 32767", k, pk);
            check(irq, 1, "SC-01 end raises CB1");
            if (pk < 100) begin
                $display("FAIL SC-01 vowel is silent"); errors = errors + 1;
            end
        end
        rdb(8'h0D); check(rv, 8'h90, "IFR CB1 + any");
        rdb(8'h00); settle; check(irq, 0, "ORB read clears CB1");
        wr(8'h00, 8'h3F);                  // STOP
        wr(8'h0E, 8'h10); wr(8'h0C, 8'h00);
        wr(8'h00, 8'h04);

        // ------------------------------------------------- mix and I2S, real rate
        ce_div = 112;
        ports(8'h00); ports(8'h80);

        // Worst case: all three voices of AY 0 flat out and in phase with the
        // speaker, a ~1 kHz square; AY 1 off.  It must span the 16 bits, not wrap.
        ay(8'h00, 8'd0, 8'd64); ay(8'h00, 8'd1, 8'd0);
        ay(8'h00, 8'd2, 8'd64); ay(8'h00, 8'd3, 8'd0);
        ay(8'h00, 8'd4, 8'd64); ay(8'h00, 8'd5, 8'd0);
        ay(8'h00, 8'd7, 8'h38);
        ay(8'h00, 8'd8, 8'd15); ay(8'h00, 8'd9, 8'd15); ay(8'h00, 8'd10, 8'd15);
        force dut.u_ay0.tone_a = spkr;
        force dut.u_ay0.tone_b = spkr;
        force dut.u_ay0.tone_c = spkr;

        t_a = $time; f_a = frames;
        lmin = 0; lmax = 0; rmin = 0; rmax = 0;
        for (i = 0; i < 20000; i = i + 1) begin      // ~20 ms
            wait_ce(1);
            if (i % 512 == 0) spkr = ~spkr;           // ~1 kHz square
            if (i > 10000) begin
                if ($signed(pl) < lmin) lmin = $signed(pl);
                if ($signed(pl) > lmax) lmax = $signed(pl);
                if ($signed(pr) < rmin) rmin = $signed(pr);
                if ($signed(pr) > rmax) rmax = $signed(pr);
            end
        end
        $display("left  %0d..%0d, right %0d..%0d, %0d frames in %0d us", lmin, lmax, rmin, rmax,
                 frames - f_a, ($time - t_a) / 1000000);
        if (lmax - lmin < 30000) begin $display("FAIL left span"); errors = errors + 1; end
        if (lmax > 32767 || lmin < -32768) begin $display("FAIL left range"); errors = errors + 1; end
        if (rmax - rmin < 2000 || rmax - rmin > 10000) begin $display("FAIL right should be speaker only"); errors = errors + 1; end
        c1 = (frames - f_a) * 1000000 / (($time - t_a) / 1000000);
        if (c1 < 47900 || c1 > 48100) begin $display("FAIL frame rate %0d", c1); errors = errors + 1; end
        check(i2s_bad, 0, "I2S carries samples");

        release dut.u_ay0.tone_a; release dut.u_ay0.tone_b; release dut.u_ay0.tone_c;

        // Stop everything: silence at DC zero, with the speaker left high
        ay(8'h00, 8'd7, 8'h3F);
        ay(8'h00, 8'd8, 8'd0); ay(8'h00, 8'd9, 8'd0); ay(8'h00, 8'd10, 8'd0);
        spkr = 1;
        wait_ce(100000);                              // ~100 ms: many DC time constants
        $display("settled left %0d right %0d", $signed(pl), $signed(pr));
        if ($signed(pl) > 8 || $signed(pl) < -8 || $signed(pr) > 8 || $signed(pr) < -8) begin
            $display("FAIL DC not removed"); errors = errors + 1;
        end

        if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
