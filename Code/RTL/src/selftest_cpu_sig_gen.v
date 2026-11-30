// Self-test with the CPU-socket-only signal generator: see src/selftest.v.
// Safe with SRAM U11 fitted (holds sram_ce/sram_oe/sram_we HIGH so U11 stays Hi-Z).
// ONLY with U12 (65C02 CPU) empty: a fitted 65C02 drives A, D, RWB and SYNC.
`define SIG_GEN
`define SIG_GEN_CPU_ONLY
`include "selftest.v"
