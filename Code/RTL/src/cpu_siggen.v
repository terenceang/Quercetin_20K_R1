// cpu_siggen.v - scope test signals on the empty CPU socket U12 (PLCC-44) and
// the unfitted SRAM U11 pads (PRD 18.2 decision 27: U11 stays empty).
// Only for an empty U12: A, D, RWB and SYNC are 65C02 outputs.
//   Mode 0: OFF (all outputs tri-stated Hi-Z on boot for safety)
//   Mode 1: a square wave per pin (frequencies in Documents/Guides/SELFTEST.md)
//   Mode 2: walking 1, 50 ms per CPU line (32 lines, 1.6 s round)
//   Mode 3: all high (3.3 V)
//   Mode 4: all low
// `next` (one clk27 pulse, the debounced RESET button) steps the mode 0..4.
`default_nettype none

module cpu_siggen (
    input  wire        clk27,
    input  wire        rst_n,
    input  wire        next,
    output reg  [2:0]  mode = 3'd0,
    output wire [15:0] a,
    output wire [7:0]  d,
    output wire        phi2, rwb, be, resb, rdy, irqb, nmib, sync,
    output wire        a16, sram_a12, sram_ce, sram_oe, sram_we
);
    always @(posedge clk27)
        if (!rst_n) mode <= 3'd0;
        else if (next) mode <= (mode == 3'd4) ? 3'd0 : mode + 3'd1;

    // Mode 0: four base squares from clk27 (27 MHz / 27, 90, 72, 80), each
    // feeding a binary divider for the lower frequencies.
    wire phi2_q, phi2_t, d_q, d_t, al_q, al_t, ah_q, ah_t;
    siggen_div #(27) u_phi2 (.clk(clk27), .q(phi2_q), .tick(phi2_t));   // 1 MHz
    siggen_div #(90) u_d    (.clk(clk27), .q(d_q),    .tick(d_t));      // 300 kHz
    siggen_div #(72) u_al   (.clk(clk27), .q(al_q),   .tick(al_t));     // 375 kHz
    siggen_div #(80) u_ah   (.clk(clk27), .q(ah_q),   .tick(ah_t));     // 337.5 kHz

    reg [6:0]  ctrl_div = 7'd0, d_div = 7'd0, al_div = 7'd0;
    reg [11:0] ah_div = 12'd0;
    always @(posedge clk27) begin
        if (phi2_t) ctrl_div <= ctrl_div + 7'd1;
        if (d_t)    d_div    <= d_div + 7'd1;
        if (al_t)   al_div   <= al_div + 7'd1;
        if (ah_t)   ah_div   <= ah_div + 12'd1;
    end

    // Mode 1: walking 1 over the 32 CPU lines (bit order as `pins` below).
    reg [20:0] walk_t = 21'd0;
    reg [4:0]  walk_i = 5'd0;
    always @(posedge clk27)
        if (!rst_n) begin
            walk_t <= 21'd0;
            walk_i <= 5'd0;
        end else if (walk_t == 21'd1349999) begin  // 50 ms
            walk_t <= 21'd0;
            walk_i <= walk_i + 5'd1;
        end else walk_t <= walk_t + 21'd1;

    // All 37 pins as one vector: SRAM pads, control (sync..rwb), PHI2, D, A.
    wire [36:0] m1 = {ah_div[11:7], ctrl_div, phi2_q, d_div, d_q, ah_div[6:0], ah_q, al_div, al_q};
    wire [36:0] m2 = {5'd0, 32'd1 << walk_i};
    wire [36:0] pins = (mode == 3'd1) ? m1 : (mode == 3'd2) ? m2 : {37{mode == 3'd3}};
    wire        oe   = (mode != 3'd0);
    assign {sram_we, sram_oe, sram_ce, sram_a12, a16,
            sync, nmib, irqb, rdy, resb, be, rwb, phi2, d, a} = oe ? pins : 37'bz;
endmodule

// Square wave at clk / N (high from count N-1 to (N-1)/2) and a one-clock
// tick per period.
module siggen_div #(parameter N = 2) (
    input  wire clk,
    output reg  q = 1'b0,
    output wire tick
);
    reg [6:0] c = 7'd0;
    assign tick = c == N - 1;
    always @(posedge clk) begin
        c <= tick ? 7'd0 : c + 7'd1;
        if (tick) q <= 1'b1;
        else if (c == (N - 1) / 2) q <= 1'b0;
    end
endmodule
`default_nettype wire
