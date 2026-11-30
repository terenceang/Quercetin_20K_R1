// Rev1 unattended self-test video sequence.
// Stages:
//   0: STAGE_COLORBAR (3.0s): 720x480 standard 8-bar pattern + 1 kHz stereo tone
//   1: STAGE_SPLASH   (10.0s): Quercetin //e banner, project info, version
//   2: STAGE_DIAG     (inf) : 90x30 diagnostic console (text_screen) driven by ESP32
//
// The six simulated Apple //e video modes (40/80-column text, lo-res, double
// lo-res, hi-res, double hi-res) were removed on 2026-11-07: 12 s of boot time
// that verified nothing the result rows do not.
//
// Pressing SW_RESET skips straight to STAGE_DIAG.
`default_nettype none

module selftest_video #(
    // Splash screen page & palette (src/apple_modes_text.hex):
    //   0: Full Self-Test (selftest.fs)
    //   1: CPU-Only Signal Generator (selftest_cpu_sig_gen.fs)
    //   2: Full CPU + SRAM Signal Generator (selftest_sig_gen.fs)
    parameter [1:0] VARIANT = 2'd0
) (
    input  wire        clk_pixel,    // 27.0 MHz
    input  wire        rst_n,
    input  wire        skip,         // Debounced RESET button (any clock domain)
    input  wire [9:0]  x,            // 0..719
    input  wire [9:0]  y,            // 0..479
    output reg  [23:0] rgb,
    // Diagnostic screen SPI interface
    input  wire        wclk,
    input  wire        we_chr,
    input  wire        we_attr,
    input  wire [11:0] waddr,
    input  wire [7:0]  wdata,
    // Audio 48 kHz strobe & sample outputs
    input  wire        sample_stb,
    output reg  [15:0] audio_l,
    output reg  [15:0] audio_r,
    // Current stage output for status reporting
    output wire [3:0]  stage_out,
    // Active cpu_siggen mode (0:OFF, 1:Square, 2:Walk-1, 3:HIGH, 4:LOW)
    input  wire [2:0]  siggen_mode
);

    localparam [3:0]
        STAGE_COLORBAR = 4'd0,
        STAGE_SPLASH   = 4'd1,
        STAGE_DIAG     = 4'd2;

    reg [3:0] stage = STAGE_COLORBAR;
    assign stage_out = stage;

    // ---- Stage Sequence Timer ------------------------------------------------
    // Colour bars + audio tone 3.0 s (180 frames) on all builds.
    //   - Full self-test (VARIANT == 0): 10.0 s splash -> 90x30 diagnostic console
    //     (SW_RESET skips straight to the diagnostic console).
    //   - Signal-generator builds (VARIANT != 0): hold permanently on the
    //     reference screen after colorbars (SW_RESET steps cpu_siggen modes).
    reg [9:0] frame_in_stage = 10'd0;
    reg [1:0] skip_s = 2'b00;
    wire frame_tick = (x == 10'd0 && y == 10'd0);
    wire [9:0] stage_last = (stage == STAGE_COLORBAR) ? 10'd179 : 10'd599;
    wire hold_splash = (VARIANT != 2'd0) && (stage == STAGE_SPLASH);

    always @(posedge clk_pixel or negedge rst_n) begin
        if (!rst_n) begin
            stage          <= STAGE_COLORBAR;
            frame_in_stage <= 10'd0;
            skip_s         <= 2'b00;
        end else begin
            skip_s <= {skip_s[0], skip};
            if (VARIANT == 2'd0 && skip_s[1]) begin
                stage          <= STAGE_DIAG;
                frame_in_stage <= 10'd0;
            end else if (frame_tick && stage != STAGE_DIAG && !hold_splash) begin
                if (frame_in_stage == stage_last) begin
                    stage          <= stage + 4'd1;
                    frame_in_stage <= 10'd0;
                end else frame_in_stage <= frame_in_stage + 10'd1;
            end
        end
    end

    // Synchronize siggen_mode into clk_pixel domain for live highlight on Row 14
    reg [2:0] mode_s1 = 3'd0, mode_s = 3'd0;
    always @(posedge clk_pixel) begin
        mode_s1 <= siggen_mode;
        mode_s  <= mode_s1;
    end

    // ---- 1 kHz Pure Sine Audio Tone (active only during STAGE_COLORBAR) ------
    reg [5:0] tone_idx = 6'd0;
    reg signed [15:0] tone_val = 16'sd0;
    always @(posedge clk_pixel) begin
        if (sample_stb) begin
            tone_idx <= (tone_idx == 6'd47) ? 6'd0 : tone_idx + 6'd1;
            case (tone_idx)
                6'd0:  tone_val <= 16'sd0;
                6'd1:  tone_val <= 16'sd1069;
                6'd2:  tone_val <= 16'sd2120;
                6'd3:  tone_val <= 16'sd3135;
                6'd4:  tone_val <= 16'sd4096;
                6'd5:  tone_val <= 16'sd4987;
                6'd6:  tone_val <= 16'sd5793;
                6'd7:  tone_val <= 16'sd6499;
                6'd8:  tone_val <= 16'sd7094;
                6'd9:  tone_val <= 16'sd7568;
                6'd10: tone_val <= 16'sd7913;
                6'd11: tone_val <= 16'sd8122;
                6'd12: tone_val <= 16'sd8192;
                6'd13: tone_val <= 16'sd8122;
                6'd14: tone_val <= 16'sd7913;
                6'd15: tone_val <= 16'sd7568;
                6'd16: tone_val <= 16'sd7094;
                6'd17: tone_val <= 16'sd6499;
                6'd18: tone_val <= 16'sd5793;
                6'd19: tone_val <= 16'sd4987;
                6'd20: tone_val <= 16'sd4096;
                6'd21: tone_val <= 16'sd3135;
                6'd22: tone_val <= 16'sd2120;
                6'd23: tone_val <= 16'sd1069;
                6'd24: tone_val <= 16'sd0;
                6'd25: tone_val <= -16'sd1069;
                6'd26: tone_val <= -16'sd2120;
                6'd27: tone_val <= -16'sd3135;
                6'd28: tone_val <= -16'sd4096;
                6'd29: tone_val <= -16'sd4987;
                6'd30: tone_val <= -16'sd5793;
                6'd31: tone_val <= -16'sd6499;
                6'd32: tone_val <= -16'sd7094;
                6'd33: tone_val <= -16'sd7568;
                6'd34: tone_val <= -16'sd7913;
                6'd35: tone_val <= -16'sd8122;
                6'd36: tone_val <= -16'sd8192;
                6'd37: tone_val <= -16'sd8122;
                6'd38: tone_val <= -16'sd7913;
                6'd39: tone_val <= -16'sd7568;
                6'd40: tone_val <= -16'sd7094;
                6'd41: tone_val <= -16'sd6499;
                6'd42: tone_val <= -16'sd5793;
                6'd43: tone_val <= -16'sd4987;
                6'd44: tone_val <= -16'sd4096;
                6'd45: tone_val <= -16'sd3135;
                6'd46: tone_val <= -16'sd2120;
                default: tone_val <= -16'sd1069;
            endcase
            if (stage == STAGE_COLORBAR) begin
                audio_l <= tone_val;
                audio_r <= tone_val;
            end else begin
                audio_l <= 16'sd0;
                audio_r <= 16'sd0;
            end
        end
    end

    // ---- Sub-Generator 1: Colorbar -------------------------------------------
    wire [23:0] colorbar_rgb;
    colorbar_gen u_colorbar (
        .clk_pixel(clk_pixel),
        .reset(~rst_n),
        .x(x),
        .y(y),
        .rgb(colorbar_rgb)
    );

    // ---- Sub-Generator 2: Diagnostic Screen ----------------------------------
    wire [23:0] diag_rgb;
    text_screen u_diag_screen (
        .clk_pixel(clk_pixel),
        .x(x),
        .y(y),
        .rgb(diag_rgb),
        .wclk(wclk),
        .we_chr(we_chr),
        .we_attr(we_attr),
        .waddr(waddr),
        .wdata(wdata)
    );

    // ---- ROMs for the splash screen ------------------------------------------
    reg [7:0] font_rom [0:1023];
    reg [7:0] text_rom [0:8191];
    initial begin
        $readmemh("src/font8x8.hex", font_rom);
        $readmemh("src/apple_modes_text.hex", text_rom);
    end

    // Apple II standard active region: 560 x 384 centered in 720 x 480
    localparam [9:0] A2_X0 = 10'd80,  A2_X1 = 10'd640;
    localparam [9:0] A2_Y0 = 10'd48,  A2_Y1 = 10'd432;

    wire in_apple_x = (x >= A2_X0) && (x < A2_X1);
    wire in_apple_y = (y >= A2_Y0) && (y < A2_Y1);
    wire [9:0] x_apple = in_apple_x ? (x - A2_X0) : 10'd0;
    wire [8:0] y_apple = in_apple_y ? (y - A2_Y0) : 9'd0;

    // Pipeline text fetch 2 cycles ahead (xa = x + 2)
    wire [9:0] xa = x + 10'd2;
    wire in_apple_xa = (xa >= A2_X0) && (xa < A2_X1);
    wire [9:0] xa_apple = in_apple_xa ? (xa - A2_X0) : 10'd0;
    wire [4:0] text_row = y_apple[8:4];    // y / 16 (0..23)
    wire [2:0] glyph_row = y_apple[3:1];   // (y % 16) / 2 (0..7)
    wire [6:0] col80 = xa_apple / 10'd7;   // 0..79

    // Splash text lives in 2048-byte pages of text_rom, selected by VARIANT.
    wire [10:0] cell_idx = text_row * 11'd80 + {4'd0, col80};
    wire [12:0] rom_addr = {VARIANT, cell_idx};

    reg [7:0] p1_char;
    reg [2:0] p1_grow;
    reg [6:0] p1_col, p2_col;
    reg [7:0] p2_bits;
    always @(posedge clk_pixel) begin
        p1_char <= text_rom[rom_addr];
        p1_grow <= glyph_row;
        p1_col  <= col80;
        p2_col  <= p1_col;
        p2_bits <= font_rom[{p1_char[6:0], p1_grow}];
    end

    wire [2:0] dot_x80 = x_apple % 10'd7;
    wire text_bit80 = p2_bits[dot_x80];

    // ---- Splash renderer (palette varies by self-test build VARIANT) ---------
    localparam [23:0]
        COL_BORDER = (VARIANT == 2'd2) ? 24'hD03030 :
                     (VARIANT == 2'd1) ? 24'hC08020 : 24'h4A6A9C,
        COL_SURR   = (VARIANT == 2'd2) ? 24'h140606 :
                     (VARIANT == 2'd1) ? 24'h140E06 : 24'h080C14,
        COL_BG     = (VARIANT == 2'd2) ? 24'h220808 :
                     (VARIANT == 2'd1) ? 24'h1E1408 : 24'h0E1428,
        COL_TITLE  = (VARIANT == 2'd2) ? 24'hFF5050 :
                     (VARIANT == 2'd1) ? 24'hFFC020 : 24'hFFE040,
        COL_BOX    = (VARIANT == 2'd2) ? 24'hFF3030 :
                     (VARIANT == 2'd1) ? 24'hFF5050 : 24'h60FF80,
        COL_PROMPT = (VARIANT == 2'd2) ? 24'hFFE040 :
                     (VARIANT == 2'd1) ? 24'hFFE060 : 24'hFF9040,
        COL_TEXT   = (VARIANT == 2'd2) ? 24'hFFF0F0 :
                     (VARIANT == 2'd1) ? 24'hFFF4E0 : 24'hF0F4FF;

    // Live active-mode highlight on Row 14 for signal-generator builds:
    //   10..23: [0] OFF (Hi-Z) | 26..35: [1] Square | 38..47: [2] Walk-1
    //   50..57: [3] HIGH       | 60..66: [4] LOW
    wire in_mode_bar = (VARIANT != 2'd0) && (text_row == 5'd14) && (p2_col >= 7'd10) && (p2_col <= 7'd66);
    wire mode_active = (mode_s == 3'd0 && p2_col >= 7'd10 && p2_col <= 7'd23) ||
                       (mode_s == 3'd1 && p2_col >= 7'd26 && p2_col <= 7'd35) ||
                       (mode_s == 3'd2 && p2_col >= 7'd38 && p2_col <= 7'd47) ||
                       (mode_s == 3'd3 && p2_col >= 7'd50 && p2_col <= 7'd57) ||
                       (mode_s == 3'd4 && p2_col >= 7'd60 && p2_col <= 7'd66);
    wire [23:0] mode_hi_col = (mode_s == 3'd0) ? 24'h40E0FF : 24'h40FF60;

    reg [23:0] splash_rgb;
    always @(*) begin
        if (!in_apple_x || !in_apple_y) begin
            // Border area around the Apple screen
            if (x == A2_X0 - 1 || x == A2_X1 || y == A2_Y0 - 1 || y == A2_Y1)
                splash_rgb = COL_BORDER;
            else
                splash_rgb = COL_SURR;
        end else if (text_bit80) begin
            if (text_row >= 5'd1 && text_row <= 5'd4)
                splash_rgb = COL_TITLE;
            else if (text_row >= 5'd16 && text_row <= 5'd19)
                splash_rgb = COL_BOX;
            else if (text_row == 5'd21)
                splash_rgb = COL_PROMPT;
            else if (in_mode_bar)
                splash_rgb = mode_active ? mode_hi_col : 24'h606060;
            else
                splash_rgb = COL_TEXT;
        end else begin
            splash_rgb = COL_BG;
        end
    end

    // ---- Master Video Output Multiplexer ------------------------------------
    always @(*) begin
        case (stage)
            STAGE_COLORBAR: rgb = colorbar_rgb;
            STAGE_SPLASH:   rgb = splash_rgb;
            default:        rgb = diag_rgb;
        endcase
    end

endmodule

`default_nettype wire
