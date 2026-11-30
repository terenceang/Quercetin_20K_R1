# 9. Gateware: Z-80 SoftCard

> Part of the Q2e PRD, see [index](00-index.md).

> **Status: implemented in Rev 1 gateware (Milestone 6)** — Apple II (not ///)
> SoftCard, slot 5, booting a CP/M 2.2 disk from slot 6. See
> `Documents/PRD/16-roadmap-risks.md` for the roadmap row and `Code/RTL/src/z80_softcard.v`
> for the RTL.
>
> **This chapter was corrected during implementation.** 9.3, 9.4, 9.5 and 9.6 as
> first written did not match the hardware the card has to imitate: the handshake
> is not `$C0D0`/`$C0D1` and involves no Z80 I/O instructions, the address map is
> not four anonymous 4/12 KB windows, and the card masters nothing (the Z80's
> cycles are injected into the internal bus instead).
> The text below is the corrected specification; PRD 17 decision 31 records what
> changed and why.


## 9.1 Architectural Background & Principles
In 1980, Microsoft released the Z-80 SoftCard (BYTE credits the hardware to Don Burtis of Burtronix and the software to Neil Konzen), which quickly became Microsoft's most successful early hardware product. It enabled the Apple II to run the CP/M operating system and unlocked the massive library of CP/M business software (WordStar, dBase II, SuperCalc, Turbo Pascal, Microsoft BASIC-80).

Rather than implementing an isolated coprocessor with expensive dual-port RAM or asynchronous mailbox FIFOs (as done on the rarer PCPI Appli-Card), the Microsoft SoftCard pioneered an elegant **direct bus-sharing architecture**:
1. The Z80 processor directly masters the Apple II 6502 address and data buses.
2. The 6502 is halted and its bus pins placed into high-impedance.
3. An address scrambler remaps the Z80's memory map to match CP/M's expectation of RAM at `$0000` (the Transient Program Area, TPA), swapping it with the 6502's Zero Page and Stack.
4. The Z80 directly accesses Apple II peripheral hardware ($C000–$CFFF), including the Slot 6 Disk II controller, keyboard, and video memory.

The Q2e implements this architecture in FPGA gateware. **The adopted disk is Microsoft CP/M 2.23 60K, with 2.20B 56K as the regression disk** (decision 32); both boot on the board. CP/M 3.1 does not run from slot 5: it stops with `NO Z80 FOUND` on the board, and its README requires slot 4. 2.25, 2.26 and 2.26B are for the aux-slot Premium card and 2.28B for the SoftCard II, so none of them is expected to run on this card.

---

## 9.2 Subsystem Block Diagram

```
                                  +-------------------------------------------------------+
                                  |                         Q2e Board                     |
                                  |                                                       |
 [ Physical W65C02S Microprocessor ] <--- BE (PLCC 40) ------------------+                   |
 (Physical pins tri-stated during CP/M; driven by FPGA SO-DIMM 44 & 42)    |
                                                                       |                  |
 [ Gowin GW2A-LV18 FPGA Logic ]                                        |                  |
 +-------------------------------------------------------------------+ |                  |
 |                                                                   | |                  |
 |  [ Master Clock ] ---> [ Prescaler / Clock Mux ]                  | |                  |
 |   (14.31818 MHz)       - Authentic: 2.045 MHz (/7)                | |                  |
 |                        - Fast:      3.580 MHz (/4)                | |                  |
 |                        - Turbo:     7.160 MHz (/2)                | |                  |
 |                                     |                             | |                  |
 |                                     v                             | |                  |
 |  [ Open-Source T80s Z-80 CPU Core ]                               | |                  |
 |  (Registers, ALU, Microcode FSM)                                  | |                  |
 |             |                                                     | |                  |
 |    Z80 Bus  v                                                     | |                  |
 |  +--------------------------------------------------------------+ | |                  |
 |  | Dynamic SoftCard Address Scrambler & Banking Matrix          | | |                  |
 |  | - Z80 $0000-$AFFF (44 KB) -> Apple II $1000-$BFFF  (+$1000)  | | |                  |
 |  | - Z80 $B000-$DFFF (12 KB) -> Apple II $D000-$FFFF  (+$2000)  | | |                  |
 |  | - Z80 $E000-$EFFF ( 4 KB) -> Apple II $C000-$CFFF  (-$2000)  | | |                  |
 |  | - Z80 $F000-$FFFF ( 4 KB) -> Apple II $0000-$0FFF  (-$F000)  | | |                  |
 |  +--------------------------------------------------------------+ | |                  |
 |             |                                                     | |                  |
 |             v                                                     v |                  |
 |  [ Slot 5 CPU switch: a 6502 store to $C500 starts the Z80,         |                  |
 |    a Z80 access that translates to $C500 stops it ] ----------------+                  |
 |                                     |                                                  |
 +-------------------------------------+--------------------------------------------------+
                                       |
                                       v Internal System Bus
        +------------------------------+------------------------------+
        |                              |                              |
        v                              v                              v
[ 48 KB Main RAM in FPGA BRAM ]  [ Apple //e I/O Logic ]     [ Slot 6 Disk II Engine ]
(TPA/Stack; aux + LC in DDR3)    ($C000 Keyboard, Video, etc.) (Direct GCR Sector Read/Write)
```

---

## 9.3 Bus Handshake & Hardware Arbitration

The SoftCard has **no control port**. Both directions of the switch are defined
by one address, the card's base address `$C500`:

1. **6502 → Z80: a 6502 *store* to exactly `$C500`.**
   - The stored value is ignored; it is the *write* that counts (a read does
     nothing, which is what lets the CP/M boot loader's `LDA` probes
     come back harmlessly).
   - The first such store after reset is the **cold start**: the Z80's `PC` and
     `SP` are loaded with `$0000`, so it begins at Z80 `$0000` = Apple `$1000`,
     where the loader has just put the CP/M image.
   - Later stores **resume** the Z80 exactly where it stopped, registers and all.
   - The 6502 resumes at the *next* instruction (`STA $C500` is three bytes, so
     `pc + 3`) and never sees the store land in memory.
   - **Recorded deviation.** The exact byte is this gateware's decode, not a
     measured property of the card. Every open-source emulator read switches on a
     store anywhere in the page, and the manual as paraphrased points the same way.
     The CP/M loaders store only at `$Cn00`, so no known disk sees the difference.
     The earlier reason given, that the //e's slot scan writes into `$C5xx`, has no
     source and the ROM has not been traced. The real card needs measuring.
2. **Z80 → 6502: any Z80 memory access whose *translated* Apple address is
   `$C500`.**
   - Read or write, it does not matter: *any* access there ends the Z80's turn.
   - That access is **consumed** — it never becomes an Apple cycle, so no slot-5
     side effect occurs and nothing is written to memory. This is exactly how
     the CP/M BIOS's "give the bus back" instruction works (`LD ($E500),A`,
     where `$E500` translates to `$C500`).
