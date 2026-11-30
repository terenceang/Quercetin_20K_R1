// Rev1 unattended self-test bitstream (Documents/Guides/SELFTEST.md).
// Two builds from this file: `selftest` (a fitted CPU runs src/cpu_test.v) and
// `selftest_sig_gen` (src/selftest_sig_gen.v defines SIG_GEN: src/cpu_siggen.v scope
// signals on the CPU socket and SRAM pads, ONLY with U12 and U11 empty).
//   - HDMI (src/selftest_video.v / src/colorbar_gen.v / src/text_screen.v):
//     3 s of colour bars with a 1 kHz stereo tone, 10 s of splash screen, then
//     the 90x30 diagnostic console fed by the ESP32.  The six simulated Apple
//     //e video modes were removed on 2026-11-07: 12 s of boot time that
//     verified nothing the rows do not.
//   - SPI link (src/selftest_link.v, 28.6 MHz): screen rows and a test
//     pattern from the ESP32, FPGA status, active stage, and test pattern back.
//   - FPGA status for the ESP32: Y_OSC1 within 1 % of 14.31818 MHz (measured
//     against the SOM's 27 MHz), bus PLL lock, pixel PLL lock, HDMI hot plug,
//     RESET button, DDR3 calibrated, DDR3 test passed.
//   - Audio: 1 kHz stereo sine on HDMI during the colour bars, ~442/884 Hz
//     squares on the PCM5102A I2S DAC (src/i2s_test.v).
//   - DDR3 (src/ddr3_tester.v, Gowin DDR3 IP): calibration, 8-bank bursts,
//     byte mask, walking bits.
//   - SRAM U11 (src/sram_check.v): the same functional check as the bench tool
//     (src/sram_test.v), run first, while it holds the 65C02 in reset and owns
//     the bus (BE low).  Result in frame byte 3.
//   - CPU (src/cpu_test.v): a fitted W65C02S runs a test program from the
//     FPGA at 1.023 MHz once the SRAM check has finished; the result goes to
//     the ESP32 in frame byte 4. RDY/IRQB/NMIB (board pull-ups) and SYNC are
//     unconstrained (inputs).
//   - No LEDs: their pins share I/O blocks with DDR3 (PRD 4.1.4, decision 28);
//     held off as pulled-down inputs.
//   - RESET (SW_RESET, debounced): skips the intro.
//   powershell -File Code/RTL/tools/build.ps1 -Top selftest
`default_nettype none

module selftest (
    input  wire clk14m,
    input  wire clk27,
    output wire spi_sck, spi_mosi, spi_cs,
    input  wire spi_miso, copper_irq,
    output wire i2s_bck, i2s_lrck, i2s_din,
    input  wire sw_reset,
    input  wire hpd_n,
    output wire tmds_d0_p, tmds_d0_n,
    output wire tmds_d1_p, tmds_d1_n,
    output wire tmds_d2_p, tmds_d2_n,
    output wire tmds_clk_p, tmds_clk_n,
`ifdef SIG_GEN
    // CPU socket U12 and SRAM U11 pads, driven for scoping: ONLY with both empty
    output wire [15:0] a,
    output wire [7:0]  d,
    output wire        phi2, rwb, be, resb, rdy, irqb, nmib, sync,
    output wire        a16, sram_a12, sram_ce, sram_oe, sram_we,
