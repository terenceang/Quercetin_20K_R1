// debug_ctrl.v - run-control debugger for the physical W65C02S
// (Documents/Designs/debugger_design.md 4.1-4.3, commit 1 of the debugger plan).
//
// One clk_bus FSM that owns RDY and NMIB, watches the registered cycle taps
// a2_bus exports (cmp_stb/cmp_a/cmp_rwb and the flopped SYNC pin -- never the
// live pins: design 6.1), parks the CPU as a bus master exactly like the
// Z-80 SoftCard (RDY first, master second; master off first, RDY last on
// resume), and serves the NMI trampoline page + redirected $FFFA vector
// through a2_bus's d_out.
//
// Timing discipline (design 6):
//   - every decision input is a register: cmp_a/rd_q come from a2_bus's
//     cycle registers, SYNC is flopped once here, slots are registers.  The
//     breakpoint compare runs on dbg_cmp_stb, the a2_bus tick at PHI2
//     cnt==6 -- the same registered address the cycle decode uses, taken
//     early enough in the cycle that RDY can drop while the matched fetch is
//     still running (design 4.1 halts *in* that fetch, so the bus holds PC).
//   - RDY/NMI/master are drive registers at the end of short FSM paths.
//   - no false paths are used or needed anywhere (design 6.5).
//
// Trace ring (design 4.1/6.3, medium call recorded in design 8.1): 4096
// entries x 28 b in BSRAM -- 7 of the 11 free blocks.  The distributed-RAM
// medium the design asked for needs ~6900 RAM16 (a third of the device) and
// cannot fit; BSRAM is the deliberate deviation.  Capture runs at io_last+1
// on the registered a_q/d_q/rwb taps, keeps counting through RDY stalls (the
// freeze post-mortem), and stops while the bus master owns the machine.  The
// drain streams 6 entries x 5 bytes per SPI frame through the debug window.
//
// Trampoline (design 4.2), served from $FFC0 while the session is armed:
//   PHP PHA PHX PHY TSX TXA PHA / spin: JMP (self) / unwind: PLA TAX TXS
//   PLY PLX PLA PLP RTI
// 65C02 opcodes: PHX=$DA, PHY=$5A, PLX=$FA, PLY=$7A (the NMOS pair 5A/7A is
// PHY/PLY; the design doc's listing had PHX/PHY swapped -- corrected here).
// The design's listing used LDA $C040 / BPL spin.  The JMP form is kept
// because it has no flag dependency at all: the FPGA owns the JMP's target
// operand, so DBG_CONT simply serves the unwind address instead of the spin
// address (go_flag selects).  The branch form also depends on the loaded
// byte's flag commit landing before the branch decision, which is a modelling
// hazard in the simulated 65C02 (branch decides on the fetch edge) and an
// unnecessary one on silicon.
//
// DMA peek/poke runs parked cycles through the ordinary decode (design 4.3):
// bank bit 0 forces aux (the SSOT's aux bank); the window banks are the same
// aux bit plus a window address, because the window/aux split is address
// decided in a2_bus.  U11 writes drive D on the pins (the z80_wr_d pattern);
// every read is captured internally from d_out at the cycle's high_last.
`default_nettype none

module debug_ctrl (
    input  wire        clk,           // clk_bus
    input  wire        rst,           // bus_rst || !resb: RESB aborts the session (design 4.2)
    input  wire        sync,          // 65C02 SYNC pin
    input  wire        alt_master,    // z80_master: the SoftCard owns the bus, no debug then

    // SPI dispatcher command port (q2e.v).  The dispatcher latches the payload
    // bytes and pulses cmd_stb when a command's last byte has landed; the
    // byte layout is the SSOT's DBG_* block (q2e_protocol.vh).
    input  wire        cmd_stb,
    input  wire [7:0]  cmd_op,
    input  wire [7:0]  cmd_b1,
    input  wire [7:0]  cmd_b2,
    input  wire [7:0]  cmd_b3,
    input  wire [7:0]  cmd_b4,
    input  wire [63:0] cmd_poke_data, // DBG_POKE bytes 5..12, low byte first

    // Registered cycle taps from a2_bus
    input  wire        cmp_stb,       // one tick per cycle, PHI2 high, cnt==6
    input  wire [15:0] cmp_a,
    input  wire        cmp_rwb,       // 1 = read cycle
    input  wire        dbg_phi2,      // phi2_q: park/unpark wait for the low phase
    input  wire        dbg_last_stb,  // io_last: this cycle's data byte is settled
    input  wire [7:0]  dbg_d,         // the cycle's data byte (registered)
    input  wire        dbg_held,      // the cycle was a DDR3-held one

    // Injected-cycle handshake from a2_bus
    input  wire        bus_ack,       // high_last of an injected cycle
    input  wire [7:0]  bus_rdata,     // d_out captured at that high_last

    // Parked bus master to a2_bus (BE/PHI2 pin in q2e)
    output reg         dbg_master = 1'b0,
    output reg         dbg_req    = 1'b0,
    output reg  [15:0] dbg_addr   = 16'h0000,
    output reg         dbg_we     = 1'b0,
    output reg  [7:0]  dbg_wdata  = 8'h00,
    output reg         dbg_aux    = 1'b0,   // aux override for the injected cycle

    // Trampoline serving to a2_bus's d_out mux
    output reg         tramp_en   = 1'b0,   // the session is armed
    output wire        tramp_sel,           // cmp_a is in the page or the vector
    output reg  [7:0]  tramp_byte = 8'h00,
    output wire        dbg_go,              // the $C040 soft switch, bit 7

    // CPU pins to q2e
    output reg         rdy_n  = 1'b1,       // 1 = released (open-drain high)
    output reg         nmi_n  = 1'b1,       // 1 = released

    // Telemetry view to q2e (the CAP window when dbg_tel_sel)
    output wire        st_parked,
    output wire        st_tramp_wait,
    output wire        st_bp_hit,
    output wire        st_trace_arm,
    output wire        st_rdy_n,
    output wire        st_sync_q,
    output wire        st_cpu_active,
    output wire        st_dbg_en,
    output wire [7:0]  pc_hi,
    output wire [7:0]  pc_lo,
    output reg  [7:0]  regs_base  = 8'h00,  // $01xx low byte of the state image
    output reg  [63:0] regs_flat  = 64'd0,  // {S_copy, Y, X, A, P, P, PCL, PCH}
    input  wire [3:0]  peek_idx,   // telemetry window's byte index inside the peek
    output wire [7:0]  peek_byte,  // 16x8 distributed RAM read (1 clk)
    output reg  [4:0]  peek_len   = 5'd0,

    // Trace ring drain (design 4.1/6.3): frame_tick pulses once per SPI frame
    // (q2e wires it to spi_start); each frame then carries up to 6 entries of
    // 5 bytes in the debug window's trace layout.  win_idx is the window's
    // byte index; trace_byte is the distributed window RAM's answer and
    // trace_tel says the window is in trace layout.
    input  wire        frame_tick,
    input  wire [4:0]  win_idx,
    output wire        trace_tel,
    output wire [7:0]  trace_byte
);

    `include "src/q2e_protocol.vh"

    // ------------------------------------------------------------- trampoline
    localparam [15:0] TRAMP_BASE = 16'hFFC0;   // page $FFC0-$FFD1 while armed
    localparam [15:0] SPIN_A     = TRAMP_BASE + 16'd7;    // JMP fetch: parked here
    localparam [15:0] UNWIND_A   = TRAMP_BASE + 16'd10;   // first unwind opcode

    assign tramp_sel = tramp_en &&
                       ((cmp_a[15:5] == TRAMP_BASE[15:5] && cmp_a[4:0] < 5'd18) ||
                        cmp_a == 16'hFFFA || cmp_a == 16'hFFFB);

    // DBG_GO (design 4.2): set by DBG_CONT, cleared by the first fetch that is
    // not the spin itself.  It selects the spin JMP's target: SPIN_A while
    // halted (self-loop), UNWIND_A once resumed.
    reg go_flag = 1'b0;
    assign dbg_go = go_flag;

    // The trampoline bytes, served byte-by-byte from the registered cycle
    // address; $FFFA/$FFFB read as the redirected vector.
    always @(posedge clk) begin
        if      (cmp_a == 16'hFFFA) tramp_byte <= TRAMP_BASE[7:0];
        else if (cmp_a == 16'hFFFB) tramp_byte <= TRAMP_BASE[15:8];
        else case (cmp_a[4:0])
            5'd0:  tramp_byte <= 8'h08;   // PHP
            5'd1:  tramp_byte <= 8'h48;   // PHA
            5'd2:  tramp_byte <= 8'hDA;   // PHX  ($DA on the 65C02; $5A is PHY)
            5'd3:  tramp_byte <= 8'h5A;   // PHY  ($5A; $7A is PLY)
            5'd4:  tramp_byte <= 8'hBA;   // TSX
            5'd5:  tramp_byte <= 8'h8A;   // TXA
            5'd6:  tramp_byte <= 8'h48;   // PHA
            5'd7:  tramp_byte <= 8'h4C;   // spin: JMP target below
            5'd8:  tramp_byte <= go_flag ? UNWIND_A[7:0]  : SPIN_A[7:0];
            5'd9:  tramp_byte <= go_flag ? UNWIND_A[15:8] : SPIN_A[15:8];
            5'd10: tramp_byte <= 8'h68;   // unwind: PLA
            5'd11: tramp_byte <= 8'hAA;   // TAX
            5'd12: tramp_byte <= 8'h9A;   // TXS
            5'd13: tramp_byte <= 8'h7A;   // PLY
            5'd14: tramp_byte <= 8'hFA;   // PLX
            5'd15: tramp_byte <= 8'h68;   // PLA
            5'd16: tramp_byte <= 8'h28;   // PLP
            5'd17: tramp_byte <= 8'h40;   // RTI
            default: tramp_byte <= 8'h00;
        endcase
    end

    // -------------------------------------------------------- SYNC / status
    reg sync_r = 1'b0, sync_r2 = 1'b0;
    reg tramp_sel_r = 1'b0;
    always @(posedge clk) begin
        sync_r      <= sync;
        sync_r2     <= sync_r;
        tramp_sel_r <= tramp_sel;
    end
    wire sync_rise = sync_r && !sync_r2;

    // Honest CPU status (design 4.1): SYNC edges seen in the last ~2^17
    // clk_bus ticks (~1.1 ms).  Injected debug cycles and Z-80 cycles are not
    // the 6502 and do not count.
    reg [16:0] act_div    = 17'd0;
    reg        act_seen   = 1'b0;
    reg        cpu_active = 1'b0;
    always @(posedge clk) begin
        act_div <= act_div + 17'd1;
        if (&act_div) begin
            cpu_active <= act_seen;
            act_seen   <= 1'b0;
        end
        if (sync_rise && !dbg_master && !alt_master) act_seen <= 1'b1;
    end

    // ---------------------------------------------------------- breakpoints
    // Four slots of {addr, rwb, sync_only}.  rwb (watchpoints): 1 matches
    // reads.  sync_only: instruction breakpoint -- the fetch address, with
    // SYNC high on the registered tap; else a data watchpoint on the cycle's
    // direction.  Every compare input is a register.
    reg       bp_en   [0:3];
    reg [15:0] bp_a   [0:3];
    reg        bp_rwb [0:3];
    reg        bp_syn [0:3];
    integer bi;
    initial for (bi = 0; bi < 4; bi = bi + 1) begin
        bp_en[bi] = 1'b0; bp_a[bi] = 16'h0000; bp_rwb[bi] = 1'b1; bp_syn[bi] = 1'b1;
    end

    wire bp_hit0 = bp_en[0] && cmp_a == bp_a[0] && (bp_syn[0] ?  sync_r : cmp_rwb == bp_rwb[0]);
    wire bp_hit1 = bp_en[1] && cmp_a == bp_a[1] && (bp_syn[1] ?  sync_r : cmp_rwb == bp_rwb[1]);
    wire bp_hit2 = bp_en[2] && cmp_a == bp_a[2] && (bp_syn[2] ?  sync_r : cmp_rwb == bp_rwb[2]);
    wire bp_hit3 = bp_en[3] && cmp_a == bp_a[3] && (bp_syn[3] ?  sync_r : cmp_rwb == bp_rwb[3]);
    // which slot kind fired: sync_only (instruction) if any firing slot has it
    wire bp_sync_fire = (bp_hit0 && bp_syn[0]) || (bp_hit1 && bp_syn[1]) ||
                        (bp_hit2 && bp_syn[2]) || (bp_hit3 && bp_syn[3]);

    // The per-slot compare registers one tick after cmp_stb and the FSM eats
    // the flops, so the 16-bit equality never sits inside the FSM's next-state
    // path (it was the top clk_bus family after the quick wins).  The fire
    // decision lands on the same tick as before: the hit flops are visible
    // from cnt==7 either way.
    reg bp_h0_q = 1'b0, bp_h1_q = 1'b0, bp_h2_q = 1'b0, bp_h3_q = 1'b0;
    always @(posedge clk) begin
        if (cmp_stb) begin
            bp_h0_q <= bp_hit0;
            bp_h1_q <= bp_hit1;
            bp_h2_q <= bp_hit2;
            bp_h3_q <= bp_hit3;
        end else begin
            bp_h0_q <= 1'b0;
            bp_h1_q <= 1'b0;
            bp_h2_q <= 1'b0;
            bp_h3_q <= 1'b0;
        end
    end
    wire bp_fire_q = bp_h0_q || bp_h1_q || bp_h2_q || bp_h3_q;
    wire bp_sync_fire_q = (bp_h0_q && bp_syn[0]) || (bp_h1_q && bp_syn[1]) ||
                          (bp_h2_q && bp_syn[2]) || (bp_h3_q && bp_syn[3]);

    // ------------------------------------------------------------------ FSM
    localparam [3:0] S_RUN        = 4'd0,   // running, RDY released
                     S_PARK0      = 4'd1,   // halted: wait PHI2 low, take the bus
                     S_PARKED     = 4'd2,   // parked: bus master idle, DMA on demand
                     S_DMA        = 4'd3,   // one injected cycle up
                     S_DMA_WAIT   = 4'd4,   // waiting bus_ack
                     S_UNPARK     = 4'd5,   // master off first (design 4.3 order)
                     S_RDY_ON     = 4'd6,   // ... then RDY last
                     S_STEP_RUN   = 4'd7,   // stepping: waiting for the next catch
                     S_BP_NMI     = 4'd8,   // bp fetch halted, NMI low for one cycle
                     S_BP_RELEASE = 4'd9;   // NMI + RDY released: run to the spin
    reg [3:0] st = S_RUN;

    reg        halt_req   = 1'b0;   // DBG_HALT pending: catch the next fetch
    reg        step_pend  = 1'b0;   // DBG_STEP armed: catch after release
    reg        step_cyc   = 1'b0;   // DBG_STEP mode 1: cycle-granular
    reg        bp_hit     = 1'b0;   // status: the halt came from a slot
    reg        tramp_wt   = 1'b0;   // status: parked in the spin, image ready
    reg        nmi_watch  = 1'b0;   // watching the NMI push cycles for S
    reg        regs_pend  = 1'b0;   // fetch the 8 stack image bytes next
    reg        step_skip  = 1'b0;   // the released fetch is still on the bus
                                    // (RDY extended it, SYNC stays high): the
                                    // first cmp_stb after release is that same
                                    // cycle, not the one to catch -- skip it
    reg        step_unwind = 1'b0;  // stepping out of NMI trampoline: wait until RTI exits it
    reg        trace_arm  = 1'b0;   // DBG_TRACE echo (the ring is the STOP item)
    reg  [15:0] pc_q      = 16'h0000;

    // DMA engine
    reg  [4:0]  dma_i    = 5'd0;
    reg  [4:0]  dma_len  = 5'd0;
    reg         dma_rd   = 1'b0;
    reg         dma_regs = 1'b0;     // capture into regs_flat, else peek_flat
    reg  [15:0] dma_a0   = 16'h0000;
    reg  [1:0]  dma_bank = 2'd0;

    assign st_parked     = dbg_master;
    assign st_tramp_wait = tramp_wt;
    assign st_bp_hit     = bp_hit;
    assign st_trace_arm  = trace_arm;
    assign st_rdy_n      = ~rdy_n;    // 1 = halted
    assign st_sync_q     = sync_r;
    assign st_cpu_active = cpu_active;
    assign st_dbg_en     = tramp_en;
    assign pc_hi = pc_q[15:8];
    assign pc_lo = pc_q[7:0];

    // Page-1 write watch.  Between the NMI pulse and the spin the CPU performs
    // exactly eight page-1 writes: the NMI's three (PCH@Sn, PCL@Sn-1, P@Sn-2)
    // then the trampoline's five (P, A, X, Y, S_copy).  The oldest of the
    // eight is therefore the NMI's PCH push at $01{Sn}, so the 8-byte state
    // image sits at Sn-7 (design 4.2's "$0100+S", found without asking the
    // CPU).  A watchpoint armed on a push instruction still lands right: its
    // own pushes fall off the front of the 8-deep history.
    reg [7:0]  img_oldest = 8'd0;   // first page-1 push after the NMI (design 4.2)
    reg        img_have   = 1'b0;   // img_oldest is valid this window
    reg        push_clr   = 1'b0;   // one tick: a new NMI window starts

    // The last DBG_PEEK result: 16x8 distributed RAM, read one byte at a
    // time by the telemetry window (128 flops saved -- design 6 discipline).
    reg [7:0]  peek_ram [0:15];
    reg [7:0]  peek_q   = 8'h00;
    assign peek_byte = peek_q;
    always @(posedge clk) peek_q <= peek_ram[peek_idx];

    // ------------------------------------------------------- trace ring
    // 4096 entries of {catch, held, sync, rwb, d[7:0], a[15:0]} -- 28 bits --
    // in BSRAM: 7 of the 11 free 18 Kb blocks (42/46 after).  The
    // distributed-RAM medium of design 6.3 needed ~6900 RAM16 and could not
    // fit (design 8.1); BSRAM is the medium call this entry records.  Port A
    // writes one entry per CPU cycle while armed -- the last ~4 ms survives a
    // hang: the capture keeps running through RDY stalls (that is the
    // freeze post-mortem) and stops only while the bus master owns the
    // machine.  Port B is the drain's read.
    reg  [27:0] ring [0:4095];
    reg  [27:0] ring_q = 28'd0;
    reg  [11:0] ring_wa = 12'd0;      // write pointer (wraps: oldest survives)
    reg  [12:0] ring_cnt = 13'd0;     // captures since arm, saturating at 4096
    reg  [11:0] drain_ra = 12'd0;
    reg  [12:0] drain_left = 13'd0;
    reg         last_stb_r = 1'b0;    // io_last one tick late: dbg_d pairs with dbg_a
    reg         held_r = 1'b0;        // hold sampled at io_last (it can drop at the fall)
    reg         ring_mark = 1'b0;     // the entry being written caught a halt
    reg         ring_clr = 1'b0;      // one tick: (re)arm resets the pointers
    reg         drain_start = 1'b0;   // one tick: snapshot the oldest entry + length
    reg         drain_on = 1'b0;      // a drain is streaming (the window is in trace layout)
    reg         drain_done = 1'b0;    // one tick from the packer: drain_left hit 0
    reg  [5:0]  drain_seq = 6'd0;     // frame sequence number in the trace header
    reg         done_pending = 1'b0;  // one tick: write a count=0 done-frame
    reg         dp_done_mode = 1'b0;  // DP_HDR is writing the done-frame
    reg         done_hold    = 1'b0;  // keeps trace_tel high through the done-frame SPI transfer

    always @(posedge clk) begin
        last_stb_r <= dbg_last_stb;
        held_r     <= dbg_held;
    end
    wire        ring_we = trace_arm && last_stb_r && !dbg_master && !alt_master;
    wire [27:0] ring_wd = {ring_mark, held_r, sync_r, cmp_rwb, dbg_d, cmp_a};
    wire [11:0] ring_oldest = (ring_cnt == 13'd4096) ? ring_wa : 12'd0;

    // Drain packer: at each frame_tick, up to 6 entries are read from the
    // ring and unpacked into a 32x8 distributed window RAM (5 bytes an
    // entry: {a_lo, a_hi, d, flags={rwb,sync,held,catch}, 0}).  4096 entries
    // stream in 683 frames -- seconds, post-mortem only (design 5.2).
    localparam [1:0] DP_IDLE = 2'd0, DP_RD = 2'd1, DP_PK = 2'd2, DP_HDR = 2'd3;
    reg [1:0]  dp_st = DP_IDLE;
    reg [11:0] dp_ra = 12'd0;
    reg [2:0]  dp_i  = 3'd0;          // entries packed this frame
    reg [2:0]  dp_n  = 3'd0;          // entries this frame
    reg [2:0]  dp_ph = 3'd0;          // byte phase within an entry / header
    reg        twr_en = 1'b0;
    reg [4:0]  twr_a  = 5'd0;
    reg [7:0]  twr_d  = 8'h00;

    wire drain_rd = (dp_st == DP_RD);
    wire dp_commit = (dp_st == DP_HDR) && dp_ph[0] && !dp_done_mode;

    // memory + pointers: this block owns the array, ring_wa, ring_cnt,
    // drain_ra and drain_left
    always @(posedge clk) begin
        if (ring_we) ring[ring_wa] <= ring_wd;
        if (drain_rd) ring_q <= ring[dp_ra];
        if (ring_clr) begin
            ring_wa  <= 12'd0;
            ring_cnt <= 13'd0;
        end else if (ring_we) begin
            ring_wa  <= ring_wa + 12'd1;
            if (ring_cnt != 13'd4096) ring_cnt <= ring_cnt + 13'd1;
        end
        if (drain_start) begin
            drain_ra   <= ring_oldest;
            drain_left <= ring_cnt;
        end else if (dp_commit) begin
            drain_ra   <= drain_ra + {12'd0, dp_n};
            drain_left <= drain_left - {12'd0, dp_n};
        end
    end

    always @(posedge clk) begin
        drain_done <= 1'b0;
        twr_en     <= 1'b0;
        if (rst) begin
            dp_st        <= DP_IDLE;
            dp_i         <= 3'd0;
            dp_n         <= 3'd0;
            dp_ph        <= 3'd0;
            drain_seq    <= 6'd0;
            done_pending <= 1'b0;
            dp_done_mode <= 1'b0;
            done_hold    <= 1'b0;
        end else begin
        if (frame_tick) done_hold <= 1'b0;
        case (dp_st)
            DP_IDLE:
                if (frame_tick && drain_on && drain_left != 13'd0) begin
                    dp_n  <= (drain_left >= 13'd6) ? 3'd6 : drain_left[2:0];
                    dp_i  <= 3'd0;
                    dp_ph <= 3'd0;
                    dp_ra <= drain_ra;
                    dp_st <= DP_RD;
                end else if (frame_tick && drain_on && drain_left == 13'd0) begin
                    // Empty ring drain: emit a count=0 done-frame and keep trace_tel
                    // active for this full SPI frame via done_pending (cleared on next frame_tick).
                    drain_done   <= 1'b1;
                    done_pending <= 1'b1;
                    dp_ph        <= 3'd0;
                    dp_done_mode <= 1'b1;
                    dp_st        <= DP_HDR;
                end else if (frame_tick && done_pending) begin
                    dp_ph        <= 3'd0;
                    dp_done_mode <= 1'b1;
                    dp_st        <= DP_HDR;
                end
            DP_RD: dp_st <= DP_PK;    // ring_q now holds ring[dp_ra]
            DP_PK: begin
                twr_en <= 1'b1;
                twr_a  <= 5'd2 + {dp_i, 2'd0} + {2'd0, dp_i} + {2'd0, dp_ph};
                twr_d  <= (dp_ph == 3'd0) ? ring_q[7:0]   :
                          (dp_ph == 3'd1) ? ring_q[15:8]  :
                          (dp_ph == 3'd2) ? ring_q[23:16] :
                          (dp_ph == 3'd3) ? {ring_q[24], ring_q[25], ring_q[26],
                                             ring_q[27], 4'b0000} : 8'h00;
                if (dp_ph == 3'd4) begin
                    dp_ph <= 3'd0;
                    dp_ra <= dp_ra + 12'd1;
                    dp_i  <= dp_i + 3'd1;
                    dp_st <= (dp_i + 3'd1 >= dp_n) ? DP_HDR : DP_RD;
                end else
                    dp_ph <= dp_ph + 3'd1;
            end
            DP_HDR: begin
                twr_en <= 1'b1;
                twr_a  <= dp_ph[0] ? 5'd1 : 5'd0;
                twr_d  <= dp_ph[0] ? (dp_done_mode ? 8'd0 : {3'b000, dp_n})
                                   : {dp_done_mode ? 1'b0 : 1'b1, trace_arm, drain_seq};
                if (dp_ph[0]) begin
                    dp_ph <= 3'd0;
                    if (dp_done_mode) begin
                        dp_done_mode <= 1'b0;
                        done_pending <= 1'b0;
                        done_hold    <= 1'b1;
                    end else begin
                        drain_seq <= drain_seq + 6'd1;
                        if (drain_left == {12'd0, dp_n}) begin
                            drain_done   <= 1'b1;
                            done_pending <= 1'b1;
                        end
                    end
                    dp_st <= DP_IDLE;
                end else
                    dp_ph <= {2'd0, ~dp_ph[0]};
            end
            default: dp_st <= DP_IDLE;
            endcase
        end
    end

    // 32x8 distributed RAM (16 RAM16): written once per frame by the packer,
    // read combinationally all frame long by the telemetry window.
    reg [7:0] trace_ram [0:31];
    always @(posedge clk) if (twr_en) trace_ram[twr_a] <= twr_d;
    assign trace_byte = trace_ram[win_idx];
    wire trace_tel_w = drain_on || done_pending || done_hold;
    assign trace_tel  = trace_tel_w;

    // ---------------------------------------------------------------- decode
    wire cmd_halt = cmd_stb && cmd_op == Q2E_CMD_DBG_HALT;
    wire cmd_cont = cmd_stb && cmd_op == Q2E_CMD_DBG_CONT;
    wire cmd_step = cmd_stb && cmd_op == Q2E_CMD_DBG_STEP;
    wire cmd_bpst = cmd_stb && cmd_op == Q2E_CMD_DBG_BP_SET;
    wire cmd_bpcl = cmd_stb && cmd_op == Q2E_CMD_DBG_BP_CLR;
    wire cmd_peek = cmd_stb && cmd_op == Q2E_CMD_DBG_PEEK;
    wire cmd_poke = cmd_stb && cmd_op == Q2E_CMD_DBG_POKE;
    wire cmd_trce = cmd_stb && cmd_op == Q2E_CMD_DBG_TRACE;
    wire cmd_regs = cmd_stb && cmd_op == Q2E_CMD_DBG_REGS;

    wire dma_ok = (rdy_n == 1'b0) && !alt_master;       // design 4.3: parked only
    wire [4:0] peek_n = (cmd_b4 > 8'd16) ? 5'd16 : cmd_b4[4:0];
    wire [4:0] poke_n = (cmd_b4 > 8'd8)  ? 5'd8  : cmd_b4[4:0];
    // session stays armed while anything is set or a halt is in progress
    wire [3:0] bp_en_v   = {bp_en[3], bp_en[2], bp_en[1], bp_en[0]};
    wire [3:0] bp_clr_m  = (cmd_b1 == 8'hFF) ? 4'b1111 : (4'b0001 << cmd_b1[1:0]);
    wire [3:0] bp_en_after = bp_en_v & ~bp_clr_m;

    always @(posedge clk) begin
        if (rst) begin
            // RESB abort (design 4.2): RDY high, master off, everything
            // disarmed -- and go_flag forced SET so a trampoline caught
            // mid-spin unwinds instead of wedging the machine.
            st        <= S_RUN;
            rdy_n     <= 1'b1;
            nmi_n     <= 1'b1;
            dbg_master<= 1'b0;
            dbg_req   <= 1'b0;
            dbg_we    <= 1'b0;
            dbg_aux   <= 1'b0;
            tramp_en  <= 1'b0;
            tramp_wt  <= 1'b0;
            bp_hit    <= 1'b0;
            // RESB abort is a full session teardown: a stale slot would
            // re-catch the rebooted machine and park it with nobody watching
            bp_en[0]  <= 1'b0;
            bp_en[1]  <= 1'b0;
            bp_en[2]  <= 1'b0;
            bp_en[3]  <= 1'b0;
            halt_req    <= 1'b0;
            step_pend   <= 1'b0;
            step_unwind <= 1'b0;
            nmi_watch   <= 1'b0;
            regs_pend <= 1'b0;
            trace_arm <= 1'b0;
            // sticky while reset is held: entry captures the armed state
            go_flag   <= tramp_en | go_flag;
            img_oldest <= 8'd0;
            img_have   <= 1'b0;
            push_clr   <= 1'b0;
            dma_i     <= 5'd0;
            // trace ring: an abort kills the drain and the marks; the armed
            // capture state itself only moves through DBG_TRACE.  The packer
            // owns its own state (see its block below).
            drain_on    <= 1'b0;
            ring_mark   <= 1'b0;
            ring_clr    <= 1'b0;
            drain_start <= 1'b0;
        end else begin
            // ---- command side effects ----
            ring_clr    <= 1'b0;
            drain_start <= 1'b0;
            if (cmd_bpst) begin
                bp_en [cmd_b1[1:0]] <= 1'b1;
                bp_a  [cmd_b1[1:0]] <= {cmd_b3, cmd_b2};
                bp_rwb[cmd_b1[1:0]] <= cmd_b4[0];
                bp_syn[cmd_b1[1:0]] <= cmd_b4[1];
                tramp_en <= 1'b1;
            end
            if (cmd_bpcl) begin
                bp_en[0] <= bp_en_after[0];
                bp_en[1] <= bp_en_after[1];
                bp_en[2] <= bp_en_after[2];
                bp_en[3] <= bp_en_after[3];
                tramp_en <= (bp_en_after != 4'b0000) || trace_arm ||
                            (rdy_n == 1'b0) || (st != S_RUN);
            end
            if (cmd_trce) begin
                trace_arm <= cmd_b1[0];
                tramp_en  <= tramp_en || cmd_b1[0];
                if (cmd_b1[0]) ring_clr <= 1'b1;   // (re)arm: fresh pointers
                if (cmd_b1[1]) begin               // start streaming the ring
                    drain_start <= 1'b1;
                    drain_on    <= 1'b1;
                end
                if (cmd_b1 == 8'h04) drain_on <= 1'b0;   // stop the drain
            end
            if (drain_done) drain_on <= 1'b0;
            if (cmd_cont) begin
                go_flag  <= 1'b1;
                bp_hit   <= 1'b0;
                tramp_wt <= 1'b0;
            end
            if (cmd_regs && dma_ok && tramp_wt) begin
                regs_pend <= 1'b1;
                if (!dbg_master) st <= S_PARK0;   // park first, then fetch it
            end

            // ---- run control ----
            case (st)
                S_RUN: begin
                    if (cmd_halt) begin
                        halt_req <= 1'b1;
                        bp_hit   <= 1'b0;
                    end
                    // breakpoint fire (rdy high, not parked, no Z80 in flight)
                    if (bp_fire_q && !dbg_master && !alt_master && rdy_n) begin
                        pc_q   <= cmp_a;
                        bp_hit <= 1'b1;
                        go_flag <= 1'b0;   // the trampoline must spin, not unwind
                        ring_mark <= 1'b1; // the ring marks the catch (design 4.1)
                        if (bp_sync_fire_q) begin
                            // instruction bp: halt in the fetch, pulse NMI for
                            // one cycle if the trampoline is armed (design 4.1)
                            rdy_n <= 1'b0;
                            if (tramp_en) begin
                                nmi_n    <= 1'b0;
                                st       <= S_BP_NMI;
                            end else
                                st       <= S_PARK0;
                        end else begin
                            // watchpoint: RDY halt only, no NMI (design 4.1)
                            rdy_n <= 1'b0;
                            st    <= S_PARK0;
                        end
                    end
                    // DBG_HALT catch: halt in the next fetch (design 4.1)
                    else if (halt_req && rdy_n && !alt_master && cmp_stb &&
                             sync_r && !dbg_master) begin
                        rdy_n    <= 1'b0;
                        pc_q     <= cmp_a;
                        halt_req <= 1'b0;
                        ring_mark <= 1'b1;   // the ring marks the catch
                        st       <= S_PARK0;
                    end
                end

                S_BP_NMI:
                    // the fetch is halted (RDY low); one cmp_stb later the NMI
                    // has crossed a PHI2 fall and is latched: release both and
                    // let the machine run the bp instruction into the NMI.
                    if (cmp_stb && !dbg_master) begin
                        nmi_n     <= 1'b1;
                        rdy_n     <= 1'b1;
                        nmi_watch <= 1'b1;
                        push_clr  <= 1'b1;
                        st        <= S_BP_RELEASE;
                    end

                S_BP_RELEASE:
                    // the trampoline is spinning: the JMP fetch at SPIN_A is
                    // unambiguous, so no SYNC gate is needed (and it would be
                    // one cycle late in some models).  Park it and pull the image.
                    if (cmp_stb && !dbg_master && !alt_master && cmp_a == SPIN_A) begin
                        nmi_watch <= 1'b0;
                        tramp_wt  <= 1'b1;
                        rdy_n     <= 1'b0;       // parked means halted: dma_ok needs it
                        regs_base <= img_oldest - 8'd7;
                        regs_pend <= 1'b1;
                        st        <= S_PARK0;
                    end

                S_PARK0:
                    // master lands on a PHI2 low so no half-cycle is injected
                    if (!dbg_phi2) begin
                        dbg_master <= 1'b1;
                        st         <= S_PARKED;
                    end

                S_PARKED: begin
                    if (regs_pend && tramp_wt) begin
                        // pull the 8-byte state image off page 1 (design 4.2)
                        regs_pend <= 1'b0;
                        dma_i     <= 5'd0;
                        dma_len   <= 5'd8;
                        dma_rd    <= 1'b1;
                        dma_regs  <= 1'b1;
                        dma_a0    <= {8'h01, regs_base};
                        dma_bank  <= 2'd0;
                        st        <= S_DMA;
                    end else if (cmd_peek && dma_ok && peek_n != 5'd0) begin
                        dma_i     <= 5'd0;
                        dma_len   <= peek_n;
                        dma_rd    <= 1'b1;
                        dma_regs  <= 1'b0;
                        dma_a0    <= {cmd_b3[1:0] == 2'd0 ? cmd_b2 : cmd_b2, cmd_b1};
                        dma_bank  <= cmd_b3[1:0];
                        peek_len  <= 5'd0;
                        st        <= S_DMA;
                    end else if (cmd_poke && dma_ok && poke_n != 5'd0) begin
                        dma_i     <= 5'd0;
                        dma_len   <= poke_n;
                        dma_rd    <= 1'b0;
                        dma_regs  <= 1'b0;
                        dma_a0    <= {cmd_b2, cmd_b1};
                        dma_bank  <= cmd_b3[1:0];
                        st        <= S_DMA;
                    end else if (cmd_cont) begin
                        // resume: master off first (design 4.3 order)
                        tramp_wt <= 1'b0;
                        st       <= S_UNPARK;
                    end else if (cmd_step) begin
                        step_pend <= 1'b1;
                        step_cyc  <= cmd_b1[0];
                        // stepping out of the trampoline must let it unwind
                        // first, or the CPU would trap inside $FFCA-$FFD1
                        if (tramp_wt) begin
                            go_flag     <= 1'b1;
                            tramp_wt    <= 1'b0;
                            bp_hit      <= 1'b0;
                            step_unwind <= 1'b1;
                        end
                        st        <= S_UNPARK;
                    end
                end

                S_DMA: begin
                    dbg_addr  <= dma_regs ? {8'h01, regs_base + {3'd0, dma_i}}
                                          : (dma_a0 + {11'd0, dma_i});
                    dbg_aux   <= dma_bank[0];
                    dbg_we    <= !dma_rd;
                    dbg_wdata <= cmd_poke_data[{dma_i[2:0], 3'b000} +: 8];
                    dbg_req   <= 1'b1;
                    st        <= S_DMA_WAIT;
                end

                S_DMA_WAIT:
                    if (bus_ack) begin
                        dbg_req <= 1'b0;
                        if (dma_rd) begin
                            if (dma_regs)
                                regs_flat[{dma_i[2:0], 3'b000} +: 8] <= bus_rdata;
                            else
                                peek_ram[dma_i[3:0]] <= bus_rdata;
                        end
                        if (dma_i == dma_len - 5'd1) begin
                            if (!dma_regs && dma_rd) peek_len <= dma_len;
                            st <= S_PARKED;
                        end else begin
                            dma_i <= dma_i + 5'd1;
                            st    <= S_DMA;
                        end
                    end

                S_UNPARK:
                    if (!dbg_phi2) begin
                        dbg_master <= 1'b0;
                        st         <= S_RDY_ON;
                    end

                S_RDY_ON:
                    // RDY releases during a PHI2 low phase: a full tick of
                    // setup before the CPU samples it at the fall (design 4.1)
                    if (!dbg_phi2) begin
                        rdy_n <= 1'b1;
                        if (step_pend) begin
                            step_skip <= 1'b1;   // the extended fetch is still on the bus
                            st        <= S_STEP_RUN;
                        end else begin
                            st        <= S_RUN;
                        end
                    end

                S_STEP_RUN: begin
                    // instruction step: catch the next fetch; cycle step:
                    // catch the next cycle (design 4.1).  The released fetch
                    // completes first -- RDY low extended it and SYNC is
                    // still high -- so its cmp_stb is skipped (see step_skip).
                    // When stepping out of the NMI trampoline (step_unwind),
                    // wait until RTI finishes and fetches outside tramp_sel.
                    if (cmp_stb && step_skip)
                        step_skip <= 1'b0;
                    else if (cmp_stb && !dbg_master && !alt_master && rdy_n &&
                             (step_unwind ? (sync_r && !tramp_sel_r) : (sync_r || step_cyc))) begin
                        rdy_n       <= 1'b0;
                        pc_q        <= cmp_a;
                        step_pend   <= 1'b0;
                        step_unwind <= 1'b0;
                        ring_mark   <= 1'b1;   // the ring marks the catch
                        st          <= S_PARK0;
                    end
                end

                default: st <= S_RUN;
            endcase

            // the mark rides the entry the capture writes for the catch cycle
            if (ring_we && ring_mark) ring_mark <= 1'b0;

            // ---- DBG_GO lifecycle (design 4.2) ----
            // Deterministic, no address heuristic: the flag is cleared at the
            // breakpoint (the trampoline must spin) and set only by DBG_CONT
            // (the spin's JMP then targets the unwind).  Nothing else touches
            // it, so a stray literal read cannot strand the machine.

            // ---- page-1 push history (design 4.2) ----
            // One driver only: the FSM block owns push_hist.  push_clr starts
            // a fresh 8-deep window after each NMI pulse.
            if (push_clr) begin
                push_clr <= 1'b0;
                img_have <= 1'b0;
            end else if (nmi_watch && !img_have && !dbg_master && !alt_master &&
                         cmp_stb && !cmp_rwb && cmp_a[15:8] == 8'h01) begin
                img_oldest <= cmp_a[7:0];   // PCH push: the image base is this - 7
                img_have   <= 1'b1;
            end
        end
    end

endmodule

`default_nettype wire
