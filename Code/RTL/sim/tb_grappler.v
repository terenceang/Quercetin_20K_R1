// ============================================================================
// tb_grappler.v - Orange Micro Grappler+ parallel printer card (src/grappler.v)
// Part of Project Quercetin //e 20K (Q2e)
// ============================================================================
`timescale 1ns/1ps

module tb_grappler;

    reg        clk = 1'b0;
    reg        rst = 1'b1;
    reg  [7:0] a = 8'h00;
    reg  [15:0] a_full = 16'hC000;
    reg        sel_io = 1'b0;
    reg        sel_rom = 1'b0;
    reg        sel_c8 = 1'b0;
    reg        rd_q = 1'b1;
    reg        io_last = 1'b0;
    reg  [7:0] din = 8'h00;
    wire [7:0] dout;
    wire       dout_oe;
    wire       irq;

    wire [7:0] prn_data;
    wire       prn_strobe;
    reg        prn_busy = 1'b0;

    reg        stage_we = 1'b0;
    reg [11:0] stage_addr = 12'd0;
    reg  [7:0] stage_data = 8'd0;

    wire       prn_has_data;
    reg        prn_win_load = 1'b0;
    reg  [4:0] prn_win_idx = 5'd0;
    wire [7:0] prn_win_data;
    wire [4:0] prn_win_count;

    integer errors = 0;

    grappler #(.SLOT(4'd1)) dut (
        .clk(clk),
        .rst(rst),
        .a(a),
        .a_full(a_full),
        .sel_io(sel_io),
        .sel_rom(sel_rom),
        .sel_c8(sel_c8),
        .rd_q(rd_q),
        .io_last(io_last),
        .din(din),
        .dout(dout),
        .dout_oe(dout_oe),
        .irq(irq),
        .prn_data(prn_data),
        .prn_strobe(prn_strobe),
        .prn_busy(prn_busy),
        .prn_has_data(prn_has_data),
        .prn_win_load(prn_win_load),
        .prn_win_idx(prn_win_idx),
        .prn_win_data(prn_win_data),
        .prn_win_count(prn_win_count),
        .stage_we(stage_we),
        .stage_addr(stage_addr),
        .stage_data(stage_data)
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

    // Bus cycle helpers: driven on negedge clk for clean synchronous setup
    task read_rom(input [15:0] addr, output [7:0] val);
        begin
            @(negedge clk);
            a = addr[7:0];
            a_full = addr;
            sel_rom = 1'b1;
            sel_io  = 1'b0;
            sel_c8  = 1'b0;
            rd_q    = 1'b1;
            io_last = 1'b0;
            @(negedge clk);
            io_last = 1'b1;
            @(negedge clk);
            val = dout;
            io_last = 1'b0;
            sel_rom = 1'b0;
        end
    endtask

    task read_c8(input [15:0] addr, output [7:0] val);
        begin
            @(negedge clk);
            a = addr[7:0];
            a_full = addr;
            sel_c8  = 1'b1;
            sel_rom = 1'b0;
            sel_io  = 1'b0;
            rd_q    = 1'b1;
            io_last = 1'b0;
            @(negedge clk);
            io_last = 1'b1;
            @(negedge clk);
            val = dout;
            io_last = 1'b0;
            sel_c8  = 1'b0;
        end
    endtask

    task read_io(input [7:0] reg_a, output [7:0] val);
        begin
            @(negedge clk);
            a = reg_a;
            a_full = {8'hC0, reg_a};
            sel_io  = 1'b1;
            sel_rom = 1'b0;
            sel_c8  = 1'b0;
            rd_q    = 1'b1;
            io_last = 1'b1;
            #1 val = dout;  // combinational when sel_io is active
            @(negedge clk);
            io_last = 1'b0;
            sel_io  = 1'b0;
        end
    endtask

    task write_io(input [7:0] reg_a, input [7:0] val);
        begin
            @(negedge clk);
            a = reg_a;
            a_full = {8'hC0, reg_a};
            din = val;
            sel_io  = 1'b1;
            sel_rom = 1'b0;
            sel_c8  = 1'b0;
            rd_q    = 1'b0;
            io_last = 1'b1;
            @(negedge clk);
            io_last = 1'b0;
            sel_io  = 1'b0;
            rd_q    = 1'b1;
        end
    endtask

    reg [7:0] rb;

    initial begin
        $display("--- tb_grappler starting ---");
        // Reset
        rst = 1'b1;
        repeat (5) @(posedge clk);
        rst = 1'b0;
        repeat (2) @(posedge clk);

        // 1. Initial State / Status byte at $C090
        read_io(8'h90, rb);
        check("init: $C090 status byte == 0x03 (idle, ACK=1, SEL=1)", rb == 8'h03);
        check("init: prn_strobe == 0", prn_strobe == 1'b0);
        check("init: irq == 0", irq == 1'b0);

        // 2. Slot ROM Identification Bytes ($C100, $C105, $C107)
        read_rom(16'hC100, rb);
        check("rom: $C100 byte 0 == 0x18", rb == 8'h18);
        read_rom(16'hC105, rb);
        check("rom: $C105 ID byte == 0x38", rb == 8'h38);
        read_rom(16'hC107, rb);
        check("rom: $C107 ID byte == 0x18", rb == 8'h18);

        // 3. Expansion ROM $C800 Bank 0
        read_c8(16'hC800, rb);
        check("c8: $C800 Bank 0 == 0x18", rb == 8'h18);

        // 4. ROM Bank Switching
        // Access $C091 (A[0]=1) switches to Bank 1
        read_io(8'h91, rb);
        read_c8(16'hC800, rb);
        check("bank: $C800 after $C091 access is Bank 1 == 0xA0", rb == 8'hA0);

        // Access $C100 resets back to Bank 0
        read_rom(16'hC100, rb);
        read_c8(16'hC800, rb);
        check("bank: $C800 after $C100 access is Bank 0 == 0x18", rb == 8'h18);

        // 5. Polling Loop Redirect and Data Output
        // Normal read of $C1C5 when idle (ack_latch == 1)
        read_rom(16'hC1C5, rb);
        check("poll: normal $C1C5 reads offset 0xC5 == 0x00", rb == 8'h00);

        // Write data to $C090 ('A' = 0x41)
        write_io(8'h90, 8'h41);
        check("data: prn_data == 0x41", prn_data == 8'h41);
        read_io(8'h90, rb);
        check("status: $C090 status ACK is low (0x02)", rb == 8'h02);

        // While ack_latch is 0, reading $C1C5 masks bit 6 -> reads offset $C185 (0x18)
        read_rom(16'hC1C5, rb);
        check("poll: redirected $C1C5 when busy reads offset 0x85 == 0x18", rb == 8'h18);

        // 6. Auto-acknowledge Timer
        // Let auto-ack timer run down (8 clock cycles)
        repeat (10) @(posedge clk);
        read_io(8'h90, rb);
        check("timer: auto-ack returns $C090 status to 0x03", rb == 8'h03);
        read_rom(16'hC1C5, rb);
        check("poll: normal $C1C5 after ACK returns to 0x00", rb == 8'h00);

        // 7. Interrupt Control
        // Enable IRQ via write to $C094 (A[2]=1)
        write_io(8'h94, 8'h00);
        check("irq: IRQ asserted after enable with ACK=1", irq == 1'b1);
        read_io(8'h90, rb);
        check("irq: status byte bit 7 (IRQ flag) == 1", rb[7] == 1'b1);

        // Disable IRQ via write to $C092 (A[1]=1)
        write_io(8'h92, 8'h00);
        check("irq: IRQ cleared after write to $C092", irq == 1'b0);
        read_io(8'h90, rb);
        check("irq: status byte bit 7 cleared", rb[7] == 1'b0);

        // 8. Dynamic ROM Staging
        @(negedge clk);
        stage_we = 1'b1;
        stage_addr = 12'h005;
        stage_data = 8'h42;
        @(negedge clk);
        stage_we = 1'b0;
        read_rom(16'hC105, rb);
        check("stage: staged byte at 0x005 reads back 0x42", rb == 8'h42);

        // 9. Printer FIFO & Readback Window
        // Step 5 wrote 'A' (0x41)
        check("prn: has_data flag set", prn_has_data == 1'b1);
        @(negedge clk);
        prn_win_load = 1'b1;
        @(negedge clk);
        prn_win_load = 1'b0;
        // Wait 30 cycles for copy to finish
        repeat (30) @(posedge clk);
        check("prn: win_count == 1", prn_win_count == 5'd1);
        prn_win_idx = 5'd0;
        #1;
        check("prn: win_data[0] == 0x41 ('A')", prn_win_data == 8'h41);
        check("prn: FIFO now drained, has_data == 0", prn_has_data == 1'b0);

        $display("--- tb_grappler completed with %0d errors ---", errors);
        if (errors == 0) $display("SUCCESS");
        else $display("FAILED");
        $finish;
    end

endmodule
