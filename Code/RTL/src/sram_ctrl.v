// sram_ctrl.v - single-port controller for the external 128K x 8 SRAM U11
// (IS61WV1288EEBLL-10 or any 3.3 V 10 ns JEDEC 32-pin TSOP-II part).
//
// clk_bus runs at 114.545 MHz (8.73 ns), so ONE cycle is shorter than the
// part's 10 ns access time: every access takes 5 cycles (43.6 ns).
//   IDLE  wait for a req pulse
//   ADDR  drive the address, assert CE# (and OE# for a read, or the data for
//         a write); one full cycle of address setup before any strobe
//   ACC   2 cycles: WE# low for a write (17.5 ns pulse, tWP >= 8 ns for the
//         10 ns part), OE# low for a read
//   CAP   read: rdata <= pad, sampled 3 cycles (26 ns) after the address
//         changed - comfortable against the 10 ns access plus pad delays.
//         write: data held one more cycle (8.7 ns) past the WE# rise
//   ACK   CE# high (deselect), ack pulses one cycle; rdata is valid on ack
//
// `addr` is the PHYSICAL SRAM address, already scrambled and banked exactly
// as the board wires it (PRD 2.2.2.1): {addr[16] = A16 bank select,
// addr[12] = SRAM_A12 language-card remap, addr[15:13] and addr[11:0] = the
// shared CPU address lines}.  The CPU's A12 never reaches U11, so the caller
// supplies the remapped SRAM_A12 bit itself.
`default_nettype none

module sram_ctrl (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        req,          // one-cycle pulse while idle starts an access
    input  wire        we,           // 1 = write
    input  wire [16:0] addr,         // physical address, see header
    input  wire [7:0]  wdata,
    output wire        ack,          // one-cycle pulse; rdata valid on it
    output reg  [7:0]  rdata = 8'd0,
    output wire        busy,
    output reg  [15:0] sram_a = 16'h0000,
    output reg         sram_a12 = 1'b0,
    output reg         sram_a16 = 1'b0,
    inout  wire [7:0]  sram_d,
    output reg         sram_ce_n = 1'b1,
    output reg         sram_oe_n = 1'b1,
    output reg         sram_we_n = 1'b1
);
    localparam [2:0] IDLE = 3'd0, ADDR = 3'd1, ACC = 3'd2, CAP = 3'd3, ACK = 3'd4;

    reg [2:0] st    = IDLE;
    reg       we_q  = 1'b0;
    reg [1:0] acc_i = 2'd0;
    reg [7:0] dout  = 8'd0;
    reg       d_oe  = 1'b0;

    assign sram_d = d_oe ? dout : 8'bz;
    assign busy   = (st != IDLE);
    assign ack    = (st == ACK);

    always @(posedge clk) begin
        if (!rst_n) begin
            st        <= IDLE;
            d_oe      <= 1'b0;
            sram_ce_n <= 1'b1;
            sram_oe_n <= 1'b1;
            sram_we_n <= 1'b1;
        end else begin
            case (st)
                IDLE: if (req) begin
                    sram_a    <= addr[15:0];
                    sram_a12  <= addr[12];
                    sram_a16  <= addr[16];
                    we_q      <= we;
                    dout      <= wdata;
                    d_oe      <= we;
                    sram_ce_n <= 1'b0;
                    sram_oe_n <= we;       // read: OE# low with CE#; write: high
                    sram_we_n <= 1'b1;
                    st        <= ADDR;
                end
                ADDR: begin                // address/CE# have had one full cycle
                    acc_i     <= 2'd0;
                    sram_we_n <= we_q ? 1'b0 : 1'b1;
                    st        <= ACC;
                end
                ACC: begin
                    acc_i <= acc_i + 2'd1;
                    if (acc_i == 2'd1) begin
                        if (we_q) begin
                            sram_we_n <= 1'b1;          // 2-cycle write pulse
                        end else begin
                            rdata    <= sram_d;         // 26 ns after the address
                        end
                        st <= CAP;
                    end
                end
                CAP: begin                 // write: hold data past the WE# rise
                    d_oe      <= 1'b0;
                    sram_ce_n <= 1'b1;
                    sram_oe_n <= 1'b1;
                    st        <= ACK;
                end
                ACK: st <= IDLE;
                default: st <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
