// vcfg_decode: the 0x43 video setting byte -> video_generator's three inputs.
// Shared by q2e.v and sim/tb_video_cfg.v, so the bench tests this exact decode.
// Include it inside a module (it is a function), after q2e_protocol.vh: the
// vmode numbers come from there, so the FPGA and the C side cannot disagree.
//
// vcfg = {scanl[1:0], vmode[2:0]}; returns {scanl[1:0], mon_mode[1:0], color_tv}.
//   vmode 0 Off (sharp, green text)  1 Color TV  2 Green  3 Amber  4 White  5..7 Off
// mon_mode is video_generator's encoding: 00 colour, 01 green, 10 amber, 11 white.
function [4:0] vcfg_decode(input [4:0] vcfg);
    reg [1:0] mon;
    reg       ctv;
    begin
        ctv = (vcfg[2:0] == Q2E_VMODE_COLOR_TV);
        case (vcfg[2:0])
            Q2E_VMODE_GREEN: mon = 2'b01;
            Q2E_VMODE_AMBER: mon = 2'b10;
            Q2E_VMODE_WHITE: mon = 2'b11;
            default:         mon = 2'b00;
        endcase
        vcfg_decode = {vcfg[4:3], mon, ctv};
    end
endfunction
