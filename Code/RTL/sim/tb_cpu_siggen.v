// cpu_siggen: mode 0 frequency of every pin (the table Code/Firmware/src/selftest.c
// prints), then modes 1-3 (walking 1, all high, all low).
`timescale 1ns / 1ps
module tb_cpu_siggen;
    reg clk = 0, rst_n = 0, next = 0;
    always #18.5185 clk = ~clk;                     // 27 MHz
    wire [1:0] mode;
    wire [15:0] a; wire [7:0] d;
    wire phi2, rwb, be, resb, rdy, irqb, nmib, sync, a16, sram_a12, sram_ce, sram_oe, sram_we;
    cpu_siggen dut (.clk27(clk), .rst_n(rst_n), .next(next), .mode(mode), .a(a), .d(d),
        .phi2(phi2), .rwb(rwb), .be(be), .resb(resb), .rdy(rdy), .irqb(irqb), .nmib(nmib), .sync(sync),
        .a16(a16), .sram_a12(sram_a12), .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we));
    wire [36:0] pins = {sram_we, sram_oe, sram_ce, sram_a12, a16, sync, nmib, irqb, rdy, resb, be, rwb, phi2, d, a};

    // Expected mode 0 frequency per bit of `pins`, Hz.
    real f [0:36];
    integer i, errs = 0, rises [0:36];
    reg [36:0] prev;
    initial begin
        for (i = 0; i < 8; i = i + 1)  f[i] = 375000.0 / (1 << i);         // A0..A7
        for (i = 8; i < 16; i = i + 1) f[i] = 337500.0 / (1 << (i - 8));   // A8..A15
        for (i = 16; i < 24; i = i + 1) f[i] = 300000.0 / (1 << (i - 16)); // D0..D7
        f[24] = 1.0e6;                                                     // PHI2
        for (i = 25; i < 32; i = i + 1) f[i] = 1.0e6 / (1 << (i - 24));    // RWB..SYNC
        for (i = 32; i < 37; i = i + 1) f[i] = 337500.0 / (1 << (i - 24)); // A16, MA12, CE, OE, WE
    end

    localparam real WIN_MS = 50.0;
    initial begin
        for (i = 0; i < 37; i = i + 1) rises[i] = 0;
        #100 rst_n = 1;
        #1000;                                       // let every divider start
        prev = pins;
        repeat (27000 * 50) begin
            @(posedge clk); #1;
            for (i = 0; i < 37; i = i + 1) if (pins[i] && !prev[i]) rises[i] = rises[i] + 1;
            prev = pins;
        end
        for (i = 0; i < 37; i = i + 1)
            if (rises[i] < f[i] * WIN_MS / 1000.0 - 1.0 || rises[i] > f[i] * WIN_MS / 1000.0 + 1.0) begin
                $display("FAIL: pin %0d: %0d rises in %0.0f ms, want %0.1f", i, rises[i], WIN_MS, f[i] * WIN_MS / 1000.0);
                errs = errs + 1;
            end

        @(posedge clk) next <= 1; @(posedge clk) next <= 0; @(posedge clk) #1;
        if (mode != 1 || pins[36:32] != 0 || (pins[31:0] & (pins[31:0] - 1)) != 0 || pins[31:0] == 0) begin
            $display("FAIL: mode 1 pins %b", pins); errs = errs + 1;
        end
        @(posedge clk) next <= 1; @(posedge clk) next <= 0; @(posedge clk) #1;
        if (mode != 2 || pins != {37{1'b1}}) begin $display("FAIL: mode 2 pins %b", pins); errs = errs + 1; end
        @(posedge clk) next <= 1; @(posedge clk) next <= 0; @(posedge clk) #1;
        if (mode != 3 || pins != 37'd0) begin $display("FAIL: mode 3 pins %b", pins); errs = errs + 1; end

        $display("%s (%0d errors)", errs ? "FAIL" : "PASS", errs);
        $finish;
    end
endmodule
