`timescale 1ps / 1ps
`default_nettype none

//  tb_t80_smoke.v -- the vendored TV80 core on its own, no wait states.
//
//  cen is tied high (one T-state per clock) and /WAIT is released, so this is
//  the core exactly as upstream ships it.  The program is the same one
//  tb_softcard_handoff runs; the bench checks the memory image the core leaves
//  behind and prints every bus cycle, which is what pins down when A, /MREQ
//  and /WR are valid for a write M cycle.
//
//   cd Code/RTL && iverilog -g2005 -o build/tb_t80_smoke.vvp \
//       sim/tb_t80_smoke.v src/t80/*.v && vvp build/tb_t80_smoke.vvp

module tb_t80_smoke;

    reg clk = 1'b0;
    always #4365 clk = ~clk;

    reg  rst_n = 1'b0;
    wire [15:0] A;
    wire [7:0]  dout;
    wire        m1_n, mreq_n, iorq_n, rd_n, wr_n, rfsh_n, halt_n, busak_n;

    reg [7:0] mem [0:65535];
    integer i;
    initial for (i = 0; i < 65536; i = i + 1) mem[i] = 8'h00;

    wire [7:0] di = mem[A];          // asynchronous read, as a real bus would be
    wire       cyc = !mreq_n && rfsh_n;

    tv80s u_cpu (
        .reset_n(rst_n), .clk(clk), .cen(1'b1), .wait_n(1'b1),
        .int_n(1'b1), .nmi_n(1'b1), .busrq_n(1'b1),
        .m1_n(m1_n), .mreq_n(mreq_n), .iorq_n(iorq_n), .rd_n(rd_n), .wr_n(wr_n),
        .rfsh_n(rfsh_n), .halt_n(halt_n), .busak_n(busak_n),
        .A(A), .di(di), .dout(dout)
    );

    always @(posedge clk) begin
        if (cyc && !wr_n) mem[A] <= dout;
        if (cyc)
            $display("  cyc A=%h %s d=%h", A, wr_n ? "rd" : "wr", wr_n ? di : dout);
    end

    integer errors = 0;

    initial begin
        // LD SP,$2000 / LD A,$42 / LD ($1500),A / LD A,($1500) / CP $42 /
        // JR NZ,fail / LD ($E500),A / LD A,$99 / LD ($1501),A / JR $ /
        // fail: LD A,$FF / LD ($1502),A / JR $
        mem[16'h0000] = 8'h31; mem[16'h0001] = 8'h00; mem[16'h0002] = 8'h20;
        mem[16'h0003] = 8'h3E; mem[16'h0004] = 8'h42;
        mem[16'h0005] = 8'h32; mem[16'h0006] = 8'h00; mem[16'h0007] = 8'h15;
        mem[16'h0008] = 8'h3A; mem[16'h0009] = 8'h00; mem[16'h000A] = 8'h15;
        mem[16'h000B] = 8'hFE; mem[16'h000C] = 8'h42;
        mem[16'h000D] = 8'h20; mem[16'h000E] = 8'h0A;
        mem[16'h000F] = 8'h32; mem[16'h0010] = 8'h00; mem[16'h0011] = 8'hE5;
        mem[16'h0012] = 8'h3E; mem[16'h0013] = 8'h99;
        mem[16'h0014] = 8'h32; mem[16'h0015] = 8'h01; mem[16'h0016] = 8'h15;
        mem[16'h0017] = 8'h18; mem[16'h0018] = 8'hFE;
        mem[16'h0019] = 8'h3E; mem[16'h001A] = 8'hFF;
        mem[16'h001B] = 8'h32; mem[16'h001C] = 8'h02; mem[16'h001D] = 8'h15;
        mem[16'h001E] = 8'h18; mem[16'h001F] = 8'hFE;

        repeat (4) @(posedge clk);
        rst_n <= 1'b1;
        repeat (3000) @(posedge clk);        // plenty for the program to run

        if (mem[16'h1500] !== 8'h42) begin
            $display("FAIL: LD ($1500),A wrote %h", mem[16'h1500]);
            errors = errors + 1;
        end
        if (mem[16'h1501] !== 8'h99) begin
            $display("FAIL: LD ($1501),A wrote %h", mem[16'h1501]);
            errors = errors + 1;
        end
        if (mem[16'h1502] !== 8'h00) begin
            $display("FAIL: the core took the fail path");
            errors = errors + 1;
        end

        if (errors == 0) $display("PASS: TV80 core runs the program");
        else             $display("FAIL: %0d errors", errors);
        $finish;
    end

endmodule

`default_nettype wire
