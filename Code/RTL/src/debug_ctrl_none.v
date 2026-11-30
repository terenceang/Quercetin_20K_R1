// debug_ctrl_none.v - the null debugger, for the release image (q2e).
//
// This file declares a module called `debug_ctrl` with exactly the port list of
// src/debug_ctrl.v and drives every output to its idle value: RDY and NMIB
// released, no bus master, no trampoline page, no telemetry window.
//
// tools/build_q2e.tcl adds THIS file instead of src/debug_ctrl.v, so the
// debugger is not gated or hidden -- it is not in the netlist at all.  The
// module name is deliberately the same so q2e.v needs no conditional
// instantiation, and exactly one of the two files is ever compiled.
//
// q2e.v has one `ifdef Q2E_DEBUG guard (the telemetry window select) that the
// developer top (src/q2e_developer.v) defines; without it a DBG command would
// still re-point the capture window at this block's constant zeros and
// screencaps would come back blank.
// The ordinary `q2e` build defines nothing, so this file existing cannot
// perturb it.
//
// Removed from the 2026-11-09 q2e build by the swap: 395 logic, 160 registers
// and the 7 BSRAM blocks of the trace ring (44/46 -> ~37/46 BSRAM).
`default_nettype none

module debug_ctrl (
    input  wire        clk,
    input  wire        rst,
    input  wire        sync,
    input  wire        alt_master,

    // SPI dispatcher command port: accepted and ignored
    input  wire        cmd_stb,
    input  wire [7:0]  cmd_op,
    input  wire [7:0]  cmd_b1,
    input  wire [7:0]  cmd_b2,
    input  wire [7:0]  cmd_b3,
    input  wire [7:0]  cmd_b4,
    input  wire [63:0] cmd_poke_data,

    // Registered cycle taps from a2_bus: unused, so synthesis prunes the
    // a2_bus registers that exist only to feed them
    input  wire        cmp_stb,
    input  wire [15:0] cmp_a,
    input  wire        cmp_rwb,
    input  wire        dbg_phi2,
    input  wire        dbg_last_stb,
    input  wire [7:0]  dbg_d,
    input  wire        dbg_held,

    input  wire        bus_ack,
    input  wire [7:0]  bus_rdata,

    // Bus master: never taken
    output wire        dbg_master,
    output wire        dbg_req,
    output wire [15:0] dbg_addr,
    output wire        dbg_we,
    output wire [7:0]  dbg_wdata,
    output wire        dbg_aux,

    // Trampoline: never armed, so the $FFFA vector and $FFC0 page are the ROM's
    output wire        tramp_en,
    output wire        tramp_sel,
    output wire [7:0]  tramp_byte,
    output wire        dbg_go,

    // CPU pins: both released, exactly as a design without run control
    output wire        rdy_n,
    output wire        nmi_n,

    // Telemetry view: all idle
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
    output wire [7:0]  regs_base,
    output wire [63:0] regs_flat,
    input  wire [3:0]  peek_idx,
    output wire [7:0]  peek_byte,
    output wire [4:0]  peek_len,

    input  wire        frame_tick,
    input  wire [4:0]  win_idx,
    output wire        trace_tel,
    output wire [7:0]  trace_byte
);

    // Everything below is a constant, so the whole block folds to nothing and
    // every a2_bus / q2e mux that selected on these signals folds with it.
    // The inputs above are listed to keep the port list identical to
    // debug_ctrl.v; nothing here reads them, which is the point.

    assign dbg_master = 1'b0;
    assign dbg_req    = 1'b0;
    assign dbg_addr   = 16'h0000;
    assign dbg_we     = 1'b0;
    assign dbg_wdata  = 8'h00;
    assign dbg_aux    = 1'b0;

    assign tramp_en   = 1'b0;
    assign tramp_sel  = 1'b0;
    assign tramp_byte = 8'h00;
    assign dbg_go     = 1'b0;

    assign rdy_n      = 1'b1;
    assign nmi_n      = 1'b1;

    assign st_parked     = 1'b0;
    assign st_tramp_wait = 1'b0;
    assign st_bp_hit     = 1'b0;
    assign st_trace_arm  = 1'b0;
    assign st_rdy_n      = 1'b0;
    assign st_sync_q     = 1'b0;
    assign st_cpu_active = 1'b1;   // the CPU always owns the bus here
    assign st_dbg_en     = 1'b0;
    assign pc_hi         = 8'h00;
    assign pc_lo         = 8'h00;
    assign regs_base     = 8'h00;
    assign regs_flat     = 64'd0;
    assign peek_byte     = 8'h00;
    assign peek_len      = 5'd0;

    assign trace_tel     = 1'b0;
    assign trace_byte    = 8'h00;

endmodule

`default_nettype wire
