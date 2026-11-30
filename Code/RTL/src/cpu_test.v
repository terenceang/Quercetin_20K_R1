// Self-test CPU test: runs the fitted W65C02S at 1.023 MHz against a test
// program (tools/gen_cpu_test_rom.py -> src/cpu_test_rom.hex) served from
// the FPGA: ROM at $FF00-$FFFF, 1 KB RAM at $0000-$03FF, reads elsewhere $00.
//   done     the program wrote its result to $C000
//   prog_ok  the result was $AA (its own data-bus, RAM, ALU, stack and
//            65C02-only checks passed)
//   addr_ok  every walking-1 write (k to $0001 << k, k = 0..15) arrived
//   vec      the CPU read its reset vector ($FFFC): it is clocked and out of reset
//   pc_max   the highest program byte read ($FF00 + pc_max, below the vectors):
//            how far a CPU that never finishes got
//   dbg      {1'b0, walk writes in order (0-16), NMI vector read, IRQ/BRK vector
//            read, data and address of the first write that broke the walk order,
//            walking-1 writes seen, pc_max}: for the console
// With no CPU fitted nothing writes $C000, so done stays low.
//
// Bus cycle as src/a2_bus.v at 1.023 MHz: 56 clk ticks per PHI2 phase; the
// address and RWB are taken at the last low tick (tADS <= 40 ns), the FPGA
// drives D for reads from rise + 1 to fall + 2, write data is taken at the fall.
`default_nettype none

module cpu_test (
    input  wire        clk,            // clk_bus, 114.545 MHz
    input  wire        run,            // 0 holds RESB low
    input  wire [15:0] a,
    input  wire [7:0]  d_in,
    output reg  [7:0]  d_out = 8'h00,
    output reg         d_oe = 1'b0,
    input  wire        rwb,
    output reg         phi2 = 1'b0,
    output reg         resb = 1'b0,
    output reg         done = 1'b0,
    output reg         prog_ok = 1'b0,
    output wire        addr_ok,
    output reg         vec = 1'b0,
    output reg  [7:0]  pc_max = 8'h00,
    output wire [55:0] dbg
);
    reg [7:0] rom [0:255];
    initial $readmemh("src/cpu_test_rom.hex", rom);
    reg [7:0] ram [0:1023];

    reg  [5:0]  cnt = 6'd0;
    reg  [15:0] a_q = 16'h0000;
    reg         rd_q = 1'b1;
    reg  [15:0] seen = 16'h0000;
    reg  [7:0]  rom_q = 8'h00, ram_q = 8'h00;
    wire        last = (cnt == 6'd55);
    wire        is_rom = (a_q[15:8] == 8'hFF);
    wire        is_ram = (a_q[15:10] == 6'd0);
    reg  [15:0] wa = 16'h0000;
    reg  [7:0]  wd = 8'h00;
    reg  [1:0]  ivec = 2'b00;
    reg  [2:0]  rst_n = 3'd0;              // PHI2 cycles since run rose, stops at 4
    reg  [4:0]  wn = 5'd0;                 // walk writes so far in the expected order
    assign addr_ok = &seen;
    assign dbg = {1'b0, wn, ivec, wd, wa, seen, pc_max};

    integer k;
    always @(posedge clk) begin
        rom_q <= rom[a_q[7:0]];
        ram_q <= ram[a_q[9:0]];
        d_out <= is_rom ? rom_q : is_ram ? ram_q : 8'h00;
        // RESB stays low for the first PHI2 cycles after run rises: the clock is
        // held still while run is low, and the W65C02S needs RESB low for at
        // least two clock cycles (datasheet) before it will take the reset.
        resb  <= run && rst_n[2];
        if (!run) rst_n <= 3'd0;
        else if (phi2 && last && !rst_n[2]) rst_n <= rst_n + 3'd1;
        cnt   <= last ? 6'd0 : cnt + 6'd1;
        if (last) phi2 <= run ? ~phi2 : 1'b0;   // run low: hold the clock still too
        if (!phi2 && last) begin               // address valid: next phase is the data phase
            a_q  <= a;
            rd_q <= rwb;
        end
        if (phi2 && cnt == 6'd0) d_oe <= rd_q;
        if (!phi2 && cnt == 6'd1) d_oe <= 1'b0;
        if (phi2 && last && rd_q && resb && a_q == 16'hFFFC) vec <= 1'b1;
        if (phi2 && last && rd_q && resb && a_q == 16'hFFFA) ivec[1] <= 1'b1;
        if (phi2 && last && rd_q && resb && a_q == 16'hFFFE) ivec[0] <= 1'b1;
        if (phi2 && last && rd_q && resb && is_rom && a_q[7:0] < 8'hFA && a_q[7:0] > pc_max) pc_max <= a_q[7:0];
        if (phi2 && last && !rd_q && resb) begin   // a write ends
            if (is_ram) ram[a_q[9:0]] <= d_in;
            if (!wn[4]) begin
                if (a_q == (16'h0001 << wn[3:0]) && d_in == {4'd0, wn[3:0]}) wn <= wn + 5'd1;
                else if (wa == 16'h0000) begin wa <= a_q; wd <= d_in; end
            end
            for (k = 0; k < 16; k = k + 1)
                if (a_q == (16'h0001 << k) && d_in == k) seen[k] <= 1'b1;
            if (a_q == 16'hC000) begin
                done    <= 1'b1;
                prog_ok <= (d_in == 8'hAA);
            end
        end
        if (!run) begin
            done <= 1'b0; prog_ok <= 1'b0; seen <= 16'h0000; vec <= 1'b0; pc_max <= 8'h00;
            wa <= 16'h0000; wd <= 8'h00; ivec <= 2'b00; wn <= 5'd0;
            d_oe <= 1'b0;              // another master may own the bus while we are off
        end
    end
endmodule
`default_nettype wire
