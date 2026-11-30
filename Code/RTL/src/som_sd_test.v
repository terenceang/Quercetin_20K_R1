// ============================================================================
// som_sd_test.v: Sipeed Tang Primer 20K SOM MicroSD Slot (J2) Hardware Tester
// ============================================================================
// Performs full hardware validation of the secondary microSD socket (J2)
// located on the underside of the Tang Primer 20K core module:
//   - Bank 2 LVCMOS33 I/O pins:
//       CLK  (N10), CMD (R14), DAT0/MISO (M8), DAT1 (M7),
//       DAT2 (M10), DAT3/CS# (N11), CD# (D15)
//   - Fully automated state machine:
//       1. Card detect debouncing (D15 active-low to GND)
//       2. 20 ms power stabilization delay
//       3. 160 dummy clock cycles (20 bytes 0xFF) with CS# deasserted
//       4. CMD0 (Reset to SPI mode) with proper CS assertions
//       5. Post-command bus clocking & CS de-assertion after every transaction
//       6. CMD8 (Voltage check / V2+ detection, echo pattern 0xAA)
//       7. ACMD41 loop (CMD55 + ACMD41 with HCS=1 for V2, HCS=0 for V1)
//       8. CMD58 (Read OCR: verify voltage window & SDHC/SDXC capacity flag)
//       9. CMD16 (Set block length to 512 bytes)
//      10. CMD17 (Read Sector 0 MBR)
//      11. Verifies Sector 0 partition signature (0x55AA at bytes 510..511)
// ============================================================================

