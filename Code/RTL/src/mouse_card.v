// ============================================================================
// mouse_card.v - Apple II Mouse Interface Card (670-0030 / A22-0015)
// Part of Project Quercetin //e 20K (Q2e)
//
// Emulates the official Apple II Mouse Interface Card:
//   - Rockwell R6520 / Motorola MC6821 Peripheral Interface Adapter (PIA)
//   - Authentic 2 KB Apple Mouse Card ROM (342-0270-C), banked 8 x 256 B pages
//   - Motorola MC68705P3 microcontroller command protocol engine
//   - Host mouse delta movement / button accumulation and clipping
//   - Movement, button, and VBL interrupt generation
//   - Dynamic ROM staging port for Copper (Q2E_ROM_ID_MOUSE)
// ============================================================================

`default_nettype none

module mouse_card #(
    parameter [3:0] SLOT = 4'd4
) (
    input  wire        clk,
    input  wire        rst,

    // ---- CPU Bus Interface -------------------------------------------------
    input  wire [7:0]  a,            // A[7:0] of cycle
    input  wire        sel_io,       // Active for $C0s0 - $C0sF
    input  wire        sel_rom,      // Active for $Cs00 - $CsFF
    input  wire        rd_q,         // 1 = read, 0 = write
    input  wire        io_last,      // High on last clock of cycle (strobe)
    input  wire [7:0]  din,          // Data from CPU
    output wire [7:0]  dout,         // Data to CPU
    output wire        dout_oe,      // Drive bus enable
    output wire        irq,          // Active-high interrupt to open-drain IRQB

    // ---- VBL Timing (from video generator) ---------------------------------
    input  wire        vbl_strobe,   // 1-tick pulse at 60 Hz frame blanking

    // ---- Mouse Events (from Copper via input_controller) -------------------
    input  wire        mouse_event_stb, // 1-cycle pulse on new packet
    input  wire [7:0]  mouse_dx,        // Signed 8-bit delta X
    input  wire [7:0]  mouse_dy,        // Signed 8-bit delta Y
    input  wire        mouse_btn0,      // 1 = pressed, 0 = released
    input  wire        mouse_btn1,      // 1 = pressed, 0 = released

    // ---- Dynamic ROM Staging Port ------------------------------------------
    input  wire        mouse_stage_we,
    input  wire [10:0] mouse_stage_addr,
    input  wire [7:0]  mouse_stage_data
);

    // =========================================================================
    // 1. 2 KB Banked Firmware ROM (Apple 342-0270-C)
    // =========================================================================
    reg [7:0] card_rom [0:2047];
`ifdef Q2E_SIM_ROMS   // ROMs are staged by Copper at boot; only the simulator preloads them
    initial $readmemh("roms/mouse_rom.hex", card_rom);