3. **No Z80 I/O instructions are involved.** The switch above is decoded in
   *memory* space, so a card-side port is never needed and CP/M 2.2 never uses
   one for it.
4. **The 65C02 is parked, not tri-stated by a handshake.** While the Z80 owns the
   bus the FPGA holds `PHI2` low, so a fully static W65C02S simply stops: its
   internal state is held with no clock and it drives nothing new. `BE` is
   held low on the same cycles (`src/q2e.v`), and the FPGA is the only driver left
   on `D`. **`RDY` must stay high.** Low at the `PHI2` fall that ends the store, it
   stalls that cycle, so on resume the 6502 repeats the store to `$C500` and restarts
   the Z80, forever (seen on the board, 2026-11-05).
   - Because the FPGA holds `PHI2` low *before* it drives anything and releases it
     only after the Z80 has stopped, there is no driver-contention window and no
     dead-band timer is needed. The two CPUs never overlap by construction: one
     of them is unclocked at any instant.
5. **Z80 cycles are real Apple cycles.** The Z80 is not a coprocessor with its own
   memory: every Z80 memory access is translated (9.4) and injected into
   `src/a2_bus.v`'s cycle machinery as if the 6502 had made it, so soft switches,
   slot ROMs, the Disk II card, the DDR3 wait-states and the video shadow all
   behave identically for both CPUs. Two consequences shape the design:
   - The Z80's `/WAIT` is derived from the Apple cycle, so the Z80 steps at
     2.045 MHz against 1.023 MHz bus cycles (two T-states a cycle, stretched when
     a cycle needs more).
   - Injected cycles always use the **1.023 MHz cycle shape**, whatever the
     machine-speed setting is. This is the safe choice, not a proven need. The 2.20B
     BIOS calls 6502 code for its disk work (`LD HL,$0E03; CALL $DB3B`), and the low
     memory block holds the data-latch reads, so nibble I/O is probably not timed by
     the Z80. Whether head stepping is, and whether 2.23 follows the same path, is
     unverified (decision 32).
