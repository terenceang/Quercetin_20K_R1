# The debugger for the real 65C02

*   **Author:** Terence Ang
*   **Status:** Implemented in the developer image `q2e_developer` (`rev1-developer`). **Not in `q2e`** — the `rev1` release branch ships the same machine with this block deleted for timing margin (decision 38).
*   **Date:** 2026-11-08
*   **Branch:** `rev1`. Rev 1 hardware is frozen; this work changes RTL, firmware and web only.
*   **Predecessor:** none. The analysis that motivated it is §1, inline.
*   **Related:** `Documents/Guides/CPU_FREEZE_HANDOFF.md` (the freeze post-mortem; its known-gaps list overlaps this design), the FPGA optimization audit of 2026-11-08 (timing/resource constraints quoted in §6).

### Terms

| Term | Meaning |
| --- | --- |
| **Copper** | The ESP32-S3 and its firmware (`Code/Firmware`). |
| **Silicon** | The FPGA (GW2A-LV18 on the Tang SOM) and its image `q2e`. |
| **The debugger** | The Ctrl+B console debugger: `dbg_key` in `Code/Firmware/src/fpga_serial.c`, the wire strings in `Code/Web/src/protocol.js`, the UI in `Code/Web/src/components/DebuggerPane.tsx`. |
| **RDY halt** | Driving the W65C02S `RDY` pin low. The CPU stops in read cycles; write cycles complete. See the W65C02S datasheet (`Documents/Datasheets/w65c02s.pdf`). |
| **SYNC** | The W65C02S opcode-fetch indicator: high during the first cycle of every instruction. An FPGA input today (`q2e.v:23`). |
| **Bus master** | The FPGA taking the CPU's pins: `BE` low floats the 65C02, the FPGA drives A/D/RW and holds PHI2 low. Proven by the Z80 SoftCard (`q2e.v:375-380`, `a2_bus.v` header 37-42). |
| **Trampoline** | The short 6502 routine the NMI vector points at during a debug session (§4.2). |

--------------------------------------------------------------------------------

## 1. Problem

### 1.1 What the debugger was

The upstream `apple2e_TP20K` design ran a **synthesized** 65C02, and its debugger (`serial_debugger.v`, referenced as the wire peer at `protocol.js:8` and `protocol.js:124` — the file does not exist in this repo) read the soft core's registers directly. Halt, step and a register dump were trivial: the CPU was logic on the same die.

This repo drives a **physical W65C02S**. The debugger was demoted to a firmware stub in `fpga_serial.c:340-492` whose own header comment says "there are no registers" and "RAM is read through the VRAM capture" (`fpga_serial.c:340-342`).

### 1.2 What is broken today

| Feature | State | Evidence |
| --- | --- | --- |
| `r` Regs, `s` Step | Dead stubs; both reply "Not available" | `fpga_serial.c:461-463`; `protocol.js:143-146` encodes the stub text, and the help line still advertises `r=Regs(n/a)` |
| Registers UI | Still rendered, always empty | `DebuggerPane.tsx:64-101` builds the full PC/A/X/Y/SP/op/flags table; `protocol.js:176-186` still exports `CMD.regs`/`CMD.step` |
| `m` Mem dump | Works **only** for the two display windows | `fpga_serial.c:913-918`: zero page, stack, `$0C00-$1FFF`, `$6000-$BFFF` and the language card live in SRAM U11 and "read 00"; the `$FA60` preset reads ROM, which the capture path cannot see at all (`protocol.js:190-197` offers it) |
| `t` Stat | `CPU=RUNNING` reports RESB level, not CPU activity | `CPU_FREEZE_HANDOFF.md:21` — this actively misled the freeze diagnosis; listed as a standing gap at `CPU_FREEZE_HANDOFF.md:103` |
| Breakpoints, watchpoints, memory write, trace | Do not exist | No mechanism on any side |

Net: the debugger can show the text screen and a status line. That is all.

### 1.3 The premise of this design

The "can't do that with a real chip" comment is **wrong**. The W65C02S exposes exactly the pins a hardware debugger needs, and the FPGA already owns every one of them:

