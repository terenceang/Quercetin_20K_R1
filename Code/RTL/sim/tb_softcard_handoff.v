`timescale 1ps / 1ps
`default_nettype none

//  tb_softcard_handoff.v -- the SoftCard's CPU switch and its four-window map,
//  at the level the Apple bus sees them.
//
//  The stub below is a stand-in for a2_bus: one injected Apple cycle is 112
//  clk_bus ticks (one 1.023 MHz cycle), with `ack` on the last one and the
//  read data valid a tick before.  It holds 64 KB of Apple memory, so the
//  Z80's translated addresses are checked by where the bytes land.
//
//  What is checked:
//    * before the first handoff the Z80 is held in reset and asks for nothing
//    * a 6502 store to $C5xx starts it at Z80 $0000 (Apple $1000) -- the
//      CP/M boot disk's handoff
//    * a Z80 store that translates into $C5xx hands the bus back, and that
//      access is consumed: it never becomes an Apple cycle
//    * the next handoff *resumes* the Z80 where it stopped, not at $0000
//    * the four-window translation, at every window edge
//
//   cd Code/RTL && iverilog -g2005 -o build/tb_softcard_handoff.vvp \
//       sim/tb_softcard_handoff.v src/z80_softcard.v src/t80/*.v && \
//       vvp build/tb_softcard_handoff.vvp