6. **No SRAM bus-mastering for the Z80.** The Z80 never drives a board-level
   memory bus: its accesses are injected into `a2_bus`, which serves them from
   whatever RAM answers. `U11` has been fitted since 2026-11-07 and holds the
   language card and the CPU-only main ranges (PRD 17 decision 35), but the Z80
   still does not master it: `BE` is only held low, and the SRAM-side
   requirements of 2.2.1.4 item 6 do not apply.

---

## 9.4 Address Translation Scheme (Authentic Memory Scrambling)

CP/M was originally written for the Intel 8080 and requires the operating system
page zero and Transient Program Area (TPA) to sit at the bottom of memory
(`$0000`). On the Apple II, however, `$0000`–`$01FF` is the 6502's zero page and
stack, `$0400`–`$07FF` is the text screen, and `$C000`–`$FFFF` is no RAM at all
in the machine's address space (I/O, slot ROMs, and the language card).

The card resolves this by translating the Z80's address with four windows. The
translation is pure combinational addition: **which** Apple address the Z80 sees
depends only on which quarter of the Z80's space it asks for.

| Z80 Logical Address | Apple II Physical Address | Offset | Size | Function in CP/M System |
| :--- | :--- | :---: | :---: | :--- |
| **`$0000` – `$AFFF`** | **`$1000` – `$BFFF`** | `+$1000` | 44 KB | **TPA.** Application code and data (WordStar, Turbo Pascal), and the Z80's own zero page and stack at Z80 `$0000`–`$01FF` = Apple `$1000`–`$11FF`. |
| **`$B000` – `$DFFF`** | **`$D000` – `$FFFF`** | `+$2000` | 12 KB | **CP/M BDOS and, on 2.20B 56K, the BIOS.** Apple `$D000`–`$DFFF` is language-card RAM (bank-switched, so it must be enabled when the Z80 touches it); `$E000`–`$FFFF` is the //e system ROM, which CP/M calls into for console I/O and which holds the reset vectors. |
| **`$E000` – `$EFFF`** | **`$C000` – `$CFFF`** | `−$2000` | 4 KB | **Hardware I/O and slot ROMs.** The keyboard at `$C000`, the video soft switches, and slot 6's Disk II registers. Contains `$C500`, the CPU switch (9.3). |
| **`$F000` – `$FFFF`** | **`$0000` – `$0FFF`** | `−$F000` | 4 KB | **6502 low memory.** Zero page, the 6502 stack, text page 1 (`$0400`) and page 2 (`$0800`) — which is why CP/M's output appears on the normal Apple screen. CP/M 2.23 60K puts its BIOS here, at Z80 `$FA00` = Apple `$0A00`, in text page 2. |

Two properties are worth stating because they are easy to get wrong:

- The window edges are **not** at `$B000`/`$C000` as the pre-implementation
  sketch had them. `$B000`–`$DFFF` maps to the top 12 KB (language card + ROM)
  and `$E000`–`$EFFF` maps to I/O. A card that puts I/O at Z80 `$C000`–`$CFFF`
  and the ROM at `$D000`–`$FFFF` will not boot CP/M: its BIOS calls land in
  language-card RAM.
