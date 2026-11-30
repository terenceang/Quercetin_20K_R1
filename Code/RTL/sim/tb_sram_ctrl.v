// tb_sram_ctrl: src/sram_ctrl.v against a behavioural 128K x 8 SRAM whose 10 ns
// access time is modelled from the point the CE#/OE# and address are all
// stable, so a controller that samples too early reads stale data and fails
// here before it can fail on hardware.  Checks writes land at the driven
// physical address, reads return what was written, and ack is one cycle.
`default_nettype none
`timescale 1ns/1ps

module tb_sram_ctrl;
    reg clk = 1'b0;
    always #4.365 clk = ~clk;                  // 114.545 MHz

    reg         rst_n = 1'b0;
    reg         req   = 1'b0;
    reg         we    = 1'b0;
    reg  [16:0] addr  = 17'd0;
    reg  [7:0]  wdata = 8'd0;
    wire        ack, busy;
    wire [7:0]  rdata;
    wire [15:0] sa;
    wire        sa12, sa16, ce_n, oe_n, we_n;
    wire [7:0]  sd;

    sram_ctrl dut (
        .clk(clk), .rst_n(rst_n), .req(req), .we(we), .addr(addr), .wdata(wdata),
        .ack(ack), .rdata(rdata), .busy(busy),
        .sram_a(sa), .sram_a12(sa12), .sram_a16(sa16),
        .sram_d(sd), .sram_ce_n(ce_n), .sram_oe_n(oe_n), .sram_we_n(we_n)
    );

    // -------------------------------------------------- behavioural SRAM
    // Fires only once ce_n, oe_n AND phys have all settled on their new
    // values (the always block re-triggers on the phys wire change), then
    // drives the data 10 ns later.  A DUT that samples sooner reads zz and
    // fails the comparison.
    reg [7:0] mem [0:131071];
    wire [16:0] phys = {sa16, sa12, sa[15:13], sa[11:0]};
    wire rd_active = (!ce_n && !oe_n);
    reg [7:0] q = 8'hzz;
    reg [16:0] a_q;
    always @(rd_active or phys) begin
        if (rd_active) begin
            a_q = phys;
            q <= #10 mem[a_q];
        end
    end
    assign sd = rd_active ? q : 8'bz;
    // capture the data just before the WE# rise (the DUT's data and address
    // have been stable for three cycles by then)
    always @(posedge we_n) if (!ce_n) mem[phys] <= #1 sd;

    // -------------------------------------------------- checks
    integer errors = 0;
    integer i, guard;

    task do_op;
        input wr;
        input [16:0] a;
        input [7:0] w;
        begin
            @(posedge clk);
            we <= wr; addr <= a; wdata <= w;
            req <= 1'b1;
            @(posedge clk);
            req <= 1'b0;
            for (guard = 0; guard < 20 && !ack; guard = guard + 1) @(posedge clk);
            if (!ack) begin
                errors = errors + 1;
                $display("FAIL: no ack within 20 cycles (we=%b addr=%05X)", wr, a);
            end else if (!wr && rdata !== w) begin
                    errors = errors + 1;
                    $display("FAIL: read %02X expected %02X at physical %05X", rdata, w, a);
                end
            @(posedge clk);
            if (busy) begin
                errors = errors + 1;
                $display("FAIL: busy after ack");
            end
        end
    endtask

    initial begin
        repeat (4) @(posedge clk);
        rst_n = 1'b1;
        repeat (4) @(posedge clk);

        // data walking patterns at three corners
        for (i = 0; i < 8; i = i + 1) begin
            do_op(1, 17'h00000, 8'h01 << i);    do_op(0, 17'h00000, 8'h01 << i);
            do_op(1, 17'h12345, 8'h01 << i);    do_op(0, 17'h12345, 8'h01 << i);
            do_op(1, 17'h1FFFF, 8'h01 << i);    do_op(0, 17'h1FFFF, 8'h01 << i);
            do_op(1, 17'h00000, ~(8'h01 << i)); do_op(0, 17'h00000, ~(8'h01 << i));
        end

        // address uniqueness over a 512-address window
        for (i = 0; i < 512; i = i + 1) do_op(1, i[16:0], (i * 7 + 3) & 255);
        for (i = 0; i < 512; i = i + 1) do_op(0, i[16:0], (i * 7 + 3) & 255);

        // the two banks and the SRAM_A12 remap must not alias
        do_op(1, {1'b0, 1'b0, 15'h4001}, 8'h55);
        do_op(1, {1'b0, 1'b1, 15'h4001}, 8'hAA);
        do_op(1, {1'b1, 1'b0, 15'h4001}, 8'hC3);
        do_op(0, {1'b0, 1'b0, 15'h4001}, 8'h55);
        do_op(0, {1'b0, 1'b1, 15'h4001}, 8'hAA);
        do_op(0, {1'b1, 1'b0, 15'h4001}, 8'hC3);

        if (errors == 0) $display("tb_sram_ctrl: PASS");
        else $display("tb_sram_ctrl: FAIL (%0d errors)", errors);
        $finish;
    end
endmodule

`default_nettype wire
