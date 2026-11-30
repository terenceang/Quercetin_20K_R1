// Mockingboard C (PRD ch. 7): two 6522 VIAs, two AY-3-8910s, two SSI-263s,
// plus a 1982 Sound/Speech I Votrax SC-01 on VIA 0 Port B + CB2/CB1.
// Address decode as the card, not as an idealised map: A7 picks the VIA, A3:0
// its register, and A6:4 are ignored, so the VIAs mirror through the page.  A
// write with A6 set also reaches speech chip 0, with A5 set speech chip 1 (A2:0
// its register).  Reads only ever see the VIAs.
//   VIA 0 $Cn00: AY 0 (left),  CA1 = speech chip 1 A/!R
//   VIA 1 $Cn80: AY 1 (right), CA1 = speech chip 0 A/!R
// Port A is the AY data bus; port B bit 0 BC1, 1 BDIR, 2 /RESET.
// The card ties the AY and SSI-263 clock pins to the CPU clock, so ce_psg runs
// at exactly PHI0's 1.0227 MHz whatever the machine speed.
`default_nettype none

module mockingboard (
    input  wire        clk,
    input  wire        rst,
    input  wire        ce_phi2,   // one tick per CPU-side PHI2 cycle: 6522 timers
    input  wire        ce_psg,    // one tick per 1.0227 MHz PHI0 cycle: AY + SSI clock
    input  wire        bus,       // end of a CPU cycle on this slot's $Cn00 page
    input  wire        rd,
    input  wire [7:0]  a,
    input  wire [7:0]  di,
    output wire [7:0]  dout,
    output reg         irq = 1'b0,
    output wire [15:0] left,      // signed: AY 0 (0..24576) plus the speech chips
    output wire [15:0] right
);
    wire [7:0] pa0, pa1, pb0, pb1, pa0_in, pa1_in, dout0, dout1;
    wire       irq0, irq1, ca1_0, ca1_1;
    wire       sc01_ar, sc01_stb, sc01_mode;

    // VIA 0 port B is shared: PB2:0 run AY 0, and with CB2 in a strobe mode
    // (PCR $B0) the whole port is the SC-01's phoneme latch.  While it is, the
    // AY keeps the control lines it last saw, as AppleWin's WriteToORB does:
    // otherwise a phoneme with bit 2 clear resets the left AY and bits 1:0
    // strobe its bus.  The SC-01 takes the port pins (DDRB applied, an input
    // reads high), a clock after the ORB write that strobes it.
    reg [2:0] ay0_pb = 3'b111;
    reg       sc01_stb_q = 1'b0;
    always @(posedge clk) begin
        if (!sc01_mode) ay0_pb <= pb0[2:0];
        sc01_stb_q <= sc01_stb;
    end

    via6522 u_via0 (.clk(clk), .rst(rst), .ce(ce_phi2),
        .wr(bus && !rd && !a[7]), .rd(bus && rd && !a[7]), .a(a[3:0]), .di(di), .dout(dout0),
        .pa_in(pa0_in), .pa_out(pa0), .pb_out(pb0), .ca1(ca1_0), .cb1(sc01_ar), .cb2_stb(sc01_stb), .cb2_mode(sc01_mode), .irq(irq0));
    via6522 u_via1 (.clk(clk), .rst(rst), .ce(ce_phi2),
        .wr(bus && !rd && a[7]), .rd(bus && rd && a[7]), .a(a[3:0]), .di(di), .dout(dout1),
        .pa_in(pa1_in), .pa_out(pa1), .pb_out(pb1), .ca1(ca1_1), .cb1(1'b1), .cb2_stb(), .cb2_mode(), .irq(irq1));
    assign dout = a[7] ? dout1 : dout0;
    always @(posedge clk) irq <= irq0 || irq1;

    wire [15:0] left_ay, right_ay;
    wire signed [15:0] ssi0_audio, ssi1_audio, sc01_audio;

    ay8910 u_ay0 (.clk(clk), .rst(rst || !ay0_pb[2]), .ce(ce_psg), .fn(ay0_pb[1:0]),
        .di(pa0), .dout(pa0_in), .mix(left_ay));
    ay8910 u_ay1 (.clk(clk), .rst(rst || !pb1[2]), .ce(ce_psg), .fn(pb1[1:0]),
        .di(pa1), .dout(pa1_in), .mix(right_ay));

    // !PD/!RST (pin 18) is not connected on the card: a CTRL+RESET leaves the
    // speech chip alone, so these take no reset (the power-on state is the
    // registers' initial values, which an FPGA reconfiguration restores).
    ssi263 u_ssi0 (.clk(clk), .ce(ce_psg), .wr(bus && !rd && a[6]),
        .a(a[2:0]), .di(di), .ar_n(ca1_1), .audio(ssi0_audio));
    ssi263 u_ssi1 (.clk(clk), .ce(ce_psg), .wr(bus && !rd && a[5]),
        .a(a[2:0]), .di(di), .ar_n(ca1_0), .audio(ssi1_audio));

    // 1982 Sound/Speech I Votrax SC-01 on VIA0 Port B + CB2 strobe / CB1 A/R.
    votrax_sc01 u_sc01 (.clk(clk), .stb(sc01_stb_q),
        .di(pb0), .ar(sc01_ar), .audio(sc01_audio));

    // The speech chips mix equally into both channels; AY 0 is left and
    // AY 1 is right.  Unverified against the card: the Arnold clone schematic
    // sends each SSI-263's AOUT to one channel only (PRD O19).  Saturate so a loud speech phoneme cannot wrap the AY sum.
    // The sum is registered: AY + speech chips + the compare was one
    // 6-level path into audio_mix at 114 MHz, and one clk_bus of delay on a
    // 48 kHz signal is nothing.
    wire signed [17:0] mix_l = $signed({2'b00, left_ay})  + ssi0_audio + ssi1_audio + sc01_audio;
    wire signed [17:0] mix_r = $signed({2'b00, right_ay}) + ssi0_audio + ssi1_audio + sc01_audio;
    reg signed [17:0] mix_l_q = 18'sd0, mix_r_q = 18'sd0;
    always @(posedge clk) begin
        mix_l_q <= mix_l;
        mix_r_q <= mix_r;
    end
    assign left  = (mix_l_q > 18'sd32767)  ? 16'sd32767  :
                   (mix_l_q < -18'sd32768) ? -16'sd32768 : mix_l_q[15:0];
    assign right = (mix_r_q > 18'sd32767)  ? 16'sd32767  :
                   (mix_r_q < -18'sd32768) ? -16'sd32768 : mix_r_q[15:0];
endmodule

// -------------------------------------------------------------------- 6522
// wr and rd come at the end of the CPU cycle, the same tick as ce at 1 MHz.
// T1 counts N, ..., 1, 0, $FFFF, N: a free-running period of N + 2.  It also
// reloads in one-shot mode (only the interrupt is one-shot), as AppleWin does;
// the Rockwell R6522 data sheet says a one-shot T1 instead "will continue to
// decrement" from $FFFF, so this is unverified on silicon (PRD O19).
// ponytail: SR is a plain register (nothing on the card shifts); CA2, CB1, CB2
// and PB6 are unconnected there, so their flags stay 0 and T2 pulse mode stops.
// CA1 clears on a read or a write of reg 1 (ORA), as the R6522 data sheet and
// MAME; reg $F (no handshake) clears nothing.  AppleWin clears on neither.
module via6522 (
    input  wire       clk,
    input  wire       rst,
    input  wire       ce,
    input  wire       wr,
    input  wire       rd,
    input  wire [3:0] a,
    input  wire [7:0] di,
    output reg  [7:0] dout,
    input  wire [7:0] pa_in,
    output wire [7:0] pa_out,
    output wire [7:0] pb_out,
    input  wire       ca1,
    input  wire       cb1,
    output wire       cb2_stb,
    output wire       cb2_mode,
    output wire       irq
);
    reg [7:0]  orb = 8'h00, ora = 8'h00, ddrb = 8'h00, ddra = 8'h00;
    reg [7:0]  acr = 8'h00, pcr = 8'h00, sr = 8'h00;
    reg [6:0]  ier = 7'd0;
    reg        if_t1 = 1'b0, if_t2 = 1'b0, if_ca1 = 1'b0, ca1_q = 1'b1;
    reg        if_cb1 = 1'b0, cb1_q = 1'b1;
    // A power-up latch of 0 would make T1 a 2-cycle timer; software that finds
    // the card by reading T1C-L twice needs it counting from reset.
    reg [15:0] t1c = 16'hFFFF, t1l = 16'hFFFF, t2c = 16'hFFFF;
    reg [7:0]  t2l = 8'hFF;
    reg        t1_reload = 1'b0, t1_armed = 1'b0, t2_armed = 1'b0;

    assign pa_out  = (ora & ddra) | ~ddra;     // an undriven pin reads high
    assign pb_out  = (orb & ddrb) | ~ddrb;
    assign cb2_mode = (pcr[7:6] == 2'b10);     // CB2 handshake or pulse output
    assign cb2_stb  = wr && (a == 4'h0) && cb2_mode;

    wire [6:0] ifr = {if_t1, if_t2, if_cb1, 2'b00, if_ca1, 1'b0};
    assign irq = |(ifr & ier);

    always @(*)
        case (a)
            4'h0:    dout = pb_out;
            4'h1:    dout = (ora & ddra) | (pa_in & ~ddra);
            4'h2:    dout = ddrb;
            4'h3:    dout = ddra;
            4'h4:    dout = t1c[7:0];
            4'h5:    dout = t1c[15:8];
            4'h6:    dout = t1l[7:0];
            4'h7:    dout = t1l[15:8];
            4'h8:    dout = t2c[7:0];
            4'h9:    dout = t2c[15:8];
            4'hA:    dout = sr;
            4'hB:    dout = acr;
            4'hC:    dout = pcr;
            4'hD:    dout = {irq, ifr};
            4'hE:    dout = {1'b1, ier};
            default: dout = (ora & ddra) | (pa_in & ~ddra);
        endcase

    always @(posedge clk) begin
        // The timers run through reset: RESB clears only the control side.
        if (ce) begin
            t1_reload <= (t1c == 16'h0000);
            t1c       <= t1_reload ? t1l : t1c - 16'd1;
            if (!acr[5]) t2c <= t2c - 16'd1;
        end
        if (wr) begin
            if (a == 4'h4 || a == 4'h6) t1l[7:0] <= di;
            if (a == 4'h7) t1l[15:8] <= di;
            if (a == 4'h5) begin
                t1l[15:8] <= di;
                t1c       <= {di, t1l[7:0]};
                t1_reload <= 1'b0;
            end
            if (a == 4'h8) t2l <= di;
            if (a == 4'h9) t2c <= {di, t2l};
        end

        if (rst) begin
            orb <= 8'h00; ora <= 8'h00; ddrb <= 8'h00; ddra <= 8'h00;
            acr <= 8'h00; pcr <= 8'h00; sr <= 8'h00; ier <= 7'd0;
            if_t1 <= 1'b0; if_t2 <= 1'b0; if_ca1 <= 1'b0; if_cb1 <= 1'b0;
            t1_armed <= 1'b0; t2_armed <= 1'b0;
            ca1_q <= ca1; cb1_q <= cb1;
        end else begin
            // Software first, so a timeout on the same tick still sets its flag
            if (rd) begin
                if (a == 4'h4) if_t1 <= 1'b0;
                if (a == 4'h8) if_t2 <= 1'b0;
                if (a == 4'h1) if_ca1 <= 1'b0;
                if (a == 4'h0) if_cb1 <= 1'b0;
            end
            if (wr) begin
                case (a)
                    4'h0: begin orb <= di; if_cb1 <= 1'b0; end
                    4'h1: begin ora <= di; if_ca1 <= 1'b0; end
                    4'h2: ddrb <= di;
                    4'h3: ddra <= di;
                    4'h5: begin if_t1 <= 1'b0; t1_armed <= 1'b1; end
                    4'h7: if_t1 <= 1'b0;
                    4'h9: begin if_t2 <= 1'b0; t2_armed <= 1'b1; end
                    4'hA: sr   <= di;
                    4'hB: acr  <= di;
                    4'hC: pcr  <= di;
                    4'hD: begin
                        if (di[6]) if_t1  <= 1'b0;
                        if (di[5]) if_t2  <= 1'b0;
                        if (di[4]) if_cb1 <= 1'b0;
                        if (di[1]) if_ca1 <= 1'b0;
                    end
                    4'hE: ier <= di[7] ? (ier | di[6:0]) : (ier & ~di[6:0]);
                    4'hF: ora  <= di;
                    default: ;
                endcase
            end

            if (ce && t1c == 16'h0000 && (t1_armed || acr[6])) begin
                if_t1 <= 1'b1;
                if (!acr[6]) t1_armed <= 1'b0;
            end
            if (ce && !acr[5] && t2c == 16'h0000 && t2_armed) begin
                if_t2    <= 1'b1;
                t2_armed <= 1'b0;
            end

            ca1_q <= ca1;
            if (ca1 != ca1_q && ca1 == pcr[0]) if_ca1 <= 1'b1;   // PCR0: 0 falling, 1 rising
            cb1_q <= cb1;
            if (cb1 != cb1_q && cb1 == pcr[4]) if_cb1 <= 1'b1;   // PCR4: 0 falling, 1 rising
        end
    end
endmodule

// ----------------------------------------------------------------- AY-3-8910
// fn = {BDIR, BC1}.  A function runs on entry from the inactive state only
// (AppleWin GH#320), once, so R13 restarts the envelope once per write.
// f(tone) = clock / (16 TP): the toggle runs at clock / 8.  Noise shifts and the
// envelope steps at clock / 16.
module ay8910 (
    input  wire        clk,
    input  wire        rst,
    input  wire        ce,
    input  wire [1:0]  fn,
    input  wire [7:0]  di,
    output reg  [7:0]  dout,
    output reg  [15:0] mix = 16'd0
);
    reg [11:0] tp_a = 12'd0, tp_b = 12'd0, tp_c = 12'd0;
    reg [4:0]  np = 5'd0, vol_a = 5'd0, vol_b = 5'd0, vol_c = 5'd0;
    reg [7:0]  en = 8'h00, port_a = 8'h00, port_b = 8'h00;
    reg [15:0] ep = 16'd0;
    reg [3:0]  shape = 4'd0, addr = 4'd0;
    reg        addr_ok = 1'b0;
    reg [1:0]  fn_q = 2'b00;

    wire strobe = (fn_q == 2'b00);
    wire env_restart = !rst && strobe && fn == 2'b10 && addr_ok && addr == 4'd13;

    always @(*)
        if (fn != 2'b01 || !addr_ok) dout = 8'hFF;   // nothing drives the bus: pull-ups
        else case (addr)
            4'd0:  dout = tp_a[7:0];
            4'd1:  dout = {4'd0, tp_a[11:8]};
            4'd2:  dout = tp_b[7:0];
            4'd3:  dout = {4'd0, tp_b[11:8]};
            4'd4:  dout = tp_c[7:0];
            4'd5:  dout = {4'd0, tp_c[11:8]};
            4'd6:  dout = {3'd0, np};
            4'd7:  dout = en;
            4'd8:  dout = {3'd0, vol_a};
            4'd9:  dout = {3'd0, vol_b};
            4'd10: dout = {3'd0, vol_c};
            4'd11: dout = ep[7:0];
            4'd12: dout = ep[15:8];
            4'd13: dout = {4'd0, shape};
            4'd14: dout = port_a;
            4'd15: dout = port_b;
        endcase

    always @(posedge clk) begin
        fn_q <= fn;
        if (rst) begin
            tp_a <= 12'd0; tp_b <= 12'd0; tp_c <= 12'd0; np <= 5'd0;
            vol_a <= 5'd0; vol_b <= 5'd0; vol_c <= 5'd0; en <= 8'h00;
            ep <= 16'd0; shape <= 4'd0; port_a <= 8'h00; port_b <= 8'h00;
            addr <= 4'd0; addr_ok <= 1'b0;
        end else if (strobe) begin
            if (fn == 2'b11) begin
                addr    <= di[3:0];
                addr_ok <= (di[7:4] == 4'h0);    // high nibble is the chip address
            end
            if (fn == 2'b10 && addr_ok)
                case (addr)
                    4'd0:  tp_a[7:0]  <= di;
                    4'd1:  tp_a[11:8] <= di[3:0];
                    4'd2:  tp_b[7:0]  <= di;
                    4'd3:  tp_b[11:8] <= di[3:0];
                    4'd4:  tp_c[7:0]  <= di;
                    4'd5:  tp_c[11:8] <= di[3:0];
                    4'd6:  np         <= di[4:0];
                    4'd7:  en         <= di;
                    4'd8:  vol_a      <= di[4:0];
                    4'd9:  vol_b      <= di[4:0];
                    4'd10: vol_c      <= di[4:0];
                    4'd11: ep[7:0]    <= di;
                    4'd12: ep[15:8]   <= di;
                    4'd13: shape      <= di[3:0];
                    4'd14: port_a     <= di;
                    4'd15: port_b     <= di;
                endcase
        end
    end

    // ------------------------------------------------------- generators
    reg [3:0]  pre = 4'd0;
    wire ce8  = ce && (pre[2:0] == 3'd7);
    wire ce16 = ce && (pre == 4'd15);
    always @(posedge clk) if (ce) pre <= pre + 4'd1;

    // A period of 0 acts as 1: the +1 compare fires every tick
    reg [11:0] cnt_a = 12'd0, cnt_b = 12'd0, cnt_c = 12'd0;
    reg        tone_a = 1'b0, tone_b = 1'b0, tone_c = 1'b0;
    reg [4:0]  cnt_n = 5'd0;
    reg [16:0] lfsr = 17'd1;
    reg [15:0] cnt_e = 16'd0;
    reg [3:0]  env = 4'd15;
    reg        env_inv = 1'b0, env_hold = 1'b0, env_stop = 1'b0, env_alt = 1'b0;
    // A clock ahead of the CE chain it feeds; cnt_e only moves on ce16, so it has settled by then
    reg        e_hit = 1'b0;
    always @(posedge clk) e_hit <= {1'b0, cnt_e} + 17'd1 >= {1'b0, ep};

    // The tone timers use the same registered-compare shape: the add+compare
    // (13-bit) runs every clk into a flop and the ce8 edge consumes the flag,
    // so the counter's own RESET/toggle does not sit behind a 13-bit compare
    // (it was the audit's #2 clk_bus path family, 8 of the top-25 endpoints).
    // cnt_a/b/c only move on ce8, so the flag at that edge is the compare of
    // the same pre-edge count -- bit-identical decisions, shorter path.
    reg        hit_a = 1'b0, hit_b = 1'b0, hit_c = 1'b0;
    always @(posedge clk) begin
        hit_a <= {1'b0, cnt_a} + 13'd1 >= {1'b0, tp_a};
        hit_b <= {1'b0, cnt_b} + 13'd1 >= {1'b0, tp_b};
        hit_c <= {1'b0, cnt_c} + 13'd1 >= {1'b0, tp_c};
    end

    always @(posedge clk) begin
        if (ce8) begin
            if (hit_a) begin cnt_a <= 12'd0; tone_a <= ~tone_a; end
            else cnt_a <= cnt_a + 12'd1;
            if (hit_b) begin cnt_b <= 12'd0; tone_b <= ~tone_b; end
            else cnt_b <= cnt_b + 12'd1;
            if (hit_c) begin cnt_c <= 12'd0; tone_c <= ~tone_c; end
            else cnt_c <= cnt_c + 12'd1;
        end
        if (ce16) begin
            if ({1'b0, cnt_n} + 6'd1 >= {1'b0, np}) begin
                cnt_n <= 5'd0;
                lfsr  <= {lfsr[0] ^ lfsr[3], lfsr[16:1]};
            end else
                cnt_n <= cnt_n + 5'd1;
        end
        if (env_restart) begin
            // Shape: C, Att, Alt, Hold.  C = 0 falls to level 0 and stays.
            cnt_e    <= 16'd0;
            env      <= 4'd15;
            env_stop <= 1'b0;
            env_inv  <= di[2];
            env_hold <= !di[3] || di[0];
            env_alt  <= di[3] ? di[1] : di[2];
        end else if (ce16) begin
            if (e_hit) begin
                cnt_e <= 16'd0;
                if (!env_stop) begin
                    if (env != 4'd0)  env <= env - 4'd1;
                    else if (env_hold) begin
                        env_stop <= 1'b1;
                        if (env_alt) env_inv <= ~env_inv;
                    end else begin
                        env <= 4'd15;
                        if (env_alt) env_inv <= ~env_inv;
                    end
                end
            end else
                cnt_e <= cnt_e + 16'd1;
        end
    end

    // ------------------------------------------------------- output
    // Measured AY-3-8910 ladder (Westcott, in MAME ay8910.cpp): the pin idles
    // at 1.147 V and each level adds V(level) - V(0), normalized so level 15
    // peaks at 8192 (three voices then 24576, leaving the speaker 8191 of
    // 16-bit headroom: the mix cannot clip, so no limiter).  These are the
    // real non-uniform steps: ~15 codes at the bottom, ~1000 at the top.
    function [13:0] amp(input [3:0] level);
        case (level)
            4'd0:  amp = 14'd0;     4'd1:  amp = 14'd86;
            4'd2:  amp = 14'd126;   4'd3:  amp = 14'd177;
            4'd4:  amp = 14'd257;   4'd5:  amp = 14'd377;
            4'd6:  amp = 14'd520;   4'd7:  amp = 14'd869;
            4'd8:  amp = 14'd1080;  4'd9:  amp = 14'd1772;
            4'd10: amp = 14'd2435;  4'd11: amp = 14'd3201;
            4'd12: amp = 14'd4202;  4'd13: amp = 14'd5219;
            4'd14: amp = 14'd6706;  4'd15: amp = 14'd8192;
        endcase
    endfunction

    wire [3:0] env_out = env_inv ? ~env : env;
    wire on_a = (tone_a | en[0]) & (lfsr[0] | en[3]);
    wire on_b = (tone_b | en[1]) & (lfsr[0] | en[4]);
    wire on_c = (tone_c | en[2]) & (lfsr[0] | en[5]);

    reg [13:0] amp_a = 14'd0, amp_b = 14'd0, amp_c = 14'd0;
    always @(posedge clk) begin
        amp_a <= on_a ? amp(vol_a[4] ? env_out : vol_a[3:0]) : 14'd0;
        amp_b <= on_b ? amp(vol_b[4] ? env_out : vol_b[3:0]) : 14'd0;
        amp_c <= on_c ? amp(vol_c[4] ? env_out : vol_c[3:0]) : 14'd0;
        mix   <= amp_a + amp_b + amp_c;
    end
endmodule

// ------------------------------------------------------------------- SSI-263
// Registers and the A/!R handshake, timed as the SSI-263A data sheet and
// AppleWin agree: DR1:DR0 = reg 0 bits 7:6 (data sheet; MAME's bits 6:5 are
// wrong), RATE = reg 2 bits 7:4, phoneme = frame x (4 - DUR) with frame =
// 4096 x (16 - RATE) / XCK.  The RTL counts 4095 per frame (0.02 % short).  The
// phoneme repeats until replaced by a reg 0 write or CTL=1; A/!R asserts at each
// completion while enabled and is released by a write to regs 0-2 or CTL=1.
//
// Reg 4 (aliased at 4-7) is the filter frequency: the vocal-tract filter clock
// is XCK / (2 x (256 - FF)).  Only FF = $FF is modelled, the power-on value:
// it puts the filter clock at XCK / 2 and every formant ~25x up, out of the
// audio band, so the chip is silent until software writes a real value (as
// AppleWin).  Any other value speaks with the fixed formant tables.
//
// Not modelled (data sheet behaviour, PRD O14): the formant shift with reg 4
// (the data sheet's bass/baritone voices); the articulation rate T2:T0 and the amplitude glide (formants and
// amplitude switch at once); transitioned inflection (I10:I6 target, I5:I3
// rate) and the low inflection bits (pitch uses I11:I7 only); frame-timing
// mode (DR = 01 at CTL 1->0 should request every frame, not every 3 frames).
//
// The voice is driven by the chip's own phoneme ROM: 64 phonemes x 29 bits,
// read off the die (Code/RTL/src/ssi263_rom_bits.csv, from tgeczy/ssi263-speech
// and Visual6502.org's SSI-263P photographs), decoded to three 4-bit formant
// codes, separate voice and fricative amplitudes, and voiced/fricative flags by
// Code/RTL/tools/gen_ssi263_table.py.  The code->hertz scale is Casso's SC-01A capacitor
// fit, the only published decode of those bits; the die read, the field
// mapping and what is still disputed are documented in that project's
// docs/die.md.  Pitch is the datasheet law, XCK / (8 * (4096 - I)), with I the
// 12-bit inflection value scattered over regs 1 and 2.
//
// The engine is three one-pole sections at a 48.7 kHz sample tick, excited by a
// glottal pulse (voice amplitude) or the LFSR (fricative amplitude), with the
// fricative branch entering after F1 so a sibilant is not low-passed by the
// vowel formant.  Each section runs one multiply, sequenced over the 21 clocks
// a sample has, so one multiplier per chip serves all three.  It is not the
// chip's five-pole switched-capacitor ladder: real resonators with the bandwidth
// Casso measured are the next step, and O14's recorded sample bank remains the
// exact-timbre upgrade.

module ssi263 (
    input  wire       clk,
    input  wire       ce,
    input  wire       wr,
    input  wire [2:0] a,
    input  wire [7:0] di,
    output reg        ar_n = 1'b1,
    output reg signed [15:0] audio = 16'sd0
);
    localparam [17:0] FRAME = 18'd4095;    // one rate unit, 4.004 ms

    // The phoneme ROM, its formant-coefficient tables and the datasheet pitch
    // law, generated by Code/RTL/tools/gen_ssi263_table.py.
    `include "src/ssi263_phonemes.vh"

    reg [1:0]  dur = 2'd0;                 // reg 0 bits 7:6, also the A/!R mode
    reg [3:0]  rate = 4'd0;                // reg 2 bits 7:4
    reg [7:0]  infl = 8'd0;                // reg 1 = inflection I10..I3
    reg [3:0]  iext = 4'd0;                // reg 2 bits 3:0 = {I11, I2..I0}
    reg [3:0]  amp = 4'd0;                 // reg 3 bits 3:0
    reg        ctl = 1'b1, int_en = 1'b0, active = 1'b0;
    reg        ff_off = 1'b1;              // reg 4 = $FF: filter out of band
    reg [17:0] reload = 18'd0, cnt = 18'd0;
    reg        cnt_load = 1'b0;            // load cnt from reload next tick

    // (16 - RATE) x 4095 x (4 - DUR).  Kept as one multiply (it maps to a DSP,
    // which placed cleaner than fabric carry chains next to the DDR3 shadow):
    // reload only changes on a register write, so the cost is irrelevant.
    // cnt is loaded from the registered reload a tick later (cnt_load) rather
    // than from the product itself: rate -> multiply -> cnt was a 2.7 ns miss.
    wire [4:0] units = 5'd16 - {1'b0, rate};             // 16 - RATE, 1..16
    wire [17:0] reload_next = units * FRAME * (5'd4 - {3'b0, di[7:6]});

    // The phoneme's parameters, straight out of the ROM at the reg 0 write.
    wire [21:0] par     = ph_rom(di[5:0]);
    wire [11:0] infl12  = {iext[3], infl, iext[2:0]};

    reg [7:0]  va8 = 8'd0, fa8 = 8'd0;     // voice / fricative excitation
    reg [7:0]  a1 = 8'd0, a2 = 8'd0, a3 = 8'd0;   // one-pole increments
    reg        voiced_q = 1'b0, fric_q = 1'b0;
    reg [15:0] pinc = 16'd0;               // glottal phase increment
    reg [21:0] par_q = 22'd0;              // the ROM row, one cycle behind
    reg        par_stb = 1'b0;

    // ~48.7 kHz sample tick from the 1.0227 MHz PSG clock (21 ticks).
    reg [4:0]  sdiv = 5'd0;
    wire       sample_tick = ce && (sdiv == 5'd20);
    always @(posedge clk)
        if (ce) sdiv <= (sdiv == 5'd20) ? 5'd0 : sdiv + 5'd1;

    reg [15:0] phase = 16'd0, lfsr = 16'hACE1;
    reg signed [17:0] s1 = 18'sd0, s2 = 18'sd0, s3 = 18'sd0;
    reg signed [17:0] x_q = 18'sd0, mul_a = 18'sd0;
    reg [8:0]  mul_b = 9'd0;
    reg signed [25:0] prd = 26'sd0;
    reg [3:0]  scnt = 4'd0;
    reg        run  = 1'b0;

    // Excitation: a square glottal pulse scaled by the phoneme's voice
    // amplitude, plus white noise scaled by its fricative amplitude.
    wire signed [17:0] vx = phase[15] ? $signed({2'b00, va8}) : -$signed({2'b00, va8});
    wire signed [17:0] nx = lfsr[0]  ? $signed({2'b00, fa8}) : -$signed({2'b00, fa8});
    wire signed [17:0] exc = (voiced_q ? vx : 18'sd0) + (fric_q ? nx : 18'sd0);

    // One-pole section: s += ((in - s) * alpha) >> 8, one multiply per stage.
    wire signed [17:0] s1_n = s1 + (prd >>> 8);
    wire signed [17:0] s2_n = s2 + (prd >>> 8);
    wire signed [17:0] s3_n = s3 + (prd >>> 8);

    // Output: the difference across the tract (a band from F1 to F3), scaled by
    // the amplitude register at the last two states, so the multiply and the
    // saturate are separate clocks.  Gain picked from Code/RTL/tools/model_ssi263.py so
    // nothing clips; tb_audio measures phoneme A at amplitude 15 peaking at
    // 3600 of 32767 (2026-11-11).  Real-card level against the AYs is unmeasured.
    wire signed [25:0] yg = prd <<< 3;

    always @(posedge clk) begin
        // Down-counter, not an up-counter plus a >= compare: the compare was
        // an 18-bit carry chain into ar_n and the developer image's limiter.
        // cnt counts the ce ticks left in the phoneme; zero-test instead.
        if (ce && active && !ctl && !cnt_load) begin
            if (cnt <= 18'd1) begin
                if (int_en) ar_n <= 1'b0;
                cnt <= reload;                       // the phoneme repeats
            end else
                cnt <= cnt - 18'd1;
        end
        // cnt_load copies the registered reload in, so the phoneme restarts one
        // tick after the register write rather than off the multiply.
        if (cnt_load) begin
            cnt      <= reload;
            cnt_load <= 1'b0;
        end

        // ---- the sample sequencer: F1, then F2, then F3, then publish
        if (sample_tick) begin
            phase <= phase + pinc;
            lfsr  <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            x_q   <= exc;
            run   <= 1'b1;
            scnt  <= 4'd0;
        end
        if (run) begin
            case (scnt)
                4'd0:  begin mul_a <= x_q - s1;                    mul_b <= {1'b0, a1}; end
                4'd1:  prd <= mul_a * $signed({1'b0, mul_b});
                4'd2:  s1  <= s1_n;
                // A fricative enters after F1: the vowel formant would low-pass
                // the hiss before F2 ever saw it (Casso measured the same).
                4'd3:  begin mul_a <= (fric_q ? x_q : s1) - s2;    mul_b <= {1'b0, a2}; end
                4'd4:  prd <= mul_a * $signed({1'b0, mul_b});
                4'd5:  s2  <= s2_n;
                4'd6:  begin mul_a <= s2 - s3;                     mul_b <= {1'b0, a3}; end
                4'd7:  prd <= mul_a * $signed({1'b0, mul_b});
                4'd8:  begin s3 <= s3_n; mul_a <= s1 - s3_n;       mul_b <= {5'd0, amp}; end
                4'd9:  prd <= mul_a * $signed({1'b0, mul_b});
                default: begin
                    run <= 1'b0;
                    if (ctl || !active || amp == 4'd0 || ff_off)
                        audio <= 16'sd0;
                    else if (yg > 26'sd32767)
                        audio <= 16'sd32767;
                    else if (yg < -26'sd32768)
                        audio <= -16'sd32768;
                    else
                        audio <= yg[15:0];
                end
            endcase
            scnt <= scnt + 4'd1;
        end

        // The ROM lookup and the coefficient lookups are two cycles, not one:
        // a 64-entry row mux feeding a 16-entry coefficient mux is five LUT
        // levels on the write strobe, and the write is a 114 MHz path.
        if (par_stb) begin
            va8      <= {par_q[19:16], 4'h0};      // voice amplitude, x16
            fa8      <= {2'b00, par_q[15:12], 2'b00};  // fricative, x4 (balance)
            voiced_q <= par_q[20];
            fric_q   <= par_q[21];
            a1       <= alf1(par_q[11:8]);
            a2       <= alf2(par_q[7:4]);
            a3       <= alf3(par_q[3:0]);
            par_stb  <= 1'b0;
        end

        if (wr) begin
            if (a <= 3'd2) ar_n <= 1'b1;           // regs 0,1,2 release A/!R
            if (a == 3'd0) begin                   // DUR + phoneme: (re)start
                dur      <= di[7:6];
                reload   <= reload_next;
                cnt_load <= 1'b1;
                active   <= 1'b1;
                par_q    <= par;
                par_stb  <= 1'b1;
            end
            if (a == 3'd1) begin                   // inflection, I10..I3
                infl <= di;
                pinc <= pitch_inc({iext[3], di, iext[2:0]} >> 7);
            end
            if (a == 3'd2) begin                   // RATE, and the I11/I2..I0 half
                rate <= di[7:4];
                iext <= di[3:0];
                pinc <= pitch_inc({di[3], infl, di[2:0]} >> 7);
            end
            if (a[2]) ff_off <= (di == 8'hFF);     // filter frequency, regs 4-7
            if (a == 3'd3) begin                   // CTL / articulation / amplitude
                ctl <= di[7];
                amp <= di[3:0];
                if (di[7]) ar_n <= 1'b1;           // power-down releases A/!R
                else if (ctl) begin                // 1 to 0: out of standby, play
                    int_en <= (dur != 2'd0);
                    cnt    <= reload;
                end
            end
        end
    end
endmodule

// ------------------------------------------------------------------ Votrax SC-01
// Models the 1982 Sound/Speech I Votrax SC-01 on VIA0 Port B + CB2/CB1:
//   - stb pulses for 1 clk_bus after a VIA0 ORB ($Cn00) write with CB2 handshake.
//   - di is VIA0 port B: di[5:0] selects one of 64 phonemes ($3F = STOP), di[7:6] selects inflection.
//   - ar drops low while the phoneme plays, then rises to 1 (triggering VIA0
//     CB1 / IFR bit 4) when the phoneme duration expires.
//   - Uses 2 BSRAMs (f2v_ram, f2n_ram) and a time-multiplexed 25x18 DSP MAC
//     implementing the MAME-exact cascaded filter chain at ~41.38 kHz
//     (~745 kHz master clock / 18).
//   - SSOT note: CLK_DIV and FN_A0/FN_B1/FN_B2 are coupled to clk = 114.545454 MHz.
module votrax_sc01 #(
    parameter CLK_DIV = 2768
) (
    input  wire       clk,
    input  wire       stb,      // 1-cycle strobe on VIA0 ORB write
    input  wire [7:0] di,       // [7:6] inflection, [5:0] phoneme
    output reg        ar = 1'b1,
    output reg signed [15:0] audio = 16'sd0
);
    function [44:0] sc01_rom(input [5:0] ph);
        case (ph)
            6'h00: sc01_rom = 45'h026170B008F9;
            6'h01: sc01_rom = 45'h02E270B008F9;
            6'h02: sc01_rom = 45'h04C260B008F9;
            6'h03: sc01_rom = 45'h11E330C00907;
            6'h04: sc01_rom = 45'h01FD68C0F604;
            6'h05: sc01_rom = 45'h02E160B00BF6;
            6'h06: sc01_rom = 45'h042150B00BF6;
            6'h07: sc01_rom = 45'h03A778E1FB12;
            6'h08: sc01_rom = 45'h02E260B003FF;
            6'h09: sc01_rom = 45'h024240C00AF5;
            6'h0A: sc01_rom = 45'h034250C00AF5;
            6'h0B: sc01_rom = 45'h04C250C00AF5;
            6'h0C: sc01_rom = 45'h0425609F03A1;
            6'h0D: sc01_rom = 45'h034360DF08C1;
            6'h0E: sc01_rom = 45'h02F650C003F1;
            6'h0F: sc01_rom = 45'h02E77691F312;
            6'h10: sc01_rom = 45'h02E779E1FB02;
            6'h11: sc01_rom = 45'h04C739E1FB02;
            6'h12: sc01_rom = 45'h02E65BD40312;
            6'h13: sc01_rom = 45'h05C130A002FD;
            6'h14: sc01_rom = 45'h04C230BC0CC2;
            6'h15: sc01_rom = 45'h05C240B003FF;
            6'h16: sc01_rom = 45'h042150A002F8;
            6'h17: sc01_rom = 45'h074140A002F8;
            6'h18: sc01_rom = 45'h042370F002A6;
            6'h19: sc01_rom = 45'h03541480FA03;
            6'h1A: sc01_rom = 45'h01EA37E1FA11;
            6'h1B: sc01_rom = 45'h02E73190F805;
            6'h1C: sc01_rom = 45'h02F760800AF2;
            6'h1D: sc01_rom = 45'h04252494F304;
            6'h1E: sc01_rom = 45'h025880E009F1;
            6'h1F: sc01_rom = 45'h03A82FC00704;
            6'h20: sc01_rom = 45'h074240B00BF6;
            6'h21: sc01_rom = 45'h02A170E00EF3;
            6'h22: sc01_rom = 45'h034160D00D81;
            6'h23: sc01_rom = 45'h01E470B003FC;
            6'h24: sc01_rom = 45'h098240B003FF;
            6'h25: sc01_rom = 45'h04352681F204;
            6'h26: sc01_rom = 45'h074240B001F7;
            6'h27: sc01_rom = 45'h074240C00AF5;
            6'h28: sc01_rom = 45'h074240A001F3;
            6'h29: sc01_rom = 45'h042160D00EC2;
            6'h2A: sc01_rom = 45'h02F72FC00604;
            6'h2B: sc01_rom = 45'h03A4703004C6;
            6'h2C: sc01_rom = 45'h074130E00EF2;
            6'h2D: sc01_rom = 45'h0344909000F3;
            6'h2E: sc01_rom = 45'h074130B009FD;
            6'h2F: sc01_rom = 45'h042130B009FD;
            6'h30: sc01_rom = 45'h03A160A002FD;
            6'h31: sc01_rom = 45'h02E470B003FC;
            6'h32: sc01_rom = 45'h042360B003FC;
            6'h33: sc01_rom = 45'h074350B003FC;
            6'h34: sc01_rom = 45'h034150B001F7;
            6'h35: sc01_rom = 45'h04C240A001F7;
            6'h36: sc01_rom = 45'h0264908004F5;
            6'h37: sc01_rom = 45'h03A250A001F3;
            6'h38: sc01_rom = 45'h034641C00713;
            6'h39: sc01_rom = 45'h02E813A00805;
            6'h3A: sc01_rom = 45'h05C1403004F6;
            6'h3B: sc01_rom = 45'h074250B008F9;
            6'h3C: sc01_rom = 45'h04C250E00EF2;
            6'h3D: sc01_rom = 45'h098350A002FD;
            6'h3E: sc01_rom = 45'h174440C00907;
            6'h3F: sc01_rom = 45'h01F110C40907;
        endcase
    endfunction

    function [53:0] f1_rom(input [3:0] idx);
        case (idx)
            4'd0: f1_rom = 54'h0001EC050C7ED7;
            4'd1: f1_rom = 54'h00041C057C7ED7;
            4'd2: f1_rom = 54'h00061C05E87ED7;
            4'd3: f1_rom = 54'h00083C06587ED7;
            4'd4: f1_rom = 54'h000A2C06C07ED7;
            4'd5: f1_rom = 54'h000C4C07307ED7;
            4'd6: f1_rom = 54'h000E5C079C7ED7;
            4'd7: f1_rom = 54'h00107C080C7ED7;
            4'd8: f1_rom = 54'h00126C08747ED7;
            4'd9: f1_rom = 54'h00148C08E47ED7;
            4'd10: f1_rom = 54'h00168C09507ED7;
            4'd11: f1_rom = 54'h0018AC09C47ED7;
            4'd12: f1_rom = 54'h001A9C0A287ED7;
            4'd13: f1_rom = 54'h001CBC0A9C7ED7;
            4'd14: f1_rom = 54'h001ECC0B087ED7;
            4'd15: f1_rom = 54'h0020EC0B787ED7;
        endcase
    endfunction

    function [53:0] f3_rom(input [3:0] idx);
        case (idx)
            4'd0: f3_rom = 54'h00140C1F947D1A;
            4'd1: f3_rom = 54'h00193C24C87D1B;
            4'd2: f3_rom = 54'h001E8C2A0C7D1D;
            4'd3: f3_rom = 54'h0023BC2F3C7D1E;
            4'd4: f3_rom = 54'h00293C34B07D1F;
            4'd5: f3_rom = 54'h002E6C39DC7D21;
            4'd6: f3_rom = 54'h0033AC3F187D22;
            4'd7: f3_rom = 54'h0038DC44407D23;
            4'd8: f3_rom = 54'h003E4C49A87D24;
            4'd9: f3_rom = 54'h00436C4ECC7D26;
            4'd10: f3_rom = 54'h0048AC53FC7D27;
            4'd11: f3_rom = 54'h004DCC591C7D28;
            4'd12: f3_rom = 54'h00532C5E7C7D2A;
            4'd13: f3_rom = 54'h00584C63947D2B;
            4'd14: f3_rom = 54'h005D7C68C07D2C;
            4'd15: f3_rom = 54'h00629C6DD47D2D;
        endcase
    endfunction

    (* syn_ramstyle = "block_ram" *) reg [35:0] f2v_ram [0:511];
    (* syn_ramstyle = "block_ram" *) reg [35:0] f2n_ram [0:511];
    initial begin
        f2v_ram[  0] = 36'h0EB0C3058; f2n_ram[  0] = 36'hA66A49DA8;
        f2v_ram[  1] = 36'h0E91540EA; f2n_ram[  1] = 36'hD57CF5ADA;
        f2v_ram[  2] = 36'h0E61F518C; f2n_ram[  2] = 36'hE58DA6A01;
        f2v_ram[  3] = 36'h0E4280219; f2n_ram[  3] = 36'hEC3DCB9B9;
        f2v_ram[  4] = 36'h0E23162AF; f2n_ram[  4] = 36'hF09DC5999;
        f2v_ram[  5] = 36'h0E039D337; f2n_ram[  5] = 36'hF33DAB991;
        f2v_ram[  6] = 36'h0DE4323CD; f2n_ram[  6] = 36'hF55D81995;
        f2v_ram[  7] = 36'h0DC4B4450; f2n_ram[  7] = 36'hF6BD569A0;
        f2v_ram[  8] = 36'h0DB5164B2; f2n_ram[  8] = 36'hF78D329AB;
        f2v_ram[  9] = 36'h0D9593531; f2n_ram[  9] = 36'hF87D009BC;
        f2v_ram[ 10] = 36'h0D761F5BE; f2n_ram[ 10] = 36'hF94CC79D3;
        f2v_ram[ 11] = 36'h0D5699638; f2n_ram[ 11] = 36'hF9EC939E8;
        f2v_ram[ 12] = 36'h0D371B6BC; f2n_ram[ 12] = 36'hFA7C5AA00;
        f2v_ram[ 13] = 36'h0D1791732; f2n_ram[ 13] = 36'hFAEC25A17;
        f2v_ram[ 14] = 36'h0D08137B5; f2n_ram[ 14] = 36'hFB4BEAA31;
        f2v_ram[ 15] = 36'h0CE885827; f2n_ram[ 15] = 36'hFB9BB5A49;
        f2v_ram[ 16] = 36'h13E0E9058; f2n_ram[ 16] = 36'h940927ECC;
        f2v_ram[ 17] = 36'h13B1790EA; f2n_ram[ 17] = 36'hC99C3DB95;
        f2v_ram[ 18] = 36'h13821A18C; f2n_ram[ 18] = 36'hDD6D2AA80;
        f2v_ram[ 19] = 36'h1352A5218; f2n_ram[ 19] = 36'hE5FD6DA1A;
        f2v_ram[ 20] = 36'h13233A2AF; f2n_ram[ 20] = 36'hEB9D7C9E6;
        f2v_ram[ 21] = 36'h12F3C0336; f2n_ram[ 21] = 36'hEEFD6E9D1;
        f2v_ram[ 22] = 36'h12C4553CD; f2n_ram[ 22] = 36'hF1BD4F9CB;
        f2v_ram[ 23] = 36'h12A4D644F; f2n_ram[ 23] = 36'hF38D2A9CF;
        f2v_ram[ 24] = 36'h1285384B1; f2n_ram[ 24] = 36'hF4AD0A9D6;
        f2v_ram[ 25] = 36'h1255B5530; f2n_ram[ 25] = 36'hF5DCDE9E2;
        f2v_ram[ 26] = 36'h1236415BD; f2n_ram[ 26] = 36'hF6FCA89F4;
        f2v_ram[ 27] = 36'h1206BA637; f2n_ram[ 27] = 36'hF7CC78A06;
        f2v_ram[ 28] = 36'h11E73C6BA; f2n_ram[ 28] = 36'hF88C41A1B;
        f2v_ram[ 29] = 36'h11B7B1730; f2n_ram[ 29] = 36'hF91C0FA30;
        f2v_ram[ 30] = 36'h1198337B3; f2n_ram[ 30] = 36'hF9ABD6A48;
        f2v_ram[ 31] = 36'h1178A4825; f2n_ram[ 31] = 36'hFA1BA3A5E;
        f2v_ram[ 32] = 36'h19010E058; f2n_ram[ 32] = 36'h85683FFB6;
        f2v_ram[ 33] = 36'h18D19E0EA; f2n_ram[ 33] = 36'hBF0B98C3C;
        f2v_ram[ 34] = 36'h18923E18C; f2n_ram[ 34] = 36'hD5ECB8AF5;
        f2v_ram[ 35] = 36'h1852C9218; f2n_ram[ 35] = 36'hE00D14A76;
        f2v_ram[ 36] = 36'h18135D2AE; f2n_ram[ 36] = 36'hE6CD35A30;
        f2v_ram[ 37] = 36'h17E3E3335; f2n_ram[ 37] = 36'hEAED34A0F;
        f2v_ram[ 38] = 36'h17A4783CC; f2n_ram[ 38] = 36'hEE4D1E9FF;
        f2v_ram[ 39] = 36'h1774F844E; f2n_ram[ 39] = 36'hF07D009FC;
        f2v_ram[ 40] = 36'h17555A4B0; f2n_ram[ 40] = 36'hF1DCE49FF;
        f2v_ram[ 41] = 36'h1725D752F; f2n_ram[ 41] = 36'hF35CBCA07;
        f2v_ram[ 42] = 36'h16E6625BC; f2n_ram[ 42] = 36'hF4BC8BA15;
        f2v_ram[ 43] = 36'h16B6DA636; f2n_ram[ 43] = 36'hF5BC5DA24;
        f2v_ram[ 44] = 36'h16875C6B9; f2n_ram[ 44] = 36'hF6AC2AA36;
        f2v_ram[ 45] = 36'h1657D172F; f2n_ram[ 45] = 36'hF75BFAA49;
        f2v_ram[ 46] = 36'h1628527B2; f2n_ram[ 46] = 36'hF80BC2A5F;
        f2v_ram[ 47] = 36'h15F8C3824; f2n_ram[ 47] = 36'hF89B91A73;
        f2v_ram[ 48] = 36'h1E3134058; f2n_ram[ 48] = 36'h795780076;
        f2v_ram[ 49] = 36'h1DF1C30EA; f2n_ram[ 49] = 36'hB57B04CD3;
        f2v_ram[ 50] = 36'h1DA26318B; f2n_ram[ 50] = 36'hCEDC4CB64;
        f2v_ram[ 51] = 36'h1D62ED217; f2n_ram[ 51] = 36'hDA5CC0ACE;
        f2v_ram[ 52] = 36'h1D13812AE; f2n_ram[ 52] = 36'hE22CF1A77;
        f2v_ram[ 53] = 36'h1CD406335; f2n_ram[ 53] = 36'hE6FCFBA4B;
        f2v_ram[ 54] = 36'h1C949A3CB; f2n_ram[ 54] = 36'hEAECEEA32;
        f2v_ram[ 55] = 36'h1C551B44D; f2n_ram[ 55] = 36'hED8CD6A29;
        f2v_ram[ 56] = 36'h1C257C4B0; f2n_ram[ 56] = 36'hEF2CBFA28;
        f2v_ram[ 57] = 36'h1BE5F852E; f2n_ram[ 57] = 36'hF0EC9BA2C;
        f2v_ram[ 58] = 36'h1BA6835BA; f2n_ram[ 58] = 36'hF27C6EA35;
        f2v_ram[ 59] = 36'h1B66FB634; f2n_ram[ 59] = 36'hF3AC43A41;
        f2v_ram[ 60] = 36'h1B277C6B7; f2n_ram[ 60] = 36'hF4CC12A51;
        f2v_ram[ 61] = 36'h1AF7F172D; f2n_ram[ 61] = 36'hF5ABE4A61;
        f2v_ram[ 62] = 36'h1AB8727B0; f2n_ram[ 62] = 36'hF67BAFA75;
        f2v_ram[ 63] = 36'h1A78E2822; f2n_ram[ 63] = 36'hF71B80A88;
        f2v_ram[ 64] = 36'h225152058; f2n_ram[ 64] = 36'h7126FE0F8;
        f2v_ram[ 65] = 36'h2201E10E9; f2n_ram[ 65] = 36'hAE7A97D41;
        f2v_ram[ 66] = 36'h21B28018B; f2n_ram[ 66] = 36'hC97BFBBB7;
        f2v_ram[ 67] = 36'h21630A217; f2n_ram[ 67] = 36'hD5FC7FB11;
        f2v_ram[ 68] = 36'h21139E2AD; f2n_ram[ 68] = 36'hDE8CBDAAD;
        f2v_ram[ 69] = 36'h20C423334; f2n_ram[ 69] = 36'hE3ECCFA7A;
        f2v_ram[ 70] = 36'h2074B63CA; f2n_ram[ 70] = 36'hE83CC9A5A;
        f2v_ram[ 71] = 36'h20353644C; f2n_ram[ 71] = 36'hEB2CB6A4C;
        f2v_ram[ 72] = 36'h1FF5974AF; f2n_ram[ 72] = 36'hECFCA1A48;
        f2v_ram[ 73] = 36'h1FB61352D; f2n_ram[ 73] = 36'hEEEC81A48;
        f2v_ram[ 74] = 36'h1F669E5B9; f2n_ram[ 74] = 36'hF0BC57A4F;
        f2v_ram[ 75] = 36'h1F2715633; f2n_ram[ 75] = 36'hF21C2EA59;
        f2v_ram[ 76] = 36'h1EE7966B6; f2n_ram[ 76] = 36'hF34BFFA66;
        f2v_ram[ 77] = 36'h1EA80A72C; f2n_ram[ 77] = 36'hF44BD3A75;
        f2v_ram[ 78] = 36'h1E588B7AF; f2n_ram[ 78] = 36'hF53BA0A87;
        f2v_ram[ 79] = 36'h1E18FB820; f2n_ram[ 79] = 36'hF5EB72A98;
        f2v_ram[ 80] = 36'h278177058; f2n_ram[ 80] = 36'h685673184;
        f2v_ram[ 81] = 36'h2722060E9; f2n_ram[ 81] = 36'hA67A1ADC0;
        f2v_ram[ 82] = 36'h26C2A518B; f2n_ram[ 82] = 36'hC33B9BC19;
        f2v_ram[ 83] = 36'h26632E217; f2n_ram[ 83] = 36'hD0DC31B61;
        f2v_ram[ 84] = 36'h2603C12AD; f2n_ram[ 84] = 36'hDA3C7EAEF;
        f2v_ram[ 85] = 36'h25B446334; f2n_ram[ 85] = 36'hE02C99AB2;
        f2v_ram[ 86] = 36'h2554D93CA; f2n_ram[ 86] = 36'hE50C9CA8A;
        f2v_ram[ 87] = 36'h25055944C; f2n_ram[ 87] = 36'hE84C8EA77;
        f2v_ram[ 88] = 36'h24C5B94AE; f2n_ram[ 88] = 36'hEA5C7DA6F;
        f2v_ram[ 89] = 36'h24763552C; f2n_ram[ 89] = 36'hEC8C61A6B;
        f2v_ram[ 90] = 36'h2426BF5B8; f2n_ram[ 90] = 36'hEE9C3AA6E;
        f2v_ram[ 91] = 36'h23D736632; f2n_ram[ 91] = 36'hF01C15A75;
        f2v_ram[ 92] = 36'h2387B76B5; f2n_ram[ 92] = 36'hF17BE9A80;
        f2v_ram[ 93] = 36'h23382A72A; f2n_ram[ 93] = 36'hF29BBEA8C;
        f2v_ram[ 94] = 36'h22E8AB7AD; f2n_ram[ 94] = 36'hF3AB8DA9D;
        f2v_ram[ 95] = 36'h22A91A81F; f2n_ram[ 95] = 36'hF47B60AAC;
        f2v_ram[ 96] = 36'h2CA19D058; f2n_ram[ 96] = 36'h60D5FC1FB;
        f2v_ram[ 97] = 36'h2C322B0E9; f2n_ram[ 97] = 36'h9F29A9E32;
        f2v_ram[ 98] = 36'h2BC2C918A; f2n_ram[ 98] = 36'hBD5B42C75;
        f2v_ram[ 99] = 36'h2B6352216; f2n_ram[ 99] = 36'hCBEBE8BAD;
        f2v_ram[100] = 36'h2AF3E52AC; f2n_ram[100] = 36'hD61C41B2F;
        f2v_ram[101] = 36'h2A9469333; f2n_ram[101] = 36'hDC9C65AE9;
        f2v_ram[102] = 36'h2A34FC3C9; f2n_ram[102] = 36'hE1EC70AB9;
        f2v_ram[103] = 36'h29D57B44B; f2n_ram[103] = 36'hE58C68AA0;
        f2v_ram[104] = 36'h2995DB4AD; f2n_ram[104] = 36'hE7CC5AA95;
        f2v_ram[105] = 36'h29365652B; f2n_ram[105] = 36'hEA3C42A8E;
        f2v_ram[106] = 36'h28D6E05B7; f2n_ram[106] = 36'hEC7C1FA8D;
        f2v_ram[107] = 36'h287757631; f2n_ram[107] = 36'hEE2BFCA91;
        f2v_ram[108] = 36'h2827D76B3; f2n_ram[108] = 36'hEFBBD2A9A;
        f2v_ram[109] = 36'h27C84A729; f2n_ram[109] = 36'hF0EBAAAA4;
        f2v_ram[110] = 36'h2778CA7AC; f2n_ram[110] = 36'hF21B7AAB2;
        f2v_ram[111] = 36'h27293981D; f2n_ram[111] = 36'hF30B4FAC0;
        f2v_ram[112] = 36'h31C1C2058; f2n_ram[112] = 36'h5A5595263;
        f2v_ram[113] = 36'h3152500E9; f2n_ram[113] = 36'h987941E9C;
        f2v_ram[114] = 36'h30D2ED18A; f2n_ram[114] = 36'hB7CAEDCCC;
        f2v_ram[115] = 36'h306376216; f2n_ram[115] = 36'hC73BA1BF6;
        f2v_ram[116] = 36'h2FF4082AC; f2n_ram[116] = 36'hD21C07B6C;
        f2v_ram[117] = 36'h2F848C332; f2n_ram[117] = 36'hD91C33B1E;
        f2v_ram[118] = 36'h2F051E3C8; f2n_ram[118] = 36'hDEEC45AE7;
        f2v_ram[119] = 36'h2EA59D44A; f2n_ram[119] = 36'hE2CC42AC9;
        f2v_ram[120] = 36'h2E55FD4AC; f2n_ram[120] = 36'hE53C38ABA;
        f2v_ram[121] = 36'h2DF67852A; f2n_ram[121] = 36'hE7EC23AAF;
        f2v_ram[122] = 36'h2D87015B6; f2n_ram[122] = 36'hEA6C04AAB;
        f2v_ram[123] = 36'h2D277762F; f2n_ram[123] = 36'hEC3BE3AAD;
        f2v_ram[124] = 36'h2CB7F76B2; f2n_ram[124] = 36'hEDFBBCAB3;
        f2v_ram[125] = 36'h2C686A727; f2n_ram[125] = 36'hEF4B95ABB;
        f2v_ram[126] = 36'h2BF8E97AA; f2n_ram[126] = 36'hF09B68AC8;
        f2v_ram[127] = 36'h2BA95881B; f2n_ram[127] = 36'hF19B3EAD4;
        f2v_ram[128] = 36'h35E1E0058; f2n_ram[128] = 36'h55B54C2AC;
        f2v_ram[129] = 36'h35626D0E9; f2n_ram[129] = 36'h9388F4EEA;
        f2v_ram[130] = 36'h34E30B18A; f2n_ram[130] = 36'hB38AADD0D;
        f2v_ram[131] = 36'h346393215; f2n_ram[131] = 36'hC39B6BC2E;
        f2v_ram[132] = 36'h33E4252AB; f2n_ram[132] = 36'hCF0BD9B9B;
        f2v_ram[133] = 36'h3374A8332; f2n_ram[133] = 36'hD65C0CB47;
        f2v_ram[134] = 36'h32F53A3C7; f2n_ram[134] = 36'hDC8C23B0A;
        f2v_ram[135] = 36'h3285B8449; f2n_ram[135] = 36'hE0AC25AE9;
        f2v_ram[136] = 36'h3226184AB; f2n_ram[136] = 36'hE34C1DAD8;
        f2v_ram[137] = 36'h31C693529; f2n_ram[137] = 36'hE61C0BACA;
        f2v_ram[138] = 36'h31471B5B5; f2n_ram[138] = 36'hE8CBEEAC3;
        f2v_ram[139] = 36'h30E79262E; f2n_ram[139] = 36'hEABBD0AC3;
        f2v_ram[140] = 36'h3078116B1; f2n_ram[140] = 36'hEC8BAAAC7;
        f2v_ram[141] = 36'h300883726; f2n_ram[141] = 36'hEDFB85ACE;
        f2v_ram[142] = 36'h2F99037A9; f2n_ram[142] = 36'hEF6B59AD8;
        f2v_ram[143] = 36'h2F397181A; f2n_ram[143] = 36'hF07B31AE4;
        f2v_ram[144] = 36'h3B0205058; f2n_ram[144] = 36'h5094FB2FE;
        f2v_ram[145] = 36'h3A82920E9; f2n_ram[145] = 36'h8DB89AF45;
        f2v_ram[146] = 36'h39E32F18A; f2n_ram[146] = 36'hAE8A61D5C;
        f2v_ram[147] = 36'h3963B7215; f2n_ram[147] = 36'hBF4B2BC71;
        f2v_ram[148] = 36'h38D4482AB; f2n_ram[148] = 36'hCB4BA3BD5;
        f2v_ram[149] = 36'h3854CB331; f2n_ram[149] = 36'hD31BDDB79;
        f2v_ram[150] = 36'h37C55C3C7; f2n_ram[150] = 36'hD99BFBB36;
        f2v_ram[151] = 36'h3755DA448; f2n_ram[151] = 36'hDE0C00B10;
        f2v_ram[152] = 36'h36F63A4AA; f2n_ram[152] = 36'hE0DBFCAFC;
        f2v_ram[153] = 36'h3676B4528; f2n_ram[153] = 36'hE3EBEDAEA;
        f2v_ram[154] = 36'h35F73C5B4; f2n_ram[154] = 36'hE6CBD4AE0;
        f2v_ram[155] = 36'h3587B262D; f2n_ram[155] = 36'hE8EBB8ADD;
        f2v_ram[156] = 36'h3508316AF; f2n_ram[156] = 36'hEADB95ADF;
        f2v_ram[157] = 36'h3498A3724; f2n_ram[157] = 36'hEC6B72AE4;
        f2v_ram[158] = 36'h3429227A7; f2n_ram[158] = 36'hEDEB47AED;
        f2v_ram[159] = 36'h33B990818; f2n_ram[159] = 36'hEF1B20AF7;
        f2v_ram[160] = 36'h40222B058; f2n_ram[160] = 36'h4C04B3347;
        f2v_ram[161] = 36'h3F82B70E8; f2n_ram[161] = 36'h886848F99;
        f2v_ram[162] = 36'h3EE353189; f2n_ram[162] = 36'hA9DA19DA5;
        f2v_ram[163] = 36'h3E53DB215; f2n_ram[163] = 36'hBB1AEDCB1;
        f2v_ram[164] = 36'h3DC46C2AA; f2n_ram[164] = 36'hC7BB6EC0C;
        f2v_ram[165] = 36'h3D34EE330; f2n_ram[165] = 36'hCFEBAFBAA;
        f2v_ram[166] = 36'h3C957F3C6; f2n_ram[166] = 36'hD6CBD3B60;
        f2v_ram[167] = 36'h3C15FC447; f2n_ram[167] = 36'hDB7BDDB36;
        f2v_ram[168] = 36'h3BB65B4A9; f2n_ram[168] = 36'hDE7BDCB1F;
        f2v_ram[169] = 36'h3B36D5527; f2n_ram[169] = 36'hE1BBD0B0A;
        f2v_ram[170] = 36'h3AA75D5B2; f2n_ram[170] = 36'hE4CBBAAFD;
        f2v_ram[171] = 36'h3A27D362C; f2n_ram[171] = 36'hE70BA0AF8;
        f2v_ram[172] = 36'h39A8516AE; f2n_ram[172] = 36'hE92B7FAF7;
        f2v_ram[173] = 36'h3928C3723; f2n_ram[173] = 36'hEADB5EAFB;
        f2v_ram[174] = 36'h38A9417A5; f2n_ram[174] = 36'hEC7B36B02;
        f2v_ram[175] = 36'h3829AF816; f2n_ram[175] = 36'hEDBB10B0B;
        f2v_ram[176] = 36'h454250058; f2n_ram[176] = 36'h47F472387;
        f2v_ram[177] = 36'h44A2DC0E8; f2n_ram[177] = 36'h8377FBFE7;
        f2v_ram[178] = 36'h43E378189; f2n_ram[178] = 36'hA559D5DEB;
        f2v_ram[179] = 36'h4353FE214; f2n_ram[179] = 36'hB72AB2CEE;
        f2v_ram[180] = 36'h42A48F2AA; f2n_ram[180] = 36'hC43B3BC41;
        f2v_ram[181] = 36'h421511330; f2n_ram[181] = 36'hCCCB82BD9;
        f2v_ram[182] = 36'h4175A13C5; f2n_ram[182] = 36'hD40BACB8A;
        f2v_ram[183] = 36'h40E61F446; f2n_ram[183] = 36'hD90BBBB5B;
        f2v_ram[184] = 36'h40767D4A8; f2n_ram[184] = 36'hDC2BBCB41;
        f2v_ram[185] = 36'h3FE6F7526; f2n_ram[185] = 36'hDF9BB4B2A;
        f2v_ram[186] = 36'h3F477E5B1; f2n_ram[186] = 36'hE2DBA0B19;
        f2v_ram[187] = 36'h3EC7F362A; f2n_ram[187] = 36'hE54B89B12;
        f2v_ram[188] = 36'h3E38716AC; f2n_ram[188] = 36'hE77B6AB0F;
        f2v_ram[189] = 36'h3DB8E2721; f2n_ram[189] = 36'hE94B4BB11;
        f2v_ram[190] = 36'h3D29607A4; f2n_ram[190] = 36'hEB0B24B16;
        f2v_ram[191] = 36'h3CA9CE815; f2n_ram[191] = 36'hEC5B00B1E;
        f2v_ram[192] = 36'h49526E057; f2n_ram[192] = 36'h44F4433B7;
        f2v_ram[193] = 36'h48A2FA0E8; f2n_ram[193] = 36'h7FC7C1022;
        f2v_ram[194] = 36'h47F395189; f2n_ram[194] = 36'hA1E9A0E21;
        f2v_ram[195] = 36'h47441B214; f2n_ram[195] = 36'hB41A84D1E;
        f2v_ram[196] = 36'h4694AB2A9; f2n_ram[196] = 36'hC18B14C6A;
        f2v_ram[197] = 36'h46052D32F; f2n_ram[197] = 36'hCA5B5FBFE;
        f2v_ram[198] = 36'h4555BD3C4; f2n_ram[198] = 36'hD1EB8EBAA;
        f2v_ram[199] = 36'h44B63A446; f2n_ram[199] = 36'hD70BA0B78;
        f2v_ram[200] = 36'h4446984A7; f2n_ram[200] = 36'hDA5BA3B5C;
        f2v_ram[201] = 36'h43B711525; f2n_ram[201] = 36'hDDEB9DB42;
        f2v_ram[202] = 36'h4307985B0; f2n_ram[202] = 36'hE15B8CB30;
        f2v_ram[203] = 36'h42780D629; f2n_ram[203] = 36'hE3DB77B26;
        f2v_ram[204] = 36'h41E88B6AB; f2n_ram[204] = 36'hE62B5AB22;
        f2v_ram[205] = 36'h4158FC720; f2n_ram[205] = 36'hE80B3CB22;
        f2v_ram[206] = 36'h40C9797A2; f2n_ram[206] = 36'hE9DB16B26;
        f2v_ram[207] = 36'h4039E6813; f2n_ram[207] = 36'hEB4AF3B2D;
        f2v_ram[208] = 36'h4E7293057; f2n_ram[208] = 36'h41940E3EC;
        f2v_ram[209] = 36'h4DB31E0E8; f2n_ram[209] = 36'h7B677E066;
        f2v_ram[210] = 36'h4CF3B9188; f2n_ram[210] = 36'h9DD962E60;
        f2v_ram[211] = 36'h4C443F213; f2n_ram[211] = 36'hB06A4DD57;
        f2v_ram[212] = 36'h4B84CF2A9; f2n_ram[212] = 36'hBE4AE4C9C;
        f2v_ram[213] = 36'h4AD55032F; f2n_ram[213] = 36'hC76B35C2A;
        f2v_ram[214] = 36'h4A25E03C4; f2n_ram[214] = 36'hCF4B69BD2;
        f2v_ram[215] = 36'h49765C445; f2n_ram[215] = 36'hD4AB7EB9C;
        f2v_ram[216] = 36'h4906BA4A6; f2n_ram[216] = 36'hD81B84B7D;
        f2v_ram[217] = 36'h486733524; f2n_ram[217] = 36'hDBDB81B61;
        f2v_ram[218] = 36'h47B7B95AF; f2n_ram[218] = 36'hDF6B74B4B;
        f2v_ram[219] = 36'h47182D628; f2n_ram[219] = 36'hE21B60B40;
        f2v_ram[220] = 36'h4678AB6AA; f2n_ram[220] = 36'hE48B45B39;
        f2v_ram[221] = 36'h45E91B71F; f2n_ram[221] = 36'hE68B29B38;
        f2v_ram[222] = 36'h4549987A1; f2n_ram[222] = 36'hE87B05B3A;
        f2v_ram[223] = 36'h44BA05812; f2n_ram[223] = 36'hE9FAE3B3F;
        f2v_ram[224] = 36'h5382B8057; f2n_ram[224] = 36'h3E93DE41D;
        f2v_ram[225] = 36'h52C3430E8; f2n_ram[225] = 36'h77573F0A6;
        f2v_ram[226] = 36'h51E3DD188; f2n_ram[226] = 36'h99F927E9D;
        f2v_ram[227] = 36'h513463213; f2n_ram[227] = 36'hACEA18D8D;
        f2v_ram[228] = 36'h5064F22A8; f2n_ram[228] = 36'hBB1AB6CCD;
        f2v_ram[229] = 36'h4FB57332E; f2n_ram[229] = 36'hC49B0CC56;
        f2v_ram[230] = 36'h4EE6023C3; f2n_ram[230] = 36'hCCBB45BF8;
        f2v_ram[231] = 36'h4E467E444; f2n_ram[231] = 36'hD25B5EBBF;
        f2v_ram[232] = 36'h4DB6DC4A5; f2n_ram[232] = 36'hD5EB67B9E;
        f2v_ram[233] = 36'h4D1754523; f2n_ram[233] = 36'hD9DB66B7E;
        f2v_ram[234] = 36'h4C57DA5AE; f2n_ram[234] = 36'hDD9B5BB66;
        f2v_ram[235] = 36'h4BB84E627; f2n_ram[235] = 36'hE05B4AB58;
        f2v_ram[236] = 36'h4B08CB6A8; f2n_ram[236] = 36'hE2FB31B50;
        f2v_ram[237] = 36'h4A693B71D; f2n_ram[237] = 36'hE50B16B4D;
        f2v_ram[238] = 36'h49B9B879F; f2n_ram[238] = 36'hE70AF4B4E;
        f2v_ram[239] = 36'h492A24810; f2n_ram[239] = 36'hE8AAD3B52;
        f2v_ram[240] = 36'h5892DE057; f2n_ram[240] = 36'h3BC3B2449;
        f2v_ram[241] = 36'h57D3680E8; f2n_ram[241] = 36'h7387040E2;
        f2v_ram[242] = 36'h56E402188; f2n_ram[242] = 36'h9648EFED6;
        f2v_ram[243] = 36'h562487213; f2n_ram[243] = 36'hA979E5DC2;
        f2v_ram[244] = 36'h5545152A8; f2n_ram[244] = 36'hB80A89CFB;
        f2v_ram[245] = 36'h54959632D; f2n_ram[245] = 36'hC1CAE4C80;
        f2v_ram[246] = 36'h53B6243C2; f2n_ram[246] = 36'hCA3B22C1E;
        f2v_ram[247] = 36'h5306A0443; f2n_ram[247] = 36'hD00B3EBE1;
        f2v_ram[248] = 36'h5276FD4A4; f2n_ram[248] = 36'hD3CB49BBE;
        f2v_ram[249] = 36'h51C775522; f2n_ram[249] = 36'hD7DB4CB9B;
        f2v_ram[250] = 36'h50F7FA5AD; f2n_ram[250] = 36'hDBCB43B81;
        f2v_ram[251] = 36'h50586E625; f2n_ram[251] = 36'hDEAB34B71;
        f2v_ram[252] = 36'h4F98EA6A7; f2n_ram[252] = 36'hE16B1DB67;
        f2v_ram[253] = 36'h4EF95A71C; f2n_ram[253] = 36'hE38B04B62;
        f2v_ram[254] = 36'h4E39D779D; f2n_ram[254] = 36'hE5AAE3B61;
        f2v_ram[255] = 36'h4D9A4380E; f2n_ram[255] = 36'hE75AC4B64;
        f2v_ram[256] = 36'h5CB2FB057; f2n_ram[256] = 36'h39B39146A;
        f2v_ram[257] = 36'h5BD3850E7; f2n_ram[257] = 36'h70A6D710F;
        f2v_ram[258] = 36'h5AE41F188; f2n_ram[258] = 36'h9368C4F03;
        f2v_ram[259] = 36'h5A14A3212; f2n_ram[259] = 36'hA6D9BEDEA;
        f2v_ram[260] = 36'h5935322A7; f2n_ram[260] = 36'hB5AA66D20;
        f2v_ram[261] = 36'h5875B132D; f2n_ram[261] = 36'hBFAAC5CA1;
        f2v_ram[262] = 36'h5796403C1; f2n_ram[262] = 36'hC83B06C3B;
        f2v_ram[263] = 36'h56D6BB442; f2n_ram[263] = 36'hCE3B26BFC;
        f2v_ram[264] = 36'h5647184A4; f2n_ram[264] = 36'hD21B32BD7;
        f2v_ram[265] = 36'h558790521; f2n_ram[265] = 36'hD64B37BB2;
        f2v_ram[266] = 36'h54B8155AC; f2n_ram[266] = 36'hDA5B30B95;
        f2v_ram[267] = 36'h540888624; f2n_ram[267] = 36'hDD5B23B84;
        f2v_ram[268] = 36'h5339046A6; f2n_ram[268] = 36'hE02B0DB78;
        f2v_ram[269] = 36'h52897371A; f2n_ram[269] = 36'hE25AF5B73;
        f2v_ram[270] = 36'h51C9EF79C; f2n_ram[270] = 36'hE49AD6B71;
        f2v_ram[271] = 36'h512A5B80D; f2n_ram[271] = 36'hE64AB7B72;
        f2v_ram[272] = 36'h61C321057; f2n_ram[272] = 36'h37536C490;
        f2v_ram[273] = 36'h60E3AA0E7; f2n_ram[273] = 36'h6D46A2145;
        f2v_ram[274] = 36'h5FE443187; f2n_ram[274] = 36'h900890F38;
        f2v_ram[275] = 36'h5F04C7212; f2n_ram[275] = 36'hA3B98FE1B;
        f2v_ram[276] = 36'h5E15552A7; f2n_ram[276] = 36'hB2CA3CD4C;
        f2v_ram[277] = 36'h5D45D432C; f2n_ram[277] = 36'hBCFA9FCC9;
        f2v_ram[278] = 36'h5C56623C1; f2n_ram[278] = 36'hC5DAE4C5F;
        f2v_ram[279] = 36'h5B96DD441; f2n_ram[279] = 36'hCC0B07C1D;
        f2v_ram[280] = 36'h5AF73A4A3; f2n_ram[280] = 36'hCFFB16BF5;
        f2v_ram[281] = 36'h5A37B1520; f2n_ram[281] = 36'hD46B1DBCF;
        f2v_ram[282] = 36'h5958355AB; f2n_ram[282] = 36'hD88B19BAF;
        f2v_ram[283] = 36'h5898A8623; f2n_ram[283] = 36'hDBAB0EB9C;
        f2v_ram[284] = 36'h57C9246A5; f2n_ram[284] = 36'hDE9AFAB8F;
        f2v_ram[285] = 36'h571993719; f2n_ram[285] = 36'hE0EAE3B87;
        f2v_ram[286] = 36'h564A0F79B; f2n_ram[286] = 36'hE33AC5B84;
        f2v_ram[287] = 36'h559A7A80B; f2n_ram[287] = 36'hE50AA8B84;
        f2v_ram[288] = 36'h66D346057; f2n_ram[288] = 36'h3523494B2;
        f2v_ram[289] = 36'h65E3CF0E7; f2n_ram[289] = 36'h6A1671177;
        f2v_ram[290] = 36'h64D467187; f2n_ram[290] = 36'h8CD85FF6A;
        f2v_ram[291] = 36'h63E4EB211; f2n_ram[291] = 36'hA0A961E4A;
        f2v_ram[292] = 36'h62F5782A6; f2n_ram[292] = 36'hB00A13D77;
        f2v_ram[293] = 36'h6215F732C; f2n_ram[293] = 36'hBA6A7ACF0;
        f2v_ram[294] = 36'h6126843C0; f2n_ram[294] = 36'hC38AC3C82;
        f2v_ram[295] = 36'h6046FF441; f2n_ram[295] = 36'hC9DAE9C3D;
        f2v_ram[296] = 36'h5FA75B4A2; f2n_ram[296] = 36'hCDFAFAC13;
        f2v_ram[297] = 36'h5ED7D251F; f2n_ram[297] = 36'hD28B04BEA;
        f2v_ram[298] = 36'h5DF8565A9; f2n_ram[298] = 36'hD6DB02BC9;
        f2v_ram[299] = 36'h5D28C8622; f2n_ram[299] = 36'hDA0AF9BB4;
        f2v_ram[300] = 36'h5C59446A3; f2n_ram[300] = 36'hDD1AE7BA4;
        f2v_ram[301] = 36'h5B99B2717; f2n_ram[301] = 36'hDF7AD2B9B;
        f2v_ram[302] = 36'h5ABA2D799; f2n_ram[302] = 36'hE1EAB5B96;
        f2v_ram[303] = 36'h59FA98809; f2n_ram[303] = 36'hE3CA99B96;
        f2v_ram[304] = 36'h6BE36B057; f2n_ram[304] = 36'h3323294D3;
        f2v_ram[305] = 36'h6AE3F30E7; f2n_ram[305] = 36'h6716421A7;
        f2v_ram[306] = 36'h69C48B187; f2n_ram[306] = 36'h89B830F9A;
        f2v_ram[307] = 36'h68D50E211; f2n_ram[307] = 36'h9DB936E78;
        f2v_ram[308] = 36'h67D59B2A6; f2n_ram[308] = 36'hAD49EBDA0;
        f2v_ram[309] = 36'h66E61A32B; f2n_ram[309] = 36'hB7FA56D16;
        f2v_ram[310] = 36'h65E6A63BF; f2n_ram[310] = 36'hC13AA3CA5;
        f2v_ram[311] = 36'h650720440; f2n_ram[311] = 36'hC7CACCC5C;
        f2v_ram[312] = 36'h64577D4A1; f2n_ram[312] = 36'hCBFADFC31;
        f2v_ram[313] = 36'h6387F351D; f2n_ram[313] = 36'hD0AAEBC05;
        f2v_ram[314] = 36'h6298765A8; f2n_ram[314] = 36'hD51AECBE1;
        f2v_ram[315] = 36'h61B8E9620; f2n_ram[315] = 36'hD86AE4BCB;
        f2v_ram[316] = 36'h60D9636A2; f2n_ram[316] = 36'hDB9AD4BBA;
        f2v_ram[317] = 36'h6019D2716; f2n_ram[317] = 36'hDE1AC0BAF;
        f2v_ram[318] = 36'h5F2A4C797; f2n_ram[318] = 36'hE09AA5BA9;
        f2v_ram[319] = 36'h5E6AB7808; f2n_ram[319] = 36'hE28A8ABA7;
        f2v_ram[320] = 36'h6FE389057; f2n_ram[320] = 36'h31A3114EB;
        f2v_ram[321] = 36'h6EE4110E7; f2n_ram[321] = 36'h64C61E1CB;
        f2v_ram[322] = 36'h6DC4A8186; f2n_ram[322] = 36'h87580CFC0;
        f2v_ram[323] = 36'h6CC52B211; f2n_ram[323] = 36'h9B7913E9B;
        f2v_ram[324] = 36'h6BB5B72A5; f2n_ram[324] = 36'hAB39CCDC1;
        f2v_ram[325] = 36'h6AC63632A; f2n_ram[325] = 36'hB5FA3AD33;
        f2v_ram[326] = 36'h69B6C23BF; f2n_ram[326] = 36'hBF7A8ACC0;
        f2v_ram[327] = 36'h68D73B43F; f2n_ram[327] = 36'hC61AB5C75;
        f2v_ram[328] = 36'h6827974A0; f2n_ram[328] = 36'hCA6ACAC48;
        f2v_ram[329] = 36'h67380D51D; f2n_ram[329] = 36'hCF3AD8C1B;
        f2v_ram[330] = 36'h6648915A7; f2n_ram[330] = 36'hD3BADABF5;
        f2v_ram[331] = 36'h65690261F; f2n_ram[331] = 36'hD72AD4BDD;
        f2v_ram[332] = 36'h64797D6A1; f2n_ram[332] = 36'hDA6AC5BCB;
        f2v_ram[333] = 36'h63A9EB715; f2n_ram[333] = 36'hDCFAB2BBF;
        f2v_ram[334] = 36'h62BA65796; f2n_ram[334] = 36'hDF8A99BB8;
        f2v_ram[335] = 36'h61FACF806; f2n_ram[335] = 36'hE18A7EBB5;
        f2v_ram[336] = 36'h74F3AE057; f2n_ram[336] = 36'h2FD2F5507;
        f2v_ram[337] = 36'h73E4350E6; f2n_ram[337] = 36'h6215F41F6;
        f2v_ram[338] = 36'h72B4CC186; f2n_ram[338] = 36'h8477E0FEC;
        f2v_ram[339] = 36'h71B54E210; f2n_ram[339] = 36'h98B8EAEC5;
        f2v_ram[340] = 36'h7095DA2A5; f2n_ram[340] = 36'hA8A9A7DE8;
        f2v_ram[341] = 36'h6F965832A; f2n_ram[341] = 36'hB39A18D57;
        f2v_ram[342] = 36'h6E86E43BE; f2n_ram[342] = 36'hBD4A6BCE1;
        f2v_ram[343] = 36'h6D875D43E; f2n_ram[343] = 36'hC41A99C93;
        f2v_ram[344] = 36'h6CD7B949F; f2n_ram[344] = 36'hC87AAFC65;
        f2v_ram[345] = 36'h6BE82E51C; f2n_ram[345] = 36'hCD6ABFC35;
        f2v_ram[346] = 36'h6AD8B15A6; f2n_ram[346] = 36'hD21AC4C0D;
        f2v_ram[347] = 36'h69F92361E; f2n_ram[347] = 36'hD59ABFBF4;
        f2v_ram[348] = 36'h69099C69F; f2n_ram[348] = 36'hD8EAB3BE0;
        f2v_ram[349] = 36'h682A0A713; f2n_ram[349] = 36'hDB9AA1BD3;
        f2v_ram[350] = 36'h673A84794; f2n_ram[350] = 36'hDE3A89BCA;
        f2v_ram[351] = 36'h665AEE804; f2n_ram[351] = 36'hE04A70BC6;
        f2v_ram[352] = 36'h7A03D3057; f2n_ram[352] = 36'h2E32DB521;
        f2v_ram[353] = 36'h78E45A0E6; f2n_ram[353] = 36'h5F75CC21F;
        f2v_ram[354] = 36'h77A4F0186; f2n_ram[354] = 36'h81B7B7017;
        f2v_ram[355] = 36'h769572210; f2n_ram[355] = 36'h9608C3EEE;
        f2v_ram[356] = 36'h7565FD2A4; f2n_ram[356] = 36'hA62982E0E;
        f2v_ram[357] = 36'h74667B329; f2n_ram[357] = 36'hB149F7D7B;
        f2v_ram[358] = 36'h7337063BD; f2n_ram[358] = 36'hBB2A4DD01;
        f2v_ram[359] = 36'h72377F43D; f2n_ram[359] = 36'hC21A7ECB1;
        f2v_ram[360] = 36'h7177DA49E; f2n_ram[360] = 36'hC69A96C81;
        f2v_ram[361] = 36'h70884F51A; f2n_ram[361] = 36'hCBAAA8C4F;
        f2v_ram[362] = 36'h6F78D25A5; f2n_ram[362] = 36'hD07AAFC25;
        f2v_ram[363] = 36'h6E894361D; f2n_ram[363] = 36'hD41AACC0A;
        f2v_ram[364] = 36'h6D89BC69E; f2n_ram[364] = 36'hD77AA0BF4;
        f2v_ram[365] = 36'h6C9A29712; f2n_ram[365] = 36'hDA3A90BE6;
        f2v_ram[366] = 36'h6B9AA3793; f2n_ram[366] = 36'hDCFA79BDC;
        f2v_ram[367] = 36'h6ABB0C803; f2n_ram[367] = 36'hDF1A61BD7;
        f2v_ram[368] = 36'h7F03F8057; f2n_ram[368] = 36'h2CA2C3539;
        f2v_ram[369] = 36'h7DE47E0E6; f2n_ram[369] = 36'h5D05A6245;
        f2v_ram[370] = 36'h7C9514185; f2n_ram[370] = 36'h7F178F040;
        f2v_ram[371] = 36'h7B759520F; f2n_ram[371] = 36'h93789CF16;
        f2v_ram[372] = 36'h7A46202A3; f2n_ram[372] = 36'hA3B95FE33;
        f2v_ram[373] = 36'h79369D328; f2n_ram[373] = 36'hAF09D6D9D;
        f2v_ram[374] = 36'h77F7283BC; f2n_ram[374] = 36'hB90A30D20;
        f2v_ram[375] = 36'h76F7A043C; f2n_ram[375] = 36'hC02A63CCE;
        f2v_ram[376] = 36'h7627FB49D; f2n_ram[376] = 36'hC4BA7CC9C;
        f2v_ram[377] = 36'h752870519; f2n_ram[377] = 36'hC9EA91C69;
        f2v_ram[378] = 36'h7408F25A4; f2n_ram[378] = 36'hCEDA9AC3D;
        f2v_ram[379] = 36'h73196361C; f2n_ram[379] = 36'hD28A98C20;
        f2v_ram[380] = 36'h7209DC69C; f2n_ram[380] = 36'hD61A8EC08;
        f2v_ram[381] = 36'h711A48710; f2n_ram[381] = 36'hD8EA80BF9;
        f2v_ram[382] = 36'h700AC2791; f2n_ram[382] = 36'hDBBA6ABEE;
        f2v_ram[383] = 36'h6F2B2B801; f2n_ram[383] = 36'hDDEA53BE8;
        f2v_ram[384] = 36'h831415057; f2n_ram[384] = 36'h2B82B054C;
        f2v_ram[385] = 36'h81D49B0E6; f2n_ram[385] = 36'h5B2588263;
        f2v_ram[386] = 36'h808531185; f2n_ram[386] = 36'h7D1770060;
        f2v_ram[387] = 36'h7F65B220F; f2n_ram[387] = 36'h91887FF35;
        f2v_ram[388] = 36'h7E263D2A3; f2n_ram[388] = 36'hA1D943E50;
        f2v_ram[389] = 36'h7D06B9328; f2n_ram[389] = 36'hAD49BDDB8;
        f2v_ram[390] = 36'h7BC7433BC; f2n_ram[390] = 36'hB76A18D39;
        f2v_ram[391] = 36'h7AB7BB43C; f2n_ram[391] = 36'hBE9A4DCE5;
        f2v_ram[392] = 36'h79E81649C; f2n_ram[392] = 36'hC34A68CB2;
        f2v_ram[393] = 36'h78D88B519; f2n_ram[393] = 36'hC88A7EC7D;
        f2v_ram[394] = 36'h77B90C5A3; f2n_ram[394] = 36'hCD8A89C4F;
        f2v_ram[395] = 36'h76B97C61B; f2n_ram[395] = 36'hD15A89C31;
        f2v_ram[396] = 36'h75A9F569B; f2n_ram[396] = 36'hD4FA80C19;
        f2v_ram[397] = 36'h74AA6170F; f2n_ram[397] = 36'hD7DA73C08;
        f2v_ram[398] = 36'h739ADA790; f2n_ram[398] = 36'hDAAA5EBFC;
        f2v_ram[399] = 36'h72AB43800; f2n_ram[399] = 36'hDCEA48BF5;
        f2v_ram[400] = 36'h88143A057; f2n_ram[400] = 36'h2A229B562;
        f2v_ram[401] = 36'h86D4C00E6; f2n_ram[401] = 36'h58E566286;
        f2v_ram[402] = 36'h857555185; f2n_ram[402] = 36'h7A974A086;
        f2v_ram[403] = 36'h8445D520F; f2n_ram[403] = 36'h8F185BF5A;
        f2v_ram[404] = 36'h82F6602A3; f2n_ram[404] = 36'h9F9922E73;
        f2v_ram[405] = 36'h81D6DC327; f2n_ram[405] = 36'hAB199EDD9;
        f2v_ram[406] = 36'h8087663BB; f2n_ram[406] = 36'hB569FCD57;
        f2v_ram[407] = 36'h7F67DD43B; f2n_ram[407] = 36'hBCBA33D01;
        f2v_ram[408] = 36'h7E983749B; f2n_ram[408] = 36'hC17A50CCC;
        f2v_ram[409] = 36'h7D78AB518; f2n_ram[409] = 36'hC6DA68C96;
        f2v_ram[410] = 36'h7C492C5A2; f2n_ram[410] = 36'hCBFA74C66;
        f2v_ram[411] = 36'h7B499C619; f2n_ram[411] = 36'hCFDA76C47;
        f2v_ram[412] = 36'h7A2A1569A; f2n_ram[412] = 36'hD38A6FC2D;
        f2v_ram[413] = 36'h792A8170E; f2n_ram[413] = 36'hD68A62C1B;
        f2v_ram[414] = 36'h780AF978E; f2n_ram[414] = 36'hD97A4FC0D;
        f2v_ram[415] = 36'h770B617FE; f2n_ram[415] = 36'hDBCA3AC05;
        f2v_ram[416] = 36'h8D145F057; f2n_ram[416] = 36'h28E287576;
        f2v_ram[417] = 36'h8BC4E40E6; f2n_ram[417] = 36'h56C5452A7;
        f2v_ram[418] = 36'h8A5578185; f2n_ram[418] = 36'h7847270AB;
        f2v_ram[419] = 36'h8915F920E; f2n_ram[419] = 36'h8CC838F7E;
        f2v_ram[420] = 36'h87C6822A2; f2n_ram[420] = 36'h9D5901E95;
        f2v_ram[421] = 36'h8696FE327; f2n_ram[421] = 36'hA9097FDF9;
        f2v_ram[422] = 36'h8537873BA; f2n_ram[422] = 36'hB369E1D75;
        f2v_ram[423] = 36'h8417FF43A; f2n_ram[423] = 36'hBADA1AD1C;
        f2v_ram[424] = 36'h83385949A; f2n_ram[424] = 36'hBFBA38CE6;
        f2v_ram[425] = 36'h8218CC516; f2n_ram[425] = 36'hC53A52CAE;
        f2v_ram[426] = 36'h80D94D5A0; f2n_ram[426] = 36'hCA7A60C7D;
        f2v_ram[427] = 36'h7FC9BC618; f2n_ram[427] = 36'hCE6A63C5C;
        f2v_ram[428] = 36'h7E9A34699; f2n_ram[428] = 36'hD22A5DC40;
        f2v_ram[429] = 36'h7D9AA070C; f2n_ram[429] = 36'hD53A52C2D;
        f2v_ram[430] = 36'h7C6B1878D; f2n_ram[430] = 36'hD83A40C1E;
        f2v_ram[431] = 36'h7B6B807FC; f2n_ram[431] = 36'hDA9A2CC16;
        f2v_ram[432] = 36'h921484057; f2n_ram[432] = 36'h27A273589;
        f2v_ram[433] = 36'h90C5090E5; f2n_ram[433] = 36'h54C5252C7;
        f2v_ram[434] = 36'h8F459C184; f2n_ram[434] = 36'h7607040CE;
        f2v_ram[435] = 36'h8DF61C20E; f2n_ram[435] = 36'h8A8816FA1;
        f2v_ram[436] = 36'h8C96A52A1; f2n_ram[436] = 36'h9B28E2EB6;
        f2v_ram[437] = 36'h8B5720326; f2n_ram[437] = 36'hA6F962E18;
        f2v_ram[438] = 36'h89F7A93B9; f2n_ram[438] = 36'hB189C5D91;
        f2v_ram[439] = 36'h88C820439; f2n_ram[439] = 36'hB90A01D37;
        f2v_ram[440] = 36'h87D87A49A; f2n_ram[440] = 36'hBE0A20D00;
        f2v_ram[441] = 36'h86B8ED515; f2n_ram[441] = 36'hC39A3CCC6;
        f2v_ram[442] = 36'h85696D59F; f2n_ram[442] = 36'hC8EA4CC93;
        f2v_ram[443] = 36'h8449DC617; f2n_ram[443] = 36'hCCFA50C70;
        f2v_ram[444] = 36'h831A53697; f2n_ram[444] = 36'hD0DA4CC53;
        f2v_ram[445] = 36'h820ABF70B; f2n_ram[445] = 36'hD3EA42C40;
        f2v_ram[446] = 36'h80CB3678B; f2n_ram[446] = 36'hD70A31C2F;
        f2v_ram[447] = 36'h7FCB9E7FB; f2n_ram[447] = 36'hD97A1EC26;
        f2v_ram[448] = 36'h9614A1056; f2n_ram[448] = 36'h26C265598;
        f2v_ram[449] = 36'h94B5260E5; f2n_ram[449] = 36'h53350D2E0;
        f2v_ram[450] = 36'h9335B9184; f2n_ram[450] = 36'h7446E90EA;
        f2v_ram[451] = 36'h91D63920D; f2n_ram[451] = 36'h88B7FCFBC;
        f2v_ram[452] = 36'h9076C12A1; f2n_ram[452] = 36'h9978C9ED0;
        f2v_ram[453] = 36'h8F273C325; f2n_ram[453] = 36'hA5594BE30;
        f2v_ram[454] = 36'h8DC7C53B9; f2n_ram[454] = 36'hAFF9B0DA8;
        f2v_ram[455] = 36'h8C883B438; f2n_ram[455] = 36'hB7A9EDD4D;
        f2v_ram[456] = 36'h8B9894499; f2n_ram[456] = 36'hBCAA0ED14;
        f2v_ram[457] = 36'h8A6907515; f2n_ram[457] = 36'hC24A2BCD9;
        f2v_ram[458] = 36'h89198759E; f2n_ram[458] = 36'hC7BA3CCA4;
        f2v_ram[459] = 36'h87E9F6616; f2n_ram[459] = 36'hCBDA42C81;
        f2v_ram[460] = 36'h86AA6D696; f2n_ram[460] = 36'hCFCA3FC63;
        f2v_ram[461] = 36'h859AD8709; f2n_ram[461] = 36'hD2EA36C4E;
        f2v_ram[462] = 36'h845B4F78A; f2n_ram[462] = 36'hD60A26C3D;
        f2v_ram[463] = 36'h834BB67F9; f2n_ram[463] = 36'hD88A13C32;
        f2v_ram[464] = 36'h9B14C6056; f2n_ram[464] = 36'h25A2545A9;
        f2v_ram[465] = 36'h99A54A0E5; f2n_ram[465] = 36'h5154F02FD;
        f2v_ram[466] = 36'h9815DD184; f2n_ram[466] = 36'h7226C910B;
        f2v_ram[467] = 36'h96B65C20D; f2n_ram[467] = 36'h8697DCFDD;
        f2v_ram[468] = 36'h9546E42A0; f2n_ram[468] = 36'h9768ABEF0;
        f2v_ram[469] = 36'h93E75F325; f2n_ram[469] = 36'hA3592EE4E;
        f2v_ram[470] = 36'h9277E73B8; f2n_ram[470] = 36'hAE2996DC4;
        f2v_ram[471] = 36'h91385C437; f2n_ram[471] = 36'hB5E9D5D67;
        f2v_ram[472] = 36'h9038B6498; f2n_ram[472] = 36'hBAF9F7D2D;
        f2v_ram[473] = 36'h8EF928513; f2n_ram[473] = 36'hC0BA15CF0;
        f2v_ram[474] = 36'h8D99A759D; f2n_ram[474] = 36'hC63A29CBA;
        f2v_ram[475] = 36'h8C6A16614; f2n_ram[475] = 36'hCA6A30C95;
        f2v_ram[476] = 36'h8B2A8C695; f2n_ram[476] = 36'hCE6A2EC76;
        f2v_ram[477] = 36'h8A0AF7708; f2n_ram[477] = 36'hD1AA26C60;
        f2v_ram[478] = 36'h88BB6D788; f2n_ram[478] = 36'hD4DA17C4E;
        f2v_ram[479] = 36'h879BD47F7; f2n_ram[479] = 36'hD76A06C42;
        f2v_ram[480] = 36'hA014EB056; f2n_ram[480] = 36'h24A2445B9;
        f2v_ram[481] = 36'h9E956E0E5; f2n_ram[481] = 36'h4F94D431A;
        f2v_ram[482] = 36'h9CF601183; f2n_ram[482] = 36'h7016AA12A;
        f2v_ram[483] = 36'h9B867F20D; f2n_ram[483] = 36'h8487BDFFD;
        f2v_ram[484] = 36'h9A07072A0; f2n_ram[484] = 36'h95688DF0E;
        f2v_ram[485] = 36'h98A781324; f2n_ram[485] = 36'hA17913E6B;
        f2v_ram[486] = 36'h9728083B7; f2n_ram[486] = 36'hAC597DDDF;
        f2v_ram[487] = 36'h95D87E437; f2n_ram[487] = 36'hB429BDD80;
        f2v_ram[488] = 36'h94D8D7497; f2n_ram[488] = 36'hB959E1D45;
        f2v_ram[489] = 36'h939949512; f2n_ram[489] = 36'hBF2A01D07;
        f2v_ram[490] = 36'h9229C759C; f2n_ram[490] = 36'hC4CA16CCF;
        f2v_ram[491] = 36'h90EA35613; f2n_ram[491] = 36'hC90A1ECA9;
        f2v_ram[492] = 36'h8F9AAB693; f2n_ram[492] = 36'hCD2A1EC88;
        f2v_ram[493] = 36'h8E6B16706; f2n_ram[493] = 36'hD06A17C72;
        f2v_ram[494] = 36'h8D1B8C787; f2n_ram[494] = 36'hD3BA09C5E;
        f2v_ram[495] = 36'h8BFBF27F6; f2n_ram[495] = 36'hD649F9C52;
        f2v_ram[496] = 36'hA50510056; f2n_ram[496] = 36'h23A2345C9;
        f2v_ram[497] = 36'hA385930E5; f2n_ram[497] = 36'h4DD4BA334;
        f2v_ram[498] = 36'hA1D624183; f2n_ram[498] = 36'h6E268C149;
        f2v_ram[499] = 36'hA066A220C; f2n_ram[499] = 36'h82879F01C;
        f2v_ram[500] = 36'h9ED72A29F; f2n_ram[500] = 36'h937871F2C;
        f2v_ram[501] = 36'h9D67A3323; f2n_ram[501] = 36'h9F98F8E88;
        f2v_ram[502] = 36'h9BD82A3B6; f2n_ram[502] = 36'hAA8964DFA;
        f2v_ram[503] = 36'h9A789F436; f2n_ram[503] = 36'hB279A6D99;
        f2v_ram[504] = 36'h9978F8496; f2n_ram[504] = 36'hB7B9CBD5D;
        f2v_ram[505] = 36'h982969511; f2n_ram[505] = 36'hBDA9ECD1D;
        f2v_ram[506] = 36'h96B9E859B; f2n_ram[506] = 36'hC35A03CE4;
        f2v_ram[507] = 36'h956A55612; f2n_ram[507] = 36'hC7BA0CCBD;
        f2v_ram[508] = 36'h940ACB692; f2n_ram[508] = 36'hCBDA0DC9B;
        f2v_ram[509] = 36'h92DB34705; f2n_ram[509] = 36'hCF2A08C83;
        f2v_ram[510] = 36'h917BAA785; f2n_ram[510] = 36'hD289FBC6E;
        f2v_ram[511] = 36'h904C107F4; f2n_ram[511] = 36'hD529EBC61;
    end

    localparam signed [17:0] F4_A0 = 18'sd3085, F4_A1 = 18'sd6169, F4_A2 = 18'sd3084, F4_B1 = -18'sd52375, F4_B2 = 18'sd31946;
    localparam signed [17:0] FX_A0 = 18'sd8225, FX_B1 = -18'sd16317;
    localparam signed [17:0] FN_A0 = 18'sd5353, FN_B1 = -18'sd16, FN_B2 = -18'sd32752;

    function signed [24:0] glottal_lut(input [3:0] idx);
        case (idx)
            4'd0: glottal_lut = 25'sd0;
            4'd1: glottal_lut = -25'sd149796;
            4'd2: glottal_lut = 25'sd262144;
            4'd3: glottal_lut = 25'sd224695;
            4'd4: glottal_lut = 25'sd187246;
            4'd5: glottal_lut = 25'sd149796;
            4'd6: glottal_lut = 25'sd112347;
            4'd7: glottal_lut = 25'sd74898;
            4'd8: glottal_lut = 25'sd37449;
            default: glottal_lut = 25'sd0;
        endcase
    endfunction

    function signed [17:0] inv15(input [3:0] n);
        case (n)
            4'd0: inv15 = 18'sd0;
            4'd1: inv15 = 18'sd2185;
            4'd2: inv15 = 18'sd4369;
            4'd3: inv15 = 18'sd6554;
            4'd4: inv15 = 18'sd8738;
            4'd5: inv15 = 18'sd10923;
            4'd6: inv15 = 18'sd13107;
            4'd7: inv15 = 18'sd15292;
            4'd8: inv15 = 18'sd17476;
            4'd9: inv15 = 18'sd19661;
            4'd10: inv15 = 18'sd21845;
            4'd11: inv15 = 18'sd24030;
            4'd12: inv15 = 18'sd26214;
            4'd13: inv15 = 18'sd28399;
            4'd14: inv15 = 18'sd30583;
            4'd15: inv15 = 18'sd32768;
        endcase
    endfunction

    function signed [17:0] inv7(input [2:0] n);
        case (n)
            3'd0: inv7 = 18'sd0;
            3'd1: inv7 = 18'sd4681;
            3'd2: inv7 = 18'sd9362;
            3'd3: inv7 = 18'sd14043;
            3'd4: inv7 = 18'sd18725;
            3'd5: inv7 = 18'sd23406;
            3'd6: inv7 = 18'sd28087;
            3'd7: inv7 = 18'sd32768;
        endcase
    endfunction

    reg [5:0]  ph = 6'h3F;
    reg [1:0]  inf = 2'd0;
    reg [2:0]  commit_cnt = 3'd0;
    reg        commit_pend = 1'b0;
    reg [44:0] rom_q = 45'd0;
    wire       rom_pause   = rom_q[44];
    wire [6:0] rom_dur     = rom_q[43:37];
    wire       rom_closure = rom_q[36];
    wire [3:0] rom_vd      = rom_q[35:32];
    wire [3:0] rom_cld     = rom_q[31:28];
    wire [3:0] rom_fa      = rom_q[27:24];
    wire [3:0] rom_f3      = rom_q[23:20];
    wire [3:0] rom_f2q     = rom_q[19:16];
    wire [3:0] rom_fc      = rom_q[15:12];
    wire [3:0] rom_f2      = rom_q[11:8];
    wire [3:0] rom_va      = rom_q[7:4];
    wire [3:0] rom_f1      = rom_q[3:0];

    reg [7:0]  cur_fa = 8'd0, cur_fc = 8'd0, cur_va = 8'd0;
    reg [7:0]  cur_f1 = 8'd0, cur_f2 = 8'd0, cur_f2q = 8'd0, cur_f3 = 8'd0;
    reg [3:0]  filt_fa = 4'd0, filt_fc = 4'd0, filt_va = 4'd0;
    reg [3:0]  filt_f1 = 4'd0, filt_f2q = 4'd0, filt_f3 = 4'd0;
    reg [4:0]  filt_f2 = 5'd0;

    reg [8:0]  phonetick = 9'd0;
    reg [4:0]  ticks = 5'h10;
    reg [5:0]  update_cnt = 6'd0;
    reg [4:0]  closure_cnt = 5'd0;
    reg        cur_closure = 1'b1;
    reg [7:0]  pitch = 8'd0;
    reg [14:0] noise_sr = 15'd0;
    reg        cur_noise = 1'b0;

    // ~41.38 kHz sample tick (114.545454 MHz / 2768 = 41,382 Hz; ~745 kHz / 18)
    reg [11:0] sdiv = 12'd0;
    reg        chip_tog = 1'b0;
    wire       sample_tick = (sdiv == (CLK_DIV - 1));
    always @(posedge clk) sdiv <= sample_tick ? 12'd0 : (sdiv + 12'd1);

    // Synchronous BSRAM read
    reg [35:0] f2v_q = 36'd0, f2n_q = 36'd0, f2v_q_r = 36'd0, f2n_q_r = 36'd0;
    wire [8:0] f2_idx = {filt_f2, filt_f2q};
    always @(posedge clk) begin
        f2v_q <= f2v_ram[f2_idx];
        f2n_q <= f2n_ram[f2_idx];
    end

    wire [53:0] f1_c = f1_rom(filt_f1);
    wire [53:0] f3_c = f3_rom(filt_f3);
    wire signed [17:0] f1_a0 = f1_c[53:36], f1_b1 = f1_c[35:18], f1_b2 = f1_c[17:0];
    wire signed [17:0] f1_a1 = (18'sd32768 + f1_b1 + f1_b2) >>> 1;
    wire signed [17:0] f1_a2 = f1_a1 - f1_a0;
    wire signed [17:0] f3_a0 = f3_c[53:36], f3_b1 = f3_c[35:18], f3_b2 = f3_c[17:0];
    wire signed [17:0] f3_a1 = (18'sd32768 + f3_b1 + f3_b2) >>> 1;
    wire signed [17:0] f3_a2 = f3_a1 - f3_a0;

    wire signed [17:0] f2v_a0 = $signed({5'd0, f2v_q_r[35:24], 1'b0});
    wire signed [17:0] f2v_b1 = $signed({4'd0, f2v_q_r[23:12], 2'b00}) - 18'sd65536;
    wire signed [17:0] f2v_b2 = 18'sd32768 - $signed({4'd0, f2v_q_r[11:0], 2'b00});
    wire signed [17:0] f2v_a1 = (18'sd32768 + f2v_b1 + f2v_b2) >>> 1;
    wire signed [17:0] f2v_a2 = f2v_a1 - f2v_a0;

    wire signed [17:0] f2n_a0 = $signed({3'd0, f2n_q_r[35:24], 3'b000});
    wire signed [17:0] f2n_a1 = -$signed({3'd0, f2n_q_r[23:12], 3'b000});
    wire signed [17:0] f2n_b1 = $signed({{2{f2n_q_r[11]}}, f2n_q_r[11:0], 4'b0000});

    reg signed [24:0] gl_val_r = 25'sd0, ns_val_r = 25'sd0;
    reg signed [17:0] va_r = 18'sd0, fa_r = 18'sd0, fc_r = 18'sd0, fc_inv_r = 18'sd0, cl_r = 18'sd0;
    reg signed [17:0] f1_a0_r  = 18'sd0, f1_a1_r  = 18'sd0, f1_a2_r  = 18'sd0, f1_b1_r  = 18'sd0, f1_b2_r  = 18'sd0;
    reg signed [17:0] f2v_a0_r = 18'sd0, f2v_a1_r = 18'sd0, f2v_a2_r = 18'sd0, f2v_b1_r = 18'sd0, f2v_b2_r = 18'sd0;
    reg signed [17:0] f2n_a0_r = 18'sd0, f2n_a1_r = 18'sd0, f2n_b1_r = 18'sd0;
    reg signed [17:0] f3_a0_r  = 18'sd0, f3_a1_r  = 18'sd0, f3_a2_r  = 18'sd0, f3_b1_r  = 18'sd0, f3_b2_r  = 18'sd0;

    // Filter delay states (s5.18 = 25-bit signed)
    reg signed [24:0] f1_x1  = 25'sd0, f1_x2  = 25'sd0, f1_y1  = 25'sd0, f1_y2  = 25'sd0;
    reg signed [24:0] f2v_x1 = 25'sd0, f2v_x2 = 25'sd0, f2v_y1 = 25'sd0, f2v_y2 = 25'sd0;
    reg signed [24:0] fn_x1  = 25'sd0, fn_x2  = 25'sd0, fn_y1  = 25'sd0, fn_y2  = 25'sd0;
    reg signed [24:0] f2n_x1 = 25'sd0, f2n_y1 = 25'sd0;
    reg signed [24:0] f3_x1  = 25'sd0, f3_x2  = 25'sd0, f3_y1  = 25'sd0, f3_y2  = 25'sd0;
    reg signed [24:0] f4_x1  = 25'sd0, f4_x2  = 25'sd0, f4_y1  = 25'sd0, f4_y2  = 25'sd0;
    reg signed [24:0] fx_x1  = 25'sd0, fx_y1  = 25'sd0;

    // Single time-multiplexed 25x18 signed DSP MAC
    (* syn_preserve = 1 *) reg signed [24:0] mul_a = 25'sd0;
    reg signed [24:0] x_cur = 25'sd0, v_hold = 25'sd0, n_hold = 25'sd0, vn_hold = 25'sd0;
    (* syn_preserve = 1 *) reg signed [17:0] mul_b = 18'sd0;
    reg signed [42:0] mul_p = 43'sd0, acc = 43'sd0;
    reg        mul_sub = 1'b0, p_sub = 1'b0;
    reg [5:0]  scnt = 6'd0;
    reg        run = 1'b0;

    wire signed [24:0] acc_y = acc >>> 15;
    wire signed [24:0] gl_val = (pitch >= 8'd72) ? 25'sd0 : glottal_lut(pitch[6:3]);
    wire signed [24:0] ns_val = (pitch[6] && cur_noise) ? 25'sd262144 : -25'sd262144;
    wire signed [24:0] out_s = acc_y >>> 6; // scale s(5.18) to 16-bit audio

    function [7:0] interp(input [7:0] c, input [3:0] t);
        interp = c - {3'd0, c[7:3]} + {3'd0, t, 1'b0};
    endfunction

    wire [44:0] ph_rom = sc01_rom(ph);

    always @(posedge clk) begin
        if (stb) begin
            ar <= 1'b0;
            inf <= di[7:6];
            ph <= di[5:0];
            commit_cnt <= 3'd4;
            commit_pend <= 1'b1;
        end

        if (sample_tick) begin
            if (commit_pend) begin
                if (commit_cnt == 3'd1) begin
                    commit_pend <= 1'b0;
                    rom_q <= ph_rom;
                    phonetick <= 9'd0;
                    ticks <= 5'd0;
                    if (ph_rom[35:32] == 4'd0)
                        cur_closure <= ph_rom[36];
                end else begin
                    commit_cnt <= commit_cnt - 3'd1;
                end
            end

            chip_tog <= ~chip_tog;
            if (!chip_tog) begin : chip_upd
                reg [5:0] nxt_upd;
                reg       t625, t208, inp;
                if (ticks != 5'h10 && !commit_pend) begin
                    if (phonetick + 9'd1 == {rom_dur, 2'b01}) begin
                        phonetick <= 9'd0;
                        ticks <= ticks + 5'd1;
                        if (ticks + 5'd1 == {1'b0, rom_vd})
                            cur_closure <= rom_closure;
                        if (ticks + 5'd1 == 5'h10)
                            ar <= 1'b1;
                    end else begin
                        phonetick <= phonetick + 9'd1;
                    end
                end
                nxt_upd = (update_cnt == 6'd47) ? 6'd0 : (update_cnt + 6'd1);
                update_cnt <= nxt_upd;
                t625 = (nxt_upd[3:0] == 4'd0);
                t208 = (nxt_upd == 6'h28);
                if (t208 && (!rom_pause || (filt_fa == 4'd0 && filt_va == 4'd0))) begin
                    cur_f1  <= interp(cur_f1,  rom_f1);
                    cur_f2  <= interp(cur_f2,  rom_f2);
                    cur_f2q <= interp(cur_f2q, rom_f2q);
                    cur_f3  <= interp(cur_f3,  rom_f3);
                end
                if (t625) begin
                    if (ticks >= {1'b0, rom_vd}) begin
                        cur_fa <= interp(cur_fa, rom_fa);
                        cur_fc <= interp(cur_fc, rom_fc);
                    end
                    if (ticks >= {1'b0, rom_cld})
                        cur_va <= interp(cur_va, rom_va);
                end
                if (!cur_closure && (filt_fa != 4'd0 || filt_va != 4'd0))
                    closure_cnt <= 5'd0;
                else if (closure_cnt != 5'd28)
                    closure_cnt <= closure_cnt + 5'd1;

                if (pitch + 8'd1 == ((8'hE0 ^ {1'b0, inf, 5'd0} ^ {3'd0, filt_f1, 1'b0}) + 8'd2))
                    pitch <= 8'd0;
                else
                    pitch <= pitch + 8'd1;

                if (((pitch + 8'd1) & 8'hF9) == 8'h08) begin
                    filt_fa  <= cur_fa[7:4];
                    filt_fc  <= cur_fc[7:4];
                    filt_va  <= cur_va[7:4];
                    filt_f1  <= cur_f1[7:4];
                    filt_f2  <= cur_f2[7:3];
                    filt_f2q <= cur_f2q[7:4];
                    filt_f3  <= cur_f3[7:4];
                end

                inp = cur_noise && (noise_sr != 15'h7FFF);
                noise_sr <= {noise_sr[13:0], inp};
                cur_noise <= ~(noise_sr[14] ^ noise_sr[13]);
            end

            run <= 1'b1;
            scnt <= 6'd0;
        end

        if (run) begin
            mul_p <= mul_a * mul_b;
            p_sub <= mul_sub;
            if (scnt >= 6'd2)
                acc <= p_sub ? (acc - mul_p) : (acc + mul_p);

            case (scnt)
                // Pre-register LUTs & BSRAM outputs
                6'd0:  begin
                    mul_a <= 25'sd0; mul_b <= 18'sd0; mul_sub <= 1'b0; acc <= 43'sd0;
                    gl_val_r <= gl_val; ns_val_r <= ns_val;
                    va_r <= inv15(filt_va); fa_r <= inv15(filt_fa); fc_r <= inv15(filt_fc);
                    fc_inv_r <= inv15(4'd15 ^ filt_fc); cl_r <= inv7(3'd7 ^ closure_cnt[4:2]);
                    f1_a0_r <= f1_a0; f1_a1_r <= f1_a1; f1_a2_r <= f1_a2; f1_b1_r <= f1_b1; f1_b2_r <= f1_b2;
                    f3_a0_r <= f3_a0; f3_a1_r <= f3_a1; f3_a2_r <= f3_a2; f3_b1_r <= f3_b1; f3_b2_r <= f3_b2;
                end
                // v0 = gl_val * inv15(filt_va), plus register BSRAM f2v_q / f2n_q
                6'd1:  begin mul_a <= gl_val_r; mul_b <= va_r; mul_sub <= 1'b0; acc <= 43'sd0; f2v_q_r <= f2v_q; f2n_q_r <= f2n_q; end
                6'd2:  begin
                    mul_a <= 25'sd0; mul_b <= 18'sd0;
                    f2v_a0_r <= f2v_a0; f2v_a1_r <= f2v_a1; f2v_a2_r <= f2v_a2; f2v_b1_r <= f2v_b1; f2v_b2_r <= f2v_b2;
                    f2n_a0_r <= f2n_a0; f2n_a1_r <= f2n_a1; f2n_b1_r <= f2n_b1;
                end
                6'd3:  begin end
                // F1 biquad (v0 ready at 4)
                6'd4:  begin x_cur <= acc_y; mul_a <= acc_y;  mul_b <= f1_a0_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd5:  begin mul_a <= f1_x1; mul_b <= f1_a1_r; mul_sub <= 1'b0; end
                6'd6:  begin mul_a <= f1_x2; mul_b <= f1_a2_r; mul_sub <= 1'b0; end
                6'd7:  begin mul_a <= f1_y1; mul_b <= f1_b1_r; mul_sub <= 1'b1; end
                6'd8:  begin mul_a <= f1_y2; mul_b <= f1_b2_r; mul_sub <= 1'b1; end
                6'd9:  begin mul_a <= 25'sd0; mul_b <= 18'sd0; f1_x2 <= f1_x1; f1_x1 <= x_cur; end
                6'd10: begin end
                // F2v biquad (F1 ready at 11)
                6'd11: begin f1_y2 <= f1_y1; f1_y1 <= acc_y; x_cur <= acc_y; mul_a <= acc_y;  mul_b <= f2v_a0_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd12: begin mul_a <= f2v_x1; mul_b <= f2v_a1_r; mul_sub <= 1'b0; end
                6'd13: begin mul_a <= f2v_x2; mul_b <= f2v_a2_r; mul_sub <= 1'b0; end
                6'd14: begin mul_a <= f2v_y1; mul_b <= f2v_b1_r; mul_sub <= 1'b1; end
                6'd15: begin mul_a <= f2v_y2; mul_b <= f2v_b2_r; mul_sub <= 1'b1; end
                6'd16: begin mul_a <= 25'sd0; mul_b <= 18'sd0; f2v_x2 <= f2v_x1; f2v_x1 <= x_cur; end
                6'd17: begin end
                // n0 = ns_val * inv15(filt_fa) (F2v ready at 18)
                6'd18: begin f2v_y2 <= f2v_y1; f2v_y1 <= acc_y; v_hold <= acc_y; mul_a <= ns_val_r; mul_b <= fa_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd19: begin mul_a <= 25'sd0; mul_b <= 18'sd0; end
                6'd20: begin end
                // FN biquad (a1=0) (n0 ready at 21)
                6'd21: begin x_cur <= acc_y; mul_a <= acc_y; mul_b <= FN_A0; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd22: begin mul_a <= fn_x2; mul_b <= -FN_A0; mul_sub <= 1'b0; end
                6'd23: begin mul_a <= fn_y1; mul_b <= FN_B1;  mul_sub <= 1'b1; end
                6'd24: begin mul_a <= fn_y2; mul_b <= FN_B2;  mul_sub <= 1'b1; end
                6'd25: begin mul_a <= 25'sd0; mul_b <= 18'sd0; fn_x2 <= fn_x1; fn_x1 <= x_cur; end
                6'd26: begin end
                // n2 = n_hold * inv15(filt_fc) (FN ready at 27)
                6'd27: begin fn_y2 <= fn_y1; fn_y1 <= acc_y; n_hold <= acc_y; mul_a <= acc_y; mul_b <= fc_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd28: begin mul_a <= 25'sd0; mul_b <= 18'sd0; end
                6'd29: begin end
                // F2n 1st-order (n2 ready at 30)
                6'd30: begin x_cur <= acc_y; mul_a <= acc_y; mul_b <= f2n_a0_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd31: begin mul_a <= f2n_x1; mul_b <= f2n_a1_r; mul_sub <= 1'b0; end
                6'd32: begin mul_a <= f2n_y1; mul_b <= f2n_b1_r; mul_sub <= 1'b1; end
                6'd33: begin mul_a <= 25'sd0; mul_b <= 18'sd0; f2n_x1 <= x_cur; end
                6'd34: begin end
                // F2n ready at 35
                6'd35: begin f2n_y1 <= acc_y; x_cur <= v_hold + acc_y; end
                // F3 biquad on vn = v_hold + n2
                6'd36: begin mul_a <= x_cur; mul_b <= f3_a0_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd37: begin mul_a <= f3_x1; mul_b <= f3_a1_r; mul_sub <= 1'b0; end
                6'd38: begin mul_a <= f3_x2; mul_b <= f3_a2_r; mul_sub <= 1'b0; end
                6'd39: begin mul_a <= f3_y1; mul_b <= f3_b1_r; mul_sub <= 1'b1; end
                6'd40: begin mul_a <= f3_y2; mul_b <= f3_b2_r; mul_sub <= 1'b1; end
                6'd41: begin mul_a <= 25'sd0; mul_b <= 18'sd0; f3_x2 <= f3_x1; f3_x1 <= x_cur; end
                6'd42: begin end
                // 2nd noise injection: vn += n_hold * inv15(15 ^ filt_fc) (F3 ready at 43)
                6'd43: begin f3_y2 <= f3_y1; f3_y1 <= acc_y; vn_hold <= acc_y; mul_a <= n_hold; mul_b <= fc_inv_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd44: begin mul_a <= 25'sd0; mul_b <= 18'sd0; end
                6'd45: begin end
                6'd46: begin x_cur <= vn_hold + acc_y; end
                // F4 biquad
                6'd47: begin mul_a <= x_cur; mul_b <= F4_A0; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd48: begin mul_a <= f4_x1; mul_b <= F4_A1; mul_sub <= 1'b0; end
                6'd49: begin mul_a <= f4_x2; mul_b <= F4_A2; mul_sub <= 1'b0; end
                6'd50: begin mul_a <= f4_y1; mul_b <= F4_B1; mul_sub <= 1'b1; end
                6'd51: begin mul_a <= f4_y2; mul_b <= F4_B2; mul_sub <= 1'b1; end
                6'd52: begin mul_a <= 25'sd0; mul_b <= 18'sd0; f4_x2 <= f4_x1; f4_x1 <= x_cur; end
                6'd53: begin end
                // Closure: vn *= inv7(7 ^ closure_cnt[4:2]) (F4 ready at 54)
                6'd54: begin f4_y2 <= f4_y1; f4_y1 <= acc_y; mul_a <= acc_y; mul_b <= cl_r; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd55: begin mul_a <= 25'sd0; mul_b <= 18'sd0; end
                6'd56: begin end
                // FX 1st-order lowpass (Closure ready at 57)
                6'd57: begin x_cur <= acc_y; mul_a <= acc_y; mul_b <= FX_A0; mul_sub <= 1'b0; acc <= 43'sd0; end
                6'd58: begin mul_a <= fx_x1; mul_b <= FX_A0; mul_sub <= 1'b0; end
                6'd59: begin mul_a <= fx_y1; mul_b <= FX_B1; mul_sub <= 1'b1; end
                6'd60: begin mul_a <= 25'sd0; mul_b <= 18'sd0; fx_x1 <= x_cur; end
                6'd61: begin end
                6'd62: begin
                    fx_y1 <= acc_y;
                    run <= 1'b0;
                    if (out_s > 25'sd32767)       audio <= 16'sd32767;
                    else if (out_s < -25'sd32768) audio <= -16'sd32768;
                    else                          audio <= out_s[15:0];
                end
                default: run <= 1'b0;
            endcase
            scnt <= scnt + 6'd1;
        end
    end
endmodule
