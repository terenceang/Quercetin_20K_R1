# src/t80/

A vendored Z-80 core, not written for this project.

- The **T80** is Daniel Wallner's Z-80 core (OpenCores, BSD-style terms).
- **TV80** is Guy Hutchison's Verilog port of it (`tv80s.v` and friends),
  (c) 2004, maintained at [hutch31/tv80](https://github.com/hutch31/tv80)
  under the MIT licence (see [`LICENSE`](LICENSE), copied from that
  repository's master branch, commit tree `66a131c`, 2026).

The TV80 is the SoftCard's Z-80 (`src/z80_softcard.v`, PRD 9): it runs on
`clk_bus` behind the `cen` clock enable the wrapper passes to `tv80_core`.

**Local changes**, all of them about that clock enable — nothing in the core's
instruction behaviour is touched:

- `tv80s.v`: the clock enable is exposed as a port (`input cen`) instead of the
  hardwired `assign cen = 1;`. Upstream runs the core on every clock; the
  SoftCard steps it at the authentic 2.045 MHz (`clk_bus`/56) and freezes it
  between CPU handoffs.
- `tv80s.v`: the wrapper's own output registers (`mreq_n`, `rd_n`, `wr_n`,
  `iorq_n`, `di_reg`) are gated by `cen` too. Their inputs already only change on
  a `cen` edge, so this changes nothing functionally, but it makes them part of
  the same 56-clock world as the core — which is what lets `src/q2e.sdc` time
  them at 2.045 MHz instead of 114.5 MHz. Without it they are the critical path
  (`IR` -> `rd_n`) at ~9.1 ns.
- `tv80_reg.v`: `(* syn_ramstyle = "registers" *)` on the two register arrays.
  Gowin otherwise infers three `RAM16SDP4` copies of each half (one per
  asynchronous read port), and a RAM write is timed against `clk` with no
  clock-enable relationship to inherit, so the ~15 ns write path cannot be
  given a multicycle and fails `clk_bus` timing. As flip-flops they are covered
  like the rest of the core.

Keep the licence headers intact.
