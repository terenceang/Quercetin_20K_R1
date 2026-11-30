// ============================================================================
//  tb_som_sd.v -- Testbench for Tang Primer 20K SOM MicroSD Card Controller
// ============================================================================
`timescale 1ns / 1ps
`default_nettype none

module tb_som_sd;

    reg clk = 1'b0;
    always #18.5185 clk = ~clk; // 27 MHz

    reg rst_n = 1'b0;
    wire sd_sck;
    wire sd_mosi;
    reg  sd_miso = 1'b1;
    wire sd_cs_n;
    reg  sd_cd_n = 1'b1;
    wire [7:0] status;

    som_sd_test #(.FAST_SIM(1)) u_dut (
        .clk(clk),
        .rst_n(rst_n),
        .sd_sck(sd_sck),
        .sd_mosi(sd_mosi),
        .sd_miso(sd_miso),
        .sd_cs_n(sd_cs_n),
        .sd_cd_n(sd_cd_n),
        .status(status)
    );

    // ------------------------------------------------------------------------
    // Simulated MicroSD Card (SPI Mode)
    // ------------------------------------------------------------------------
    reg [47:0] cmd_shift = 48'd0;
    reg [5:0]  cmd_bits = 6'd0;
    reg        cmd_receiving = 1'b0;
    reg        cmd_done = 1'b0;

    reg [7:0] resp_queue [0:1023];
    integer   resp_len = 0;
    integer   resp_head = 0;
    reg       sending_resp = 1'b0;
    reg [7:0] tx_curr_byte = 8'hFF;

    // Detect and receive 48-bit commands on posedge sd_sck
    wire [47:0] full_cmd = {cmd_shift[46:0], sd_mosi};
    always @(posedge sd_sck or posedge sd_cs_n) begin
        if (sd_cs_n) begin
            cmd_receiving <= 1'b0;
            cmd_bits      <= 6'd0;
            cmd_done      <= 1'b0;
        end else if (!cmd_receiving) begin
            if (sd_mosi == 1'b0) begin
                // Start bit (0) detected
                cmd_receiving <= 1'b1;
                cmd_shift     <= {47'd0, 1'b0};
                cmd_bits      <= 6'd1;
                cmd_done      <= 1'b0;
            end
        end else begin
            cmd_shift <= {cmd_shift[46:0], sd_mosi};
            cmd_bits  <= cmd_bits + 6'd1;
            if (cmd_bits == 6'd47) begin
                cmd_receiving <= 1'b0;
                cmd_done      <= 1'b1;
                handle_sd_command(full_cmd[47:40], full_cmd[39:8]);
            end
        end
    end

    // Transmit response on negedge sd_sck
    reg [3:0] tx_bit_cnt = 4'd0;
    always @(negedge sd_sck or posedge sd_cs_n) begin
        if (sd_cs_n) begin
            sd_miso      <= 1'b1;
            sending_resp <= 1'b0;
            cmd_done     <= 1'b0;
            tx_bit_cnt   <= 4'd0;
        end else if (cmd_done) begin
            // Falling edge of bit 47: immediately drive bit 7 of response while SCK is LOW
            cmd_done     <= 1'b0;
            sending_resp <= 1'b1;
            sd_miso      <= tx_curr_byte[7];
            tx_curr_byte <= {tx_curr_byte[6:0], 1'b1};
            tx_bit_cnt   <= 4'd1;
        end else if (sending_resp) begin
            sd_miso      <= tx_curr_byte[7];
            tx_curr_byte <= {tx_curr_byte[6:0], 1'b1};
            if (tx_bit_cnt == 4'd7) begin
                tx_bit_cnt <= 4'd0;
                if (resp_head < resp_len) begin
                    tx_curr_byte <= resp_queue[resp_head];
                    resp_head    <= resp_head + 1;
                end else begin
                    sending_resp <= 1'b0;
                end
            end else begin
                tx_bit_cnt <= tx_bit_cnt + 4'd1;
            end
        end else begin
            sd_miso <= 1'b1;
        end
    end

    integer k;
    task handle_sd_command;
        input [7:0]  cmd;
        input [31:0] arg;
        begin
            $display("time %t: SD CARD RECEIVED CMD 0x%02X", $time, cmd);
            $fflush();
            resp_head = 0;
            resp_len = 0;

            case (cmd)
                8'h40: begin // CMD0
                    resp_queue[0] = 8'h01; // R1: Idle
                    resp_len = 1;
                end
                8'h48: begin // CMD8
                    // R7: 0x01, 0x00, 0x00, 0x01, 0xAA
                    resp_queue[0] = 8'h01;
                    resp_queue[1] = 8'h00;
                    resp_queue[2] = 8'h00;
                    resp_queue[3] = 8'h01;
                    resp_queue[4] = 8'hAA;
                    resp_len = 5;
                end
                8'h77: begin // CMD55
                    resp_queue[0] = 8'h01;
                    resp_len = 1;
                end
                8'h69: begin // ACMD41
                    // R1: 0x00 (Ready)
                    resp_queue[0] = 8'h00;
                    resp_len = 1;
                end
                8'h7A: begin // CMD58
                    // R3: 0x00 + OCR (0xC0, 0xFF, 0x80, 0x00 -> CCS=1, SDHC)
                    resp_queue[0] = 8'h00;
                    resp_queue[1] = 8'hC0;
                    resp_queue[2] = 8'hFF;
                    resp_queue[3] = 8'h80;
                    resp_queue[4] = 8'h00;
                    resp_len = 5;
                end
                8'h50: begin // CMD16
                    resp_queue[0] = 8'h00;
                    resp_len = 1;
                end
                8'h51: begin // CMD17 (Read Sector 0)
                    resp_queue[0] = 8'h00; // R1
                    resp_queue[1] = 8'hFE; // Data token
                    for (k = 0; k < 510; k = k + 1) begin
                        resp_queue[2 + k] = 8'h00;
                    end
                    resp_queue[2 + 510] = 8'h55; // MBR signature low
                    resp_queue[2 + 511] = 8'hAA; // MBR signature high
                    resp_queue[2 + 512] = 8'h12; // CRC16
                    resp_queue[2 + 513] = 8'h34; // CRC16
                    resp_len = 2 + 514;
                end
                default: begin
                    resp_queue[0] = 8'h00;
                    resp_len = 1;
                end
            endcase

            // Arm response transmission
            tx_curr_byte = resp_queue[0];
            resp_head = 1;
            tx_bit_cnt = 0;
        end
    endtask

    // ------------------------------------------------------------------------
    // Test Sequence
    // ------------------------------------------------------------------------
    integer errors = 0;

    initial begin
        $display("\n=======================================================");
        $display("   TESTBENCH: Tang Primer 20K SOM MicroSD (som_sd_test)");
        $display("=======================================================");
        $fflush();

        // Reset
        rst_n = 1'b0;
        sd_cd_n = 1'b1; // Card not inserted
        #100;
        rst_n = 1'b1;
        #100;

        // Check 1: Card not inserted
        if (status[0] !== 1'b0) begin
            $display("FAIL: card_present should be 0 when sd_cd_n is high");
            errors = errors + 1;
        end else begin
            $display("  -> Card detect: correctly reports empty slot");
        end
        $fflush();

        // Insert card (active-low)
        $display("[INFO] Inserting MicroSD card into socket J2 (sd_cd_n = 0)...");
        $fflush();
        sd_cd_n = 1'b0;

        // Wait for card debounced and initialization to start
        wait (status[0] == 1'b1);
        $display("  -> Card presence detected and debounced");
        $fflush();

        // Wait for initialization and sector read to complete
        $display("[INFO] Waiting for SPI initialization and Sector 0 MBR read...");
        $fflush();
        wait (status[3] == 1'b1); // read_done

        #500;

        $display("  -> Status byte = 0x%02X", status);
        $display("     - card_present : %b", status[0]);
        $display("     - init_done    : %b", status[1]);
        $display("     - init_pass    : %b", status[2]);
        $display("     - read_done    : %b", status[3]);
        $display("     - read_pass    : %b", status[4]);
        $display("     - is_sdhc      : %b", status[5]);
        $display("     - err_code     : %b", status[7:6]);
        $fflush();

        if (status[2] !== 1'b1) begin
            $display("FAIL: init_pass is not 1");
            errors = errors + 1;
        end
        if (status[4] !== 1'b1) begin
            $display("FAIL: read_pass is not 1 (MBR signature 0x55AA not verified)");
            errors = errors + 1;
        end
        if (status[5] !== 1'b1) begin
            $display("FAIL: is_sdhc is not 1");
            errors = errors + 1;
        end

        // Check card ejection
        $display("[INFO] Ejecting MicroSD card (sd_cd_n = 1)...");
        $fflush();
        sd_cd_n = 1'b1;
        #500;
        if (status[0] !== 1'b0) begin
            $display("FAIL: card_present not cleared on ejection");
            errors = errors + 1;
        end else begin
            $display("  -> Card ejection handled: flags reset");
        end
        $fflush();

        $display("=======================================================");
        if (errors == 0) begin
            $display("PASS: Tang Primer 20K SOM MicroSD testbench passed");
        end else begin
            $display("FAIL: %0d errors in SOM MicroSD testbench", errors);
        end
        $display("=======================================================\n");
        $fflush();

        $finish;
    end

endmodule
`default_nettype wire
