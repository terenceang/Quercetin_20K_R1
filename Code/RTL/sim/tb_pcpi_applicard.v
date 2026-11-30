`timescale 1ns / 1ps
`default_nettype none

module tb_pcpi_applicard;
    reg clk = 1'b0;
    always #4 clk = ~clk; // ~125 MHz

    reg        rst = 1'b1;
    reg  [3:0] a = 4'd0;
    reg        sel_io = 1'b0;
    reg        rd_q = 1'b1;
    reg        io_last = 1'b0;
    reg  [7:0] din = 8'h00;
    wire [7:0] dout;
    wire       dout_oe;

    wire        pcpi_go;
    wire [15:0] pcpi_addr;
    wire        pcpi_we;
    wire [7:0]  pcpi_wdata;
    reg  [7:0]  pcpi_rdata = 8'h00;
    reg         pcpi_ack = 1'b0;

    reg        stage_we = 1'b0;
    reg [10:0] stage_addr = 11'd0;
    reg [7:0]  stage_data = 8'h00;

    pcpi_applicard #(.SLOT(4'd5)) dut (
        .clk(clk), .rst(rst),
        .a(a), .sel_io(sel_io), .rd_q(rd_q), .io_last(io_last),
        .din(din), .dout(dout), .dout_oe(dout_oe),
        .pcpi_go(pcpi_go), .pcpi_addr(pcpi_addr), .pcpi_we(pcpi_we),
        .pcpi_wdata(pcpi_wdata), .pcpi_rdata(pcpi_rdata), .pcpi_ack(pcpi_ack),
        .pcpi_stage_we(stage_we), .pcpi_stage_addr(stage_addr), .pcpi_stage_data(stage_data)
    );

    // Simulated 64 KB DDR3 Z-80 RAM with 5-cycle latency
    reg [7:0] zram [0:65535];
    reg [2:0] ddr_cnt = 3'd0;
    reg [15:0] ddr_a = 16'd0;
    reg        ddr_w = 1'b0;
    reg [7:0]  ddr_d = 8'd0;
    always @(posedge clk) begin
        pcpi_ack <= 1'b0;
        if (pcpi_go) begin
            ddr_cnt <= 3'd5;
            ddr_a   <= pcpi_addr;
            ddr_w   <= pcpi_we;
            ddr_d   <= pcpi_wdata;
        end else if (ddr_cnt != 3'd0) begin
            ddr_cnt <= ddr_cnt - 3'd1;
            if (ddr_cnt == 3'd1) begin
                if (ddr_w) zram[ddr_a] <= ddr_d;
                else       pcpi_rdata  <= zram[ddr_a];
                pcpi_ack <= 1'b1;
            end
        end
    end

    task stage_byte(input [10:0] addr, input [7:0] val);
        begin
            @(negedge clk);
            stage_we = 1'b1; stage_addr = addr; stage_data = val;
            @(posedge clk); #1;
            stage_we = 1'b0;
        end
    endtask

    task bus6502_read(input [3:0] reg_a, output [7:0] val);
        begin
            @(negedge clk);
            sel_io = 1'b1; rd_q = 1'b1; a = reg_a; io_last = 1'b0;
            @(posedge clk); #1;
            val = dout_oe ? dout : 8'hEE;
            @(negedge clk);
            io_last = 1'b1;
            @(posedge clk); #1;
            io_last = 1'b0; sel_io = 1'b0;
        end
    endtask

    task bus6502_write(input [3:0] reg_a, input [7:0] val);
        begin
            @(negedge clk);
            sel_io = 1'b1; rd_q = 1'b0; a = reg_a; din = val; io_last = 1'b1;
            @(posedge clk); #1;
            io_last = 1'b0; sel_io = 1'b0; rd_q = 1'b1;
        end
    endtask

    integer i, errs;
    reg [7:0] v;

    initial begin
        errs = 0;
        for (i = 0; i < 65536; i = i + 1) zram[i] = 8'h00;

        // Tiny Z-80 test ROM at $0000:
        //   $0000: LD SP, $9000     (31 00 90)
        //   $0003: IN A, ($40)      (DB 40)     ; wait for 6502 byte (bit 7 = 1)
        //   $0005: AND $80          (E6 80)
        //   $0007: JR Z, $0003      (28 FA)
        //   $0009: IN A, ($20)      (DB 20)     ; read byte from 6502
        //   $000B: LD ($8123), A    (32 23 81)  ; store to high RAM (DDR3)
        //   $000E: LD A, ($8123)    (3A 23 81)  ; read back from high RAM (DDR3)
        //   $0011: INC A            (3C)        ; +1
        //   $0012: OUT ($00), A     (D3 00)     ; send back to 6502
        //   $0014: XOR A            (AF)        ; A = 0
        //   $0015: OUT ($60), A     (D3 60)     ; unmap ROM -> full 64K RAM
        //   $0017: JR $0017         (18 FE)     ; (runs from RAM $0017 if copied, or halt)
        // Put a loop at $8000 in RAM first, or just copy to $8000 and jump there!
        // Simpler: after OUT ($00), A -> write $5A to RAM $8000, unmap ROM, write $A5 to $0000,
        // read $0000, OUT ($00), A, HALT:
        // Wait: when we OUT ($60), 0 from $0015, the NEXT instruction fetch is from RAM $0017!
        // So pre-place our RAM continuation at $0017 in zram!
        stage_byte(11'h000, 8'h31); stage_byte(11'h001, 8'h00); stage_byte(11'h002, 8'h90);
        stage_byte(11'h003, 8'hDB); stage_byte(11'h004, 8'h40);
        stage_byte(11'h005, 8'hE6); stage_byte(11'h006, 8'h80);
        stage_byte(11'h007, 8'h28); stage_byte(11'h008, 8'hFA);
        stage_byte(11'h009, 8'hDB); stage_byte(11'h00A, 8'h20);
        stage_byte(11'h00B, 8'h32); stage_byte(11'h00C, 8'h23); stage_byte(11'h00D, 8'h81);
        stage_byte(11'h00E, 8'h3A); stage_byte(11'h00F, 8'h23); stage_byte(11'h010, 8'h81);
        stage_byte(11'h011, 8'h3C);
        stage_byte(11'h012, 8'hD3); stage_byte(11'h013, 8'h00);
        stage_byte(11'h014, 8'hAF);
        stage_byte(11'h015, 8'hD3); stage_byte(11'h016, 8'h60); // ROM off!
        // RAM at $0017: LD A, $5A; LD ($0050), A; LD A, ($0050); OUT ($00), A; HALT
        zram[16'h0017] = 8'h3E; zram[16'h0018] = 8'h5A;
        zram[16'h0019] = 8'h32; zram[16'h001A] = 8'h50; zram[16'h001B] = 8'h00;
        zram[16'h001C] = 8'h3A; zram[16'h001D] = 8'h50; zram[16'h001E] = 8'h00;
        zram[16'h001F] = 8'hD3; zram[16'h0020] = 8'h00;
        zram[16'h0021] = 8'h76;

        // Release reset
        repeat (10) @(posedge clk);
        rst = 1'b0;
        repeat (600) @(posedge clk);

        // 1. Send 0x41 ('A') to Z-80 via $C0n1
        bus6502_write(4'h1, 8'h41);

        // 2. Poll $C0n3 until bit 7 = 1 (Z-80 replied)
        v = 8'h00;
        for (i = 0; i < 400 && !v[7]; i = i + 1) begin
            repeat (20) @(posedge clk);
            bus6502_read(4'h3, v);
        end
        if (!v[7]) begin
            $display("FAIL: timeout waiting for first Z-80 reply");
            errs = errs + 1;
        end else begin
            bus6502_read(4'h0, v);
            if (v !== 8'h42) begin
                $display("FAIL: first reply expected 0x42, got 0x%02x", v);
                errs = errs + 1;
            end else begin
                $display("PASS: ROM boot + DDR3 high RAM + mailbox round-trip = 0x%02x", v);
            end
        end

        // 3. Wait for second reply from low RAM ($0017 after OUT $60, 0)
        v = 8'h00;
        for (i = 0; i < 400 && !v[7]; i = i + 1) begin
            repeat (20) @(posedge clk);
            bus6502_read(4'h3, v);
        end
        if (!v[7]) begin
            $display("FAIL: timeout waiting for low-RAM reply after ROM unmap");
            errs = errs + 1;
        end else begin
            bus6502_read(4'h0, v);
            if (v !== 8'h5A) begin
                $display("FAIL: low-RAM reply expected 0x5A, got 0x%02x", v);
                errs = errs + 1;
            end else begin
                $display("PASS: ROM unmap (OUT $60,0) + low-RAM execution/RW = 0x%02x", v);
            end
        end

        // 4. Reset via $C0n5 should re-map ROM and clear status
        bus6502_read(4'h5, v);
        repeat (600) @(posedge clk);
        bus6502_write(4'h1, 8'h70);
        v = 8'h00;
        for (i = 0; i < 400 && !v[7]; i = i + 1) begin
            repeat (20) @(posedge clk);
            bus6502_read(4'h3, v);
        end
        bus6502_read(4'h0, v);
        if (v !== 8'h71) begin
            $display("FAIL: post-$C0n5 reset reply expected 0x71, got 0x%02x", v);
            errs = errs + 1;
        end else begin
            $display("PASS: $C0n5 software reset re-mapped ROM and restarted Z-80 = 0x%02x", v);
        end

        if (errs == 0) $display("ALL PCPI TESTS PASSED");
        else           $display("PCPI TESTS FAILED (%0d errors)", errs);
        $finish;
    end
endmodule
`default_nettype wire
