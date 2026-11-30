// DDR3 memory tester for Tang Primer 20K SOM (H5TQ1G63EFR, 128 MB x16 DDR3-800).
//
// Generates the 398.25 MHz memory clock via rPLL (27 MHz * 59 / 4), manages IP
// reset sequencing, and interfaces with Gowin's DDR3 Memory Interface IP.
//
// Once the IP finishes calibration (init_calib_complete), executes an automated
// hardware memory test:
//   1. Burst pattern writes across 8 banks (bank 0..7) with unique bank & word data
//   2. Readback and verification of all 8 banks (64 words total)
//   3. Byte-masked write to verify DDR3 byte-enable mask lines (word 3 overwritten)
//   4. Readback to verify masked write landed and surrounding words were preserved
//
// Status outputs are synchronised to the clk domain.
`timescale 1ns / 1ps
`default_nettype none

module ddr3_tester (
    input  wire        clk,            // 27 MHz SOM oscillator (ball H11)
    input  wire        rst_n,          // active-low reset
    output wire        calib_done,     // DDR3 PHY calibration complete
    output wire        test_pass,      // Memory test passed with 0 errors
    output wire        test_fail,      // Memory test detected mismatch
    output wire        test_done,      // Memory test finished
    output reg  [7:0]  err_cnt = 8'd0, // Mismatched word count
    output wire [31:0] diag,           // Diagnostic telemetry

    // DDR3 physical pins on Tang Primer 20K SOM
    inout  wire [15:0] DDR3_DQ,
    inout  wire [1:0]  DDR3_DQS,
    inout  wire [1:0]  DDR3_DQS_n,
    output wire [13:0] DDR3_A,
    output wire [2:0]  DDR3_BA,
    output wire        DDR3_nCS,
    output wire        DDR3_nRAS,
    output wire        DDR3_nCAS,
    output wire        DDR3_nWE,
    output wire        DDR3_CK,
    output wire        DDR3_CK_n,
    output wire        DDR3_CKE,
    output wire        DDR3_nRESET,
    output wire        DDR3_ODT,
    output wire [1:0]  DDR3_DM
);
    `include "src/ddr3_defs.vh"

    // -------------------------------------------------------------------------
    // DDR3 Memory Clock: 27 MHz * 59 / 4 = 398.25 MHz (DDR3-800)
    // -------------------------------------------------------------------------
    wire ddr_memory_clk;
    wire ddr_lock;

    rPLL #(`DDR3_PLL_PARAMS) u_ddr_pll (
        .CLKIN(clk), .CLKOUT(ddr_memory_clk), .CLKOUTP(), .CLKOUTD(),
        .CLKOUTD3(), .LOCK(ddr_lock),
        .RESET(~rst_n), .RESET_P(1'b0), .CLKFB(1'b0),
        .FBDSEL(6'b0), .IDSEL(6'b0), .ODSEL(6'b0),
        .PSDA(4'b0), .DUTYDA(4'b0), .FDLY(4'b0)
    );

    // Reset hold counter: 128 cycles of 27 MHz after PLL lock before releasing IP
    reg [7:0] ip_rst_cnt = 8'd0;
    wire      ip_rst_n   = ip_rst_cnt[7];
    always @(posedge clk or negedge ddr_lock) begin
        if (!ddr_lock)
            ip_rst_cnt <= 8'd0;
        else if (!ip_rst_n)
            ip_rst_cnt <= ip_rst_cnt + 8'd1;
    end

    // -------------------------------------------------------------------------
    // DDR3 IP Native Interface
    // -------------------------------------------------------------------------
    wire         mclk;
    wire         m_calib;
    wire         m_cmd_ready;
    wire         m_wr_rdy;
    wire         m_rd_valid;
    wire [127:0] m_rd_data;

    reg          m_wr = 1'b0;
    reg  [25:0]  m_addr = 26'd0;
    reg  [127:0] m_wr_data = 128'd0;
    reg  [15:0]  m_mask = 16'h0000;

    localparam S_WAIT_CALIB = 3'd0,
               S_SETUP      = 3'd1,
               S_CMD        = 3'd2,
               S_WAIT_RD    = 3'd3,
               S_DONE       = 3'd4;

    reg [2:0]  state = S_WAIT_CALIB;
    reg [4:0]  step = 5'd0;         // 0..7 write banks, 8..15 read banks, 16 mask wr, 17 mask rd
    reg        m_pass = 1'b0;
    reg        m_fail = 1'b0;
    reg        m_done = 1'b0;
    reg [15:0] first_bad_word = 16'd0;

    wire m_cmd_en = (state == S_CMD) && m_cmd_ready && (!m_wr || m_wr_rdy);

    // Pattern generator for bank b and word w:
    function [15:0] gen_pat(input [2:0] b, input [2:0] w);
        gen_pat = 16'h5AA5 ^ ({13'd0, b} * 16'h1000) ^ ({13'd0, w} * 16'h0101);
    endfunction

    // 128-bit expected data for current step
    function [127:0] get_burst(input [4:0] s);
        integer j;
        begin
            get_burst = 128'd0;
            if (s <= 5'd7) begin
                // Bank write burst: unique data per word
                for (j = 0; j < 8; j = j + 1)
                    get_burst[16*j +: 16] = gen_pat(s[2:0], j[2:0]);
            end else if (s >= 5'd8 && s <= 5'd15) begin
                // Bank read expected: same pattern as written to that bank
                for (j = 0; j < 8; j = j + 1)
                    get_burst[16*j +: 16] = gen_pat(s[2:0], j[2:0]);
            end else if (s == 5'd16) begin
                // Masked write: only word 3 will land
                get_burst = {8{16'hC33C}};
            end else if (s == 5'd17) begin
                // Step 17 expected: word 3 changed to C33C, others preserved from bank 0
                for (j = 0; j < 8; j = j + 1)
                    get_burst[16*j +: 16] = (j == 3) ? 16'hC33C : gen_pat(3'd0, j[2:0]);
            end else begin
                // Step 18/19: Walking 1s/0s and alternating bit pattern
                get_burst = {16'hAAAA, 16'h5555, 16'hFFFD, 16'hFFFE,
                             16'h0008, 16'h0004, 16'h0002, 16'h0001};
            end
        end
    endfunction

    integer k;

    // Test sequencer running on IP user clock mclk (~100 MHz)
    always @(posedge mclk or negedge ip_rst_n) begin
        if (!ip_rst_n) begin
            state          <= S_WAIT_CALIB;
            step           <= 5'd0;
            m_wr           <= 1'b0;
            m_addr         <= 26'd0;
            m_wr_data      <= 128'd0;
            m_mask         <= 16'h0000;
            m_pass         <= 1'b0;
            m_fail         <= 1'b0;
            m_done         <= 1'b0;
            first_bad_word <= 16'd0;
            err_cnt        <= 8'd0;
        end else begin
            case (state)
                S_WAIT_CALIB: begin
                    if (m_calib) begin
                        step  <= 5'd0;
                        state <= S_SETUP;
                    end
                end

                S_SETUP: begin
                    if (step == 5'd20) begin
                        m_done <= 1'b1;
                        m_pass <= !m_fail;
                        state  <= S_DONE;
                    end else begin
                        if (step <= 5'd7) begin
                            // Write burst to bank step[2:0]
                            m_wr      <= 1'b1;
                            m_addr    <= {step[2:0], 23'd0};
                            m_wr_data <= get_burst(step);
                            m_mask    <= 16'h0000;
                        end else if (step <= 5'd15) begin
                            // Read burst from bank step[2:0]
                            m_wr   <= 1'b0;
                            m_addr <= {step[2:0], 23'd0};
                            m_mask <= 16'h0000;
                        end else if (step == 5'd16) begin
                            // Masked write to bank 0: word 3 only
                            m_wr      <= 1'b1;
                            m_addr    <= 26'd0;
                            m_wr_data <= get_burst(step);
                            m_mask    <= 16'hFF3F; // write only bytes 6,7 (word 3)
                        end else if (step == 5'd17) begin
                            // Read back bank 0 to verify mask
                            m_wr   <= 1'b0;
                            m_addr <= 26'd0;
                            m_mask <= 16'h0000;
                        end else if (step == 5'd18) begin
                            // Write walking 1s/0s pattern to Bank 1, Row 1
                            m_wr      <= 1'b1;
                            m_addr    <= {3'd1, 14'd1, 9'd0};
                            m_wr_data <= get_burst(step);
                            m_mask    <= 16'h0000;
                        end else begin
                            // Read back walking 1s/0s pattern from Bank 1, Row 1
                            m_wr   <= 1'b0;
                            m_addr <= {3'd1, 14'd1, 9'd0};
                            m_mask <= 16'h0000;
                        end
                        state <= S_CMD;
                    end
                end

                S_CMD: begin
                    if (m_cmd_en) begin
                        if (m_wr) begin
                            step  <= step + 5'd1;
                            state <= S_SETUP;
                        end else begin
                            state <= S_WAIT_RD;
                        end
                    end
                end

                S_WAIT_RD: begin
                    if (m_rd_valid) begin
                        // Compare read data against expected burst
                        if (m_rd_data != get_burst(step)) begin
                            m_fail <= 1'b1;
                            if (err_cnt != 8'hFF) err_cnt <= err_cnt + 8'd1;
                            if (first_bad_word == 16'd0)
                                first_bad_word <= m_rd_data[15:0];
                        end
                        step  <= step + 5'd1;
                        state <= S_SETUP;
                    end
                end

                S_DONE: begin
                    // Retain final pass/fail flags
                end

                default: state <= S_WAIT_CALIB;
            endcase
        end
    end

    // -------------------------------------------------------------------------
    // Gowin DDR3 Memory Interface IP Core
    // -------------------------------------------------------------------------
    DDR3_Memory_Interface_Top u_ddr3 (
        .clk(clk),
        .memory_clk(ddr_memory_clk),
        .pll_lock(ddr_lock),
        .rst_n(ip_rst_n),
        .app_burst_number(6'd0),
        .clk_out(mclk),
        .ddr_rst(),
        .init_calib_complete(m_calib),
        .cmd_ready(m_cmd_ready),
        .cmd(m_wr ? 3'd0 : 3'd1),
        .cmd_en(m_cmd_en),
        .addr(`DDR3_IP_ADDR(m_addr)),
        .wr_data_rdy(m_wr_rdy),
        .wr_data(m_wr_data),
        .wr_data_en(m_cmd_en && m_wr),
        .wr_data_end(m_cmd_en && m_wr),
        .wr_data_mask(m_mask),
        .rd_data(m_rd_data),
        .rd_data_valid(m_rd_valid),
        .rd_data_end(),
        .sr_req(1'b0), .ref_req(1'b0), .sr_ack(), .ref_ack(), .burst(1'b1),
        .O_ddr_addr(DDR3_A),
        .O_ddr_ba(DDR3_BA),
        .O_ddr_cs_n(DDR3_nCS),
        .O_ddr_ras_n(DDR3_nRAS),
        .O_ddr_cas_n(DDR3_nCAS),
        .O_ddr_we_n(DDR3_nWE),
        .O_ddr_clk(DDR3_CK),
        .O_ddr_clk_n(DDR3_CK_n),
        .O_ddr_cke(DDR3_CKE),
        .O_ddr_reset_n(DDR3_nRESET),
        .O_ddr_odt(DDR3_ODT),
        .O_ddr_dqm(DDR3_DM),
        .IO_ddr_dq(DDR3_DQ),
        .IO_ddr_dqs(DDR3_DQS),
        .IO_ddr_dqs_n(DDR3_DQS_n)
    );

    // -------------------------------------------------------------------------
    // Synchronise status to clk domain
    // -------------------------------------------------------------------------
    reg [1:0] calib_sync = 2'd0;
    reg [1:0] pass_sync  = 2'd0;
    reg [1:0] fail_sync  = 2'd0;
    reg [1:0] done_sync  = 2'd0;

    always @(posedge clk) begin
        calib_sync <= {calib_sync[0], m_calib};
        pass_sync  <= {pass_sync[0], m_pass};
        fail_sync  <= {fail_sync[0], m_fail};
        done_sync  <= {done_sync[0], m_done};
    end

    assign calib_done = calib_sync[1];
    assign test_pass  = pass_sync[1];
    assign test_fail  = fail_sync[1];
    assign test_done  = done_sync[1];

    assign diag = {8'hD3, 1'b0, state, m_calib, m_pass, m_fail, m_done, first_bad_word};

endmodule
`default_nettype wire