| Pin | Direction today | Current use | Debugger use |
| --- | --- | --- | --- |
| `RDY` | FPGA output, **strapped high** (`q2e.v:384`) | None | Halt/resume/single-step (§4.1) |
| `SYNC` | FPGA input (`q2e.v:23`) | None in `q2e` | Instruction-boundary detection, breakpoints, honest status |
| `BE` | FPGA output (`q2e.v:29`) | Low while the Z80 masters the bus (`q2e.v:380`) | Bus-master DMA peek/poke (§4.3) |
| `PHI2` | FPGA output, tick-precise (`a2_bus.v:22-29`) | Stretched for DDR3, parked for Z80 | Park the CPU during DMA |
| `NMIB` | FPGA output | Held high | Breakpoint delivery (§4.2) |
| `RESB` | FPGA output | Reset, splash RAM fill | Session abort |

And all three takeover precedents already exist in the codebase:

1.  **Injected cycles**: the Z80 SoftCard masters the internal bus and its accesses run through the ordinary decode, soft switches included (`a2_bus.v:37-42`, `q2e.v:249-264`).
2.  **DMA program load + verify**: `cpu_test.v` writes patterns into RAM and reads vectors back on the real bus (`cpu_test.v:11`).
3.  **RAM fill while parked**: `splash_we` writes main RAM while RESB is low (`a2_bus.v:50-52`).

Finally, the system ROM is served from inside the FPGA (`a2_bus.v:511`, `$readmemh("roms/apple2e_rom.hex", rom)`), so **the FPGA answers vector fetches** and can redirect `$FFFA` (NMI) to resident debug code without touching user memory (§4.2).

--------------------------------------------------------------------------------

## 2. Overview

Three tiers, in dependency order:

1.  **Run control** (RTL): RDY/SYNC halt, resume, instruction step, hardware breakpoints and watchpoints, honest CPU status, and a cycle trace ring.
2.  **Visibility** (RTL): bus-master DMA peek/poke of every byte of RAM, and full register readout via an NMI trampoline whose vector the FPGA redirects.
3.  **Surfaces** (firmware + web): the wire protocol, console commands, REST API, and the debugger UI — which already has a register table waiting for data.

Nothing in this design requires the CPU to cooperate, and nothing user-visible changes while the debugger is idle.

--------------------------------------------------------------------------------

## 3. Non-goals

*   No in-FPGA disassembler. The web client owns that (§5.4); the FPGA ships raw bytes.
*   No change to normal-run timing behaviour. While disarmed the debug logic only snoops registered buses; every active feature is behind a `dbg_en` gate (§6).
*   No self-test integration in this design. The self-test's CPU exerciser (`cpu_test.v`) stays as it is; a debug smoke check can join it later.
*   No Rev 2 carry-over promises. §7.4 lists what Rev 2 should re-decide.

--------------------------------------------------------------------------------

## 4. Design

### 4.1 Tier 1: run control (`debug_ctrl.v`, new)

A small FSM on `clk_bus` that owns RDY, listens to the registered bus (`a_q`/`d_q`/`rwb_q`/`sync`), and talks to Copper through the SPI dispatcher.

**Halt.** `DBG_HALT` command, or a breakpoint hit. The FSM waits for the next cycle where `SYNC` is high (an opcode fetch, i.e. a read cycle), then asserts `RDY` low on the PHI2 fall that starts that cycle. The W65C02S halts in that read state; the address bus holds the **PC**. Halt is instruction-atomic by construction. Write cycles are never caught: per the datasheet RDY does not stop writes, so the FSM simply waits for the next fetch — worst case the CPU finishes its current instruction first, which is what we want anyway.

**Resume.** Release `RDY` on a PHI2 fall. One `clk_bus` tick of setup is trivially available because the FSM sees every tick of the cycle (`a2_bus.v:22-29` documents the tick ledger).

**Step.** Release `RDY`, count cycles until the next `SYNC` high, re-assert `RDY`. That executes exactly one instruction. Cycle-granular stepping (release for one cycle regardless of SYNC) comes free and is exposed as a separate command for bus-level debugging.

**Breakpoints.** 4 slots, each `{addr[15:0], rwb, sync_only}`. The compare runs on the `io_last` tick decode — the same registered, stable-by-construction address the cycle decode uses (`a2_bus.v:31-32`) — never on live pins. `sync_only=1` → instruction breakpoint: on match, assert RDY (§4.1 halt) *and* pulse `NMIB` for one cycle if the trampoline is armed (§4.2). `sync_only=0` → data watchpoint: RDY halt only (no NMI — the CPU is mid-instruction and the trace buffer says which cycle matched).

