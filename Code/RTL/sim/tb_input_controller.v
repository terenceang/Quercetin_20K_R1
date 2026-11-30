// tb_input_controller: the packet parser keeps its place whatever the bytes are.
// 0x02 used to be dropped everywhere as a debugger toggle, so Solid Apple or a Ctrl-B
// inside a packet shifted every later byte by one.
`timescale 1ns/1ps
`default_nettype none

module tb_input_controller;
    reg        clk = 1'b0, reset = 1'b1, ce_1m = 1'b0, byte_valid = 1'b0, io_read = 1'b0, io_write = 1'b0;
    reg  [7:0] byte_in = 8'h00, io_addr = 8'h00;
    wire       in_bit, key_strobe, akd, kbd_reset;
    wire       mouse_event_stb, mouse_btn0, mouse_btn1;
    wire [7:0] kbd, mouse_dx, mouse_dy;
    integer    fails = 0;

    always #4.365 clk = ~clk;

    input_controller dut (
        .clk(clk), .reset(reset), .ce_1m(ce_1m),
        .byte_valid(byte_valid), .byte_in(byte_in),
        .io_addr(io_addr), .io_read(io_read), .io_write(io_write), .in_bit(in_bit),
        .kbd_data_out(kbd), .key_strobe(key_strobe), .akd_out(akd), .kbd_reset(kbd_reset),
        .mouse_event_stb(mouse_event_stb), .mouse_dx(mouse_dx), .mouse_dy(mouse_dy),
        .mouse_btn0(mouse_btn0), .mouse_btn1(mouse_btn1));

    task send(input [7:0] b);
        begin
            @(negedge clk); byte_in = b; byte_valid = 1'b1;
            @(negedge clk); byte_valid = 1'b0;
        end
    endtask

    task read_bit(input [7:0] a, input want, input [127:0] what);
        begin
            @(negedge clk); io_addr = a; #1;
            if (in_bit !== want) begin
                $display("FAIL: %0s: $C0%h bit 7 = %b", what, a, in_bit);
                fails = fails + 1;
            end
        end
    endtask

    task key_is(input [6:0] k, input [127:0] what);
        begin
            if (kbd !== {1'b1, k}) begin
                $display("FAIL: %0s: key latch %h", what, kbd);
                fails = fails + 1;
            end
        end
    endtask

    initial begin
        repeat (4) @(negedge clk);
        reset = 1'b0;

        // Solid Apple held: the button byte is 0x02
        send(8'hFE); send(8'h41); send(8'h02);
        key_is(7'h41, "A with Solid Apple");
        read_bit(8'h62, 1'b1, "PB1 down");
        read_bit(8'h61, 1'b0, "PB0 up");
        read_bit(8'h6A, 1'b1, "PB1 at its $C06A mirror");

        // ...and the next packet still parses
        send(8'hFE); send(8'h42); send(8'h00);
        key_is(7'h42, "the next key");
        read_bit(8'h62, 1'b0, "PB1 up");

        // Ctrl-B is a key: in a packet and as a plain byte
        send(8'hFE); send(8'h02); send(8'h00);
        key_is(7'h02, "Ctrl-B in a packet");
        send(8'h41); send(8'h02);
        key_is(7'h02, "Ctrl-B as a plain byte");

        // Gamepad with a 0x02 in every field
        send(8'hFF); send(8'h01); send(8'h02); send(8'h02); send(8'h02);
        send(8'h43);
        key_is(7'h43, "a key after a gamepad packet");
        read_bit(8'h62, 1'b1, "PB1 from the gamepad");

        // $C07E/$C07F are IOUDIS, not PTRIG: they must not start the paddles
        read_bit(8'h64, 1'b0, "PDL0 inactive before any trigger");
        @(negedge clk); io_addr = 8'h7E; io_write = 1'b1;
        @(negedge clk); io_write = 1'b0;
        read_bit(8'h64, 1'b0, "$C07E write fired PTRIG");
        @(negedge clk); io_addr = 8'h7F; io_write = 1'b1;
        @(negedge clk); io_write = 1'b0;
        read_bit(8'h64, 1'b0, "$C07F write fired PTRIG");

        // PTRIG on a write as well as a read, and countdown via ce_1m
        // (pdl0 was set to 2 above -> 2 * 11 = 22 ticks)
        @(negedge clk); io_addr = 8'h70; io_write = 1'b1;
        @(negedge clk); io_write = 1'b0;
        read_bit(8'h64, 1'b1, "PDL0 timing after a write to $C070");
        repeat (22) begin
            @(negedge clk); ce_1m = 1'b1;
            @(negedge clk); ce_1m = 1'b0;
        end
        read_bit(8'h64, 1'b0, "PDL0 expires after 22 ce_1m ticks");

        // $C010 read clears keyboard strobe while keeping AKD until FF 04
        send(8'hFE); send(8'h7F); send(8'h00); // Apple //e DELETE passthrough
        key_is(7'h7F, "DELETE (0x7F) passthrough in 0xFE packet");
        if (!akd) begin $display("FAIL: AKD not set after 0xFE key"); fails = fails + 1; end
        @(negedge clk); io_addr = 8'h10; io_read = 1'b1;
        @(negedge clk); io_read = 1'b0; #1;
        if (key_strobe !== 1'b0) begin $display("FAIL: $C010 did not clear key_strobe"); fails = fails + 1; end
        if (akd !== 1'b1) begin $display("FAIL: $C010 cleared AKD prematurely"); fails = fails + 1; end

        // FF 04 drops AKD
        send(8'hFF); send(8'h04); #1;
        if (akd !== 1'b0) begin $display("FAIL: FF 04 did not clear AKD"); fails = fails + 1; end

        // FF 03 asserts and releases kbd_reset + latches PB0..PB2
        send(8'hFF); send(8'h03); send(8'h09); #1; // RESET held + PB0
        if (kbd_reset !== 1'b1) begin $display("FAIL: FF 03 did not assert kbd_reset"); fails = fails + 1; end
        read_bit(8'h61, 1'b1, "PB0 held with RESET");
        send(8'hFF); send(8'h03); send(8'h00); #1; // release
        if (kbd_reset !== 1'b0) begin $display("FAIL: FF 03 did not release kbd_reset"); fails = fails + 1; end
        read_bit(8'h61, 1'b0, "PB0 released after RESET");

        // FF 05 mouse packet: buttons, signed dx, dy + 1-cycle mouse_event_stb
        send(8'hFF); send(8'h05); send(8'h03); send(8'h05);
        @(negedge clk); byte_in = 8'hFB; byte_valid = 1'b1; // dy = -5
        @(negedge clk); byte_valid = 1'b0; #1;
        if (mouse_event_stb !== 1'b1 || mouse_btn0 !== 1'b1 || mouse_btn1 !== 1'b1 ||
            mouse_dx !== 8'h05 || mouse_dy !== 8'hFB) begin
            $display("FAIL: FF 05 mouse packet mismatch stb=%b btn=%b%b dx=%h dy=%h",
                     mouse_event_stb, mouse_btn1, mouse_btn0, mouse_dx, mouse_dy);
            fails = fails + 1;
        end
        @(negedge clk); #1;
        if (mouse_event_stb !== 1'b0) begin $display("FAIL: mouse_event_stb not 1-cycle pulse"); fails = fails + 1; end

        if (fails == 0) $display("tb_input_controller: PASS");
        else            $display("FAIL: tb_input_controller: %0d checks", fails);
        $finish;
    end
endmodule

`default_nettype wire