`default_nettype none

module som_sd_test #(
    parameter FAST_SIM = 0
) (
    input  wire        clk,       // SOM 27 MHz clock
    input  wire        rst_n,     // Active-low reset
    // MicroSD physical interface
    output reg         sd_sck,    // N10
    output reg         sd_mosi,   // R14
    input  wire        sd_miso,   // M8
    output reg         sd_cs_n,   // N11
    input  wire        sd_cd_n,   // D15 (card detect, active-low)
    // Status output:
    // [0] : card_present (1 = card detected, sd_cd_n == 0)
    // [1] : init_done    (1 = card initialization attempt complete)
    // [2] : init_pass    (1 = card initialized into SPI mode successfully)
    // [3] : read_done    (1 = sector 0 read attempt complete)
    // [4] : read_pass    (1 = sector 0 read succeeded and 0x55AA verified)
    // [5] : is_sdhc      (1 = SDHC/SDXC card, 0 = SDSC)
    // [7:6]: error code  (00: OK, 01: CMD0 fail, 10: ACMD41 fail, 11: Read fail)
    output wire [7:0]  status
);

    // ------------------------------------------------------------------------
    // Clock divider parameters for ~397 kHz SPI clock (27 MHz / 68)
    // In FAST_SIM: divide by 4 (~6.75 MHz)
    // ------------------------------------------------------------------------
    localparam [6:0] DIV_MAX = FAST_SIM ? 7'd3 : 7'd67;
    localparam [6:0] DIV_MID = FAST_SIM ? 7'd1 : 7'd33;

    reg [6:0] clk_div = 7'd0;

    // ------------------------------------------------------------------------
    // Card Detect Synchronizer & Debouncer (~20 ms = 540,000 cycles @ 27 MHz)
    // ------------------------------------------------------------------------
    localparam [19:0] DEBOUNCE_MAX = FAST_SIM ? 20'd16 : 20'd540000;

    reg [1:0]  cd_sync = 2'b11;
    reg [19:0] cd_cnt = 20'd0;
    reg        card_present = 1'b0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cd_sync      <= 2'b11;
            cd_cnt       <= 20'd0;
            card_present <= 1'b0;
        end else begin
            cd_sync <= {cd_sync[0], sd_cd_n};
            // 0 = inserted (active-low switch to GND)
            if (cd_sync[1] == 1'b0) begin
                if (cd_cnt < DEBOUNCE_MAX)
                    cd_cnt <= cd_cnt + 20'd1;
                else
                    card_present <= 1'b1;
            end else begin
                cd_cnt       <= 20'd0;
                card_present <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------------
    // Byte-Level SPI Transceiver (Mode 0: SCK idles 0, sample rise, shift fall)
    // ------------------------------------------------------------------------
    reg        tx_start = 1'b0;
    reg [7:0]  tx_data = 8'hFF;
    reg [7:0]  tx_shift = 8'hFF;
    reg [7:0]  rx_shift = 8'hFF;
    reg [7:0]  rx_byte = 8'hFF;
    reg [3:0]  bit_cnt = 4'd0;
    reg        spi_busy = 1'b0;
    reg        byte_done = 1'b0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sd_sck    <= 1'b0;
            sd_mosi   <= 1'b1;
            clk_div   <= 7'd0;
            tx_shift  <= 8'hFF;
            rx_shift  <= 8'hFF;
            rx_byte   <= 8'hFF;
            bit_cnt   <= 4'd0;
            spi_busy  <= 1'b0;
            byte_done <= 1'b0;
        end else begin
            byte_done <= 1'b0;
            if (!spi_busy) begin
                sd_sck  <= 1'b0;
                clk_div <= 7'd0;
                if (tx_start) begin
                    spi_busy <= 1'b1;
                    tx_shift <= {tx_data[6:0], 1'b1};
                    sd_mosi  <= tx_data[7];
                    bit_cnt  <= 4'd0;
                end
            end else begin
                if (clk_div == DIV_MAX) begin
                    clk_div <= 7'd0;
                    // Full period: SCK falling edge
                    sd_sck <= 1'b0;
                    if (bit_cnt == 4'd7) begin
                        spi_busy  <= 1'b0;
                        byte_done <= 1'b1;
                        rx_byte   <= rx_shift;
                    end else begin
                        bit_cnt  <= bit_cnt + 4'd1;
                        sd_mosi  <= tx_shift[7];
                        tx_shift <= {tx_shift[6:0], 1'b1};
                    end
                end else begin
                    clk_div <= clk_div + 7'd1;
                    if (clk_div == DIV_MID) begin
                        // Half period: SCK rising edge
                        sd_sck   <= 1'b1;
                        rx_shift <= {rx_shift[6:0], sd_miso};
                    end
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // SD Card Initialization & Block Read FSM
    // ------------------------------------------------------------------------
    localparam S_IDLE        = 4'd0;
    localparam S_POWER_WAIT  = 4'd1;
    localparam S_DUMMY_CLK   = 4'd2;
    localparam S_SEND_CMD    = 4'd3;
    localparam S_RECV_RESP   = 4'd4;
    localparam S_RECV_EXTRA  = 4'd5;
    localparam S_POST_CMD    = 4'd6;
    localparam S_ACMD_WAIT   = 4'd7;
    localparam S_READ_WAIT   = 4'd8;
    localparam S_READ_DATA   = 4'd9;
    localparam S_READ_CRC    = 4'd10;
    localparam S_DONE        = 4'd11;
    localparam S_FAIL        = 4'd12;

    localparam ACT_NEXT_CMD   = 2'd0;
    localparam ACT_ACMD_WAIT  = 2'd1;
    localparam ACT_RETRY_CMD0 = 2'd2;

    reg [3:0]  state = S_IDLE;
    reg [1:0]  post_action = ACT_NEXT_CMD;
    reg [4:0]  next_cmd = 5'd0;
    reg [19:0] wait_cnt = 20'd0;
    reg [4:0]  cmd_idx = 5'd0;
    reg [47:0] cmd_buf = 48'd0;
    reg [3:0]  cmd_byte_cnt = 4'd0;
    reg [7:0]  resp_timeout = 8'd0;
    reg [11:0] retry_cnt = 12'd0;
    reg [3:0]  extra_cnt = 4'd0;
    reg [9:0]  data_byte_cnt = 10'd0;
    reg [7:0]  sig_lo = 8'd0;
    reg [7:0]  sig_hi = 8'd0;

    // Status registers
    reg        init_done = 1'b0;
    reg        init_pass = 1'b0;
    reg        read_done = 1'b0;
    reg        read_pass = 1'b0;
    reg        is_sdhc = 1'b0;
    reg        is_v2 = 1'b0;
    reg [1:0]  err_code = 2'b00;

    assign status = {err_code, is_sdhc, read_pass, read_done, init_pass, init_done, card_present};

    // Command Identifiers
    localparam CMD_CMD0   = 5'd0;
    localparam CMD_CMD8   = 5'd1;
    localparam CMD_CMD55  = 5'd2;
    localparam CMD_ACMD41 = 5'd3;
    localparam CMD_CMD58  = 5'd4;
    localparam CMD_CMD16  = 5'd5;
    localparam CMD_CMD17  = 5'd6;

    // Precomputed Command frames {Command Byte, 4-byte Arg, CRC7+endbit}:
    function [47:0] get_cmd_frame;
        input [4:0] id;
        input       v2;
        case (id)
            CMD_CMD0:   get_cmd_frame = 48'h40_00_00_00_00_95; // CMD0: arg 0, CRC 0x95
            CMD_CMD8:   get_cmd_frame = 48'h48_00_00_01_AA_87; // CMD8: 2.7-3.6V, pattern 0xAA, CRC 0x87
            CMD_CMD55:  get_cmd_frame = 48'h77_00_00_00_00_65; // CMD55: arg 0, CRC 0x65
            CMD_ACMD41: get_cmd_frame = v2 ? 48'h69_40_00_00_00_77  // ACMD41: HCS=1, CRC 0x77
                                           : 48'h69_00_00_00_00_E5; // ACMD41: HCS=0, CRC 0xE5
            CMD_CMD58:  get_cmd_frame = 48'h7A_00_00_00_00_FD; // CMD58: read OCR
            CMD_CMD16:  get_cmd_frame = 48'h50_00_00_02_00_15; // CMD16: 512 bytes
            CMD_CMD17:  get_cmd_frame = 48'h51_00_00_00_00_55; // CMD17: read block 0
            default:    get_cmd_frame = 48'hFF_FF_FF_FF_FF_FF;
        endcase
    endfunction

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state         <= S_IDLE;
            sd_cs_n       <= 1'b1;
            tx_start      <= 1'b0;
            tx_data       <= 8'hFF;
            wait_cnt      <= 20'd0;
            cmd_idx       <= CMD_CMD0;
            next_cmd      <= CMD_CMD0;
            post_action   <= ACT_NEXT_CMD;
            cmd_buf       <= 48'd0;
            cmd_byte_cnt  <= 4'd0;
            resp_timeout  <= 8'd0;
            retry_cnt     <= 12'd0;
            extra_cnt     <= 4'd0;
            data_byte_cnt <= 10'd0;
            sig_lo        <= 8'd0;
            sig_hi        <= 8'd0;
            init_done     <= 1'b0;
            init_pass     <= 1'b0;
            read_done     <= 1'b0;
            read_pass     <= 1'b0;
            is_sdhc       <= 1'b0;
            is_v2         <= 1'b0;
            err_code      <= 2'b00;
        end else begin
            tx_start <= 1'b0;

            // If card is removed, reset state immediately
            if (!card_present) begin
                state     <= S_IDLE;
                sd_cs_n   <= 1'b1;
                init_done <= 1'b0;
                init_pass <= 1'b0;
                read_done <= 1'b0;
                read_pass <= 1'b0;
                is_sdhc   <= 1'b0;
                is_v2     <= 1'b0;
                err_code  <= 2'b00;
            end else case (state)

                S_IDLE: begin
                    // Wait 20 ms after card insertion before initiating clocks
                    sd_cs_n   <= 1'b1;
                    wait_cnt  <= 20'd0;
                    retry_cnt <= 12'd0;
                    state     <= S_POWER_WAIT;
                end

                S_POWER_WAIT: begin
                    if (wait_cnt < (FAST_SIM ? 20'd32 : 20'd540000)) begin
                        wait_cnt <= wait_cnt + 20'd1;
                    end else begin
                        // 160 dummy clock cycles = 20 bytes of 0xFF with CS_n = 1
                        sd_cs_n      <= 1'b1;
                        wait_cnt     <= 20'd0;
                        cmd_byte_cnt <= 4'd0;
                        state        <= S_DUMMY_CLK;
                    end
                end

                S_DUMMY_CLK: begin
                    if (!spi_busy && !tx_start) begin
                        if (cmd_byte_cnt < 4'd20) begin
                            tx_data      <= 8'hFF;
                            tx_start     <= 1'b1;
                            cmd_byte_cnt <= cmd_byte_cnt + 4'd1;
                        end else begin
                            // Proceed to CMD0 with CS asserted
                            cmd_idx      <= CMD_CMD0;
                            cmd_buf      <= get_cmd_frame(CMD_CMD0, 1'b0);
                            cmd_byte_cnt <= 4'd0;
                            sd_cs_n      <= 1'b0;
                            state        <= S_SEND_CMD;
                        end
                    end
                end

                S_SEND_CMD: begin
                    if (!spi_busy && !tx_start) begin
                        if (cmd_byte_cnt < 4'd6) begin
                            tx_data      <= cmd_buf[47:40];
                            cmd_buf      <= {cmd_buf[39:0], 8'hFF};
                            tx_start     <= 1'b1;
                            cmd_byte_cnt <= cmd_byte_cnt + 4'd1;
                        end else begin
                            resp_timeout <= 8'd0;
                            // Immediately start polling for response byte
                            tx_data      <= 8'hFF;
                            tx_start     <= 1'b1;
                            state        <= S_RECV_RESP;
                        end
                    end
                end

                S_RECV_RESP: begin
                    if (!spi_busy && !tx_start) begin
                        if (byte_done) begin
                            // Valid R1 response has MSB == 0
                            if (rx_byte[7] == 1'b0) begin
                                case (cmd_idx)
                                    CMD_CMD0: begin
                                        if (rx_byte == 8'h01) begin
                                            // In Idle State: deassert CS, send dummy byte, then CMD8
                                            sd_cs_n     <= 1'b1;
                                            tx_data     <= 8'hFF;
                                            tx_start    <= 1'b1;
                                            post_action <= ACT_NEXT_CMD;
                                            next_cmd    <= CMD_CMD8;
                                            state       <= S_POST_CMD;
                                        end else if (retry_cnt < (FAST_SIM ? 12'd10 : 12'd100)) begin
                                            retry_cnt   <= retry_cnt + 12'd1;
                                            sd_cs_n     <= 1'b1;
                                            tx_data     <= 8'hFF;
                                            tx_start    <= 1'b1;
                                            post_action <= ACT_RETRY_CMD0;
                                            state       <= S_POST_CMD;
                                        end else begin
                                            init_done <= 1'b1;
                                            init_pass <= 1'b0;
                                            err_code  <= 2'b01; // CMD0 fail
                                            state     <= S_FAIL;
                                        end
                                    end

                                    CMD_CMD8: begin
                                        if (rx_byte == 8'h01) begin
                                            // V2+ card: read next 4 bytes (R7)
                                            extra_cnt <= 4'd4;
                                            tx_data   <= 8'hFF;
                                            tx_start  <= 1'b1;
                                            state     <= S_RECV_EXTRA;
                                        end else begin
                                            // V1.x or SDSC card: deassert CS, then CMD55
                                            is_v2       <= 1'b0;
                                            retry_cnt   <= 12'd0;
                                            sd_cs_n     <= 1'b1;
                                            tx_data     <= 8'hFF;
                                            tx_start    <= 1'b1;
                                            post_action <= ACT_NEXT_CMD;
                                            next_cmd    <= CMD_CMD55;
                                            state       <= S_POST_CMD;
                                        end
                                    end

                                    CMD_CMD55: begin
                                        // CMD55 accepted: deassert CS, dummy byte, then ACMD41
                                        sd_cs_n     <= 1'b1;
                                        tx_data     <= 8'hFF;
                                        tx_start    <= 1'b1;
                                        post_action <= ACT_NEXT_CMD;
                                        next_cmd    <= CMD_ACMD41;
                                        state       <= S_POST_CMD;
                                    end

                                    CMD_ACMD41: begin
                                        if (rx_byte == 8'h00) begin
                                            // Card is fully initialized!
                                            init_done   <= 1'b1;
                                            init_pass   <= 1'b1;
                                            sd_cs_n     <= 1'b1;
                                            tx_data     <= 8'hFF;
                                            tx_start    <= 1'b1;
                                            post_action <= ACT_NEXT_CMD;
                                            next_cmd    <= is_v2 ? CMD_CMD58 : CMD_CMD16;
                                            state       <= S_POST_CMD;
                                        end else if (retry_cnt < (FAST_SIM ? 12'd20 : 12'd2000)) begin
                                            retry_cnt   <= retry_cnt + 12'd1;
                                            sd_cs_n     <= 1'b1;
                                            tx_data     <= 8'hFF;
                                            tx_start    <= 1'b1;
                                            post_action <= ACT_ACMD_WAIT;
                                            state       <= S_POST_CMD;
                                        end else begin
                                            init_done <= 1'b1;
                                            init_pass <= 1'b0;
                                            err_code  <= 2'b10; // ACMD41 timeout
                                            state     <= S_FAIL;
                                        end
                                    end

                                    CMD_CMD58: begin
                                        // Read 4 OCR bytes
                                        extra_cnt <= 4'd4;
                                        tx_data   <= 8'hFF;
                                        tx_start  <= 1'b1;
                                        state     <= S_RECV_EXTRA;
                                    end

                                    CMD_CMD16: begin
                                        // Block len 512 set: deassert CS, dummy byte, then CMD17
                                        sd_cs_n     <= 1'b1;
                                        tx_data     <= 8'hFF;
                                        tx_start    <= 1'b1;
                                        post_action <= ACT_NEXT_CMD;
                                        next_cmd    <= CMD_CMD17;
                                        state       <= S_POST_CMD;
                                    end

                                    CMD_CMD17: begin
                                        if (rx_byte == 8'h00) begin
                                            // Read command accepted: poll for data token 0xFE with CS held low
                                            resp_timeout <= 8'd0;
                                            tx_data      <= 8'hFF;
                                            tx_start     <= 1'b1;
                                            state        <= S_READ_WAIT;
                                        end else begin
                                            read_done <= 1'b1;
                                            read_pass <= 1'b0;
                                            err_code  <= 2'b11;
                                            state     <= S_FAIL;
                                        end
                                    end
                                endcase
                            end else begin
                                // Poll next response byte (max 128 bytes)
                                if (resp_timeout < 8'd128) begin
                                    resp_timeout <= resp_timeout + 8'd1;
                                    tx_data      <= 8'hFF;
                                    tx_start     <= 1'b1;
                                end else begin
                                    // Timeout on this command
                                    if (cmd_idx == CMD_CMD0 && retry_cnt < (FAST_SIM ? 12'd10 : 12'd100)) begin
                                        retry_cnt   <= retry_cnt + 12'd1;
                                        sd_cs_n     <= 1'b1;
                                        tx_data     <= 8'hFF;
                                        tx_start    <= 1'b1;
                                        post_action <= ACT_RETRY_CMD0;
                                        state       <= S_POST_CMD;
                                    end else begin
                                        init_done <= 1'b1;
                                        init_pass <= 1'b0;
                                        err_code  <= (cmd_idx == CMD_CMD0) ? 2'b01 : 2'b10;
                                        state     <= S_FAIL;
                                    end
                                end
                            end
                        end
                    end
                end

                S_RECV_EXTRA: begin
                    if (!spi_busy && !tx_start) begin
                        if (byte_done) begin
                            if (cmd_idx == CMD_CMD8 && extra_cnt == 4'd1) begin
                                // 4th byte of CMD8 response (echo pattern 0xAA)
                                if (rx_byte == 8'hAA) is_v2 <= 1'b1;
                            end else if (cmd_idx == CMD_CMD58 && extra_cnt == 4'd4) begin
                                // 1st byte of OCR: bit 30 (bit 6 of byte) is CCS (1 = SDHC/SDXC)
                                if (rx_byte[6]) is_sdhc <= 1'b1;
                            end

                            if (extra_cnt > 4'd1) begin
                                extra_cnt <= extra_cnt - 4'd1;
                                tx_data   <= 8'hFF;
                                tx_start  <= 1'b1;
                            end else begin
                                // Extra bytes complete: deassert CS, dummy byte, then next command
                                sd_cs_n     <= 1'b1;
                                tx_data     <= 8'hFF;
                                tx_start    <= 1'b1;
                                post_action <= ACT_NEXT_CMD;
                                next_cmd    <= (cmd_idx == CMD_CMD8) ? CMD_CMD55 : CMD_CMD16;
                                if (cmd_idx == CMD_CMD8) retry_cnt <= 12'd0;
                                state       <= S_POST_CMD;
                            end
                        end
                    end
                end

                S_POST_CMD: begin
                    // 8 dummy clock cycles with CS# high to complete transaction & reset card pipeline
                    if (!spi_busy && !tx_start) begin
                        if (byte_done) begin
                            case (post_action)
                                ACT_NEXT_CMD: begin
                                    cmd_idx      <= next_cmd;
                                    cmd_buf      <= get_cmd_frame(next_cmd, is_v2);
                                    cmd_byte_cnt <= 4'd0;
                                    sd_cs_n      <= 1'b0; // Assert CS for next command
                                    state        <= S_SEND_CMD;
                                end
                                ACT_ACMD_WAIT: begin
                                    wait_cnt <= 20'd0;
                                    state    <= S_ACMD_WAIT;
                                end
                                ACT_RETRY_CMD0: begin
                                    cmd_idx      <= CMD_CMD0;
                                    cmd_buf      <= get_cmd_frame(CMD_CMD0, 1'b0);
                                    cmd_byte_cnt <= 4'd0;
                                    sd_cs_n      <= 1'b0; // Assert CS to retry CMD0
                                    state        <= S_SEND_CMD;
                                end
                                default: state <= S_FAIL;
                            endcase
                        end
                    end
                end

                S_ACMD_WAIT: begin
                    // Brief delay between ACMD41 retries (~1 ms) with CS# kept high
                    if (wait_cnt < (FAST_SIM ? 20'd16 : 20'd27000)) begin
                        wait_cnt <= wait_cnt + 20'd1;
                    end else begin
                        // Send CMD55 + ACMD41 with CS asserted
                        cmd_idx      <= CMD_CMD55;
                        cmd_buf      <= get_cmd_frame(CMD_CMD55, is_v2);
                        cmd_byte_cnt <= 4'd0;
                        sd_cs_n      <= 1'b0;
                        state        <= S_SEND_CMD;
                    end
                end

                S_READ_WAIT: begin
                    // Wait for data start token 0xFE with CS held low
                    if (!spi_busy && !tx_start) begin
                        if (byte_done) begin
                            if (rx_byte == 8'hFE) begin
                                data_byte_cnt <= 10'd0;
                                tx_data       <= 8'hFF;
                                tx_start      <= 1'b1;
                                state         <= S_READ_DATA;
                            end else if (resp_timeout < 8'hFF) begin
                                resp_timeout <= resp_timeout + 8'd1;
                                tx_data      <= 8'hFF;
                                tx_start     <= 1'b1;
                            end else begin
                                read_done <= 1'b1;
                                read_pass <= 1'b0;
                                err_code  <= 2'b11;
                                state     <= S_FAIL;
                            end
                        end
                    end
                end

                S_READ_DATA: begin
                    if (!spi_busy && !tx_start) begin
                        if (byte_done) begin
                            if (data_byte_cnt == 10'd510) sig_lo <= rx_byte;
                            if (data_byte_cnt == 10'd511) sig_hi <= rx_byte;

                            if (data_byte_cnt < 10'd511) begin
                                data_byte_cnt <= data_byte_cnt + 10'd1;
                                tx_data       <= 8'hFF;
                                tx_start      <= 1'b1;
                            end else begin
                                extra_cnt <= 4'd2; // 2 CRC bytes
                                tx_data   <= 8'hFF;
                                tx_start  <= 1'b1;
                                state     <= S_READ_CRC;
                            end
                        end
                    end
                end

                S_READ_CRC: begin
                    if (!spi_busy && !tx_start) begin
                        if (byte_done) begin
                            if (extra_cnt > 4'd1) begin
                                extra_cnt <= extra_cnt - 4'd1;
                                tx_data   <= 8'hFF;
                                tx_start  <= 1'b1;
                            end else begin
                                // Finished block read: deassert CS, check MBR signature 0x55AA
                                sd_cs_n   <= 1'b1;
                                read_done <= 1'b1;
                                read_pass <= (sig_lo == 8'h55 && sig_hi == 8'hAA);
                                err_code  <= (sig_lo == 8'h55 && sig_hi == 8'hAA) ? 2'b00 : 2'b11;
                                state     <= S_DONE;
                            end
                        end
                    end
                end

                S_DONE: begin
                    sd_cs_n  <= 1'b1;
                    tx_start <= 1'b0;
                end

                S_FAIL: begin
                    sd_cs_n  <= 1'b1;
                    tx_start <= 1'b0;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule

`default_nettype wire