**Trace ring.** Every CPU cycle appends `{a_q[15:0], d_q[7:0], rwb_q, sync_q, held}` — 5 bytes — to a 4096-entry ring in **distributed RAM** (BSRAM is at 35/46 blocks; see §6). Always-on when armed: the last ~4 ms of bus traffic (≈1 cycle/µs at 1.023 MHz) survives any hang, which is exactly what the freeze post-mortem lacked. Drain is word-streamed to Copper over the telemetry capture window (§5.2); a full ring is ≈20 KB ≈ a few seconds of frames — acceptable for post-mortem, and partial drains work.

**Honest status.** `CPU=RUNNING` becomes "SYNC edges seen in the last N frames" — the FSM has this for free. RESB stays reported separately.

### 4.2 Tier 2a: register readout — the NMI trampoline

The problem the synthesized-CPU debugger never had: a real 6502 hides A/X/Y/P/S. It does, however, push `P` and `PC` itself on NMI, and the trampoline pushes the rest. Because the FPGA answers the ROM (`a2_bus.v:511`) and owns the vector fetches, the FPGA can serve a redirected `$FFFA` while a debug session is armed, pointing at a 21-byte trampoline in a debug page the FPGA also serves. User memory is never touched.

```asm
        PHP             ; 08    P pushed first; the flag read may clobber flags
        PHA             ; 48
        PHX             ; 5A    W65C02S: PHX/PHY exist
        PHY             ; 7A
        TSX             ; BA    A = S after five pushes
        TXA             ; 8A
        PHA             ; 48    stack now holds a full state image, see below
spin:   LDA DBG_GO      ; AD lo hi   debug soft switch, bit7 = go
        BPL spin        ; 30 FD
        PLA             ; 68    the S copy
        TAX             ; AA
        TXS             ; 9A    S = image base again (explicit; costs 3 bytes)
        PLY             ; 7A
        PLX             ; FA
        PLA             ; 68
        PLP             ; 28
        RTI             ; 40    pops P, PCL, PCH pushed by the NMI
```

**How the registers come out.** With `S0` = S at NMI entry, after the seventh push `S = S0-7` and the eight bytes at `$0100+(S0-7)` are `{S_copy, P, A, X, Y, P, PCL, PCH}` — the complete machine state. When the FSM sees the trampoline's spin (a `SYNC` fetch of the `LDA DBG_GO` address), it: parks the CPU (bus master, §4.3), tells Copper "halted, state at $0100+S", and Copper DMA-reads 8 bytes. All eight come off the stack page — zero user RAM clobbered, the same trick the //e monitor uses after a BRK.

**DBG_GO is a real decode, not a floating read.** Unclaimed `$C0xx` reads currently float to the HDMI scanner's last byte (a known q2e gap, `CPU_FREEZE_HANDOFF.md:104`). If DBG_GO floated, `BPL spin` would exit on scanner noise. The debug switch is therefore decoded unconditionally in the `d_out` mux ahead of the float path and returns `bit7 = go_flag` from `debug_ctrl`, all other bits 0, whether or not a session is active.