- `$C500` is reachable from the Z80 **only** through the I/O window, as `$E500`,
  and reaching it ends the Z80's turn (9.3). Nothing
  else in the translation is special-cased.

---

## 9.5 Clocking and Turbo Modes

The authentic Microsoft SoftCard was clocked at **2.045 MHz**, derived from the
Apple II 14.31818 MHz master clock divided by 7. On Q2e the Z80's clock is
`clk_bus / 56` (114.545 MHz / 56), which is the same 2.045 MHz against a
1.023 MHz bus cycle.

**Rev 1 implements the authentic rate only.** `src/z80_softcard.v` takes a
`speed` input and `src/q2e.v` ties it to `2'd0`, as nothing selects it. Whether
CP/M's Disk II I/O depends on Z80 timing is unverified (9.3 item 5).

The intended turbo modes remain:
1. **Authentic (2.045 MHz):** 100% authentic vintage timing; cycle-accurate for time-sensitive CP/M serial protocols and games.
2. **Fast (3.580 MHz, $14.31818\text{ MHz} / 4$):** 75% speedup.
3. **Turbo (7.160 MHz, $14.31818\text{ MHz} / 2$):** Instantaneous compilation in Turbo Pascal, instantaneous text reformatting in WordStar, and blazing database searches in dBase II.

---

## 9.6 Gateware Footprint & Build Strategy

- **Core Selection:** **TV80** — Guy Hutchison's Verilog port of Daniel Wallner's
  T80 (MIT), vendored in `src/t80/` with its licence and a list of the three local
  edits (`cen` as a port, the wrapper's output registers `cen`-gated, and the
  register file forced to flip-flops). Nothing in the core's instruction
  behaviour is modified.
- **Resource Utilization**, measured on the full `q2e` build of 2026-11-07 (`GW2A-18`, `tools/build.ps1`): logic 11354/20736 (55 %), CLS 7801/10368 (76 %), registers 6062/16173 (38 %), **BSRAM 8**. The card adds no block RAM of its own — the register file is deliberately built from flip-flops (see below) — and the 8 blocks are the two display windows, since the rest of main RAM moved to the fitted `U11` (PRD 17 decision 35). The Z80's cycles are served from that same SRAM through `a2_bus`, so their timing is an ordinary RAM cycle.
- **Timing.** This is the part that surprised the implementation, and it is worth
  recording because it constrains any future Z80 here:
  - TV80's datapath is a 1970s design: measured in this device its worst internal
    path is **~16 ns** (instruction register → the register file's `DI`), which at
    114.5 MHz is nowhere close. Running the core behind a clock enable does *not*
    help on its own: synthesis and static timing see one clock.
  - Both are fixed in `src/q2e.sdc`, not in the RTL: every register of the core
    (and of the `tv80s` wrapper) only updates inside a `cen`/`ClkEn` guard, so
    each internal path gets a **56-clock multicycle**. The one register whose
    fanout must cross into `a2_bus` — `master_q`, the "Z80 owns the bus" level —
    is a `false_path`, because it only changes at a handoff and the bus is idle
    for at least a full Z80 cycle afterwards.
  - Two RTL details are needed for that to hold: Gowin inferred the register file
    as `RAM16SDP4` copies (three per half, one per asynchronous read port), and a
    RAM write cannot inherit a clock enable — hence the `syn_ramstyle =
    "registers"` attribute; and `tv80s`'s own `mreq_n`/`rd_n`/`wr_n`/`di_reg`
    were clocked every cycle, so they are now `cen`-gated too.
  - Result: `clk_bus` closes at **115.283 MHz** against the 114.546 MHz
    constraint on the 2026-11-07 build (114.893 MHz before the SRAM move) — a
    margin of 0.6 %, still thin, so a change that adds levels to the `clk_bus`
    decode has to check the report rather than assume it closed.
- **One bitstream.** The SoftCard is part of the single Rev 1 image.
