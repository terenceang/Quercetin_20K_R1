// End to end on the real bus: the //e ROM boots with the card in slot 4, Applesoft
// takes CALL 768, and a 65C02 program at $300 finds the card by reading T1 twice,
// plays a tone through VIA 0 and takes 6522 timer interrupts through the ROM's
// IRQ path to $3FE.
`timescale 1ps / 1ps
module tb_mockingboard;
    reg clk = 1'b0;
    always #4365 clk = ~clk;                 // 114.545 MHz

    reg  rst = 1'b1, cpu_run = 1'b0;
    reg  [1:0] speed = 2'd2;                 // boot in turbo, test at 1 MHz
    wire [15:0] a;
    wire [7:0]  d, d_out;
    wire        d_oe, rwb, phi2, resb, m_go, m_we;
    wire [25:0] m_addr;
    wire [7:0]  m_wdata;
    reg         m_busy = 1'b0;
    reg  [7:0]  m_rdata = 8'h00;
    reg         key_stb = 1'b0;
    reg  [7:0]  key_byte = 8'h00;
    wire        kbd_strobe_out, mb_irq, mb_ce_psg;
    wire [15:0] mb_left, mb_right;

    // U11: the CPU-only main ranges and the language card (phase S2)
    wire        sram_ce, sram_oe, sram_we, sram_a12, sram_a16;

    a2_bus dut (
        // Super Serial Card (slot 1): not exercised by this bench
        .ssc_rx_push(1'b0), .ssc_rx_data(8'h00), .ssc_rx_full(),
        .ssc_dcd(1'b0), .ssc_dsr(1'b0), .ssc_attn_ack(1'b0),
        .ssc_win_load(1'b0), .ssc_win_idx(5'd0), .ssc_win_data(), .ssc_win_count(),
        .ssc_status(), .ssc_cmd(), .ssc_ctrl(), .ssc_tx_empty(), .ssc_attn(),
        .hold_cpu(1'b0), .splash_we(1'b0), .splash_addr(16'd0), .splash_data(8'd0),
        .clk(clk), .rst(rst), .cpu_run(cpu_run), .speed(speed),
        .a_in(a), .d_in(d), .d_out(d_out), .d_oe(d_oe), .rwb(rwb),
        .phi2(phi2), .resb(resb),
        // no SoftCard in this bench: the bus's Z80 side is idle
        .sc_hit(),
        .z80_master(1'b0), .z80_req(1'b0), .z80_addr(16'h0000),
        .z80_we(1'b0), .z80_wdata(8'h00), .z80_ack(), .z80_rdata(),
        // debugger idle: the debug master never asserts in this bench
        .dbg_master(1'b0), .dbg_req(1'b0), .dbg_addr(16'h0000),
        .dbg_we(1'b0), .dbg_wdata(8'h00), .dbg_aux(1'b0),
        .dbg_tramp_sel(1'b0), .dbg_tramp_byte(8'h00), .dbg_go(1'b0),
        .dbg_phi2(), .dbg_ack(), .dbg_rdata(),
        .dbg_cmp_stb(), .dbg_a(), .dbg_rwb(),
        .key_stb(key_stb), .key_byte(key_byte),
        .kbd_strobe_out(kbd_strobe_out), .kbd_data_out(), .akd_out(),
        .vclk(clk), .vaddr(16'h0400), .vdata(),
        .m_go(m_go), .m_we(m_we), .m_addr(m_addr), .m_wdata(m_wdata),
        .m_busy(m_busy), .m_rdata(m_rdata),
        .text_mode(), .mixed_mode(), .page2(), .hires_mode(), .col80(),
        .altchar(), .dhires(), .store80(), .spkr(),
        .slot_irq(mb_irq), .mb_ce_psg(mb_ce_psg), .mb_left(mb_left), .mb_right(mb_right),
        .hd_present(2'b00), .hd_size0(16'd0), .hd_size1(16'd0),
        .hd_go(), .hd_addr(), .hd_we(), .hd_be(), .hd_wdata(),
        .hd_rdata(16'd0), .hd_ack(1'b0),
        .hd_wb_go(), .hd_wb_drv(), .hd_wb_blk(),
        .hd_rb_go(), .hd_rb_ok(1'b0), .hd_sd_busy(1'b0), .hd_port_busy(1'b0),
        .dsk_go(), .dsk_addr(), .dsk_we(), .dsk_wdata(),
        .dsk_rdata(16'd0), .dsk_ack(1'b0),
        .dsk_fl_wr(), .dsk_fl_wr_drv(), .dsk_fl_wr_blk(),
        .dsk_up_go(1'b0), .dsk_up_drv(1'b0), .dsk_up_addr(20'd0),
        .dsk_up_data(8'd0), .dsk_up_last(1'b0), .dsk_up_ro(1'b0),
        .dsk_up_bad(1'b0), .dsk_up_busy(), .dsk_up_done(), .dsk_head(),
        .sram_ce(sram_ce), .sram_oe(sram_oe), .sram_we(sram_we),
        .sram_a12(sram_a12), .sram_a16(sram_a16)
    );
    assign d = d_oe ? d_out : 8'bz;

    sram_model u_sram (
        .a(a), .d(d), .ce_n(sram_ce), .oe_n(sram_oe), .we_n(sram_we),
        .a12(sram_a12), .a16(sram_a16)
    );

    // ---------------------------------------------------------- W65C02S
    wire [15:0] ab;
    wire [7:0]  dout;
    wire        we;
    reg  [7:0]  di_q = 8'h00, do_q = 8'h00;
    reg  [15:0] ab_q = 16'h0000;
    reg         we_q = 1'b0, core_clk = 1'b0;
    cpu_65c02 cpu (
        .clk(core_clk), .reset(~resb), .AB(ab), .DI(di_q), .DO(dout), .WE(we),
        .IRQ(mb_irq), .NMI(1'b0), .RDY(1'b1), .SYNC(),
        .debug_a(), .debug_x(), .debug_y(), .debug_s(), .debug_p(), .debug_pc(), .debug_ir()
    );
    initial begin cpu.AXYS[0] = 8'h00; cpu.AXYS[1] = 8'hFF; cpu.AXYS[2] = 8'h00; cpu.AXYS[3] = 8'h00; end
    reg [15:0] a_pin = 16'h0000;
    reg        rw_pin = 1'b1, cpu_drv = 1'b0;
    always @(negedge phi2) begin
        di_q = d;
        #1 begin ab_q = ab; we_q = we && resb; do_q = dout; end
        #1 core_clk = 1'b1;
        #1 core_clk = 1'b0;
    end
    always @(negedge phi2) begin
        #10000 cpu_drv <= 1'b0;
        #30000 begin a_pin <= ab_q; rw_pin <= ~we_q; end
    end
    always @(posedge phi2) #40000 cpu_drv <= !rw_pin;
    assign a   = a_pin;
    assign rwb = rw_pin;
    assign d   = cpu_drv ? do_q : 8'bz;

    // ------------------------------------------------------ DDR3 model
    reg [7:0] xm [0:131071];
    integer i, m_cnt = 0;
    initial for (i = 0; i < 131072; i = i + 1) xm[i] = 8'h00;
    always @(posedge clk)
        if (m_go) begin
            m_busy <= 1'b1;
            m_cnt  <= 35;
        end else if (m_busy) begin
            if (m_cnt == 0) begin
                m_busy <= 1'b0;
                if (m_we) xm[m_addr] <= m_wdata;
                else      m_rdata <= xm[m_addr];
            end else
                m_cnt <= m_cnt - 1;
        end

    task key(input [6:0] code);
        begin
            @(posedge clk); key_byte <= 8'hFE; key_stb <= 1'b1;
            @(posedge clk); key_byte <= {1'b0, code};
            @(posedge clk); key_byte <= 8'h00;
            @(posedge clk); key_stb  <= 1'b0;
            while (kbd_strobe_out) @(posedge clk);
            #200000000;
        end
    endtask

    // ------------------------------------------------------- the program
    // Phase S2: $0000-$03FF / $0C00-$1FFF / $6000-$BFFF are in U11; only the
    // text and hi-res windows are in a2_bus's block RAM.  Keep mem_idx in step
    // with src/a2_bus.v.
    function win;
        input [15:0] a;
        win = (a[15:10] == 6'b000001) || (a[15:10] == 6'b000010) ||
              (a[15:13] == 3'b001)    || (a[15:13] == 3'b010);
    endfunction
    function [14:0] mem_idx;
        input [15:0] a;
        mem_idx = (a[15:13] == 3'b001 || a[15:13] == 3'b010)
                ? 15'd2048 + {1'b0, a[13:0] - 14'h2000}
                : {4'b0, a[10:0] - 11'h400};
    endfunction
    function [7:0] peek;
        input [15:0] ad;
        peek = win(ad) ? dut.mem[mem_idx(ad)] : u_sram.mem[17'h10000 | ad];
    endfunction
    task poke;
        input [15:0] ad;
        input [7:0]  v;
        begin
            if (win(ad)) dut.mem[mem_idx(ad)] = v;
            else         u_sram.mem[17'h10000 | ad] = v;
        end
    endtask
    reg [8*200-1:0] prog = {
        // $0300: find the card: T1 read twice, 6 cycles apart
        8'h78,                   // SEI
        8'hAD, 8'h04, 8'hC4,     // LDA $C404
        8'h38,                   // SEC
        8'hED, 8'h04, 8'hC4,     // SBC $C404
        8'h85, 8'hE0,            // STA $E0
        // $030A: ports
        8'hA9, 8'h07, 8'h8D, 8'h02, 8'hC4,  // DDRB
        8'hA9, 8'hFF, 8'h8D, 8'h03, 8'hC4,  // DDRA
        8'hA9, 8'h04, 8'h8D, 8'h00, 8'hC4,  // ORB inactive
        // $0319: AY writes from the table at $0360
        8'hA2, 8'h00,            // LDX #0
        8'hBD, 8'h60, 8'h03,     // loop: LDA $0360,X
        8'h8D, 8'h01, 8'hC4,     // STA ORA
        8'hA9, 8'h07, 8'h8D, 8'h00, 8'hC4,  // latch
        8'hA9, 8'h04, 8'h8D, 8'h00, 8'hC4,  // inactive
        8'hBD, 8'h61, 8'h03,     // LDA $0361,X
        8'h8D, 8'h01, 8'hC4,     // STA ORA
        8'hA9, 8'h06, 8'h8D, 8'h00, 8'hC4,  // write
        8'hA9, 8'h04, 8'h8D, 8'h00, 8'hC4,  // inactive
        8'hE8, 8'hE8,            // INX INX
        8'hE0, 8'h08,            // CPX #8
        8'hD0, 8'hDA,            // BNE loop
        // $0341: T1 free-running, N = 999: an interrupt every 1001 cycles
        8'hA9, 8'h40, 8'h8D, 8'h0B, 8'hC4,  // ACR
        8'hA9, 8'hE7, 8'h8D, 8'h04, 8'hC4,  // T1C-L
        8'hA9, 8'h03, 8'h8D, 8'h05, 8'hC4,  // T1C-H
        8'hA9, 8'hC0, 8'h8D, 8'h0E, 8'hC4,  // IER
        8'h58,                   // CLI
        8'h4C, 8'h56, 8'h03      // JMP *
    };
    localparam PROG_LEN = 89;

    integer tests = 0, errors = 0, c1, t0, t_half, irqs;
    reg booted = 1'b0;
    reg [15:0] l0;
    integer ms = 0, ri;

    function [15:0] row_addr(input integer r);
        row_addr = 16'h0400 + (r % 8) * 128 + (r / 8) * 40;
    endfunction

    integer ce_total = 0;
    always @(posedge clk) if (mb_ce_psg) ce_total = ce_total + 1;

    initial begin
        #200000 rst = 1'b0;
        #1000000 cpu_run = 1'b1;

        while (ms < 400 && !booted) begin
            #10000000000;
            ms = ms + 10;
            for (ri = 0; ri < 24; ri = ri + 1)
                if ((peek(row_addr(ri)) & 8'h7F) == "]") booted = 1'b1;
        end
        if (!booted) begin $display("FAIL: no BASIC prompt"); $finish; end
        $display("booted to ] at %0d ms with the card in slot 4", ms);

        for (i = 0; i < PROG_LEN; i = i + 1)
            poke(16'h0300 + i, prog[8*(PROG_LEN-1-i) +: 8]);
        // $0360: R0 = 100, R1 = 0, R7 = tone A only, R8 = level 15
        poke(16'h0360, 8'h00); poke(16'h0361, 8'h64);
        poke(16'h0362, 8'h01); poke(16'h0363, 8'h00);
        poke(16'h0364, 8'h07); poke(16'h0365, 8'h3E);
        poke(16'h0366, 8'h08); poke(16'h0367, 8'h0F);
        // $0370, reached by JMP ($03FE): clear the flag, count
        poke(16'h0370, 8'hAD); poke(16'h0371, 8'h04); poke(16'h0372, 8'hC4);
        poke(16'h0373, 8'hE6); poke(16'h0374, 8'hE1);
        poke(16'h0375, 8'h40);                       // RTI
        poke(16'h03FE, 8'h70); poke(16'h03FF, 8'h03);
        poke(16'h00E0, 8'h00); poke(16'h00E1, 8'h00);

        speed = 2'd0;
        key("C"); key("A"); key("L"); key("L"); key(" ");
        key("7"); key("6"); key("8"); key(7'h0D);

        t0 = $time / 1000000;
        while (peek(16'h00E1) == 0 && ($time / 1000000) - t0 < 100000) #100000000;
        if (peek(16'h00E1) == 0) begin $display("FAIL: no interrupt reached $3FE"); errors = errors + 1; end

        $display("T1 read twice, 6 cycles apart: difference %0d", peek(16'h00E0));
        if (peek(16'h00E0) !== 8'd6) begin $display("FAIL: card detect delta"); errors = errors + 1; end

        // Interrupt rate: 1001 CPU cycles
        irqs = peek(16'h00E1);
        c1 = ce_total;
        #20000000000;                                // 20 ms
        irqs = (peek(16'h00E1) - irqs) & 255;
        c1 = ce_total - c1;
        $display("%0d interrupts in %0d cycles", irqs, c1);
        if (irqs < c1 / 1001 - 1 || irqs > c1 / 1001 + 1) begin $display("FAIL: interrupt rate"); errors = errors + 1; end

        // Tone: R0 = 100, half period 800 clocks
        l0 = mb_left; while (mb_left == l0) @(posedge clk);
        t0 = ce_total;
        l0 = mb_left; while (mb_left == l0) @(posedge clk);
        t_half = ce_total - t0;
        $display("tone half period %0d clocks, level %0d/%0d", t_half, mb_left, l0);
        if (t_half != 800) begin $display("FAIL: tone"); errors = errors + 1; end
        if (mb_left != 8192 && l0 != 8192) begin $display("FAIL: level"); errors = errors + 1; end
        if (mb_right != 0) begin $display("FAIL: right should be silent"); errors = errors + 1; end

        if (errors == 0) $display("PASS"); else $display("FAIL: %0d errors", errors);
        $finish;
    end
endmodule
