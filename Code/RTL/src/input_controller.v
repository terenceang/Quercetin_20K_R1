// Apple //e Input Controller for Quercetin 20K
// Handles keyboard, paddle buttons, and reset from SPI / stream packets.
//
// Protocol (leaders in q2e_protocol.vh):
//   0xFE <code> <buttons>         one keypress: <code> is 7-bit Apple II key code,
//                                 <buttons> bit0/1/2 = PB0/PB1/PB2
//   0xFF 0x01 <b> <x> <y>         gamepad: buttons, paddle 0, paddle 1
//   0xFF 0x03 <b>                 RESET key: b bit3 = RESET held, bits 0-2 = PB0-2
//   0xFF 0x04                     all keys up: clears any-key-down (AKD, $C010 bit 7)
//   0xFF 0x05 <b> <dx> <dy>       mouse: buttons[1:0], signed 8-bit dx, dy
//   anything else (< 0x80)        a single plain ASCII keystroke (sim/legacy)
//
`default_nettype none

module input_controller (
    input  wire        clk,           // clk_bus (114.545 MHz)
    input  wire        reset,
    input  wire        ce_1m,         // 1.023 MHz clock enable

    // Byte stream input (from SPI frame or UART)
    input  wire        byte_valid,
    input  wire [7:0]  byte_in,

    // CPU Bus Interface ($C0xx)
    input  wire [7:0]  io_addr,       // A[7:0]
    input  wire        io_read,       // Read strobe
    input  wire        io_write,      // Write strobe
    output reg         in_bit,        // $C06x bit 7

    // Status and registers
    output wire [7:0]  kbd_data_out,
    output wire        key_strobe,
    output wire        akd_out,
    output wire        kbd_reset,

    // Mouse Event Outputs (Q2E_PKT_SPECIAL_MOUSE)
    output reg         mouse_event_stb,
    output reg [7:0]   mouse_dx,
    output reg [7:0]   mouse_dy,
    output reg         mouse_btn0,
    output reg         mouse_btn1
);
`include "src/q2e_protocol.vh"

    // Keyboard & Gamepad Registers
    reg [7:0] kbd_data  = 8'h00; // Bit 7: strobe, Bits 6:0: key code
    reg       pb0       = 1'b0;  // Pushbutton 0 ($C061 - Open Apple)
    reg       pb1       = 1'b0;  // Pushbutton 1 ($C062 - Solid Apple)
    reg       pb2       = 1'b0;  // Pushbutton 2 ($C063)
    reg       key_reset = 1'b0;  // RESET key held
    reg [7:0] joy_pdl0  = Q2E_PKT_PADDLE_CENTER;// Analog paddle 0 (default center)
    reg [7:0] joy_pdl1  = Q2E_PKT_PADDLE_CENTER;// Analog paddle 1 (default center)

    // Paddle countdown timers (triggered on $C070-$C07F read)
    reg [11:0] pdl0_cnt = 12'd0;
    reg [11:0] pdl1_cnt = 12'd0;
    reg        pdl0_active = 1'b0;
    reg        pdl1_active = 1'b0;

    // Paddle time, x * 11.  Registered: the position only changes on a gamepad packet.
    reg [11:0] joy_pdl0_x11 = Q2E_PKT_PADDLE_CENTER * 12'd11;
    reg [11:0] joy_pdl1_x11 = Q2E_PKT_PADDLE_CENTER * 12'd11;
    always @(posedge clk) begin
        joy_pdl0_x11 <= joy_pdl0 * 4'd11;
        joy_pdl1_x11 <= joy_pdl1 * 4'd11;
    end

    always @(posedge clk or posedge reset) begin
        if (reset) begin
            pdl0_cnt    <= 12'd0;
            pdl1_cnt    <= 12'd0;
            pdl0_active <= 1'b0;
            pdl1_active <= 1'b0;
        end else begin
            // PTRIG: $C070 exactly, as the IOU decodes it.  $C071-$C07F are
            // unused (and $C07E/$C07F are IOUDIS), so they must not fire it.
            if ((io_read || io_write) && (io_addr == 8'h70)) begin
                pdl0_cnt    <= joy_pdl0_x11;
                pdl1_cnt    <= joy_pdl1_x11;
                pdl0_active <= 1'b1;
                pdl1_active <= 1'b1;
            end else if (ce_1m) begin
                if (pdl0_cnt > 12'd1) pdl0_cnt <= pdl0_cnt - 1'b1;
                else begin
                    pdl0_cnt    <= 12'd0;
                    pdl0_active <= 1'b0;
                end

                if (pdl1_cnt > 12'd1) pdl1_cnt <= pdl1_cnt - 1'b1;
                else begin
                    pdl1_cnt    <= 12'd0;
                    pdl1_active <= 1'b0;
                end
            end
        end
    end

    // Protocol parser states
    localparam PKT_NORMAL   = 4'd0;
    localparam PKT_GP_HDR   = 4'd3;
    localparam PKT_GP_BTN   = 4'd4;
    localparam PKT_GP_X     = 4'd5;
    localparam PKT_GP_Y     = 4'd6;
    localparam PKT_KEY_CODE = 4'd8;
    localparam PKT_KEY_BTN  = 4'd9;
    localparam PKT_RST_BTN  = 4'd10;
    localparam PKT_MOUSE_BTN= 4'd11;
    localparam PKT_MOUSE_DX = 4'd12;
    localparam PKT_MOUSE_DY = 4'd13;

    reg [3:0]  pkt_state = PKT_NORMAL;

    // Any-key-down for $C010 bit 7
    reg        akd        = 1'b0;
    reg        akd_legacy = 1'b0;
    reg [17:0] akd_cnt    = 18'd0;
    localparam [17:0] AKD_100MS_1M = 18'd102300; // 100 ms at 1.023 MHz

    // CR/LF mapped to Return (0x0D), DEL mapped to Backspace (0x08)
    wire [6:0] norm_key = (byte_in == 8'h0A || byte_in == 8'h0D) ? 7'h0D :
                          (byte_in == 8'h7F || byte_in == 8'h08) ? 7'h08 :
                          byte_in[6:0];

    task deliver_key(input [6:0] k);
        begin
            kbd_data   <= {1'b1, k};
            akd        <= 1'b1;
            akd_legacy <= 1'b1;
            akd_cnt    <= AKD_100MS_1M;
        end
    endtask

    function [3:0] leader(input [7:0] b);
        leader = (b == Q2E_PKT_LEADER_SPECIAL) ? PKT_GP_HDR :
                 (b == Q2E_PKT_LEADER_KEY)     ? PKT_KEY_CODE : PKT_NORMAL;
    endfunction

    task latch_buttons(input [7:0] b);
        begin
            pb0 <= b[0];
            pb1 <= b[1];
            pb2 <= b[2];
        end
    endtask

    always @(posedge clk or posedge reset) begin
        if (reset) begin
            kbd_data   <= 8'h00;
            pkt_state  <= PKT_NORMAL;
            akd        <= 1'b0;
            akd_legacy <= 1'b0;
            akd_cnt    <= 18'd0;
            pb0        <= 1'b0;
            pb1        <= 1'b0;
            pb2        <= 1'b0;
            key_reset  <= 1'b0;
            joy_pdl0   <= Q2E_PKT_PADDLE_CENTER;
            joy_pdl1   <= Q2E_PKT_PADDLE_CENTER;
            mouse_event_stb <= 1'b0;
            mouse_dx        <= 8'h00;
            mouse_dy        <= 8'h00;
            mouse_btn0      <= 1'b0;
            mouse_btn1      <= 1'b0;
        end else begin
            mouse_event_stb <= 1'b0;
            // Clear keyboard strobe on $C010 access, or any write to $C010-$C01F
            if (((io_read || io_write) && (io_addr == 8'h10)) ||
                (io_write && (io_addr[7:4] == 4'h1))) begin
                kbd_data[7] <= 1'b0;
            end

            // AKD timeout for legacy ASCII
            if (ce_1m && akd && akd_legacy) begin
                if (akd_cnt == 18'd0) akd <= 1'b0;
                else                  akd_cnt <= akd_cnt - 1'b1;
            end

            // Process incoming bytes
            if (byte_valid) begin
                case (pkt_state)
                    PKT_NORMAL: begin
                        pkt_state <= leader(byte_in);
                        if (leader(byte_in) == PKT_NORMAL)
                            deliver_key(norm_key);
                    end

                    PKT_GP_HDR: begin
                        if (byte_in == Q2E_PKT_SPECIAL_GAMEPAD)
                            pkt_state <= PKT_GP_BTN;
                        else if (byte_in == Q2E_PKT_SPECIAL_RESET)
                            pkt_state <= PKT_RST_BTN;
                        else if (byte_in == Q2E_PKT_SPECIAL_MOUSE)
                            pkt_state <= PKT_MOUSE_BTN;
                        else begin
                            if (byte_in == Q2E_PKT_SPECIAL_KEYS_UP) akd <= 1'b0;
                            pkt_state <= PKT_NORMAL;
                        end
                    end

                    PKT_MOUSE_BTN: begin
                        mouse_btn0 <= byte_in[0];
                        mouse_btn1 <= byte_in[1];
                        pkt_state  <= PKT_MOUSE_DX;
                    end

                    PKT_MOUSE_DX: begin
                        mouse_dx   <= byte_in;
                        pkt_state  <= PKT_MOUSE_DY;
                    end

                    PKT_MOUSE_DY: begin
                        mouse_dy        <= byte_in;
                        mouse_event_stb <= 1'b1;
                        pkt_state       <= PKT_NORMAL;
                    end

                    PKT_GP_BTN: begin
                        latch_buttons(byte_in);
                        pkt_state <= PKT_GP_X;
                    end

                    PKT_GP_X: begin
                        joy_pdl0  <= byte_in;
                        pkt_state <= PKT_GP_Y;
                    end

                    PKT_GP_Y: begin
                        joy_pdl1  <= byte_in;
                        pkt_state <= PKT_NORMAL;
                    end

                    PKT_KEY_CODE: begin
                        kbd_data   <= {1'b1, byte_in[6:0]};
                        akd        <= 1'b1;
                        akd_legacy <= 1'b0; // held until FF 04
                        pkt_state  <= PKT_KEY_BTN;
                    end

                    PKT_KEY_BTN: begin
                        latch_buttons(byte_in);
                        pkt_state <= PKT_NORMAL;
                    end

                    PKT_RST_BTN: begin
                        latch_buttons(byte_in);
                        key_reset <= byte_in[3];
                        pkt_state <= PKT_NORMAL;
                    end

                    default: pkt_state <= PKT_NORMAL;
                endcase
            end
        end
    end

    assign key_strobe   = kbd_data[7];
    assign kbd_data_out = kbd_data;
    assign akd_out      = akd;
    assign kbd_reset    = key_reset;

    // $C068-$C06F mirror $C060-$C067: the IOU does not decode A3
    always @(*) begin
        case (io_addr[2:0])
            3'd1:    in_bit = pb0;
            3'd2:    in_bit = pb1;
            3'd3:    in_bit = pb2;
            3'd4:    in_bit = pdl0_active;
            3'd5:    in_bit = pdl1_active;
            default: in_bit = 1'b0;
        endcase
    end

endmodule

`default_nettype wire
