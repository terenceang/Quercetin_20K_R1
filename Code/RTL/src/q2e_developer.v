// q2e with the hardware debugger: the FPGA half of the developer build.
//
//   powershell -File Code/RTL/tools/build.ps1 -Top q2e_developer
//
// The top is still module q2e (this file only defines a macro and includes it),
// the same shape as src/selftest_sig_gen.v.  Two things differ from the release
// build, and both are in tools/build_q2e_developer.tcl: src/debug_ctrl_none.v
// is replaced by the real src/debug_ctrl.v, and Q2E_DEBUG below keeps the debug
// telemetry window select in q2e.v.
//
// Copper side of the pair: firmware built with -DQ2E_DEBUGGER.
`define Q2E_DEBUG
`include "src/q2e.v"
