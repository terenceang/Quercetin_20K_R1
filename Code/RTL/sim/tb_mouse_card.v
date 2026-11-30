// ============================================================================
// tb_mouse_card.v - Testbench for Apple II Mouse Interface Card
// ============================================================================
`timescale 1ns/1ps
`default_nettype none

module tb_mouse_card;

    reg clk = 1'b0;
    always #5 clk = ~clk; // 100 MHz clock

    reg rst = 1'b1;
    reg [7:0] a = 8'h00;
    reg sel_io = 1'b0;
    reg sel_rom = 1'b0;
    reg rd_q = 1'b1;
    reg io_last = 1'b0;
    reg [7:0] din = 8'h00;
    wire [7:0] dout;
    wire dout_oe;
    wire irq;

    reg vbl_strobe = 1'b0;
    reg mouse_event_stb = 1'b0;
    reg [7:0] mouse_dx = 8'h00;
    reg [7:0] mouse_dy = 8'h00;
    reg mouse_btn0 = 1'b0;
    reg mouse_btn1 = 1'b0;

    reg mouse_stage_we = 1'b0;
    reg [10:0] mouse_stage_addr = 11'd0;
    reg [7:0] mouse_stage_data = 8'h00;

    mouse_card #(.SLOT(4'd4)) dut (
        .clk(clk),
        .rst(rst),
        .a(a),
        .sel_io(sel_io),
        .sel_rom(sel_rom),
        .rd_q(rd_q),
        .io_last(io_last),
        .din(din),
        .dout(dout),
        .dout_oe(dout_oe),
        .irq(irq),
        .vbl_strobe(vbl_strobe),
        .mouse_event_stb(mouse_event_stb),
        .mouse_dx(mouse_dx),
        .mouse_dy(mouse_dy),
        .mouse_btn0(mouse_btn0),
        .mouse_btn1(mouse_btn1),
        .mouse_stage_we(mouse_stage_we),
        .mouse_stage_addr(mouse_stage_addr),
        .mouse_stage_data(mouse_stage_data)
    );

    // CPU Bus read helper
    task cpu_read(input [7:0] addr, input is_rom, output [7:0] data);
        begin
            @(posedge clk);
            a <= addr;
            sel_io <= !is_rom;
            sel_rom <= is_rom;
            rd_q <= 1'b1;
            io_last <= 1'b0;
            @(posedge clk);
            io_last <= 1'b1;
            @(posedge clk);
            data = dout;
            io_last <= 1'b0;
            sel_io <= 1'b0;
            sel_rom <= 1'b0;
            @(posedge clk);
        end
    endtask

    // CPU Bus write helper
    task cpu_write(input [7:0] addr, input [7:0] data);
        begin
            @(posedge clk);
            a <= addr;
            din <= data;
            sel_io <= 1'b1;
            sel_rom <= 1'b0;
            rd_q <= 1'b0;
            io_last <= 1'b0;
            @(posedge clk);
            io_last <= 1'b1;
            @(posedge clk);
            io_last <= 1'b0;
            sel_io <= 1'b0;
            rd_q <= 1'b1;
            @(posedge clk);
        end
    endtask

    // Handshake: write 1 byte from 6502 to MCU via PIA
    task mcu_write_byte(input [7:0] b);
        reg [7:0] rb;
        begin
            // 1. Put byte on Port A (DDRA must be output, CRA[2]=1)
            cpu_write(8'h00, b);

            // 2. Assert WRREQUEST: write Port B with bit 5 = 1 (preserve bank)
            cpu_read(8'h02, 1'b0, rb);
            cpu_write(8'h02, (rb & 8'h0E) | 8'h20);

            // 3. Poll Port B until WRACK (bit 7) is 1
            begin : mcu_write_byte_wait1
                repeat (20) begin
                    cpu_read(8'h02, 1'b0, rb);
                    if (rb[7]) disable mcu_write_byte_wait1;
                end
                $display("ERROR: Timeout waiting for WRACK");
                $finish;
            end

            // 4. Deassert WRREQUEST: write Port B with bit 5 = 0
            cpu_read(8'h02, 1'b0, rb);
            cpu_write(8'h02, (rb & 8'h0E));

            // 5. Poll Port B until WRACK (bit 7) is 0
            begin : mcu_write_byte_wait2
                repeat (20) begin
                    cpu_read(8'h02, 1'b0, rb);
                    if (!rb[7]) disable mcu_write_byte_wait2;
                end
                $display("ERROR: Timeout waiting for WRACK deassertion");
                $finish;
            end
        end
    endtask

    // Handshake: read 1 byte from MCU to 6502 via PIA
    task mcu_read_byte(output [7:0] b);
        reg [7:0] rb;
        begin
            // 1. Poll Port B until RDREADY (bit 6) is 1
            begin : mcu_read_byte_wait1
                repeat (50) begin
                    cpu_read(8'h02, 1'b0, rb);
                    if (rb[6]) disable mcu_read_byte_wait1;
                end
                $display("ERROR: Timeout waiting for RDREADY");
                $finish;
            end

            // 2. Read byte from Port A (DDRA must be input or masked)
            cpu_read(8'h00, 1'b0, b);

            // 3. Assert RDACK: write Port B with bit 4 = 1
            cpu_read(8'h02, 1'b0, rb);
            cpu_write(8'h02, (rb & 8'h0E) | 8'h10);

            // 4. Poll Port B until RDREADY (bit 6) is 0
            begin : mcu_read_byte_wait2
                repeat (20) begin
                    cpu_read(8'h02, 1'b0, rb);
                    if (!rb[6]) disable mcu_read_byte_wait2;
                end
                $display("ERROR: Timeout waiting for RDREADY deassertion");
                $finish;
            end

            // 5. Deassert RDACK: write Port B with bit 4 = 0
            cpu_read(8'h02, 1'b0, rb);
            cpu_write(8'h02, (rb & 8'h0E));
        end
    endtask

    reg [7:0] val;
    reg [7:0] rx_b0, rx_b1, rx_b2, rx_b3, rx_b4;

    initial begin
        $display("=== tb_mouse_card: Starting Apple II Mouse Card Testbench ===");
        #20;
        rst = 1'b0;
        #20;

        // Test 1: Pascal 1.1 ROM ID Bytes
        $display("Test 1: Reading Pascal 1.1 ID bytes...");
        cpu_read(8'h05, 1'b1, val);
        if (val !== 8'h38) begin $display("FAIL: $C405 expected 0x38, got 0x%02x", val); $finish; end
        cpu_read(8'h07, 1'b1, val);
        if (val !== 8'h18) begin $display("FAIL: $C407 expected 0x18, got 0x%02x", val); $finish; end
        cpu_read(8'h0B, 1'b1, val);
        if (val !== 8'h01) begin $display("FAIL: $C40B expected 0x01, got 0x%02x", val); $finish; end
        cpu_read(8'h0C, 1'b1, val);
        if (val !== 8'h20) begin $display("FAIL: $C40C expected 0x20, got 0x%02x", val); $finish; end
        $display("PASS: ID bytes 0x38, 0x18, 0x01, 0x20 verified.");

        // Test 2: PIA Initialization (as 342-0270 ROM does at boot)
        $display("Test 2: Initializing 6520 PIA registers...");
        // CRA: select DDRA (bit 2 = 0)
        cpu_write(8'h01, 8'h00);
        // DDRA: set all outputs (0xFF)
        cpu_write(8'h00, 8'hFF);
        // CRA: select Port A (bit 2 = 1)
        cpu_write(8'h01, 8'h04);

        // CRB: select DDRB (bit 2 = 0)
        cpu_write(8'h03, 8'h00);
        // DDRB: bits 1-5 output (0x3E), bits 0, 6, 7 input
        cpu_write(8'h02, 8'h3E);
        // CRB: select Port B (bit 2 = 1)
        cpu_write(8'h03, 8'h04);
        $display("PASS: PIA configured.");

        // Test 3: INITMOUSE (Command 0x50) + 1-byte sync reply
        $display("Test 3: Sending INITMOUSE command (0x50)...");
        mcu_write_byte(8'h50);
        cpu_write(8'h01, 8'h00);
        cpu_write(8'h00, 8'h00);
        cpu_write(8'h01, 8'h04);
        mcu_read_byte(val);
        #100;
        $display("PASS: INITMOUSE accepted and 1-byte reply read (0x%02x).", val);

        // Test 4: Host Mouse Movement & READMOUSE (Command 0x10)
        $display("Test 4: Simulating mouse move (dx=42, dy=15, btn0=1)...");
        @(posedge clk);
        mouse_dx <= 8'd42;
        mouse_dy <= 8'd15;
        mouse_btn0 <= 1'b1;
        mouse_btn1 <= 1'b0;
        mouse_event_stb <= 1'b1;
        @(posedge clk);
        mouse_event_stb <= 1'b0;
        #50;

        $display("Sending READMOUSE command (0x10)...");
        // For reading, switch DDRA to input (0x00)
        cpu_write(8'h01, 8'h00); // CRA[2]=0 -> DDRA
        cpu_write(8'h00, 8'h00); // DDRA = all inputs
        cpu_write(8'h01, 8'h04); // CRA[2]=1 -> Port A

        mcu_write_byte(8'h10);

        mcu_read_byte(rx_b0); // XL
        mcu_read_byte(rx_b1); // XH
        mcu_read_byte(rx_b2); // YL
        mcu_read_byte(rx_b3); // YH
        mcu_read_byte(rx_b4); // Status

        $display("READMOUSE Reply: X=%0d (0x%02x%02x), Y=%0d (0x%02x%02x), Status=0x%02x",
                 {rx_b1, rx_b0}, rx_b1, rx_b0, {rx_b3, rx_b2}, rx_b3, rx_b2, rx_b4);

        if ({rx_b1, rx_b0} !== 16'd42) begin
            $display("FAIL: Expected X=42, got %0d", {rx_b1, rx_b0});
            $finish;
        end
        if ({rx_b3, rx_b2} !== 16'd15) begin
            $display("FAIL: Expected Y=15, got %0d", {rx_b3, rx_b2});
            $finish;
        end
        if (!rx_b4[7]) begin
            $display("FAIL: Expected Button 0 down (bit 7=1), got status=0x%02x", rx_b4);
            $finish;
        end
        $display("PASS: Coordinates and Button 0 verified.");

        // Test 5: SETMOUSE (0x00) with Interrupt Mode (0x03 = On + Move IRQ)
        $display("Test 5: Enabling mouse movement interrupts (mode 0x03)...");
        mcu_write_byte(8'h03); // SETMOUSE mode 3
        #50;
        if (irq !== 1'b0) begin $display("FAIL: IRQ should be clear"); $finish; end

        $display("Moving mouse to trigger interrupt...");
        @(posedge clk);
        mouse_dx <= 8'd10;
        mouse_dy <= 8'd0;
        mouse_event_stb <= 1'b1;
        @(posedge clk);
        mouse_event_stb <= 1'b0;
        #50;

        if (irq !== 1'b1) begin
            $display("FAIL: Expected IRQ asserted on movement!");
            $finish;
        end
        $display("PASS: IRQ asserted on mouse movement.");

        // Test 6: SERVEMOUSE (0x20)
        $display("Test 6: Servicing interrupt with SERVEMOUSE (0x20)...");
        mcu_write_byte(8'h20);
        mcu_read_byte(val);
        $display("SERVEMOUSE Reply: 0x%02x", val);
        if (!val[1]) begin
            $display("FAIL: Expected bit 1 (movement IRQ reason) set in SERVEMOUSE reply");
            $finish;
        end
        #50;
        if (irq !== 1'b0) begin
            $display("FAIL: IRQ should be deasserted after SERVEMOUSE!");
            $finish;
        end
        $display("PASS: IRQ deasserted by SERVEMOUSE.");

        // Test 7: CLEARMOUSE (0x30)
        $display("Test 7: CLEARMOUSE (0x30)...");
        mcu_write_byte(8'h30);
        #50;
        mcu_write_byte(8'h10); // READMOUSE
        mcu_read_byte(rx_b0);
        mcu_read_byte(rx_b1);
        mcu_read_byte(rx_b2);
        mcu_read_byte(rx_b3);
        mcu_read_byte(rx_b4);
        if ({rx_b1, rx_b0} !== 16'd0 || {rx_b3, rx_b2} !== 16'd0) begin
            $display("FAIL: Position not cleared by CLEARMOUSE!");
            $finish;
        end
        $display("PASS: CLEARMOUSE reset coordinates to (0,0).");

        // Test 8: CLAMPMOUSE (0x60 X, 0x61 Y) with 0..319 and 0..199 (342-0270-C byte order: minL, maxL, minH, maxH)
        $display("Test 8: CLAMPMOUSE X=[0..319], Y=[0..199]...");
        // Set DDRA output for parameter writes
        cpu_write(8'h01, 8'h00);
        cpu_write(8'h00, 8'hFF);
        cpu_write(8'h01, 8'h04);

        mcu_write_byte(8'h60); // CLAMPMOUSE X
        mcu_write_byte(8'h00); // min_L = 0
        mcu_write_byte(8'h3F); // max_L = 0x3F (319 = 0x013F)
        mcu_write_byte(8'h00); // min_H = 0
        mcu_write_byte(8'h01); // max_H = 0x01

        mcu_write_byte(8'h61); // CLAMPMOUSE Y
        mcu_write_byte(8'h00); // min_L = 0
        mcu_write_byte(8'hC7); // max_L = 0xC7 (199 = 0x00C7)
        mcu_write_byte(8'h00); // min_H = 0
        mcu_write_byte(8'h00); // max_H = 0x00

        // Move past max (dx=+100 x 4, dy=+100 x 3) and verify clamped to (319, 199)
        repeat (4) begin
            @(posedge clk);
            mouse_dx <= 8'd100; mouse_dy <= 8'd100;
            mouse_event_stb <= 1'b1;
            @(posedge clk);
            mouse_event_stb <= 1'b0;
            #30;
        end

        cpu_write(8'h01, 8'h00);
        cpu_write(8'h00, 8'h00);
        cpu_write(8'h01, 8'h04);
        mcu_write_byte(8'h10); // READMOUSE
        mcu_read_byte(rx_b0); mcu_read_byte(rx_b1);
        mcu_read_byte(rx_b2); mcu_read_byte(rx_b3);
        mcu_read_byte(rx_b4);
        if ({rx_b1, rx_b0} !== 16'd319 || {rx_b3, rx_b2} !== 16'd199) begin
            $display("FAIL: CLAMPMOUSE expected (319,199), got (%0d,%0d)", {rx_b1, rx_b0}, {rx_b3, rx_b2});
            $finish;
        end
        $display("PASS: CLAMPMOUSE clamped to (319, 199).");

        // Test 9: POSMOUSE (0x40) with (160, 100) (342-0270-C byte order: XL, XH, YL, YH)
        $display("Test 9: POSMOUSE (160, 100)...");
        cpu_write(8'h01, 8'h00);
        cpu_write(8'h00, 8'hFF);
        cpu_write(8'h01, 8'h04);

        mcu_write_byte(8'h40); // POSMOUSE
        mcu_write_byte(8'd160); // XL
        mcu_write_byte(8'd0);   // XH
        mcu_write_byte(8'd100); // YL
        mcu_write_byte(8'd0);   // YH

        cpu_write(8'h01, 8'h00);
        cpu_write(8'h00, 8'h00);
        cpu_write(8'h01, 8'h04);
        mcu_write_byte(8'h10); // READMOUSE
        mcu_read_byte(rx_b0); mcu_read_byte(rx_b1);
        mcu_read_byte(rx_b2); mcu_read_byte(rx_b3);
        mcu_read_byte(rx_b4);
        if ({rx_b1, rx_b0} !== 16'd160 || {rx_b3, rx_b2} !== 16'd100) begin
            $display("FAIL: POSMOUSE expected (160,100), got (%0d,%0d)", {rx_b1, rx_b0}, {rx_b3, rx_b2});
            $finish;
        end
        $display("PASS: POSMOUSE set coordinates to (160, 100).");

        // Test 10: VBL IRQ (mode 0x09) and SETMOUSE(0) clearing irq_vbl
        $display("Test 10: VBL IRQ (mode 0x09) and SETMOUSE(0)...");
        cpu_write(8'h01, 8'h00);
        cpu_write(8'h00, 8'hFF);
        cpu_write(8'h01, 8'h04);
        mcu_write_byte(8'h09); // SETMOUSE: On + VBL IRQ
        #20;
        @(posedge clk); vbl_strobe <= 1'b1;
        @(posedge clk); vbl_strobe <= 1'b0;
        #20;
        if (irq !== 1'b1) begin
            $display("FAIL: Expected VBL IRQ asserted");
            $finish;
        end
        mcu_write_byte(8'h00); // SETMOUSE: Off
        #20;
        if (irq !== 1'b0) begin
            $display("FAIL: Expected IRQ cleared by SETMOUSE(0)");
            $finish;
        end
        $display("PASS: VBL IRQ asserted and cleared by SETMOUSE(0).");

        $display("\n============================================================");
        $display("ALL APPLE II MOUSE CARD TESTS PASSED SUCCESSFULLY!");
        $display("============================================================\n");
        $finish;
    end

endmodule
`default_nettype wire