**Resume.** Copper sends `DBG_CONT`. `debug_ctrl` sets `go_flag`, releases the bus master, releases RDY. The trampoline reads `bit7=1`, unwinds, and `RTI`s back into the interrupted code. `debug_ctrl` clears `go_flag` on the next SYNC it sees afterwards (the trampoline's own RTI fetch is fine to catch), re-arms breakpoints, and the machine never knew.

**Session abort.** RESB asserted (Ctrl-Reset, cold reset, `cpu_run` drop — `a2_bus.v:48` notes `cpu_run` also resets soft switches) forces: RDY high, bus master off, trampoline disarmed, **`go_flag` forced set** so a trampoline caught mid-spin unwinds instead of wedging the machine. DBG_GO lives in `debug_ctrl`, deliberately *outside* the soft-switch reset, so the abort ordering is owned by one module.

**NMI ownership.** This design takes NMIB for the debugger. Nothing else in the machine drives it today (it is an FPGA output held high; `cpu_min.v:19` reads it as a board pull-up). If a future card needs NMI, the debug NMI becomes an arbitration point — recorded here so the conflict is found by search, not by scope.

### 4.3 Tier 2b: DMA peek/poke

While parked (RDY halted, then bus master asserted: `BE` low, PHI2 pin low, FPGA drives A/D/RW — the Z80 pattern generalised from `q2e.v:375-380`), injected debug cycles read and write any address through the ordinary decode:

*   **U11 ranges** (zero page, stack, `$0C00-$1FFF`, `$6000-$BFFF`, language card): served by `machine_ram.v` through the injected-cycle path, exactly as Z80 cycles are. Banked language-card reads decode through the live soft switches, so "what the CPU would see" is what the debugger sees — correct by construction.
*   **Aux RAM**: through the DDR3 arbiter as a new, lowest-priority client (`ddr3_port.v:217-260` already orders video > CPU wr > CPU rd > floppy > HD; debug joins last). Aux cycles stretch while parked — nobody is waiting.
*   **Display windows**: block RAM, same path.
*   **ROM reads**: answered from the ROM array — this also fixes the dead `$FA60` preset (§1.2) without any new mechanism.

Peek/poke is **only reachable while parked**. There is no run-state write path: a stray write into a running //e is the one thing this design must never risk.

Ordering rule: breakpoints park **RDY-first, master-second**; resume is **master-off-first, RDY-last**. The FSM owns the sequence; Copper only says halt/continue.

### 4.4 What is deliberately dropped

The old `DBG_*` naming from the synthesized era is not carried. New command names are chosen once, in §5, and `protocol.js`'s ghosts (`serial_debugger.v` references at `:8` and `:124`, the stub strings at `:143-146`) are deleted in the same commit that adds the real ones.

--------------------------------------------------------------------------------

## 5. Wire protocol and surfaces

### 5.1 SPI commands (Copper → Silicon)

New opcodes in the dispatcher (`q2e.v:569-868`), allocated as a contiguous `DBG_*` block — exact byte values assigned at implementation time alongside the existing map, then mirrored into **both** `Code/Firmware/src/q2e_protocol.h` and `Code/RTL/src/q2e_protocol.vh` in the same commit (`Tools/check_ssot.py` gates this).

| Opcode (name) | Payload | Effect |
| --- | --- | --- |
| `DBG_HALT` | — | Halt at next instruction boundary (§4.1) |
| `DBG_CONT` | — | Resume (trampoline-aware, §4.2) |
| `DBG_STEP` | `mode` (instruction / cycle) | One step, halt again |
| `DBG_BP_SET` | `slot, addr:2, rwb, sync_only` | Arm a slot |
| `DBG_BP_CLR` | `slot` | Disarm (0xFF = all) |
| `DBG_PEEK` | `addr:2, bank, len` | Parked DMA read; result streams back (§5.2) |
| `DBG_POKE` | `addr:2, bank, byte…` | Parked DMA write |
| `DBG_TRACE` | `arm` | Arm/disarm the ring |
| `DBG_REGS` | — | Same as `DBG_PEEK $0100+S, 8` after a trampoline halt; convenience only |

`bank` ∈ {main U11, aux, window-main, window-aux} — the decode already distinguishes these; the debugger just names them.

### 5.2 Telemetry (Silicon → Copper)

New telemetry offsets, mirrored per the SSOT rule above, alongside the existing debug offsets (`Q2E_TEL_OFF_*_DBG_*`, `q2e_protocol.vh:49-53`):

| Offset (name) | Content |
| --- | --- |
| `TEL_DBG_STATUS` | `{parked, trampoline_waiting, bp_hit, trace_overflow, rdyn, sync_q, 1'b cpu_active, dbg_en}` |
| `TEL_DBG_PC` | PC at halt (address bus at the caught SYNC) |
| `TEL_DBG_REGS_STREAM` | The 8 stack bytes, then peek results — byte-per-frame stream with its own rolling index, the proven capture-window pattern |
| `TEL_DBG_TRACE_STREAM` | Trace drain: 5 bytes/entry, index + payload |

Byte-per-frame streaming is slow (frames ≈ 5 ms apart) but the volumes here are small — 8 register bytes, a few hundred peeked bytes, ≈20 KB worst-case trace ≈ seconds, post-mortem only. Revisit only if a real use case needs faster.

### 5.3 Firmware and console

*   `dbg_key` gets real implementations: `r` reads the state image, `s` steps, `b` sets/lists/clears breakpoints, `k` peeks, `p` pokes, `T` arms the trace. The "Not available" stub and its `protocol.js` twin die together.
*   Console: `regs`, `bp <addr> [r|w]`, `bp clear`, `step [n]`, `peek <addr> <len> [bank]`, `poke`, `trace [dump]`.
*   REST: `/api/debug/status`, `/api/debug/regs`, `/api/debug/breakpoints`, `/api/debug/mem?addr=&len=&bank=` (read + POST write), `/api/debug/trace`. Same USB `api` framing as every other route — `a2_api.c` gains the routes, nothing else changes.
*   `status` reports CPU activity honestly (§4.1).

### 5.4 Web UI

*   `protocol.js`: delete the synthesized-era ghosts; add the new frame parsers (`$RG`, `$BP`, `$TR`) in the existing `$`-hex style so `picocom` stays readable.
*   `DebuggerPane.tsx`: the register table it already renders (`:64-101`) goes live; breakpoint list; disassembly view — a 6502 disassembler is trivial client-side, fed by `/api/debug/mem`; trace timeline (address/data/RW lanes).
*   `stream.js`: parse the new frames; the existing screen-dump path is untouched.

--------------------------------------------------------------------------------

## 6. Timing and resource discipline

The 2026-11-08 optimization audit measured `clk_bus` at 115.283 MHz against a 114.546 MHz constraint — **0.64% margin** — with BSRAM at 35/46 blocks and LW routing at 8/8. This design is written to not spend that budget:

1.  **No live-bus combinational logic.** Breakpoint compares consume the registered `io_last`-tick address (`a2_bus.v:31-32`); trace taps consume registered `a_q`/`d_q`. Nothing new taps a pin or a live path.
2.  **RDY/BE drive registers** sit at the end of short FSM paths — two levels, comparable to the existing PHI2/RESB output logic, not to the 8.6 ns decode families the audit flagged.
3.  **Trace ring in distributed RAM** (4096×40 ≈ 160 Kb spread as RAM16), not BSRAM: 11 BSRAM blocks remain and the DDR3 IP FIFOs plus display windows own them.
4.  **`dbg_en` gates everything active.** Disarmed, the only cost is the compare muxes and the ring write enable — a handful of LUTs, no path changes. The build gate for this work is: timing passes with the debug block in, and the audit's §1 margin number is quoted in the commit message before/after.
5.  **No new false paths.** The audit warned that `q2e.sdc`'s false-path families mean reported Fmax covers only the timed subset; adding debug paths to a waived family would be invisible. Any waiver the debug logic seems to need is a design bug to fix, not a constraint to add.

--------------------------------------------------------------------------------

## 7. Verification, phasing, risks

### 7.1 Simulation

New `sim/tb_debug.v`, in the style of the existing benches: a soft 65C02 stand-in drives the bus (as `tb_boot` does), and the bench proves, in order:

1.  Idle pass-through: with no session, bus behaviour and `d_out` are bit-identical to today's model.
2.  Halt/step: RDY asserts on SYNC boundaries; exactly one instruction per step; PC readback correct.
3.  Breakpoint: match on `io_last` tick; NMI pulse; trampoline fetches (served from the debug page); stack image content; park ordering.
4.  DMA peek/poke: U11, aux (via a DDR3 stand-in), display window, ROM read — each decoded through a distinct soft-switch configuration.
5.  Resume: go_flag set, trampoline unwinds, RTI lands on the interrupted instruction, machine state identical to a no-debug run.
6.  Abort: RESB mid-spin unwinds cleanly (§4.2 session abort).

Honest limits: the soft CPU models RDY/SYNC/BE the way the datasheet describes, but it is not silicon. Bench bring-up on the real W65C02S is a separate gate (§7.2).

### 7.2 Bench bring-up

1.  `tb_debug` green, then `build.ps1 -Top q2e` passes the timing gate; margin delta recorded.
2.  SRAM-load the new `q2e.fs` (volatile, JP1 1-2), confirm a normal boot is unaffected: `board_smoke.py` with `--expect-screen` and drives, per the standing rule that every flash is followed by a smoke test.
3.  Flash for the real tests (SRAM loads die at power-off; boot-behaviour claims need `--flash`).
4.  Debug bring-up ladder, cheapest first: `status` honesty → `step` on a DOS 3.3 boot → `bp` on the BASIC prompt → `regs` → `peek/poke` a text-page byte and see it on screen → trace a cold boot and diff against expectations.
5.  Only then: the CPU-freeze use case that motivated honesty here — a deliberate RESB hang drill, checking the trace ring answers "what was the CPU doing".

### 7.3 Commits

1.  **RTL core**: `debug_ctrl.v`, `a2_bus.v` hooks, `q2e.v` wiring, `DBG_*`/`TEL_DBG_*` in both protocol headers (one commit, SSOT-gated), `tb_debug` green, timing gate green.
2.  **Firmware**: console + debugger keys + REST routes; the stubs die here.
3.  **Web**: `protocol.js`/`stream.js`/`DebuggerPane.tsx`, disassembler, trace timeline.
4.  **Bench**: bring-up ladder above; README/self-test notes updated with what the debugger can and cannot see.

### 7.4 Risks and open questions

| # | Risk | Handling |
| --- | --- | --- |
| 1 | RDY timing semantics on real silicon (setup vs PHI2 phase; halt during stretched DDR3 cycles) | The FSM drives RDY on PHI2 falls with a full tick of setup; bench step 4.2 is the gate. If the W65C02S proves picky, the fallback is park-and-single-cycle (master mode per cycle) — slower, same visibility |
| 2 | Breakpoint match during a stretched (DDR3-held) cycle | `io_last` is stretched with the cycle, so the compare waits naturally; verify in sim with a stretched-cycle model |
| 3 | Trampoline `DBG_GO` decode colliding with a card that later claims that `$C0xx` address | Decode takes priority only while `dbg_en`; recorded in §4.2. Slot-card `$Cnxx` space is untouched — the debug switch lives in `$C0xx` I/O space |
| 4 | Rev 2 changes the CPU interface (board-to-board connector, PRD) | §1.3's pin inventory is the Rev 2 checklist: RDY/SYNC/BE/NMIB must remain FPGA-owned for this design to carry over. Do not treat this doc as Rev 2-approved |
| 5 | Trace ring depth (4096 cycles ≈ 4 ms) may be shallow for slow software faults | Depth is one constant; drain protocol is depth-agnostic. Measure before growing — distributed RAM is not free either |
| 6 | Two debuggers drift apart (console `mem` vs web `mem` vs API) | One implementation each on the firmware side, shared by all three surfaces (`a2_api.c` routes call the same peek/poke core the console does) — the same consolidation rule that killed the duplicated drive ladder in `fpga_serial.c` |

--------------------------------------------------------------------------------

## 8. Implementation notes (commit 1)

Written after the RTL core landed and passed its bench (`sim/tb_debug.v`, all six cases) and the timing gate. These are the places where the implementation differs from the design above, with reasons.

| # | Change | Why |
|---|---|---|
| 1 | **Trace ring built in BSRAM**, not the distributed RAM of 6.3: 4096 entries x 28 b `{catch, held, sync, rwb, d, a}` in 7 of the 11 free blocks (42/46 after). Distributed RAM at this depth is ~6900 RAM16 -- a third of the device -- and could not fit. Capture runs at `io_last`+1 on registered taps, keeps counting through RDY stalls (the freeze post-mortem) and stops only while the bus master owns the machine. The drain streams 6 entries x 5 bytes per SPI frame through the debug window (`Q2E_TEL_DBG_TRACE_*` layout, 683 frames for a full ring); the window's `trace_tel` flag switches it from the status/regs/peek layout. `sim/tb_debug.v` case 7 arms, wraps the ring, halts and checks every drained entry against the bench's tap mirror. | Design 6.3's medium was wrong for this device; BSRAM is the deliberate deviation and the CATCH mark replaces the "trace hit" status bit. |
| 2 | **The spin is a self-JMP whose target operand the FPGA swaps**, not `LDA $C040 / BPL spin`. While halted the JMP targets itself; `DBG_CONT` makes the same JMP target the unwind. | Removes every flag dependency: the design's branch form needs the loaded byte's flags to commit before the branch decides, which is a real ordering hazard in the simulated 65C02 and an unnecessary one on silicon. `go_flag` now only selects the target bytes and is cleared at the next breakpoint. |
| 3 | **Trampoline opcodes corrected.** PHX = `$DA`, PHY = `$5A` (the design listing had the NMOS pair `$5A`/`$7A`, which are PHY/PLY on the 65C02). | The design's listing was wrong; with it the trampoline pushed 7 times and pulled once. |
| 4 | **Trampoline page is `$FFC0-$FFD1`** (18 bytes: 7 prologue, 3-byte spin JMP, 8-byte unwind), `$FFFA/$FFFB` redirected. `$C040` still reads `{go, 0}` as a status/kill switch but the trampoline no longer reads it. | Smaller page, same mechanics. |
| 5 | **The register image base is `img_oldest - 7`** where `img_oldest` is the first page-1 push after the NMI (one 8-bit register), not a shifted 8-deep history. | An 8-deep 64-bit history was 64 flops for one address; the first push is the only one the base needs. Silicon still pushes exactly 8, so the image layout is the design's. |
| 6 | **The peek result is a 16x8 distributed RAM** read one byte per telemetry slot, not a 128-bit flat register. | The flat form added 128 flops to a design already at 0.64% margin -- part of why the first timing runs failed (see 8 below). |
| 7 | **Debug overrides ride the pin mux, not `d_out`.** The `$C040` decode, trampoline bytes and DMA-write data are muxed at `q2e`'s `d` pin driver; `a2_bus`'s `d_out` chain is back to its pre-debug shape, and the DMA read captures the pin bus (`d_in`). | The added branches deepened the priority chain from ~18 to 26 levels (88 MHz). The overrides only ever need to reach the CPU's pins (the Z-80 is idle in a session). `q2e` also drives the pins from a registered copy of `d_out` so its placement is not pulled to the die edge by the pad loads. |
| 8 | **`place_option` changed to 3** (the note in `build_q2e.tcl` records the new result: 3 passes at 115.121 MHz, 4 reached 104.2). | The tool's placer is the binding constraint at this margin. Re-sweep when the RTL grows. |
| 9 | **Splash-fill address decode registered** (`a2_bus.v`). | Not debugger logic, but it was the top `clk_bus` path after (7): the splash address arrives in an earlier SPI frame than its data byte, so its compacted index and window check register once. |
| 10 | **Step skips the released fetch.** The first `cmp_stb` after RDY release is the fetch RDY extended, not the next cycle. | Without the skip, a single step re-caught its own fetch and never advanced. |

### Timing and resources (2026-11-08 build, `place_option 3`)

| | Baseline (audit) | Debugger core | + trace ring and quick wins |
|---|---|---|---|
| `clk_bus` Fmax | 115.283 MHz (0.64%) | 115.121 MHz (0.50%) | **119.057 MHz (3.94%)** |
| Logic | 11,354 (55%) | 11,957 (58%) | 12,068 (59%) |
| Registers | 6,062 (38%) | 6,491 (41%) | 6,534 (41%) |
| BSRAM | 35/46 | 35/46 | 42/46 (ring) |

The audit's quick wins (AY registered hit flags, `dsk_rb_word` register, `disk2_store` `bi`/`wr_now` pipeline) were landed together with the ring and bought ~3.4 points of `clk_bus` margin -- more than the debugger cost. The ring's seven BSRAM blocks are the only pressed resource (4 left).

The debugger costs ~0.14 points of `clk_bus` margin and ~600 logic, ~430 registers. The audit's quick wins (AY hit flags, `dsk_rb_word`, `disk2_store` pipeline) are the standing headroom for commits 2-4 and the trace ring.

### SPI protocol as landed

Commands `$50-$58` (`Q2E_CMD_DBG_*`), payloads as in 5.1; `DBG_POKE` takes bytes 5-12 after its four header bytes. `DBG_TRACE`'s payload byte is a mode: bit 0 arms/restarts the ring (fresh pointers), bit 1 starts a drain, `$04` stops a drain, `$00` disarms. Every `DBG_*` command carries at least one payload byte -- the dispatcher strokes the FSM when the command's last payload byte lands. While a drain streams, the debug window carries the `Q2E_TEL_DBG_TRACE_*` layout instead of the status/regs/peek bytes. The dispatcher branch sits **last** in the command chain so no pre-existing branch (keys, disks, HD chunks) gained logic depth. The debug telemetry window occupies indices 0-29 of the existing capture window when `CAP_DBG_FLAGS[3]` (`Q2E_TEL_CAPF_DBG_SEL`) is set; a capture or DDR readback re-points the window, and any `DBG_*` command points it back.

