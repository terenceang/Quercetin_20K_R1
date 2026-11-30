// sram_check.v - functional test of the fitted SRAM U11 (IS61WV1288EEBLL-10 or
// any 3.3 V 10 ns JEDEC 32-pin TSOP-II part), as one reusable block.
//
// While busy it owns the 65C02 bus the way the SoftCard bus-master mode does:
// BE low floats the CPU's A/D/RWB/SYNC, and the parent holds PHI2 low and RESB
// low (cpu_test.run = 0), so nothing else drives the bus.  The block drives
// A0-A15, D0-D7 and all five U11-only pads through src/sram_ctrl.v.
//
// Sequence: 16-pattern data walk at one physical address, a unique byte per
// physical address over the whole 128 KB, a full read-back compare, ~146 ms
// untouched, then the read-back again (retention).  done pulses high when the
// run completes; fail says whether any read mismatched; errors and tally[]
// say how many and on which data bit.  run high (re)starts after rst_n.
//
// Used by src/sram_test.v (bench tool, SPI reporting) and src/selftest.v
// (unattended self-test row).
`default_nettype none

module sram_check #(
    parameter [23:0] RET_CYCLES = 24'hFFFFFF   // sim shrinks the retention wait
) (
    input  wire        clk,            // clk_bus, 114.545 MHz
    input  wire        rst_n,
    input  wire        run,            // 1 (re)starts the check once it is idle
    inout  wire [15:0] a_bus,          // the CPU address bus
    inout  wire [7:0]  d_bus,          // the CPU data bus
    output wire        be,             // 0 while busy: float the 65C02
    output wire        a16,
    output wire        sram_a12,
    output wire        sram_ce,
    output wire        sram_oe,
    output wire        sram_we,
    output wire        busy,
    output reg  [2:0]  stage = 3'd1,    // 3'd1 = ST_DATA; literal because the
                                        // localparams below are not in scope here
    output reg         done  = 1'b0,
    output reg         fail  = 1'b0,
    output reg  [7:0]  errors = 8'd0,
    output wire [63:0] tally_p,        // {tally[7] ... tally[0]}, packed for ports
    output reg  [16:0] bad_addr = 17'd0,
    output reg  [7:0]  exp_b  = 8'd0,
    output reg  [7:0]  act_b  = 8'd0
);
    // ------------------------------------------------------------- sequencer
    localparam [2:0] ST_DATA = 3'd1, ST_WS = 3'd2, ST_RS = 3'd3,
                     ST_RETW = 3'd4, ST_RETR = 3'd5, ST_DONE = 3'd6;
    localparam [1:0] T_IDLE = 2'd0, T_REQ = 2'd1, T_WAIT = 2'd2;

    reg  [1:0]  ts       = T_IDLE;

    reg  [16:0] paddr    = 17'd0;      // sweep pointer
    reg  [4:0]  di       = 5'd0;       // DATA stage: 16 patterns, write+read each
    reg  [23:0] wait_cnt = 24'd0;
    reg         op_we    = 1'b0;
    reg         op_check = 1'b0;
    reg  [16:0] op_addr  = 17'd0;
    reg  [7:0]  op_wdata = 8'd0;
    reg  [7:0]  op_exp   = 8'd0;
    reg         a_oe     = 1'b0;
    reg         captured = 1'b0;
    reg  [7:0]  tally [0:7];            // mismatches per data bit (saturating)
    wire [15:0] sram_a_bus;

    assign tally_p = {tally[7], tally[6], tally[5], tally[4],
                      tally[3], tally[2], tally[1], tally[0]};

    wire        ctrl_ack, ctrl_busy;
    wire [7:0]  ctrl_rdata;
    wire        req = (ts == T_REQ) && run;

    assign busy = !done || ctrl_busy;

    // Pattern phase: even di writes the pattern, odd di reads the SAME pattern
    // back - both use di[4:1], so the read compares against what was written,
    // not the next pattern in the walk.
    wire [7:0] walk = di[4] ? ~(8'h01 << di[3:1]) : (8'h01 << di[3:1]);

    // every one of the 17 physical bits changes the byte, so any aliased or
    // stuck address line shows up as a mismatch at the earlier address
    function [7:0] pat;
        input [16:0] a;
        begin
            pat = a[7:0] ^ a[15:8]
                ^ {4{a[12]}} ^ {4{a[13]}} ^ {4{a[14]}} ^ {4{a[15]}} ^ {4{a[16]}};
        end
    endfunction

    initial begin
        tally[0] = 8'd0; tally[1] = 8'd0; tally[2] = 8'd0; tally[3] = 8'd0;
        tally[4] = 8'd0; tally[5] = 8'd0; tally[6] = 8'd0; tally[7] = 8'd0;
    end

    always @(posedge clk) if (rst_n && run) begin
        case (ts)
            T_IDLE: begin
                if (stage == ST_DONE) begin
                    done <= 1'b1;
                    a_oe <= 1'b0;              // hand the bus back to the CPU
                end else if (stage == ST_RETW) begin
                    wait_cnt <= wait_cnt + 24'd1;      // no bus cycles: untouched
                    if (wait_cnt == RET_CYCLES - 24'd1) begin
                        wait_cnt <= 24'd0;
                        paddr    <= 17'd0;
                        stage    <= ST_RETR;
                    end
                end else begin
                    op_we    <= 1'b0;
                    op_check <= 1'b0;
                    if (stage == ST_DATA) begin
                        op_addr  <= 17'h12345;
                        op_we    <= ~di[0];            // even op: write, odd: read
                        op_wdata <= walk;
                        op_exp   <= walk;
                        op_check <= 1'b1;
                    end else if (stage == ST_WS) begin
                        op_addr  <= paddr;
                        op_we    <= 1'b1;
                        op_wdata <= pat(paddr);
                    end else begin                     // ST_RS / ST_RETR
                        op_addr  <= paddr;
                        op_exp   <= pat(paddr);
                        op_check <= 1'b1;
                    end
                    a_oe <= 1'b1;                      // the bus is ours from here
                    ts <= T_REQ;
                end
            end
            T_REQ: ts <= T_WAIT;
            T_WAIT: if (ctrl_ack) begin
                if (op_check && !op_we && ctrl_rdata != op_exp) begin
                    fail <= 1'b1;
                    if (errors != 8'hFF) errors <= errors + 8'd1;
                    if (!captured) begin
                        captured <= 1'b1;
                        bad_addr <= op_addr;
                        exp_b    <= op_exp;
                        act_b    <= ctrl_rdata;
                    end
                    // unrolled on purpose: a module-scope loop variable shared
                    // with the initial block is not something to hand synthesis
                    if (ctrl_rdata[0] != op_exp[0] && tally[0] != 8'hFF) tally[0] <= tally[0] + 8'd1;
                    if (ctrl_rdata[1] != op_exp[1] && tally[1] != 8'hFF) tally[1] <= tally[1] + 8'd1;
                    if (ctrl_rdata[2] != op_exp[2] && tally[2] != 8'hFF) tally[2] <= tally[2] + 8'd1;
                    if (ctrl_rdata[3] != op_exp[3] && tally[3] != 8'hFF) tally[3] <= tally[3] + 8'd1;
                    if (ctrl_rdata[4] != op_exp[4] && tally[4] != 8'hFF) tally[4] <= tally[4] + 8'd1;
                    if (ctrl_rdata[5] != op_exp[5] && tally[5] != 8'hFF) tally[5] <= tally[5] + 8'd1;
                    if (ctrl_rdata[6] != op_exp[6] && tally[6] != 8'hFF) tally[6] <= tally[6] + 8'd1;
                    if (ctrl_rdata[7] != op_exp[7] && tally[7] != 8'hFF) tally[7] <= tally[7] + 8'd1;
                end
                if (stage == ST_DATA) begin
                    di <= di + 5'd1;
                    if (di == 5'd31) begin
                        stage <= ST_WS;
                        paddr <= 17'd0;
                    end
                end else begin                          // WS / RS / RETR sweeps
                    paddr <= paddr + 17'd1;
                    if (&paddr) begin                   // wrapped past 131071
                        if (stage == ST_WS)        stage <= ST_RS;
                        else if (stage == ST_RS)   stage <= ST_RETW;
                        else                       stage <= ST_DONE;
                    end
                end
                ts <= T_IDLE;
            end
            default: ts <= T_IDLE;
        endcase
    end

    // ------------------------------------------------------------- the part
    sram_ctrl u_ctrl (
        .clk(clk), .rst_n(rst_n && run), .req(req), .we(op_we), .addr(op_addr),
        .wdata(op_wdata), .ack(ctrl_ack), .rdata(ctrl_rdata), .busy(ctrl_busy),
        .sram_a(sram_a_bus), .sram_a12(sram_a12), .sram_a16(a16),
        .sram_d(d_bus), .sram_ce_n(sram_ce), .sram_oe_n(sram_oe), .sram_we_n(sram_we)
    );
    assign a_bus = a_oe ? sram_a_bus : 16'bz;
    assign be    = a_oe ? 1'b0 : 1'b1;   // float the 65C02 whenever we might drive
endmodule

`default_nettype wire