`else
    // 65C02 CPU socket U12 (src/cpu_test.v) plus the SRAM U11 check
    // (src/sram_check.v): A and D are shared, and the check drives them while
    // it owns the bus (BE low, PHI2 low, RESB low).
    inout  wire [15:0] a,
    inout  wire [7:0]  d,
    input  wire        rwb,
    output wire        phi2,
    output wire        resb,
    output wire        be,
    output wire        a16, sram_a12, sram_ce, sram_oe, sram_we,
`endif
    // Unused LED pins (DDR3 owns their I/O blocks): inputs with pull-down, so
    // the default weak pull-up does not turn the LEDs on (PRD 4.1.4)
    input  wire        led_run, led_drv1, led_drv2, led_turbo,
    // SOM MicroSD socket J2 (Bank 2 LVCMOS33)
    output wire        som_sd_clk, som_sd_cmd, som_sd_dat3,
    input  wire        som_sd_dat0, som_sd_dat1, som_sd_dat2, som_sd_cd_n,
    // SOM DDR3 (pins in src/ddr3.cst)
    inout  wire [15:0] DDR3_DQ,
    inout  wire [1:0]  DDR3_DQS, DDR3_DQS_n,
    output wire [13:0] DDR3_A,
    output wire [2:0]  DDR3_BA,
    output wire        DDR3_nCS, DDR3_nRAS, DDR3_nCAS, DDR3_nWE,
    output wire        DDR3_CK, DDR3_CK_n, DDR3_CKE, DDR3_nRESET, DDR3_ODT,
    output wire [1:0]  DDR3_DM
);
    wire clk_bus, bus_locked, clk_tmds, clk_pixel, pix_locked;
    clk_gen u_clk_gen (
        .clk14m(clk14m), .clk27(clk27),
        .clk_bus(clk_bus), .bus_locked(bus_locked),
        .clk_tmds(clk_tmds), .clk_pixel(clk_pixel), .pix_locked(pix_locked)
    );

    // Y_OSC1 check: clk14m / 16 counted over 2^20 clk27 cycles; 14.31818 MHz
    // gives 34,754. Accept +-1 %.
    reg [3:0]  div14 = 4'd0;
    always @(posedge clk14m) div14 <= div14 + 4'd1;
    reg [2:0]  d14_s = 3'd0;
    reg [19:0] gate = 20'd0;
    reg [16:0] n14 = 17'd0;
    reg        osc_ok = 1'b0;
    always @(posedge clk27) begin
        d14_s <= {d14_s[1:0], div14[3]};
        gate  <= gate + 20'd1;
        if (gate == 20'hFFFFF) begin
            osc_ok <= (n14 >= 17'd34406) && (n14 <= 17'd35102);
            n14    <= 17'd0;
        end else if (d14_s[2:1] == 2'b01) begin
            n14 <= n14 + 17'd1;
        end
    end

    // ---- RESET button: synchronise, debounce 20 ms, press pulse ------------
    reg [1:0]  sw_s = 2'b11;
    reg [19:0] db = 20'd0;
    reg        btn = 1'b0, btn_d = 1'b0;          // btn: held (debounced, active high)
    always @(posedge clk27) begin
        sw_s  <= {sw_s[0], sw_reset};
        btn_d <= btn;
        if (~sw_s[1] == btn) db <= 20'd0;
        else if (db == 20'd540000) begin db <= 20'd0; btn <= ~sw_s[1]; end
        else db <= db + 20'd1;
    end
    wire press = btn & ~btn_d;

    wire ddr_cal, ddr_pass;
    ddr3_tester u_ddr (
        .clk(clk27), .rst_n(1'b1), .calib_done(ddr_cal), .test_pass(ddr_pass),
        .test_fail(), .test_done(), .err_cnt(), .diag(),
        .DDR3_DQ(DDR3_DQ), .DDR3_DQS(DDR3_DQS), .DDR3_DQS_n(DDR3_DQS_n), .DDR3_A(DDR3_A),
        .DDR3_BA(DDR3_BA), .DDR3_nCS(DDR3_nCS), .DDR3_nRAS(DDR3_nRAS), .DDR3_nCAS(DDR3_nCAS),
        .DDR3_nWE(DDR3_nWE), .DDR3_CK(DDR3_CK), .DDR3_CK_n(DDR3_CK_n), .DDR3_CKE(DDR3_CKE),
        .DDR3_nRESET(DDR3_nRESET), .DDR3_ODT(DDR3_ODT), .DDR3_DM(DDR3_DM)
    );

    wire [3:0] video_stage;
`ifdef SIG_GEN
    // ---- CPU socket signal generator (SW_RESET steps mode 0..4: OFF->Sq->Walk->Hi->Lo)
    wire [2:0] siggen_mode;
`ifdef SIG_GEN_CPU_ONLY
    // Safe with SRAM U11 fitted: keep U11 deselected (CE#/OE#/WE# HIGH -> Hi-Z)
    // and drive only the 32 U12 CPU socket signals.
    cpu_siggen u_cpu_siggen (
        .clk27(clk27), .rst_n(pix_locked), .next(press), .mode(siggen_mode),
        .a(a), .d(d), .phi2(phi2), .rwb(rwb), .be(be), .resb(resb), .rdy(rdy),
        .irqb(irqb), .nmib(nmib), .sync(sync),
        .a16(), .sram_a12(), .sram_ce(), .sram_oe(), .sram_we()
    );
    assign a16      = 1'b0;
    assign sram_a12 = 1'b0;
    assign sram_ce  = 1'b1;
    assign sram_oe  = 1'b1;
    assign sram_we  = 1'b1;
`else
    cpu_siggen u_cpu_siggen (
        .clk27(clk27), .rst_n(pix_locked), .next(press), .mode(siggen_mode),
        .a(a), .d(d), .phi2(phi2), .rwb(rwb), .be(be), .resb(resb), .rdy(rdy),
        .irqb(irqb), .nmib(nmib), .sync(sync),
        .a16(a16), .sram_a12(sram_a12), .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we)
    );
`endif
    wire cpu_done = 1'b0, cpu_prog_ok = 1'b0, cpu_addr_ok = 1'b0, cpu_vec = 1'b0;
    wire [55:0] cpu_dbg = 56'd0;
    wire sram_fail = 1'b0, sram_done = 1'b0;
`else
    // ---- 65C02 CPU test ----------------------------------------------------------
    reg  [19:0] cpu_por = 20'd0;           // 2^20 clk_bus = 9 ms after the bus PLL locks
    always @(posedge clk_bus or negedge bus_locked)
        if (!bus_locked)       cpu_por <= 20'd0;
        else if (!cpu_por[19]) cpu_por <= cpu_por + 20'd1;
    wire [7:0] cpu_dout;
    wire       cpu_doe, cpu_phi2, cpu_resb, cpu_done, cpu_prog_ok, cpu_addr_ok, cpu_vec;
    wire [55:0] cpu_dbg;

    // ---- SRAM U11 functional check (src/sram_check.v) ----------------------------
    // Runs first, once, on its own after the bus PLL locks: ~180 ms for the data
    // walk, a full 128 KB write/read sweep and the retention pass.  While it is
    // busy it owns the bus (BE low floats the 65C02, PHI2 and RESB held low), so
    // the CPU test is held off until it finishes.  The result rides in byte 3
    // with the MISO pattern-error count (src/selftest_link.v).
    wire        sram_busy, sram_done, sram_fail;
    sram_check u_sramchk (
        .clk(clk_bus), .rst_n(bus_locked), .run(bus_locked),
        .a_bus(a), .d_bus(d), .be(be),
        .a16(a16), .sram_a12(sram_a12), .sram_ce(sram_ce),
        .sram_oe(sram_oe), .sram_we(sram_we),
        .busy(sram_busy), .stage(), .done(sram_done), .fail(sram_fail),
        .errors(), .tally_p(),
        .bad_addr(), .exp_b(), .act_b()
    );
    assign phi2 = sram_busy ? 1'b0 : cpu_phi2;
    assign resb = sram_busy ? 1'b0 : cpu_resb;

    cpu_test u_cpu (
        .clk(clk_bus), .run(cpu_por[19] && !sram_busy), .a(a), .d_in(d), .d_out(cpu_dout), .d_oe(cpu_doe), .rwb(rwb),
        .phi2(cpu_phi2), .resb(cpu_resb), .done(cpu_done), .prog_ok(cpu_prog_ok), .addr_ok(cpu_addr_ok), .vec(cpu_vec), .pc_max(), .dbg(cpu_dbg)
    );
    wire [2:0] siggen_mode = 3'd0;
    assign d = cpu_doe ? cpu_dout : 8'bz;
`endif

    // Status byte, bit 7 always 1 (catches a stuck-low MOSI):
    //   bit 0: Y_OSC1 ok
    //   bit 1: bus PLL lock
    //   bit 2: pixel PLL lock
    //   bit 3: HDMI sink present (HPD_N is inverted by Q_HPD)
    //   bit 4: RESET button held
    //   bit 5: DDR3 calibrated
    //   bit 6: DDR3 test passed
    wire [7:0] status_a = {1'b1, ddr_pass, ddr_cal, btn, ~hpd_n, pix_locked, bus_locked, osc_ok};
    reg  [7:0] status_s1 = 8'd0, status = 8'd0;
    always @(posedge clk_bus) begin
        status_s1 <= status_a;
        status    <= status_s1;
    end

    // ---- SOM MicroSD (socket J2, Bank 2) -------------------------------------
    wire [7:0] som_sd_st;
    som_sd_test u_som_sd (
        .clk(clk27),
        .rst_n(1'b1),
        .sd_sck(som_sd_clk),
        .sd_mosi(som_sd_cmd),
        .sd_miso(som_sd_dat0),
        .sd_cs_n(som_sd_dat3),
        .sd_cd_n(som_sd_cd_n),
        .status(som_sd_st)
    );
    reg [7:0] som_sd_s1 = 8'd0, som_sd_sync = 8'd0;
    always @(posedge clk_bus) begin
        som_sd_s1   <= som_sd_st;
        som_sd_sync <= som_sd_s1;
    end

    reg  [3:0] stage_s1 = 4'd0, stage_sync = 4'd0;
    always @(posedge clk_bus) begin
        stage_s1   <= video_stage;
        stage_sync <= stage_s1;
    end

    wire        we_chr, we_attr;
    wire [11:0] waddr;
    wire [7:0]  wdata;
    selftest_link u_link (
        .clk(clk_bus), .sck(spi_sck), .mosi(spi_mosi), .cs_n(spi_cs),
        .miso(spi_miso), .irq(copper_irq), .status(status),
        .stage(stage_sync), .cpu({cpu_vec, cpu_done, cpu_prog_ok, cpu_addr_ok}), .cpu_dbg(cpu_dbg),
        .som_sd(som_sd_sync), .sram_fail(sram_fail), .sram_done(sram_done),
        .we_chr(we_chr), .we_attr(we_attr), .waddr(waddr), .wdata(wdata)
    );

    // ---- HDMI Video & Audio Generator ----------------------------------------
    reg [7:0] rst_cnt = 8'd0;
    wire      rst_n = rst_cnt[7];
    always @(posedge clk_pixel or negedge pix_locked)
        if (!pix_locked) rst_cnt <= 8'd0;
        else if (!rst_n) rst_cnt <= rst_cnt + 8'd1;

    // 48 kHz sample strobe for hdmi_tx and the audio tone generator.
    // 27 MHz / 48 kHz = 562.5 pixel clocks, which a 2-increment / 1125-modulus
    // phase accumulator hits exactly.  It used to be 17968/32 = 561.5, i.e.
    // 48.086 kHz -- audible against the 48.000 kHz ACR the same bitstream
    // declares, and disagreeing with i2s_tx in audio_mix.v (1125/256 at 3.072 MHz
    // BCK), which is the correct one.
    localparam [14:0] STB_MOD = 15'd1125;
    localparam [14:0] STB_INC = 15'd2;
    reg [14:0] acc = 15'd0;
    reg        stb = 1'b0;
    always @(posedge clk_pixel) begin
        if (acc + STB_INC >= STB_MOD) begin
            acc <= acc + STB_INC - STB_MOD;     // 1126 - 1125 = 1, alternating parity
            stb <= 1'b1;
        end else begin
            acc <= acc + STB_INC;
            stb <= 1'b0;
        end
    end

    wire [9:0]  x, y;
    wire [23:0] rgb;
    wire [15:0] audio_l, audio_r;

`ifdef SIG_GEN
  `ifdef SIG_GEN_CPU_ONLY
    localparam [1:0] SELFTEST_VARIANT = 2'd1; // selftest_cpu_sig_gen
  `else
    localparam [1:0] SELFTEST_VARIANT = 2'd2; // selftest_sig_gen
  `endif
`else
    localparam [1:0] SELFTEST_VARIANT = 2'd0; // selftest (full)
`endif

    selftest_video #(.VARIANT(SELFTEST_VARIANT)) u_video (
        .clk_pixel(clk_pixel),
        .rst_n(rst_n),
        .skip(btn),
        .x(x), .y(y), .rgb(rgb),
        .wclk(clk_bus),
        .we_chr(we_chr), .we_attr(we_attr), .waddr(waddr), .wdata(wdata),
        .sample_stb(stb),
        .audio_l(audio_l), .audio_r(audio_r),
        .stage_out(video_stage),
        .siggen_mode(siggen_mode)
    );

    // ---- I2S Output to PCM5102A DAC ------------------------------------------
    wire i2s_bck_w, i2s_lrck_w, i2s_din_w;
    i2s_test u_i2s (
        .clk(clk27),
        .bck(i2s_bck_w), .lrck(i2s_lrck_w), .din(i2s_din_w)
    );
    wire is_colorbar = (video_stage == 4'd0);
    assign i2s_bck  = is_colorbar ? i2s_bck_w  : 1'b0;
    assign i2s_lrck = is_colorbar ? i2s_lrck_w : 1'b0;
    assign i2s_din  = is_colorbar ? i2s_din_w  : 1'b0;

    // ---- TMDS Serialization --------------------------------------------------
    wire [29:0] tmds;
    hdmi_tx #(.RGB_QUANT(2'b10)) u_hdmi (
        .clk_pixel(clk_pixel), .rst_n(rst_n), .pixel_x(x), .pixel_y(y),
        .video_rgb(rgb), .audio_valid(stb), .audio_l(audio_l), .audio_r(audio_r), .tmds(tmds)
    );

    wire [39:0] sym = {10'b0000011111, tmds};
    wire [3:0]  ser;
    genvar lane;
    generate
        for (lane = 0; lane < 4; lane = lane + 1) begin : g_tmds_lane
            OSER10 #(.GSREN("false"), .LSREN("true")) u_ser (
                .D0(sym[10*lane+0]), .D1(sym[10*lane+1]), .D2(sym[10*lane+2]),
                .D3(sym[10*lane+3]), .D4(sym[10*lane+4]), .D5(sym[10*lane+5]),
                .D6(sym[10*lane+6]), .D7(sym[10*lane+7]), .D8(sym[10*lane+8]),
                .D9(sym[10*lane+9]),
                .PCLK(clk_pixel), .FCLK(clk_tmds), .RESET(~rst_n), .Q(ser[lane])
            );
        end
    endgenerate
    TLVDS_OBUF u_tmds_d0 (.I(ser[0]), .O(tmds_d0_p), .OB(tmds_d0_n));
    TLVDS_OBUF u_tmds_d1 (.I(ser[1]), .O(tmds_d1_p), .OB(tmds_d1_n));
    TLVDS_OBUF u_tmds_d2 (.I(ser[2]), .O(tmds_d2_p), .OB(tmds_d2_n));
    TLVDS_OBUF u_tmds_clk(.I(ser[3]), .O(tmds_clk_p), .OB(tmds_clk_n));
endmodule

`default_nettype wire