module tb_softcard_handoff;

    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg         rst     = 1'b1;
    reg         cpu_hit = 1'b0;
    wire        master, req, we;
    wire [15:0] addr;
    wire [7:0]  wdata;
    reg         ack   = 1'b0;
    reg  [7:0]  rdata = 8'hFF;

    z80_softcard dut (
        .clk(clk), .rst(rst), .speed(2'd0), .cpu_hit(cpu_hit),
        .master(master), .req(req), .addr(addr), .we(we), .wdata(wdata),
        .ack(ack), .rdata(rdata)
    );

    // ------------------------------------------------------ Apple memory
    reg [7:0] mem [0:65535];
    integer i;
    initial for (i = 0; i < 65536; i = i + 1) mem[i] = 8'h00;

    integer errors = 0;
    integer nreq   = 0;

    // ------------------------------------------- one injected Apple cycle
    reg         busy  = 1'b0;
    reg         req_d = 1'b0;
    reg  [7:0]  tick  = 8'd0;
    reg  [15:0] a_lat = 16'h0000;
    reg         w_lat = 1'b0;
    reg  [7:0]  d_lat = 8'h00;

    always @(posedge clk) begin
        ack  <= 1'b0;
        req_d <= req;
        if (busy) begin
            if (tick == 8'd110) begin
                if (w_lat) mem[a_lat] <= d_lat;
                else       rdata     <= mem[a_lat];
            end
            if (tick == 8'd111) begin
                busy <= 1'b0;
                tick <= 8'd0;
                ack  <= 1'b1;
            end else
                tick <= tick + 8'd1;
        end else if (req && !req_d) begin      // rising edge only: one ack per request
            busy  <= 1'b1;
            tick  <= 8'd0;
            a_lat <= addr;
            w_lat <= we;
            d_lat <= wdata;
            nreq   = nreq + 1;
            // The handoff access is taken away before it lands: it must never
            // reach the Apple side as a cycle of its own.
            if (addr == 16'hC500) begin
                $display("FAIL: the handoff access became an Apple cycle");
                errors = errors + 1;
            end
        end
    end

    // ------------------------------------------------------------ the test
    // Z80 $0000 -> Apple $1000: the CP/M boot image's home.
    task load_program;
        begin
            mem[16'h1000] = 8'h31; mem[16'h1001] = 8'h00; mem[16'h1002] = 8'h20; // LD SP,$2000
            mem[16'h1003] = 8'h3E; mem[16'h1004] = 8'h42;                       // LD A,$42
            mem[16'h1005] = 8'h32; mem[16'h1006] = 8'h00; mem[16'h1007] = 8'h15; // LD ($1500),A
            mem[16'h1008] = 8'h3A; mem[16'h1009] = 8'h00; mem[16'h100A] = 8'h15; // LD A,($1500)
            mem[16'h100B] = 8'hFE; mem[16'h100C] = 8'h42;                       // CP $42
            mem[16'h100D] = 8'h20; mem[16'h100E] = 8'h0A;                       // JR NZ,$1019
            mem[16'h100F] = 8'h32; mem[16'h1010] = 8'h00; mem[16'h1011] = 8'hE5; // LD ($E500),A
            mem[16'h1012] = 8'h3E; mem[16'h1013] = 8'h99;                       // LD A,$99
            mem[16'h1014] = 8'h32; mem[16'h1015] = 8'h01; mem[16'h1016] = 8'h15; // LD ($1501),A
            mem[16'h1017] = 8'h18; mem[16'h1018] = 8'hFE;                       // JR $
            mem[16'h1019] = 8'h3E; mem[16'h101A] = 8'hFF;                       // LD A,$FF
            mem[16'h101B] = 8'h32; mem[16'h101C] = 8'h02; mem[16'h101D] = 8'h15; // LD ($1502),A
            mem[16'h101E] = 8'h18; mem[16'h101F] = 8'hFE;                       // JR $
        end
    endtask

    task pulse_hit;
        begin
            @(posedge clk);
            cpu_hit <= 1'b1;
            @(posedge clk);
            cpu_hit <= 1'b0;
        end
    endtask

    integer t;
    reg     got_42, got_99;

    initial begin
        $dumpfile("build/tb_softcard_handoff.vcd");
        $dumpvars(0, tb_softcard_handoff);
        load_program;

        repeat (20) @(posedge clk);
        rst <= 1'b0;
        repeat (50) @(posedge clk);

        if (master !== 1'b0) begin
            $display("FAIL: the Z80 owns the bus before any handoff");
            errors = errors + 1;
        end
        if (req !== 1'b0) begin
            $display("FAIL: the Z80 asked for the bus before it was started");
            errors = errors + 1;
        end

        // ---- the translation, at every window edge
        if (dut.xlate(16'h0000) !== 16'h1000) begin $display("FAIL: $0000 -> %h", dut.xlate(16'h0000)); errors = errors + 1; end
        if (dut.xlate(16'hAFFF) !== 16'hBFFF) begin $display("FAIL: $AFFF -> %h", dut.xlate(16'hAFFF)); errors = errors + 1; end
        if (dut.xlate(16'hB000) !== 16'hD000) begin $display("FAIL: $B000 -> %h", dut.xlate(16'hB000)); errors = errors + 1; end
        if (dut.xlate(16'hDFFF) !== 16'hFFFF) begin $display("FAIL: $DFFF -> %h", dut.xlate(16'hDFFF)); errors = errors + 1; end
        if (dut.xlate(16'hE000) !== 16'hC000) begin $display("FAIL: $E000 -> %h", dut.xlate(16'hE000)); errors = errors + 1; end
        if (dut.xlate(16'hEFFF) !== 16'hCFFF) begin $display("FAIL: $EFFF -> %h", dut.xlate(16'hEFFF)); errors = errors + 1; end
        if (dut.xlate(16'hF000) !== 16'h0000) begin $display("FAIL: $F000 -> %h", dut.xlate(16'hF000)); errors = errors + 1; end
        if (dut.xlate(16'hFFFF) !== 16'h0FFF) begin $display("FAIL: $FFFF -> %h", dut.xlate(16'hFFFF)); errors = errors + 1; end

        // ---- first handoff: the Z80 cold-starts and writes $42 to $2500
        pulse_hit;
        repeat (2) @(posedge clk);
        if (master !== 1'b1) begin
            $display("FAIL: a store to $C5xx did not hand the bus to the Z80");
            errors = errors + 1;
        end

        got_42 = 1'b0;
        for (t = 0; t < 1500 && !got_42; t = t + 1) begin
            repeat (10) @(posedge clk);
            if (mem[16'h2500] == 8'h42) got_42 = 1'b1;
        end
        if (!got_42) begin
            $display("FAIL: the Z80 never wrote $42 to Apple $2500 (Z80 $1500)");
            errors = errors + 1;
        end

        // ---- the Z80's store to $E500 hands the bus back
        for (t = 0; t < 1500 && master; t = t + 1) repeat (10) @(posedge clk);
        if (master !== 1'b0) begin
            $display("FAIL: a Z80 access to $E500 (Apple $C500) did not hand the bus back");
            errors = errors + 1;
        end
        if (mem[16'h2502] != 8'h00) begin
            $display("FAIL: the Z80 took the fail path");
            errors = errors + 1;
        end

        // ---- second handoff: it resumes, and writes $99 to $2501
        pulse_hit;
        repeat (2) @(posedge clk);
        got_99 = 1'b0;
        for (t = 0; t < 4000 && !got_99; t = t + 1) begin
            repeat (10) @(posedge clk);
            if (mem[16'h2501] == 8'h99) got_99 = 1'b1;
        end
        if (!got_99) begin
            $display("FAIL: the Z80 did not resume after the second handoff");
            errors = errors + 1;
        end
        if (mem[16'h2500] != 8'h42) begin
            $display("FAIL: the Z80 restarted from $0000 instead of resuming");
            errors = errors + 1;
        end

        if (errors == 0) $display("PASS: SoftCard handoff and map (%0d Apple cycles)", nreq);
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

    initial begin
        #1_000_000_000;                      // 1 ms is plenty at 2.045 MHz
        $display("FAIL: timed out");
        $finish;
    end

endmodule

`default_nettype wire
