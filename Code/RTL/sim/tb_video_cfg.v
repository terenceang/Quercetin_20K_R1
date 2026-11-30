// ============================================================================
//  tb_video_cfg.v -- the 0x43 HDMI video setting through video_generator.
//
//  For every vcfg byte 0..31 ({scanl[1:0], vmode[2:0]}) the bench drives
//  vcfg_decode(vcfg) -- the same function q2e.v uses -- into video_generator's
//  color_tv / mon_mode / scanlines, shows a 40-column text screen whose every
//  dot is lit (or every dot dark), and checks one pixel on an even line (48)
//  and an odd line (49) against the colours typed below.
//
//  The expected colours are literals, not re-derived from the RTL:
//    Off (and vmode 5..7) / Green : lit 20,E8,20  dark 02,06,02  (P31 green)
//    Color TV                     : lit FF,FF,FF  dark 00,00,00  (colour killer: luma only)
//    Amber                        : lit FF,A0,00  dark 08,04,00  (P134)
//    White                        : lit F0,F0,F0  dark 04,04,04  (P4)
//  Scanlines are brightness-compensated: each channel becomes min(255, floor(c * k / 16)),
//  k (even, odd) = (16,16) (18,14) (21,11) (26,6) for scanl 0..3.
//
//  The character ROM is active-low (video_generator.v: "a 0 is a lit dot"), so
//  char_rom_data 8'h00 lights every dot and 8'hFF lights none.
// ============================================================================
`timescale 1ns/1ps

module tb_video_cfg;
    `include "src/q2e_protocol.vh"
    `include "src/vcfg_decode.vh"

    reg clk = 1'b0;
    always #18.5 clk = ~clk;              // ~27 MHz

    reg        reset = 1'b1;
    reg  [9:0] h_cnt = 10'd0, v_cnt = 10'd48;
    reg  [4:0] vdec  = 5'd0;
    reg  [7:0] rom   = 8'h00;
    wire [7:0] red, green, blue;

    video_generator dut (
        .clk_pixel(clk), .reset(reset), .flash_clk(1'b0),
        .h_cnt(h_cnt), .v_cnt(v_cnt),
        .text_mode(1'b1), .mixed_mode(1'b0), .page2(1'b0), .hires_mode(1'b0),
        .col80(1'b0), .dhires(1'b0), .altchar(1'b0), .store80(1'b0),
        .color_tv(vdec[0]), .scanlines(vdec[4:3]), .mon_mode(vdec[2:1]),
        .vram_addr(), .vram_data(8'hA0), .aux_data(8'hA0),
        .aux_col(), .aux_fill_addr(), .aux_fill_start(),
        .char_rom_addr(), .char_rom_data(rom),
        .red(red), .green(green), .blue(blue)
    );

    integer errors = 0;

    // Expected even-line colour for a vmode, lit or dark.
    function [23:0] want_even(input [2:0] vmode, input lit);
        case (vmode)
            3'd1:    want_even = lit ? 24'hFFFFFF : 24'h000000;   // Color TV
            3'd3:    want_even = lit ? 24'hFFA000 : 24'h080400;   // Amber
            3'd4:    want_even = lit ? 24'hF0F0F0 : 24'h040404;   // White
            default: want_even = lit ? 24'h20E820 : 24'h020602;   // Off, Green, 5..7
        endcase
    endfunction

    // Expected compensated channel: typed table, not the RTL's expression.
    function [7:0] dim(input [7:0] c, input [1:0] scanl, input odd);
        integer k, v;
        begin
            case (scanl)
                2'd1: k = odd ? 14 : 18;
                2'd2: k = odd ? 11 : 21;
                2'd3: k = odd ?  6 : 26;
                default: k = 16;
            endcase
            v = (c * k) / 16;
            dim = (v > 255) ? 8'hFF : v[7:0];
        end
    endfunction

    // Run one line up to h_cnt 200 and check the pixel the generator registered for it.
    task check_line(input [9:0] line, input [4:0] vcfg, input lit);
        reg [23:0] w;
        begin
            v_cnt = line;
            for (h_cnt = 0; h_cnt <= 10'd200; h_cnt = h_cnt + 1)
                @(posedge clk) #1;
            // red/green/blue now hold the colour for h_cnt 200
            w = want_even(vcfg[2:0], lit);
            w = {dim(w[23:16], vcfg[4:3], line[0]), dim(w[15:8], vcfg[4:3], line[0]), dim(w[7:0], vcfg[4:3], line[0])};
            if ({red, green, blue} !== w) begin
                $display("FAIL vcfg=%02h line=%0d lit=%0d got=%02h%02h%02h want=%06h",
                         vcfg, line, lit, red, green, blue, w);
                errors = errors + 1;
            end
        end
    endtask

    integer v, l;
    initial begin
        repeat (4) @(posedge clk);
        #1 reset = 1'b0;
        for (v = 0; v < 32; v = v + 1)
            for (l = 0; l < 2; l = l + 1) begin
                vdec = vcfg_decode(v[4:0]);
                rom  = l ? 8'h00 : 8'hFF;
                check_line(10'd48, v[4:0], l[0]);
                check_line(10'd49, v[4:0], l[0]);
            end
        if (errors == 0) $display("PASS: tb_video_cfg, 128 pixels (32 settings x lit/dark x even/odd)");
        else             $display("FAIL: tb_video_cfg, %0d mismatches", errors);
        $finish;
    end
endmodule
