// Synthesized Apple Disk II mechanical audio (stepper ticks, Track 0 stop
// clatter, and subtle spindle motor hum).
//
// Runs on clk_bus with ce at ~1.023 MHz (ce_1m / ce_psg).  Outputs a signed
// 16-bit PCM stream for audio_mix.v.  Multiplier-free and pipelined across
// 4 clk_bus cycles per ce tick so clk_bus (114.5 MHz) easily meets timing.
`default_nettype none

module disk2_sound (
    input  wire               clk,
    input  wire               reset,
    input  wire               ce,        // ~1.023 MHz clock enable
    input  wire               step_hit,  // 1-clk pulse: head stepped
    input  wire               trk0_hit,  // 1-clk pulse: head pulled against Track 0 stop
    input  wire               motor_on,  // spindle motor running
    output reg  signed [15:0] audio_out = 16'sd0
);
    // Capture 1-clock triggers from clk_bus until the next 1.023 MHz ce tick
    reg pend_step = 1'b0;
    reg pend_trk0 = 1'b0;

    // 16-bit LFSR for mechanical friction/housing noise
    reg [15:0] lfsr = 16'hBEEF;

    // Stepper tick voice (~1 kHz body + noise, ~8 ms decay)
    reg [11:0] step_env = 12'd0;
    reg [9:0]  step_osc = 10'd0;

    // Track 0 mechanical stop voice (~250 Hz thump + noise, ~16 ms decay)
    reg [11:0] trk0_env = 12'd0;
    reg [11:0] trk0_osc = 12'd0;

    // Spindle motor hum (~62.5 Hz + 125 Hz + faint noise, ~250 ms fade)
    reg [7:0]  motor_env = 8'd0;
    reg [13:0] motor_osc = 14'd0;

    // 1-pole low-pass filter (~1.3 kHz at 1.023 MHz: 2^-7) to round harsh edges
    localparam integer LPF_SHIFT = 7;
    reg signed [16+LPF_SHIFT:0] lpf = 0;

    // Shift-add voice terms (multiplier-free)
    wire signed [15:0] step_s = {4'b0000, step_env};
    wire signed [15:0] trk0_s = {4'b0000, trk0_env};
    wire signed [15:0] mot_s  = {8'h00, motor_env};

    wire signed [15:0] step_p1 = step_osc[9] ? step_s : -step_s;
    wire signed [15:0] step_p2 = lfsr[0]     ? step_s : -step_s;

    wire signed [15:0] trk0_p1 = trk0_osc[11] ? (trk0_s <<< 1) : -(trk0_s <<< 1);
    wire signed [15:0] trk0_p2 = lfsr[1]      ? trk0_s : -trk0_s;

    wire signed [15:0] mot_p1 = motor_osc[13] ? mot_s : -mot_s;
    wire signed [15:0] mot_p2 = motor_osc[12] ? (mot_s >>> 1) : -(mot_s >>> 1);
    wire signed [15:0] mot_p3 = lfsr[2]       ? (mot_s >>> 1) : -(mot_s >>> 1);

    // 3-stage pipeline after ce
    reg        ce_d1 = 1'b0, ce_d2 = 1'b0, ce_d3 = 1'b0;
    reg signed [15:0] step_term = 16'sd0;
    reg signed [15:0] trk0_term = 16'sd0;
    reg signed [15:0] mot_term  = 16'sd0;
    reg signed [16:0] raw_mix   = 17'sd0;

    wire signed [16+LPF_SHIFT:0] raw_ext = raw_mix <<< LPF_SHIFT;

    always @(posedge clk or posedge reset) begin
        if (reset) begin
            pend_step <= 1'b0;
            pend_trk0 <= 1'b0;
            lfsr      <= 16'hBEEF;
            step_env  <= 12'd0;
            step_osc  <= 10'd0;
            trk0_env  <= 12'd0;
            trk0_osc  <= 12'd0;
            motor_env <= 8'd0;
            motor_osc <= 14'd0;
            ce_d1     <= 1'b0;
            ce_d2     <= 1'b0;
            ce_d3     <= 1'b0;
            step_term <= 16'sd0;
            trk0_term <= 16'sd0;
            mot_term  <= 16'sd0;
            raw_mix   <= 17'sd0;
            lpf       <= 0;
            audio_out <= 16'sd0;
        end else begin
            ce_d1 <= ce;
            ce_d2 <= ce_d1;
            ce_d3 <= ce_d2;

            if (ce) begin
                lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};

                // Step voice
                if (pend_step || step_hit) begin
                    step_env <= 12'd4095;
                    step_osc <= 10'd0;
                end else if (step_env != 12'd0) begin
                    // every 2nd tick: 4095 steps of ~1 us would be 4 ms, not 8
                    if (motor_osc[0]) step_env <= step_env - ((step_env >> 11) + 12'd1);
                    step_osc <= step_osc + 10'd1;
                end

                // Track 0 mechanical stop voice
                if (pend_trk0 || trk0_hit) begin
                    trk0_env <= 12'd4095;
                    trk0_osc <= 12'd0;
                end else if (trk0_env != 12'd0) begin
                    // every 4th tick: ~16 ms
                    if (motor_osc[1:0] == 2'd3) trk0_env <= trk0_env - 12'd1;
                    trk0_osc <= trk0_osc + 12'd1;
                end

                // Spindle motor fade
                motor_osc <= motor_osc + 14'd1;
                if (motor_osc[9:0] == 10'd0) begin
                    if (motor_on && motor_env != 8'd255)
                        motor_env <= motor_env + 8'd1;
                    else if (!motor_on && motor_env != 8'd0)
                        motor_env <= motor_env - 8'd1;
                end

                pend_step <= 1'b0;
                pend_trk0 <= 1'b0;

                // Stage 1: register voice terms
                step_term <= step_p1 + step_p2;
                trk0_term <= trk0_p1 + trk0_p2;
                mot_term  <= mot_p1 + mot_p2 + mot_p3;
            end else begin
                if (step_hit) pend_step <= 1'b1;
                if (trk0_hit) pend_trk0 <= 1'b1;
            end

            // Stage 2: sum voices
            if (ce_d1)
                raw_mix <= step_term + trk0_term + mot_term;

            // Stage 3: low-pass smooth
            if (ce_d2)
                lpf <= lpf + ((raw_ext - lpf) >>> LPF_SHIFT);

            // Stage 4: publish output
            if (ce_d3)
                audio_out <= lpf >>> LPF_SHIFT;
        end
    end
endmodule

`default_nettype wire
