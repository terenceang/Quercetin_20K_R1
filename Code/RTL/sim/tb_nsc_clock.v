// ============================================================================
// tb_nsc_clock.v - Testbench for Dallas DS1216 No-Slot Clock (NSC)
// ============================================================================

`timescale 1ns/1ps
`default_nettype none

module tb_nsc_clock;

    reg         clk = 1'b0;
    reg         bus_cycle_end = 1'b0;
    reg  [15:0] a = 16'hC800;
    reg         rom_read = 1'b0;
    reg         rtc_sync_stb = 1'b0;
    reg  [63:0] rtc_sync_data = 64'd0;

    wire        nsc_active;
    wire        nsc_data_bit;

    nsc_clock uut (
        .clk(clk),
        .bus_cycle_end(bus_cycle_end),
        .a(a),
        .rom_read(rom_read),
        .rtc_sync_stb(rtc_sync_stb),
        .rtc_sync_data(rtc_sync_data),
        .rtc_sync_ack(8'd0),
        .card_set_stb(1'b0),
        .card_set_data(64'd0),
        .nsc_active(nsc_active),
        .nsc_data_bit(nsc_data_bit)
    );

    // 114.545 MHz clock (~8.73 ns period)
    always #4.365 clk = ~clk;

    // Helper task to simulate a CPU memory cycle reading from ROM
    task rom_read_cycle;
        input [15:0] addr;
        begin
            @(posedge clk);
            a <= addr;
            rom_read <= 1'b1;
            bus_cycle_end <= 1'b0;
            // 7 cycles for bus cycle
            repeat (6) @(posedge clk);
            bus_cycle_end <= 1'b1;
            @(posedge clk);
            bus_cycle_end <= 1'b0;
            rom_read <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    // Helper task to send the 64-bit knock
    task send_knock;
        reg [63:0] pattern;
        integer i;
        begin
            pattern = 64'h5CA33AC55CA33AC5;
            rom_read_cycle(16'hC804);   // the driver's read first: resets the pointer
            for (i = 0; i < 64; i = i + 1) begin
                rom_read_cycle(16'hC800 | pattern[i]);
            end
        end
    endtask

    // Helper task to read the 64-bit time
    task read_time;
        output [63:0] data;
        integer i;
        begin
            data = 64'd0;
            for (i = 0; i < 64; i = i + 1) begin
                if (!nsc_active) begin
                    $display("ERROR: nsc_active dropped early at bit %0d", i);
                    $finish;
                end
                data[i] = nsc_data_bit;
                rom_read_cycle(16'hC804); // A2 = 1, standard read address
            end
        end
    endtask

    integer    i_w;
    reg [63:0] read_result;
    reg [63:0] expected_time;

    initial begin
        $display("--- Starting No-Slot Clock (NSC) Simulation ---");

        // 1. Reset
        repeat (10) @(posedge clk);
        repeat (10) @(posedge clk);

        if (nsc_active !== 1'b0) begin
            $display("ERROR: NSC active at power-up!");
            $finish;
        end
        $display("[PASS] Reset state verified (nsc_active = 0)");

        // 2. No time from the DS3231 yet: the chip still answers, with zeros
        send_knock();
        read_time(read_result);
        if (read_result !== 64'd0) begin
            $display("ERROR: no time yet read %016X", read_result);
            $finish;
        end
        $display("[PASS] No time yet: the knock unlocks and reads zeros");

        @(posedge clk);
        rtc_sync_data <= 64'h2611030312000000;
        rtc_sync_stb  <= 1'b1;
        @(posedge clk);
        rtc_sync_stb  <= 1'b0;
        repeat (10) @(posedge clk);

        // Perform 64-bit secret knock
        $display("Sending 64-bit knock sequence...");
        send_knock();

        if (nsc_active !== 1'b1) begin
            $display("ERROR: NSC failed to unlock after 64-bit knock!");
            $finish;
        end
        $display("[PASS] NSC successfully unlocked into STREAMING mode");

        // 3. Read out the 64 bits Copper sent
        read_time(read_result);
        expected_time = 64'h2611030312000000;
        if (read_result !== expected_time) begin
            $display("ERROR: Readout mismatch! Expected %016X, got %016X", expected_time, read_result);
            $finish;
        end
        $display("[PASS] Reads back what Copper sent (2026-11-03 12:00:00)");

        // Check that NSC automatically relocked after bit 63
        if (nsc_active !== 1'b0) begin
            $display("ERROR: NSC did not automatically relock after 64th bit!");
            $finish;
        end
        $display("[PASS] NSC automatically relocked to IDLE");

        // 4. Test Copper SPI RTC Sync (Opcode 0x25)
        $display("Simulating ESP32 Copper RTC Sync (0x25)...");
        // Set new time: 2026-11-03 18:30:45 (dow=3, hsec=50)
        // {yr=26, mon=11, day=03, dow=03, hr=18, min=30, sec=45, hsec=50}
        @(posedge clk);
        rtc_sync_data <= 64'h2611030318304550;
        rtc_sync_stb  <= 1'b1;
        @(posedge clk);
        rtc_sync_stb  <= 1'b0;
        repeat (10) @(posedge clk);

        // Send knock again
        send_knock();
        if (nsc_active !== 1'b1) begin
            $display("ERROR: NSC failed to unlock after second knock!");
            $finish;
        end

        // Read out new time
        read_time(read_result);
        expected_time = 64'h2611030318304550;
        if (read_result !== expected_time) begin
            $display("ERROR: Readout mismatch after sync! Expected %016X, got %016X", expected_time, read_result);
            $finish;
        end
        $display("[PASS] Post-sync time matches: 2026-11-03 18:30:45.50");


        // 5. Only the hundredths count, with a BCD carry.  Set between clock edges: at an
        //    edge the DUT's own nonblocking prescaler update would land after these and win.
        @(negedge clk);
        uut.prescaler = 21'd1145453;
        uut.rtc_time  = 64'h2611030318304509;
        repeat (8) @(posedge clk);
        send_knock();
        read_time(read_result);
        if (read_result !== 64'h2611030318304510) begin
            $display("ERROR: hundredths carry read %016X", read_result);
            $finish;
        end
        $display("[PASS] .09 -> .10, BCD carry");

        // 6. At .99 it holds: no rollover, the seconds and calendar are the DS3231's alone.
        @(negedge clk);
        uut.prescaler = 21'd1145453;
        uut.rtc_time  = 64'h9912310723595999;
        repeat (8) @(posedge clk);
        send_knock();
        read_time(read_result);
        if (read_result !== 64'h9912310723595999) begin
            $display("ERROR: .99 did not hold: %016X", read_result);
            $finish;
        end
        $display("[PASS] .99 holds; the FPGA rolls nothing over");

        // 5. Test Mismatch Reset
        $display("Testing pattern mismatch abort...");
        // Send 10 correct bits
        rom_read_cycle(16'hC801); // bit 0: 1
        rom_read_cycle(16'hC800); // bit 1: 0
        rom_read_cycle(16'hC801); // bit 2: 1
        // Send a wrong bit (bit 3 should be 0, send 1)
        rom_read_cycle(16'hC801);
        // Complete remaining 60 bits of original pattern
        begin : test_abort
            reg [63:0] pattern;
            integer j;
            pattern = 64'h5CA33AC55CA33AC5;
            for (j = 4; j < 64; j = j + 1) begin
                rom_read_cycle(16'hC800 | pattern[j]);
            end
        end

        if (nsc_active !== 1'b0) begin
            $display("ERROR: NSC unlocked despite bit mismatch!");
            $finish;
        end
        $display("[PASS] Mismatch correctly rejected; NSC stayed locked");

        // A read during the knock aborts it, so the rest of the pattern does nothing
        begin : test_read_abort
            reg [63:0] pattern;
            integer j;
            pattern = 64'h5CA33AC55CA33AC5;
            rom_read_cycle(16'hC804);
            for (j = 0; j < 30; j = j + 1) rom_read_cycle(16'hC800 | pattern[j]);
            rom_read_cycle(16'hC804);
            for (j = 30; j < 64; j = j + 1) rom_read_cycle(16'hC800 | pattern[j]);
        end
        if (nsc_active !== 1'b0) begin
            $display("ERROR: NSC unlocked despite a read mid-knock!");
            $finish;
        end
        $display("[PASS] A read mid-knock aborts it");

        // ...and a read then a clean knock recovers from a mismatch
        send_knock();
        if (nsc_active !== 1'b1) begin
            $display("ERROR: a clean knock did not unlock after an abort!");
            $finish;
        end
        // A-high and A-low cycles both shift: write cycles use up bits too
        for (i_w = 0; i_w < 32; i_w = i_w + 1) rom_read_cycle(16'hC800);
        for (i_w = 0; i_w < 32; i_w = i_w + 1) rom_read_cycle(16'hC804);
        if (nsc_active !== 1'b0) begin
            $display("ERROR: 64 mixed cycles did not relock!");
            $finish;
        end
        $display("[PASS] Recovers after a read; 64 mixed cycles relock");

        $display("=== ALL NO-SLOT CLOCK TESTS PASSED ===");
        $finish;
    end

endmodule

`default_nettype wire
