// tb_cpu_test: src/cpu_test.v + the pin-level W65C02S model from tb_boot.v.
//   +fault=0  a good board: done, prog_ok and addr_ok all set
//   +fault=1  A3 stuck low between CPU and FPGA: addr_ok must stay low
//   +fault=2  D5 stuck high: the test must not pass (the corrupt opcodes
//             usually run the CPU off before it writes a result: done low)
// run_sim.py runs all three.
`timescale 1ps / 1ps

module tb_cpu_test;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg  run = 1'b0;
    integer fault;
    wire [15:0] a_cpu;
    wire [7:0]  d;
    wire [7:0]  d_out;
    wire        d_oe, rwb, phi2, resb, done, prog_ok, addr_ok, vec;
    wire [15:0] a_fpga = (fault == 1) ? (a_cpu & ~16'h0008) : a_cpu;
    wire [7:0]  d_fpga = (fault == 2) ? (d | 8'h20) : d;

    cpu_test dut (
        .clk(clk), .run(run), .a(a_fpga), .d_in(d_fpga), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
        .phi2(phi2), .resb(resb), .done(done), .prog_ok(prog_ok), .addr_ok(addr_ok), .vec(vec)
    );
    // D5 stuck high also corrupts what the CPU reads
    assign d = d_oe ? ((fault == 2) ? (d_out | 8'h20) : d_out) : 8'bz;

    // ---------------------------------------------------------- W65C02S
    // As tb_boot.v: at each PHI2 fall take D onto DI, let AB/WE/DO settle,
    // capture them as the next bus cycle, clock the core; pins follow the
    // datasheet maxima at 3.3 V (tADS 40 ns, tMDS 40 ns, tDHW 10 ns).
    wire [15:0] ab;
    wire [7:0]  dout;
    wire        we;
    reg  [7:0]  di_q = 8'h00, do_q = 8'h00;
    reg  [15:0] ab_q = 16'h0000;
    reg         we_q = 1'b0, core_clk = 1'b0;
    cpu_65c02 cpu (
        .clk(core_clk), .reset(~resb), .AB(ab), .DI(di_q), .DO(dout), .WE(we),
        .IRQ(1'b0), .NMI(1'b0), .RDY(1'b1), .SYNC(),
        .debug_a(), .debug_x(), .debug_y(), .debug_s(), .debug_p(), .debug_pc(), .debug_ir()
    );
    initial begin cpu.AXYS[0] = 8'h00; cpu.AXYS[1] = 8'hFF; cpu.AXYS[2] = 8'h00; cpu.AXYS[3] = 8'h00; end
    reg [15:0] a_pin = 16'h0000;
    reg        rw_pin = 1'b1;
    reg        cpu_drv = 1'b0;
    always @(negedge phi2) begin
        di_q = d;
        #1 begin ab_q = ab; we_q = we && resb; do_q = dout; end
        #1 core_clk = 1'b1;
        #1 core_clk = 1'b0;
    end
    always @(negedge phi2) begin
        #10000 cpu_drv <= 1'b0;
        #30000 begin a_pin <= ab_q; rw_pin <= ~we_q; end
    end
    always @(posedge phi2) #40000 cpu_drv <= !rw_pin;
    assign a_cpu = a_pin;
    assign rwb   = rw_pin;
    assign d     = cpu_drv ? do_q : 8'bz;

    integer errors = 0, i;
    always @(*) if (d_oe && cpu_drv) begin
        if (errors < 5) $display("FAIL: bus contention at %t", $time);
        errors = errors + 1;
    end

    initial begin
        if (!$value$plusargs("fault=%d", fault)) fault = 0;
        #1000000 run = 1'b1;
        for (i = 0; i < 200 && !done; i = i + 1) #100000000;   // up to 20 ms
        #1000;
        $display("fault %0d: vec %b done %b prog_ok %b addr_ok %b", fault, vec, done, prog_ok, addr_ok);
        case (fault)
            0: if (!(done && prog_ok && addr_ok && vec)) errors = errors + 1;
            1: if (addr_ok) errors = errors + 1;
            2: if (done && prog_ok) errors = errors + 1;
        endcase
        if (errors == 0) $display("PASS: cpu_test fault %0d", fault);
        else             $display("FAIL: cpu_test fault %0d", fault);
        $finish;
    end
endmodule