`endif

    wire [2:0] rom_bank = orb[3:1];
    wire [10:0] rom_addr = {rom_bank, a[7:0]};

    reg [7:0] rom_dout = 8'h00;
    always @(posedge clk) begin
        if (mouse_stage_we) card_rom[mouse_stage_addr] <= mouse_stage_data;
        rom_dout <= card_rom[rom_addr];
    end

    // =========================================================================
    // 2. 6520 / 6821 PIA Registers
    // =========================================================================
    // Registers:
    //   Offset 0: DDRA (cra[2]==0) or ORA (cra[2]==1)
    //   Offset 1: CRA
    //   Offset 2: DDRB (crb[2]==0) or ORB (crb[2]==1)
    //   Offset 3: CRB
    reg [7:0] ddra = 8'h00;
    reg [7:0] ora  = 8'h00;
    reg [5:0] cra  = 6'h00;

    reg [7:0] ddrb = 8'h00;
    reg [7:0] orb  = 8'h00;
    reg [5:0] crb  = 6'h00;

    // MCU Inputs to PIA:
    reg [7:0] pia_in_a = 8'h00;      // Reply data byte
    reg       mcu_rd_ready = 1'b0;   // PB6
    reg       mcu_wr_ack   = 1'b0;   // PB7

    wire [7:0] pia_port_a_in = (ora & ddra) | (pia_in_a & ~ddra);
    wire [7:0] pia_port_b_in = (orb & ddrb) | ({mcu_wr_ack, mcu_rd_ready, 6'b000000} & ~ddrb);

    reg [7:0] pia_dout = 8'h00;
    always @(*) begin
        case (a[1:0])
            2'd0: pia_dout = cra[2] ? pia_port_a_in : ddra;
            2'd1: pia_dout = {2'b00, cra};
            2'd2: pia_dout = crb[2] ? pia_port_b_in : ddrb;
            2'd3: pia_dout = {2'b00, crb};
        endcase
    end

    // Write to PIA registers on CPU write cycles
    wire pia_we = sel_io && !rd_q && io_last;
    reg old_wrrequest = 1'b0;
    reg old_rdack     = 1'b0;

    // =========================================================================
    // 3. Mouse State & Clamp Coordinates
    // =========================================================================
    reg [15:0] cur_x = 16'd0;
    reg [15:0] cur_y = 16'd0;
    reg [15:0] min_x = 16'd0;
    reg [15:0] max_x = 16'd1023;
    reg [15:0] min_y = 16'd0;
    reg [15:0] max_y = 16'd1023;

    reg        cur_btn0 = 1'b0;
    reg        cur_btn1 = 1'b0;
    reg        prev_btn0 = 1'b0;
    reg        prev_btn1 = 1'b0;
    reg        moved_since_read = 1'b0;

    reg [3:0]  mode = 4'h0; // Bit 0: On, 1: Move IRQ, 2: Btn IRQ, 3: VBL IRQ
    reg        irq_movement = 1'b0;
    reg        irq_button   = 1'b0;
    reg        irq_vbl      = 1'b0;

    assign irq = mode[0] & ((irq_movement & mode[1]) | (irq_button & mode[2]) | (irq_vbl & mode[3]));

    // Clamp helper functions (signed 16-bit coordinates)
    function [15:0] clamp_val(input [15:0] val, input [15:0] cmin, input [15:0] cmax);
        begin
            if ($signed(val) < $signed(cmin)) clamp_val = cmin;
            else if ($signed(val) > $signed(cmax)) clamp_val = cmax;
            else clamp_val = val;
        end
    endfunction

    // =========================================================================
    // 4. MCU Command & Handshake Protocol Engine
    // =========================================================================
    localparam CMD_SETMOUSE    = 4'h0;
    localparam CMD_READMOUSE   = 4'h1;
    localparam CMD_SERVEMOUSE  = 4'h2;
    localparam CMD_CLEARMOUSE  = 4'h3;
    localparam CMD_POSMOUSE    = 4'h4;
    localparam CMD_INITMOUSE   = 4'h5;
    localparam CMD_CLAMPMOUSE  = 4'h6;
    localparam CMD_HOMEMOUSE   = 4'h7;
    localparam CMD_TIMEMOUSE   = 4'h9;
    localparam CMD_RDMEMMOUSE  = 4'hA;

    reg [7:0] current_cmd = 8'h00;
    reg [2:0] write_params_needed = 3'd0;
    reg [7:0] write_buf [0:3];

    reg [2:0] reply_len = 3'd0;
    reg [2:0] reply_idx = 3'd0;
    reg [7:0] reply_buf [0:4];

    // Pipeline registers for mouse coordinate updates to break 114.5 MHz timing path
    reg               calc_pending = 1'b0;
    reg signed [16:0] calc_x_sum = 17'sd0;
    reg signed [16:0] calc_y_sum = 17'sd0;
    reg               calc_moved = 1'b0;
    reg               pending_btn0 = 1'b0;
    reg               pending_btn1 = 1'b0;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            ddra <= 8'h00; ora <= 8'h00; cra <= 6'h00;
            ddrb <= 8'h00; orb <= 8'h00; crb <= 6'h00;
            pia_in_a <= 8'h00;
            mcu_rd_ready <= 1'b0;
            mcu_wr_ack   <= 1'b0;
            old_wrrequest<= 1'b0;
            old_rdack    <= 1'b0;

            cur_x <= 16'd0; cur_y <= 16'd0;
            min_x <= 16'd0; max_x <= 16'd1023;
            min_y <= 16'd0; max_y <= 16'd1023;
            cur_btn0 <= 1'b0; cur_btn1 <= 1'b0;
            prev_btn0 <= 1'b0; prev_btn1 <= 1'b0;
            moved_since_read <= 1'b0;
            mode <= 4'h0;
            irq_movement <= 1'b0;
            irq_button   <= 1'b0;
            irq_vbl      <= 1'b0;

            current_cmd <= 8'h00;
            write_params_needed <= 3'd0;
            reply_len <= 3'd0;
            reply_idx <= 3'd0;

            calc_pending <= 1'b0;
            calc_x_sum   <= 17'sd0;
            calc_y_sum   <= 17'sd0;
            calc_moved   <= 1'b0;
            pending_btn0 <= 1'b0;
            pending_btn1 <= 1'b0;
        end else begin
            // -----------------------------------------------------------------
            // A. Host Mouse Movement & Button Updates (2-stage pipelined)
            // -----------------------------------------------------------------
            if (mouse_event_stb) begin
                // Stage 1: Register signed delta addition and inputs
                calc_pending <= 1'b1;
                calc_x_sum   <= $signed({cur_x[15], cur_x}) + $signed({{9{mouse_dx[7]}}, mouse_dx});
                calc_y_sum   <= $signed({cur_y[15], cur_y}) + $signed({{9{mouse_dy[7]}}, mouse_dy});
                calc_moved   <= (mouse_dx != 8'd0) || (mouse_dy != 8'd0);
                pending_btn0 <= mouse_btn0;
                pending_btn1 <= mouse_btn1;
            end else if (calc_pending) begin : blk_mouse_move
                // Stage 2: Signed clamping and coordinate update
                reg [15:0] next_x, next_y;
                calc_pending <= 1'b0;

                if (calc_x_sum < $signed({min_x[15], min_x})) next_x = min_x;
                else if (calc_x_sum > $signed({max_x[15], max_x})) next_x = max_x;
                else next_x = calc_x_sum[15:0];

                if (calc_y_sum < $signed({min_y[15], min_y})) next_y = min_y;
                else if (calc_y_sum > $signed({max_y[15], max_y})) next_y = max_y;
                else next_y = calc_y_sum[15:0];

                cur_x <= next_x;
                cur_y <= next_y;

                if (calc_moved) begin
                    moved_since_read <= 1'b1;
                    if (mode[0] && mode[1]) irq_movement <= 1'b1;
                end

                if (cur_btn0 != pending_btn0 || cur_btn1 != pending_btn1) begin
                    cur_btn0 <= pending_btn0;
                    cur_btn1 <= pending_btn1;
                    if (mode[0] && mode[2]) irq_button <= 1'b1;
                end
            end

            // -----------------------------------------------------------------
            // B. Vertical Blanking Timer Interrupts
            // -----------------------------------------------------------------
            if (vbl_strobe && mode[0] && mode[3]) begin
                irq_vbl <= 1'b1;
            end

            // -----------------------------------------------------------------
            // C. PIA CPU Bus Writes
            // -----------------------------------------------------------------
            if (pia_we) begin
                case (a[1:0])
                    2'd0: if (cra[2]) ora  <= din; else ddra <= din;
                    2'd1: cra <= din[5:0];
                    2'd2: if (crb[2]) orb  <= din; else ddrb <= din;
                    2'd3: crb <= din[5:0];
                endcase
            end

            // -----------------------------------------------------------------
            // D. Handshake: Write Request (6502 -> MCU)
            // -----------------------------------------------------------------
            // 6502 asserts WRREQUEST (orb[5] = 1). MCU sees it, sets WRACK (PB7 = 1).
            // When WRREQUEST falls back to 0, MCU latches Port A and executes.
            if (orb[5] && !old_wrrequest) begin
                mcu_wr_ack <= 1'b1;
            end else if (!orb[5] && old_wrrequest) begin
                mcu_wr_ack <= 1'b0;
                // Falling edge: accept byte from Port A
                if (write_params_needed != 3'd0) begin
                    write_buf[write_params_needed - 1] <= ora;
                    write_params_needed <= write_params_needed - 1;
                    if (write_params_needed == 3'd1) begin
                        // All parameters received: commit command!
                        case (current_cmd[7:4])
                            CMD_POSMOUSE: begin
                                // Params received in order: XL (buf[3]), XH (buf[2]), YL (buf[1]), YH (ora)
                                cur_x <= clamp_val({write_buf[2], write_buf[3]}, min_x, max_x);
                                cur_y <= clamp_val({ora, write_buf[1]}, min_y, max_y);
                                calc_pending <= 1'b0;
                            end
                            CMD_CLAMPMOUSE: begin : blk_clamp
                                // Params received in order: min_L (buf[3]), max_L (buf[2]), min_H (buf[1]), max_H (ora)
                                reg [15:0] c_min, c_max;
                                c_min = {write_buf[1], write_buf[3]};
                                c_max = {ora, write_buf[2]};
                                calc_pending <= 1'b0;
                                if (current_cmd[0] == 1'b0) begin
                                    min_x <= c_min; max_x <= c_max;
                                    cur_x <= clamp_val(cur_x, c_min, c_max);
                                end else begin
                                    min_y <= c_min; max_y <= c_max;
                                    cur_y <= clamp_val(cur_y, c_min, c_max);
                                end
                            end
                            CMD_RDMEMMOUSE: begin : blk_rdmem
                                // Return clamp boundary based on 8-bit 68705 RAM address (1 param byte: ora)
                                reg [15:0] raddr;
                                raddr = {8'h00, ora};
                                reply_len <= 3'd1;
                                reply_idx <= 3'd1;
                                mcu_rd_ready <= 1'b1;
                                case (raddr)
                                    16'h47: pia_in_a <= min_x[15:8];
                                    16'h48: pia_in_a <= min_y[15:8];
                                    16'h49: pia_in_a <= min_x[7:0];
                                    16'h4a: pia_in_a <= min_y[7:0];
                                    16'h4b: pia_in_a <= max_x[15:8];
                                    16'h4c: pia_in_a <= max_y[15:8];
                                    16'h4d: pia_in_a <= max_x[7:0];
                                    16'h4e: pia_in_a <= max_y[7:0];
                                    default: pia_in_a <= 8'h00;
                                endcase
                            end
                            default: ;
                        endcase
                    end
                end else begin
                    // New Command byte
                    current_cmd <= ora;
                    case (ora[7:4])
                        CMD_SETMOUSE: begin
                            mode <= ora[3:0];
                            if (!ora[0] || !ora[1]) irq_movement <= 1'b0;
                            if (!ora[0] || !ora[2]) irq_button   <= 1'b0;
                            if (!ora[0] || !ora[3]) irq_vbl      <= 1'b0;
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        CMD_READMOUSE: begin
                            // Status byte bit mapping (real 6805 status):
                            // Bit 7: Curr Btn 0 (1=down), Bit 6: Prev Btn 0 (1=down)
                            // Bit 5: Moved since read,    Bit 4: Curr Btn 1 (1=down)
                            // Bit 3: VBL IRQ,             Bit 2: Btn IRQ
                            // Bit 1: Move IRQ,            Bit 0: Prev Btn 1 (1=down)
                            reply_buf[0] <= cur_x[7:0];
                            reply_buf[1] <= cur_x[15:8];
                            reply_buf[2] <= cur_y[7:0];
                            reply_buf[3] <= cur_y[15:8];
                            reply_buf[4] <= {cur_btn0, prev_btn0, moved_since_read, cur_btn1,
                                             irq_vbl, irq_button, irq_movement, prev_btn1};
                            prev_btn0 <= cur_btn0;
                            prev_btn1 <= cur_btn1;
                            moved_since_read <= 1'b0;

                            pia_in_a     <= cur_x[7:0];
                            reply_idx    <= 3'd1;
                            reply_len    <= 3'd5;
                            mcu_rd_ready <= 1'b1;
                        end

                        CMD_SERVEMOUSE: begin
                            // Interrupt status byte: bit 3 = VBL, bit 2 = button, bit 1 = movement
                            pia_in_a     <= {4'b0000, irq_vbl, irq_button, irq_movement, 1'b0};
                            reply_idx    <= 3'd1;
                            reply_len    <= 3'd1;
                            mcu_rd_ready <= 1'b1;

                            // Acknowledge and clear interrupt
                            irq_movement <= 1'b0;
                            irq_button   <= 1'b0;
                            irq_vbl      <= 1'b0;
                        end

                        CMD_CLEARMOUSE: begin
                            cur_x <= 16'd0;
                            cur_y <= 16'd0;
                            calc_pending <= 1'b0;
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        CMD_POSMOUSE: begin
                            write_params_needed <= 3'd4;
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        CMD_INITMOUSE: begin
                            min_x <= 16'd0; max_x <= 16'd1023;
                            min_y <= 16'd0; max_y <= 16'd1023;
                            cur_x <= 16'd0; cur_y <= 16'd0;
                            calc_pending <= 1'b0;
                            mode <= 4'h0;
                            irq_movement <= 1'b0;
                            irq_button   <= 1'b0;
                            irq_vbl      <= 1'b0;
                            // 342-0270-C ROM Bank 2 reads 1 sync/status byte after the first INITMOUSE (0x50)
                            pia_in_a     <= 8'h00;
                            reply_idx    <= 3'd1;
                            reply_len    <= 3'd1;
                            mcu_rd_ready <= 1'b1;
                        end

                        CMD_CLAMPMOUSE: begin
                            write_params_needed <= 3'd4;
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        CMD_HOMEMOUSE: begin
                            cur_x <= min_x;
                            cur_y <= min_y;
                            calc_pending <= 1'b0;
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        CMD_TIMEMOUSE: begin
                            case (ora[3:2])
                                2'b01: write_params_needed <= 3'd2;
                                2'b10: write_params_needed <= 3'd1;
                                2'b11: write_params_needed <= 3'd3;
                                default: write_params_needed <= 3'd0;
                            endcase
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        CMD_RDMEMMOUSE: begin
                            write_params_needed <= 3'd1;
                            mcu_rd_ready <= 1'b0;
                            reply_len    <= 3'd0;
                            reply_idx    <= 3'd0;
                        end

                        default: ;
                    endcase
                end
            end
            old_wrrequest <= orb[5];

            // -----------------------------------------------------------------
            // E. Handshake: Read Acknowledge (6502 -> MCU)
            // -----------------------------------------------------------------
            // 6502 reads Port A and sets RDACK (orb[4] = 1). MCU clears RDREADY.
            // When RDACK falls back to 0, MCU advances to the next reply byte.
            if (orb[4] && !old_rdack) begin
                mcu_rd_ready <= 1'b0;
            end else if (!orb[4] && old_rdack) begin
                if (reply_idx < reply_len) begin
                    pia_in_a     <= reply_buf[reply_idx];
                    reply_idx    <= reply_idx + 1;
                    mcu_rd_ready <= 1'b1;
                end else begin
                    reply_len    <= 3'd0;
                    reply_idx    <= 3'd0;
                    mcu_rd_ready <= 1'b0;
                end
            end
            old_rdack <= orb[4];
        end
    end

    // =========================================================================
    // 5. Output Multiplexer
    // =========================================================================
    assign dout    = sel_io ? pia_dout : rom_dout;
    assign dout_oe = sel_io || sel_rom;

endmodule

`default_nettype wire
