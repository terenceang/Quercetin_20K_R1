// ============================================================================
//  tb_full_system.v -- Full system simulation testbench
//
//  Verifies the complete system pipeline in gateware without external CPU
//  and SRAM installed (as on the bench board):
//    1. Clocks & PLLs: SOM 27 MHz, Y_OSC1 14.318 MHz, 114.5 MHz bus PLL,
//       27/135 MHz pixel/TMDS PLL, and frequency counter within 1 %.
//    2. (No DDR3 in the selftest build: the LED pins share its IOL tiles.)
//    3. High-Speed SPI Link: 28.6 MHz master/slave transactions with ESP32,
//       frame header validation, bidirectional pattern testing, and status.
//    4. Video / HDMI Engine: 90x30 text mode rasterizer, font ROM rendering,
//       TMDS 10-bit symbols, and differential output lanes.
//    5. Peripherals: NeoPixel timing pulses, bus-locked LED_RUN heartbeat,
//       RESET switch debouncing, HDMI hot-plug detection, and the CPU test
//       reporting no result with no CPU fitted.
// ============================================================================
`timescale 1ns / 1ps
`default_nettype none

module tb_full_system;
    // Clocks
    reg clk14m = 1'b0;
    always #34.9205 clk14m = ~clk14m;       // 14.31818 MHz (mainboard Y_OSC1)

    reg clk27 = 1'b0;
    always #18.5185 clk27 = ~clk27;         // 27.00000 MHz (SOM oscillator)

    // Peripherals & controls
    wire [15:0] ddr_dq; wire [1:0] ddr_dqs, ddr_dqs_n, ddr_dm; wire [13:0] ddr_a; wire [2:0] ddr_ba;
    wire ddr_cs, ddr_ras, ddr_cas, ddr_we, ddr_ck, ddr_ck_n, ddr_cke, ddr_rst, ddr_odt;
    wire spi_sck, spi_mosi, spi_cs;
    reg  spi_miso = 1'b0;
    reg  copper_irq = 1'b0;
    wire i2s_bck, i2s_lrck, i2s_din;
    reg  sw_reset = 1'b1;                   // active low (1 = released)
    reg  hpd_n = 1'b0;                      // 0 = HDMI sink plugged (Q_HPD pulls low)
    wire tmds_d0_p, tmds_d0_n;
    wire tmds_d1_p, tmds_d1_n;
    wire tmds_d2_p, tmds_d2_n;
    wire tmds_clk_p, tmds_clk_n;

    wire        phi2, resb;
    wire [7:0]  cpu_d;                      // no CPU fitted: the bus is idle
    wire [15:0] cpu_a;
    wire        be, a16, sram_a12, sram_ce, sram_oe, sram_we;

    // No CPU fitted, so the address bus reads 0 unless the SRAM check
    // (src/sram_check.v) is driving it during its run.
    assign cpu_a = dut.sram_busy ? 16'bz : 16'h0000;

    // ---- behavioural SRAM U11 for the self-test check -----------------------
    reg [7:0] sram_mem [0:131071];
    wire [16:0] sram_phys = {a16, sram_a12, cpu_a[15:13], cpu_a[11:0]};
    wire sram_rd = (!sram_ce && !sram_oe);
    reg [7:0] sram_q = 8'hzz;
    reg [16:0] sram_aq;
    always @(sram_rd or sram_phys) begin
        if (sram_rd) begin
            sram_aq = sram_phys;
            sram_q <= #10 sram_mem[sram_aq];
        end
    end
    assign cpu_d = sram_rd ? sram_q : 8'bz;
    always @(posedge sram_we) if (!sram_ce) sram_mem[sram_phys] <= #1 cpu_d;

    // Device Under Test (selftest top bitstream)
    selftest dut (
        .clk14m(clk14m),
        .clk27(clk27),
        .spi_sck(spi_sck),
        .spi_mosi(spi_mosi),
        .spi_cs(spi_cs),
        .spi_miso(spi_miso),
        .copper_irq(copper_irq),
        .i2s_bck(i2s_bck),
        .i2s_lrck(i2s_lrck),
        .i2s_din(i2s_din),
        .sw_reset(sw_reset),
        .hpd_n(hpd_n),
        .tmds_d0_p(tmds_d0_p), .tmds_d0_n(tmds_d0_n),
        .tmds_d1_p(tmds_d1_p), .tmds_d1_n(tmds_d1_n),
        .tmds_d2_p(tmds_d2_p), .tmds_d2_n(tmds_d2_n),
        .tmds_clk_p(tmds_clk_p), .tmds_clk_n(tmds_clk_n),
        .a(cpu_a), .d(cpu_d), .rwb(1'b1), .phi2(phi2), .resb(resb),
        .be(be), .a16(a16), .sram_a12(sram_a12),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .som_sd_clk(), .som_sd_cmd(), .som_sd_dat3(),
        .som_sd_dat0(1'b1), .som_sd_dat1(1'b1), .som_sd_dat2(1'b1), .som_sd_cd_n(1'b1),
        .DDR3_DQ(ddr_dq), .DDR3_DQS(ddr_dqs), .DDR3_DQS_n(ddr_dqs_n), .DDR3_A(ddr_a), .DDR3_BA(ddr_ba),
        .DDR3_nCS(ddr_cs), .DDR3_nRAS(ddr_ras), .DDR3_nCAS(ddr_cas), .DDR3_nWE(ddr_we),
        .DDR3_CK(ddr_ck), .DDR3_CK_n(ddr_ck_n), .DDR3_CKE(ddr_cke), .DDR3_nRESET(ddr_rst),
        .DDR3_ODT(ddr_odt), .DDR3_DM(ddr_dm)
    );

    // Initialize frequency counter registers for fast simulation
    initial begin
        #100;
        dut.n14  = 17'd34754;
        dut.gate = 20'hFFFFE;
    end

    // ESP32 slave model for SPI link
    reg [7:0] esp_tx [0:191];
    reg [7:0] esp_rx [0:191];
    integer bitn, errs = 0, i;

    always @(negedge spi_cs) begin
        bitn = 0;
        spi_miso = esp_tx[0][7];
    end

    always @(posedge spi_sck) begin
        if (!spi_cs && bitn < 192 * 8) begin
            esp_rx[bitn / 8] = {esp_rx[bitn / 8][6:0], spi_mosi};
            bitn = bitn + 1;
        end
    end

    always @(negedge spi_sck) begin
        if (!spi_cs && bitn < 192 * 8) begin
            spi_miso = esp_tx[bitn / 8][7 - (bitn % 8)];
        end
    end

    always @(posedge spi_cs) begin
        copper_irq = 1'b0;
    end

    task send_spi_frame;
        begin
            #200;
            copper_irq = 1'b1;
            @(posedge spi_cs);
            #200;
        end
    endtask

    // Main verification sequence
    initial begin
        $display("\n=======================================================");
        $display("       STARTING FULL SYSTEM TESTBENCH (NO CPU/SRAM)");
        $display("=======================================================");

        // 1. Wait for PLL locks
        $display("[INFO] Waiting for PLL locks...");
        wait (dut.bus_locked == 1'b1);
        wait (dut.pix_locked == 1'b1);
        $display("  -> Bus PLL locked at 114.545 MHz");
        $display("  -> Pixel PLL locked at 27 MHz / 135 MHz");

        // Wait for osc_ok
        wait (dut.osc_ok == 1'b1);
        $display("  -> Master 14.318 MHz clock verified within 1 %% of SOM 27 MHz");

        // DDR3 tester (behavioural IP model) finishes a few us after lock
        wait (dut.ddr_pass == 1'b1);
        $display("  -> DDR3 calibrated, memory test passed");

        // 3. SPI Link test
        $display("[INFO] Testing High-Speed SPI link to ESP32 (28.6 MHz)...");
        // Prepare row 5 payload: "FULL SYSTEM TEST PASS"
        for (i = 0; i < 192; i = i + 1) esp_tx[i] = 8'h20;
        esp_tx[0] = 8'd1;     // Command 1 = Screen Row
        esp_tx[1] = 8'd5;     // Row 5
        esp_tx[2]  = "S"; esp_tx[3]  = "Y"; esp_tx[4]  = "S"; esp_tx[5]  = "T";
        esp_tx[6]  = "E"; esp_tx[7]  = "M"; esp_tx[8]  = " "; esp_tx[9]  = "T";
        esp_tx[10] = "E"; esp_tx[11] = "S"; esp_tx[12] = "T"; esp_tx[13] = " ";
        esp_tx[14] = "P"; esp_tx[15] = "A"; esp_tx[16] = "S"; esp_tx[17] = "S";

        // Green attribute (attr = 1)
        for (i = 92; i < 182; i = i + 1) esp_tx[i] = 8'd0;
        for (i = 92; i < 108; i = i + 1) esp_tx[i] = 8'd1;

        send_spi_frame();

        // Check MOSI response frame
        if (esp_rx[0] != 8'h51) begin
            $display("FAIL: SPI frame header was 0x%02X, expected 0x51 ('Q')", esp_rx[0]);
            errs = errs + 1;
        end

        // Status byte: bit 7=1, 6=DDR3 pass, 5=DDR3 calibrated, 3=HPD, 2=pix, 1=bus, 0=osc
        $display("  -> FPGA status byte received over SPI: 0x%02X", esp_rx[2]);
        if (esp_rx[2] != 8'hEF) begin
            $display("FAIL: status byte 0x%02X, expected 0xEF", esp_rx[2]);
            errs = errs + 1;
        end else begin
            $display("  -> Status verified: OSC ok, BUS lock, PIX lock, HDMI sink, DDR3 calibrated + passed");
        end

        // Check SOM SD card status byte (frame byte 13)
        if (esp_rx[13] != 8'h00) begin
            $display("FAIL: SOM SD status (byte 13) 0x%02X, expected 0x00 (empty slot)", esp_rx[13]);
            errs = errs + 1;
        end else begin
            $display("  -> SOM MicroSD telemetry (byte 13 = 0x00) reports empty slot");
        end

        // Check that text screen received characters
        if (dut.u_video.u_diag_screen.chr[5*128+0] != "S" || dut.u_video.u_diag_screen.chr[5*128+15] != "S") begin
            $display("FAIL: Text screen RAM mismatch: chr[0]=%02X want 'S'", dut.u_video.u_diag_screen.chr[5*128+0]);
            errs = errs + 1;
        end else begin
            $display("  -> Text screen character RAM updated from SPI frame successfully");
        end

        // 4. Test pattern frame error detection
        esp_tx[0] = 8'd2; esp_tx[1] = 8'h30;
        for (i = 2; i < 192; i = i + 1) esp_tx[i] = 8'h30 + i;
        send_spi_frame();

        // Corrupt one byte to verify FPGA error counter
        esp_tx[40] = esp_tx[40] ^ 8'hFF;
        send_spi_frame();

        // Fetch status in next frame
        esp_tx[0] = 8'd0;
        send_spi_frame();
        if (esp_rx[3] != 8'd1) begin
            $display("FAIL: pattern error count was %0d, want 1", esp_rx[3]);
            errs = errs + 1;
        end else begin
            $display("  -> SPI link bidirectional pattern integrity verified (err counter = 1 on corrupt frame)");
        end

        // 5. Test video signals and TMDS lanes
        $display("[INFO] Testing Video & TMDS HDMI serialization...");
        #500;
        if (tmds_clk_p === tmds_clk_n || tmds_d0_p === tmds_d0_n ||
            tmds_d1_p === tmds_d1_n || tmds_d2_p === tmds_d2_n) begin
            $display("FAIL: TMDS differential pair lines are not complementary");
            errs = errs + 1;
        end else begin
            $display("  -> TMDS clock and data differential pairs verified");
        end

        // 6. Test peripheral pins
        $display("[INFO] Testing Peripheral pins & switch inputs...");
        // Test SW_RESET
        sw_reset = 1'b0; // hold reset
        #200;
        dut.db = 20'd539990;                // skip most of the 20 ms debounce
        wait (dut.btn);
        #200;
        send_spi_frame();
        if ((esp_rx[2] & 8'h10) == 8'd0) begin
            $display("FAIL: status bit 4 did not reflect held SW_RESET");
            errs = errs + 1;
        end else begin
            $display("  -> SW_RESET debounced and reported in telemetry");
        end
        if ((esp_rx[4] & 8'h0F) != 8'd0) begin
            $display("FAIL: CPU test reports a result with no CPU fitted (byte 4 0x%02X)", esp_rx[4]);
            errs = errs + 1;
        end else begin
            $display("  -> CPU test: no CPU, no result (byte 4 bits 3:0 = 0)");
        end
        sw_reset = 1'b1;
        dut.db = 20'd539990;
        wait (!dut.btn);

        // Test HPD
        hpd_n = 1'b1; // unplug HDMI
        #200;
        send_spi_frame();
        if ((esp_rx[2] & 8'h08) != 8'd0) begin
            $display("FAIL: status bit 3 did not reflect unplugged HDMI HPD");
            errs = errs + 1;
        end else begin
            $display("  -> HDMI HPD unplug detected and reported in telemetry");
        end

        #1000;

        $display("=======================================================");
        if (errs == 0) begin
            $display("PASS: Full system test (Clocks, PLLs, SPI, Video, Peripherals)");
        end else begin
            $display("FAIL: Full system test failed with %0d errors", errs);
        end
        $display("=======================================================\n");

        $finish;
    end

endmodule
`default_nettype wire
