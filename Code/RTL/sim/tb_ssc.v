// ============================================================================
// tb_ssc.v - the slot 1 Super Serial Card (src/ssc.v)
//
// Exercises what software sees at $C090-$C09F: the 6551 register file, the
// interrupt latch, the receive/transmit FIFOs, the overrun and programmed
// reset, and the 0x61 readback window Copper reads.
// ============================================================================
`timescale 1ns/1ps

module tb_ssc;

    reg        clk = 1'b0;
    reg        rst = 1'b1;
    reg  [7:0] a = 8'h00;
    reg  [15:0] a_full = 16'hC000;
    reg        io_read = 1'b0, io_write = 1'b0;
    reg  [7:0] d_in = 8'h00;
    wire [7:0] d_out;

    reg        rx_push = 1'b0;
    reg  [7:0] rx_data = 8'h00;
    wire       rx_full, tx_empty;
    reg        line_dcd = 1'b1, line_dsr = 1'b1, attn_ack = 1'b0;
    wire       attn, irq;
    wire [7:0] status, cmd, ctrl;
    wire [7:0] rom_data;
    wire       rx_overrun;

    reg        win_load = 1'b0;
    reg  [4:0] win_idx = 5'd0;
    wire [7:0] win_data;
    wire [5:0] win_count;

    integer errors = 0;

    ssc dut (
        .clk(clk), .rst(rst), .a(a), .a_full(a_full),
        .io_read(io_read), .io_write(io_write),
        .d_in(d_in), .d_out(d_out), .rom_data(rom_data),
        .rx_push(rx_push), .rx_data(rx_data), .rx_full(rx_full), .tx_empty(tx_empty),
        .line_dcd(line_dcd), .line_dsr(line_dsr), .attn_ack(attn_ack),
        .attn(attn), .irq(irq), .status(status), .cmd(cmd), .ctrl(ctrl),
        .rx_overrun(rx_overrun),
        .win_load(win_load), .win_idx(win_idx), .win_data(win_data), .win_count(win_count)
    );

    always #5 clk = ~clk;

    task check(input [319:0] name, input cond);
        begin
            if (cond) $display("PASS %0s", name);
            else begin
                $display("FAIL %0s", name);
                errors = errors + 1;
            end
        end
    endtask

    task wr(input [1:0] regno, input [7:0] v);
        begin
            @(negedge clk);
            a = 8'h08 + regno; a_full = {8'hC0, a}; d_in = v; io_write = 1'b1;
            @(negedge clk);
            io_write = 1'b0;
        end
    endtask

    task rd(input [1:0] regno, output [7:0] v);
        begin
            @(negedge clk);
            a = 8'h08 + regno; a_full = {8'hC0, a}; io_read = 1'b1;
            #1 v = d_out;                 // combinational, before the pop
            @(negedge clk);
            io_read = 1'b0;
        end
    endtask

    task push_rx(input [7:0] v);
        begin
            @(negedge clk);
            rx_push = 1'b1; rx_data = v;
            @(negedge clk);
            rx_push = 1'b0;
        end
    endtask

    task window_load;
        begin
            @(negedge clk);
            win_load = 1'b1;
            @(negedge clk);
            win_load = 1'b0;
            repeat (40) @(posedge clk);
        end
    endtask

    reg [7:0] v;
    integer i;

    initial begin
        repeat (4) @(negedge clk);
        rst = 1'b0;

        // ---- the DIP switch blocks the card ROM reads for its baud/mode
        @(negedge clk); a = 8'h91; #1;
        check("DIP switch 1 reads 9600 / SIC ($E1)", d_out == 8'hE1);
        @(negedge clk); a = 8'h92; #1;
        check("DIP switch 2 reads 8N1 ($00)", d_out == 8'h00);

        // ---- the 341-0065 card ROM: $C100 is ROM offset $700, $C800 offset $000.
        // The expected bytes come from the dump roms.csv pins (CRC32 b7539d4c);
        // a missing or wrong dump fails here instead of silently answering $00.
        a_full = 16'hC100; @(posedge clk); #1;
        check("$C100 answers ROM offset $700 ($2C)", rom_data === 8'h2C);
        a_full = 16'hC1FF; @(posedge clk); #1;
        check("$C1FF answers ROM offset $7FF ($08)", rom_data === 8'h08);
        a_full = 16'hC800; @(posedge clk); #1;
        check("$C800 answers ROM offset $000 ($20 JSR)", rom_data === 8'h20);
        a_full = 16'hCFFF; @(posedge clk); #1;
        check("$CFFF answers ROM offset $7FF ($08)", rom_data === 8'h08);
        a_full = 16'hC000;

        // ---- a fresh card: transmitter ready, receiver empty, no IRQ
        rd(2'd1, v);
        check("status after reset: TDRE, no RDRF, no IRQ",
              v == (8'h10));
        check("no interrupt after reset", irq === 1'b0);

        // ---- program it: 8N1 19200 (control $0F), RX enable + DTR + IRQ (cmd $09)
        wr(2'd3, 8'h0F);
        wr(2'd2, 8'h09);
        rd(2'd3, v);
        check("control register reads back 8N1 19200", v == 8'h0F);
        rd(2'd2, v);
        check("command register reads back DTR + RX enable", v == 8'h09);
        check("a command write raises attention", attn === 1'b1);
        @(negedge clk); attn_ack = 1'b1;
        @(negedge clk); attn_ack = 1'b0;
        check("0x61 read clears attention", attn === 1'b0);

        // ---- the CPU writes the card: byte reaches Copper's window
        wr(2'd0, 8'h48);                 // 'H'
        check("a data write fills the transmit FIFO", tx_empty === 1'b0);
        window_load;
        check("0x61 window carries one byte", win_count == 6'd1);
        win_idx = 5'd0;
        #1;
        check("0x61 window byte is 'H'", win_data == 8'h48);
        check("the window copy empties the transmit FIFO", tx_empty === 1'b1);

        // ---- Copper writes the card: the CPU reads the byte
        push_rx(8'h69);                  // 'i'
        @(negedge clk);
        check("RDRF raises IRQ (RX IRQ enabled)", irq === 1'b1);
        rd(2'd1, v);
        check("a pushed byte sets RDRF", (v & 8'h08) != 0);
        check("status shows the IRQ bit", (v & 8'h80) != 0);
        rd(2'd0, v);
        check("reading data returns the pushed byte", v == 8'h69);
        rd(2'd1, v);
        check("RDRF clears after the read", (v & 8'h08) == 0);
        check("a status read clears the IRQ latch", irq === 1'b0);

        // ---- modem status lines land in the status register (active low)
        line_dcd = 1'b0; line_dsr = 1'b0;   // 0 = asserted / not ready
        @(negedge clk);
        @(negedge clk);
        check("a line change raises IRQ", irq === 1'b1);
        rd(2'd1, v);
        check("DCD and DSR show in status", (v & 8'h60) == 8'h60);
        check("status read clears the line IRQ", irq === 1'b0);

        // ---- overrun: fill all 256 receive entries, then one more
        for (i = 0; i < 256; i = i + 1) push_rx(i[7:0]);
        check("receive FIFO reports full", rx_full === 1'b1);
        push_rx(8'hAA);
        rd(2'd1, v);
        check("an overrun sets OVRN", (v & 8'h04) != 0);
        check("a status read clears OVRN", rx_overrun === 1'b0);

        // drain what we filled, so the FIFO is empty again
        for (i = 0; i < 256; i = i + 1) rd(2'd0, v);
        rd(2'd1, v);
        check("receive FIFO drains", (v & 8'h08) == 0);

        // ---- receiver disabled: pushed bytes are dropped, not overrun
        wr(2'd2, 8'h08);                 // DTR off (receiver off), IRQ enabled
        for (i = 0; i < 300; i = i + 1) push_rx(i[7:0]);
        rd(2'd1, v);
        check("RX disabled ignores pushed bytes", (v & 8'h08) == 0);
        check("RX disabled never sets OVRN", (v & 8'h04) == 0);

        // ---- programmed reset clears the status bits
        wr(2'd2, 8'h09);                 // RX on again
        for (i = 0; i < 257; i = i + 1) push_rx(i[7:0]);
        rd(2'd1, v);
        check("overrun before programmed reset", (v & 8'h04) != 0);
        wr(2'd3, 8'h1E);                 // a control value the reset must keep
        @(negedge clk); attn_ack = 1'b1;
        @(negedge clk); attn_ack = 1'b0;
        wr(2'd2, 8'hE9);                 // parity bits 7:5 set, DTR on
        @(negedge clk); attn_ack = 1'b1;
        @(negedge clk); attn_ack = 1'b0;
        wr(2'd1, 8'h00);                 // write the status register
        rd(2'd1, v);
        check("programmed reset clears OVRN", (v & 8'h04) == 0);
        rd(2'd2, v);
        check("programmed reset clears command bits 4:0 only", v == 8'hE0);
        rd(2'd3, v);
        check("programmed reset keeps control", v == 8'h1E);
        check("programmed reset raises attention (DTR dropped)", attn === 1'b1);
        wr(2'd3, 8'h0F);
        wr(2'd2, 8'h09);                 // RX on again
        for (i = 0; i < 256; i = i + 1) rd(2'd0, v);

        // ---- one interrupt per byte: a burst of three, taken one per IRQ
        rd(2'd1, v);
        for (i = 0; i < 3; i = i + 1) push_rx(8'h30 + i[7:0]);
        @(negedge clk);
        check("burst raises IRQ", irq === 1'b1);
        rd(2'd1, v);                     // handler: status read clears the latch
        check("status read clears the burst IRQ", irq === 1'b0);
        rd(2'd0, v);                     // take one byte, two remain
        @(negedge clk);
        check("IRQ re-raised for the second byte", irq === 1'b1);
        rd(2'd1, v);
        rd(2'd0, v);
        @(negedge clk);
        check("IRQ re-raised for the third byte", irq === 1'b1);
        rd(2'd1, v);
        rd(2'd0, v);
        @(negedge clk);
        check("no IRQ once the FIFO is empty", irq === 1'b0);

        // ---- the window is capped at 28 bytes and keeps the rest
        for (i = 0; i < 40; i = i + 1) wr(2'd0, i[7:0]);
        window_load;
        check("window stops at 28 bytes", win_count == 6'd28);
        win_idx = 5'd27; #1;
        check("window byte 27 is the 28th pushed", win_data == 8'd27);
        check("bytes past 28 wait for the next read", tx_empty === 1'b0);
        window_load;
        check("the next read gets the remaining 12", win_count == 6'd12);
        win_idx = 5'd0; #1;
        check("the remaining run starts at byte 28", win_data == 8'd28);
        check("transmit FIFO is empty after two reads", tx_empty === 1'b1);

        // ---- transmitter interrupt (TIC = 01), the original 6551's
        rd(2'd1, v);
        wr(2'd2, 8'h07);                 // DTR, IRD (no RX IRQ), TIC = 01
        @(negedge clk);
        check("enabling the TX IRQ with TDRE set interrupts at once", irq === 1'b1);
        rd(2'd1, v);
        check("status read clears the TX IRQ", irq === 1'b0);
        wr(2'd0, 8'h55);
        @(negedge clk); @(negedge clk);
        check("a byte sent raises the TX IRQ again", irq === 1'b1);
        rd(2'd1, v);
        wr(2'd2, 8'h0B);                 // TIC = 10: transmitter interrupt off
        wr(2'd0, 8'h56);
        @(negedge clk); @(negedge clk);
        check("no TX IRQ with TIC = 10", irq === 1'b0);
        window_load;
        wr(2'd2, 8'h09);

        // ---- a modem line already high when reset ends must not interrupt:
        // the board releases the CPU with DSR high, and an edge there would
        // drop every IRQ-using program into the //e monitor.
        @(negedge clk); rst = 1'b1; line_dcd = 1'b0; line_dsr = 1'b0;
        @(negedge clk); line_dsr = 1'b1;
        @(negedge clk); line_dsr = 1'b1; rst = 1'b0;
        repeat (4) @(negedge clk);
        check("power-up DSR does not latch an IRQ", irq === 1'b0);

        // ---- echo mode (command bit 4): the byte received goes back out
        wr(2'd2, 8'h19);                 // DTR + echo on, IRQ enabled
        for (i = 0; i < 4; i = i + 1) rd(2'd0, v);   // drain anything left
        push_rx(8'h41);                  // 'A'
        @(negedge clk);
        check("echo puts the received byte back in the transmit FIFO", tx_empty === 1'b0);
        window_load;
        check("echo window carries one byte", win_count == 6'd1);
        win_idx = 5'd0;
        #1;
        check("echo byte is 'A'", win_data == 8'h41);
        wr(2'd2, 8'h09);                 // echo off again

        if (errors == 0) $display("TB_SSC: PASS");
        else             $display("TB_SSC: FAIL (%0d)", errors);
        $finish;
    end

    initial begin
        #200000;
        $display("TB_SSC: FAIL (timeout)");
        $finish;
    end

endmodule
