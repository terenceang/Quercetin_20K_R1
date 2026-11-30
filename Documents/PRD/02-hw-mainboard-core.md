# 2. Mainboard: CPU, SRAM, Power, Clocks

> Part of the Q2e PRD, see [index](00-index.md).


## 2.1 Hardware Goals & Design Philosophy

The Project Quercetin //e 20K (Q2e) hardware design is governed by four uncompromising engineering principles:
1. **Pure 5.0 V Native Mainboard Architecture:**
   - The main board runs entirely and natively from standard 5.0 V USB-C (5.0 V @ up to 3.0 A) negotiated passively via dual $5.1\text{ k}\Omega$ pull-downs on CC1 and CC2.
   - High-voltage switching buck converters, charge pump inverters, and USB-PD negotiation silicon are strictly excluded from the mainboard. This guarantees ultra-low EMI, zero thermal dissipation, and 100% immunity against high-voltage overvoltage destruction of sensitive FPGA and CPU silicon.
2. **Real Physical Silicon Microprocessor:**
   - Rather than relying solely on a synthesized soft-core CPU, the system integrates a real physical **Western Design Center W65C02S** running at 3.3V LVCMOS.
   - Preserves 100% authentic analog bus behavior, exact undocumented NMOS/CMOS instruction timings, and cycle-accurate hardware interrupts.
3. **Isolated Modular High-Voltage Add-On Ecosystem ("Wings"):**
   - All vintage electromechanical peripheral interfaces—specifically vintage 5.25" floppy drives needing +12V motor power and −12V pre-amp bias, and 50-pin Apple II expansion slots requiring ±12V and ±5V rails—are strictly segregated onto modular expansion daughtercards.
   - Add-on wings host their own dedicated 12V DC barrel jacks (`J_DC12`), reverse-polarity P-FET clamps, and isolated inverting charge pumps, completely insulating the digital mainboard from motor kickback and flyback noise.
4. **Commercial-Grade 4-Layer Low-Cost Manufacturing:**
   - The mainboard is optimized for standard, low-cost 4-layer FR4 fabrication ($150.0 \times 120.0\text{ mm}$ with 3.0 mm corner radiuses, with the `J_EXP_BUS` socket overhanging the right edge, 1.6 mm thickness, JLC7628 stack-up) with a continuous ground plane, impedance-controlled TMDS pairs, and JLCPCB SMT assembly of the top side, with the bottom-side parts hand-soldered (0402 passives on the top except the 10 µF caps at 0603, 0805 on the hand-soldered bottom; BOM and LCSC codes in `BOM.md` §1a).

---

## 2.2 Mainboard (Mainboard) Architecture

### 2.2.1 Physical W65C02S Microprocessor Subsystem & Bus Timing

The Q2e uses an external physical Western Design Center (WDC) **W65C02S** 8-bit microprocessor rather than a soft core in FPGA logic. This preserves authentic cycle-accurate CMOS 65C02 silicon behavior, analog bus timing idiosyncrasies, and full compatibility with legitimate Apple II software and copy-protection routines. Note that software relying on undocumented/illegal NMOS 6502 opcodes (e.g. `ALR`, `ANC`, `ARR`, `AXS`, `LAX`, `SAX`, `DCP`, `ISC`, `RLA`, `RRA`, `SLO`, `SRE`) will not run, as the W65C02S decodes these as NOPs or distinct 65C02 instructions.

```
                              +---------------------------------------+
                              | Gowin GW2A-LV18 FPGA (Banks 0-3, 7)   |
                              +---------------------------------------+
                                  |            ^            |     ^
               PHI2 Clock (Pin 28)|            |            |     | Address Bus
               22 Ω Series Res.   |            |            |     | A0..A15
                                  v            |            |     | (Snoop / DMA)
                           +-------------+     |            |     |
                           |   W65C02S   |     |            |     |
                           |  PLCC-44 /  |     |            |     |
                           |   DIP-40    |     |            |     |
                           +-------------+     |            |     |
                             |         ^       |            |     |
              Data D0..D7    |         |       |            |     |
              (Bidirectional)|         |       |            |     |
                             v         |       |            |     |
                  +-----------------------+    |            |     |
                  | IS61WV1288EEBLL-10TLI |    |            |     |
                  | 128KB High-Speed SRAM |<---+            |     |
                  | (10 ns, 3.3V LVCMOS)  | A16 Bank Select |     |
                  +-----------------------+ (Main/Aux RAM)  |     |
                                                            v     |
                  +-----------------------------------------------+--+
                  | Dual Hardware Reset Clamp:                       |
                  | 1. FPGA Pin 34 (RESB) via 1k, 10k pull-down      |
                  | 2. (rev2) MAX803 supervisor clamp, not in rev1   |
                  +--------------------------------------------------+
```

---

#### 2.2.1.1 Microprocessor Architecture & Package Footprints

1. **Component Selection & Packaging Roadmap:**
   * **Revision 1 (Prototype / Bring-up):** **WDC W65C02S6TPLG-14** (44-pin PLCC package) installed in a surface-mount socket (**PLCC-44-SMT**). This provides maximum field serviceability, rapid chip replacement if damaged during bench testing, and allows users to self-populate their own CPU to reduce turnkey PCBA costs.
   * **Production Run (Volume Assembly):** **WDC W65C02S6TQG-14** (44-pin QFP package, soldered directly to PCB). Eliminates socket BOM cost, reduces vertical Z-height profile, eliminates socket contact oxidation over time, and optimizes automated pick-and-place manufacturing.
   * **Same signals, different pin numbers:** the PLCC-44 and QFP-44 packages carry the same signals but are numbered differently (check the WDC datasheet). Moving from the prototype PLCC socket to production QFP changes the schematic symbol's pin numbers and the footprint only; the signal-to-FPGA mapping and gateware constraints stay the same. The table below uses PLCC numbering.
   * **Operating Voltage:** Entire CPU bus operates natively at **3.3 V LVCMOS** ($\pm 10\%$, $3.0\text{ V}$ to $3.6\text{ V}$, matching WDC's 8 MHz specification range).
   * > [!WARNING]
     > **CMOS Only — Strict Voltage Prohibition:** Only static CMOS microprocessors (WDC W65C02S) rated for 3.3 V operation can be installed. Vintage NMOS 6502 parts (Synertek SY6502, Rockwell R6502, MOS 6502 from 1977–1983) require a 5.0 V supply, have high input capacitance, and will fail to operate at 3.3 V or cause illegal voltage levels.

2. **Complete Pin Mapping Table (PLCC-44 vs DIP-40 to FPGA & SRAM):**

| Signal Name | Dir | PLCC-44 Pin | DIP-40 Pin | Gowin Pin | Gowin Ball | Bank | Connects To / Function | Termination / Notes |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: | :--- | :--- |
| `VSS` | Pwr | 1, 23, 24 | 21 | — | — | — | Ground (0 V) | Tied to solid digital ground plane |
| `VPB` | Out | 2 | 1 | — | — | — | Vector Pull (indicates vector fetch $FFFA–$FFFF) | Unconnected |
| `RDY` | In/Out| 3 | 2 | 42 | `N14` | 1 | Ready / Wait-state (FPGA stalls CPU for DMA/halt) | Open-drain from the FPGA, wired-OR with Wing cards; $4.7\text{ k}\Omega$ pull-up to 3.3V |
| `PHI1O` | Out | 4 | 3 | — | — | — | Inverted Phase 1 clock output | Unconnected |
| `IRQB` | In | 5 | 4 | 40 | `N16` | 1 | Maskable interrupt request from FPGA peripherals (wired-OR with Wing cards) | Active-low; FPGA drives it open-drain; $4.7\text{ k}\Omega$ pull-up to 3.3V |
| `MLB` | Out | 6 | 5 | — | — | — | Memory Lock (active during RMW instructions) | Unconnected |
| `NMIB` | In | 7 | 6 | 30 | `P15` | 1 | Non-maskable interrupt (unused in rev1, FR1.5; wired-OR with Wing cards) | Active-low; FPGA drives it open-drain; $4.7\text{ k}\Omega$ pull-up to 3.3V |
| `SYNC` | Out | 8 | 7 | 36 | `N15` | 1 | Opcode fetch indicator (high during instruction fetch)| Feeds FPGA instruction tracer / breakpoints |
| `VDD` | Pwr | 9, 37 | 8 | — | — | — | +3.3 V Power Supply (`+3V3_FPGA`) | $100\text{ nF}$ ceramic bypass at each pin |
| `A0` | Out | 10 | 9 | 97 | `F16` | 0 | Address bit 0 | SRAM Pin 32; bidirectional on FPGA |
| `A1` | Out | 11 | 10 | 41 | `P8` | 3 | Address bit 1 | SRAM Pin 30; bidirectional on FPGA |
| `NC` | — | 12, 39 | — | — | — | — | No Connection | Unconnected |
| `A2` | Out | 13 | 11 | 39 | `T8` | 3 | Address bit 2 | SRAM Pin 4; bidirectional on FPGA |
| `A3` | Out | 14 | 12 | 35 | `R8` | 3 | Address bit 3 | SRAM Pin 3; bidirectional on FPGA |
| `A4` | Out | 15 | 13 | 33 | `T7` | 3 | Address bit 4 | SRAM Pin 2; bidirectional on FPGA |
| `A5` | Out | 16 | 14 | 29 | `P6` | 3 | Address bit 5 | SRAM Pin 1; bidirectional on FPGA |
| `A6` | Out | 17 | 15 | 27 | `T6` | 3 | Address bit 6 | SRAM Pin 20; bidirectional on FPGA |
| `A7` | Out | 18 | 16 | 107 | `A15` | 7 | Address bit 7 | SRAM Pin 19; bidirectional on FPGA |
| `A8` | Out | 19 | 17 | 109 | `B14` | 7 | Address bit 8 | SRAM Pin 18; bidirectional on FPGA |
| `A9` | Out | 20 | 18 | 113 | `A14` | 7 | Address bit 9 | SRAM Pin 17; bidirectional on FPGA |
| `A10` | Out | 21 | 19 | 115 | `B13` | 7 | Address bit 10 | SRAM Pin 16; bidirectional on FPGA |
| `A11` | Out | 22 | 20 | 74 | `L13` | 1 | Address bit 11 | SRAM Pin 21; bidirectional on FPGA |
| `A12` | Out | 25 | 22 | 76 | `K11` | 1 | Address bit 12 | Does **not** reach the SRAM: the FPGA drives SRAM pin 15 with `SRAM_A12` (language-card remap, 2.2.1.4); bidirectional on FPGA |
| `A13` | Out | 26 | 23 | 78 | `K12` | 1 | Address bit 13 | SRAM Pin 14; bidirectional on FPGA |
| `A14` | Out | 27 | 24 | 80 | `K13` | 1 | Address bit 14 | SRAM Pin 29; bidirectional on FPGA |
| `A15` | Out | 28 | 25 | 84 | `H13` | 0 | Address bit 15 | SRAM Pin 13; bidirectional on FPGA |
| `D7` | Bi | 29 | 26 | 89 | `G14` | 0 | Data bit 7 | SRAM Pin 22; shared 8-bit data bus |
| `D6` | Bi | 30 | 27 | 85 | `J14` | 0 | Data bit 6 | SRAM Pin 11; shared 8-bit data bus |
| `D5` | Bi | 31 | 28 | 83 | `J16` | 0 | Data bit 5 | SRAM Pin 23; shared 8-bit data bus |
| `D4` | Bi | 32 | 29 | 81 | `T15` | 2 | Data bit 4 | SRAM Pin 10; shared 8-bit data bus |
| `D3` | Bi | 33 | 30 | 79 | `G12` | 0 | Data bit 3 | SRAM Pin 26; shared 8-bit data bus |
| `D2` | Bi | 34 | 31 | 77 | `F13` | 0 | Data bit 2 | SRAM Pin 7; shared 8-bit data bus |
| `D1` | Bi | 35 | 32 | 75 | `M14` | 1 | Data bit 1 | SRAM Pin 27; shared 8-bit data bus |
| `D0` | Bi | 36 | 33 | 73 | `M15` | 1 | Data bit 0 | SRAM Pin 6; shared 8-bit data bus |
| `RWB` | Out | 38 | 34 | 46 | `L14` | 1 | Read/Write control (High = Read, Low = Write) | FPGA input only (the FPGA shapes `SRAM_WE#`, 2.2.2.3); $4.7\text{ k}\Omega$ pull-up |
| `BE` | In | 40 | 36 | 44 | `L16` | 1 | Bus Enable (High = active, Low = tri-state buses) | $10\text{ k}\Omega$ pull-up to 3.3V (DMA control) |
| `PHI2` | In | 41 | 37 | 28 | `R16` | 1 | Master CPU Phase 2 clock input | Driven by FPGA via $22\,\Omega$ series resistor (`R28`) |
| `SOB` | In | 42 | 38 | — | — | — | Set Overflow (active-low branch condition) | $10\text{ k}\Omega$ pull-up to 3.3V |
| `PHI2O` | Out | 43 | 39 | — | — | — | Phase 2 clock output | Unconnected |
| `RESB` | In | 44 | 40 | 34 | `P16` | 1 | Master Reset input (Active LOW) | FPGA pin 34 drives it push-pull through a $1\text{ k}\Omega$ series resistor (`R29`); $10\text{ k}\Omega$ pull-down (`R31`) holds CPU in reset until configured (2.2.1.3) |

---

#### 2.2.1.2 Master Clock Generation & Phase 2 (`PHI2`) Cycle-Stretching Engine

The Apple //e CPU clock (`PHI2`) is generated inside the Gowin GW2A FPGA synthesized from the master $14.31818\text{ MHz}$ NTSC reference oscillator (`Y_OSC1`).

1. **Cycle-Accurate Apple II Clock Generation (1.0227 MHz Standard Mode):**
   * Standard Apple II timing produces exactly **65 CPU clock cycles per horizontal scanline** across 912 master clock cycles ($14.31818\text{ MHz} \times 63.694\,\mu\text{s}$):
     * **64 "Short" Cycles:** Each short cycle spans **14 master clocks** ($14 / 14.31818\text{ MHz} \approx 977.77\text{ ns}$, frequency $1.022727\text{ MHz}$).
     * **1 "Long" Cycle (65th Cycle):** At the end of every horizontal line, the 65th cycle is stretched to **16 master clocks** ($16 / 14.31818\text{ MHz} \approx 1117.46\text{ ns}$) to allow NTSC color burst synchronization and horizontal blanking alignment.
     * **Exact Scanline Period:** $64 \times 14 + 16 = 912$ master clocks ($63.694\,\mu\text{s}$). Average CPU clock frequency is $(912 / 65) / 14.31818\text{ MHz} = \mathbf{1.022727\text{ MHz}}$.
   * Both phases of `PHI2` are synthesized with equal symmetry: short cycles feature 7 master clocks high / 7 low; long cycles feature 8 master clocks high / 8 low.

2. **Synchronous Turbo Modes:**
   * **3.5795 MHz (Turbo 4x):** Synchronous divide-by-4 of the $14.31818\text{ MHz}$ master clock ($t_{CYC} = 279.4\text{ ns}$, pulse widths $t_{PWH} = t_{PWL} \approx 139.7\text{ ns}$). Matches the classic Applied Engineering TransWarp accelerator.
   * **7.159 MHz (Turbo 8x):** Synchronous divide-by-2 of the $14.31818\text{ MHz}$ master clock ($t_{CYC} = 139.7\text{ ns}$, pulse widths $t_{PWH} = t_{PWL} \approx 69.8\text{ ns}$). Matches TransWarp II / Zip Chip 8 MHz speed ceiling.
   * **Auto-Throttle Interlock:** Whenever the physical or virtual Disk II drive motor is active (`ENABLE# = 0`), gateware automatically drops `PHI2` back to 1.0227 MHz and holds it for 1.0 s after motor turn-off to prevent disk read/write timing corruption.

3. **Clock Drive & Integrity:**
   * FPGA pin 28 (ball `R16`, Bank 1) drives `PHI2` through a **$22\,\Omega \pm 1\%$ series damping resistor** (`R28`) placed directly at the FPGA pin.
   * Output buffer drive strength is set to **$8\text{ mA}$ with fast slew rate**, ensuring crisp, monotonic transitions ($t_R, t_F < 3\text{ ns}$) into the $15\text{ pF}$ input capacitance of the W65C02S.
   * **Expansion Bus Clock Stub Note:** The `PHI2` net branches from damping resistor `R28` to both CPU Pin 41 and expansion connector `J8.B28`. In rev1 layout, this forms an unbuffered trace branch. For rev2, daisy-chaining (FPGA → R28 → CPU → J8) or providing a separate buffered clock output for `J_EXP_BUS` is recommended to prevent transmission line stub reflections at turbo speeds.

---

#### 2.2.1.3 Dual-Stage Hardware Reset & Brownout Protection (`RESB`)

The CPU `RESB` line incorporates dual-stage protection combining software-controlled gateware sequencing with instantaneous analog brownout detection:

1. **Gateware Power-On Reset:**
   * FPGA pin 34 (ball `P16`) drives `RESB` push-pull through a $1\text{ k}\Omega$ series resistor (`R_RESB_SER`). A $10\text{ k}\Omega$ pull-down (`R_RESB_PD`) holds the CPU in reset while the FPGA is unconfigured or its pin is high-impedance, so the FPGA only has to drive HIGH to release.
   * After the FPGA bitstream has configured, the internal reset controller holds `RESB` LOW for a minimum of $64\text{ ms}$ (enforcing over 65,000 clock cycles, well exceeding the WDC 2-cycle minimum) while RAM and soft-switches initialize, and keeps it LOW after that until Copper sends `OP_SYS_RESET` (release) once the ROM is loaded and the saved disks are re-mounted (FR1.2). The ESP32 never drives `RESB`.
   * A short press ($<2\text{ s}$) on the on-board `SW_RESET` tact switch (`SW3`) asserts a warm reset; a hold $>2\text{ s}$ signals Copper (ESP32) to initiate a cold reboot and reload system ROMs.

---

#### 2.2.1.4 Memory Interfacing & Bus Contention Prevention

The mainboard memory system consists of the 65C02 CPU, an external high-speed asynchronous SRAM (**ISSI IS61WV1288EEBLL-10TLI**, 128K x 8, 10 ns access time, TSOP-II-32, hand-soldered), and the Gowin GW2A FPGA.

1. **Address Bus & Bank Switching ($A_0..A_{16}$):**
   * Address lines $A_0..A_{15}$ from the CPU are wired in parallel to the external SRAM and to FPGA Banks 0, 1, 3 and 7 (3.3 V).
   * **Main / Aux RAM Banking:** The FPGA decodes the Apple //e MMU soft-switches (`$C002`/`$C003` `RAMRD`, `$C004`/`$C005` `RAMWRT`, `$C008`/`$C009` `ALTZP`) during the low phase of `PHI2` and drives $A_{16}$ (`SRAM_A16`, FPGA pin 101 / ball `E15`, Bank 1) directly to SRAM pin 31 (`A15`, see §2.2.2.1):
     * $A_{16} = 0$: Main 64 KB RAM ($0000–$FFFF).
     * $A_{16} = 1$: Auxiliary 64 KB RAM ($0000–$FFFF).
   * **Language-card bank remap (`SRAM_A12`):** the two 4 KB language-card banks at `$D000`–`$DFFF` need separate physical storage. As on the real Apple //e, Bank 2 is stored at physical `$D000`–`$DFFF` and Bank 1 at physical `$C000`–`$CFFF` (RAM that I/O space otherwise hides), in both main and aux. The //e MMU does this by replacing the CPU's A12 on the RAM address bus with $MA_{12} = A_{12} \oplus (\overline{DXXX} \cdot BANK1)$ (MMU schematic sheet 2, grid C-4; reproduced in frozen-signal's schematic-derived `MMU_RA.vhdl`). Q2e copies it: CPU `A12` goes only to the FPGA (pin 76 / ball `K11`) and `J_EXP_BUS`, and the FPGA drives SRAM pin 15 with `SRAM_A12` (pin 154 / ball `J11`, Bank 1) = `A12 xor (Dxxx and BANK1)`, where `Dxxx` is CPU `A15..A12 = 1101`. `BANK1` is the language-card latch set by an access to `$C088`–`$C08F` (address bit 3 = 1) and cleared by `$C080`–`$C087`. The path is combinational from `K11` to `J11` (same bank), so `SRAM_A12` settles a few ns after the CPU address, inside `PHI2` low; glitches are harmless because `SRAM_WE#` is asserted only in `PHI2` high. The write snoop records the physical address (with `SRAM_A12`), so the DDR3 shadow is a byte-exact image of the //e's physical RAM.
2. **Zero-Wait-State Asynchronous SRAM Reads:**
   * **Phase-Split Decoding:** Address decoding and bank selection occur during `PHI2` low. When `PHI2` rises, `SRAM_CE#` (pin 91 / ball `G15`, Bank 0) and $A_{16}$ are already stable.
   * Only `SRAM_OE#` (pin 103 / ball `D14`, Bank 1) is gated by `PHI2` high. With a 10 ns SRAM, valid data appears on $D_0..D_7$ within $10\text{ ns}$ of `PHI2` rising, providing over $50\text{ ns}$ of setup time before `PHI2` falls at 7.16 MHz.
3. **ROM and I/O Reads (FPGA Drives the Data Bus):**
   * When the CPU reads internal ROM ($C100–$FFFF) or peripheral I/O space ($C000–$C0FF), the FPGA drives $D_0..D_7$.
   * To prevent bus fighting, `SRAM_OE#` is unconditionally forced HIGH (tri-stating the SRAM) whenever ROM or I/O addresses are accessed. The FPGA data bus output drivers are enabled only during the `PHI2` high phase with a 1-clock (8.7 ns @ 114.5 MHz) non-overlapping dead-band.
4. **Floating Bus Emulation:**
   * When an unmapped address (such as an empty expansion slot $C100–$C7FF or floating video address) is read, original Apple II hardware returns the video data byte fetched by the video scanner during the preceding `PHI1` cycle.
   * The FPGA replicates this behavior: on unclaimed read cycles, the FPGA drives the current video scanline byte onto $D_0..D_7$, ensuring 100% compatibility with games that synchronize to video raster beams via floating bus reads.
5. **Writes and the DDR3 copy:**
   * CPU writes complete in the external 10 ns SRAM without wait states.
   * There is **no write snoop and no DDR3 shadow of main RAM in Rev 1** (decision 35). The two main display windows are in block RAM for the video generator; the aux display windows are in DDR3, and the rest of aux RAM plus the language card (both banks) are in U11.
6. **Bus-master mode (used by the Z-80 SoftCard, 9.3):** with `BE` LOW the CPU floats its address, data and R/W pins. The FPGA then switches `A0..A15` from inputs to outputs and drives `SRAM_CE#`, `SRAM_OE#`, `SRAM_WE#`, `A16` and `SRAM_A12` (with the same language-card remap) itself, after a one-clock (8.7 ns) dead-band. Writes made in this mode reach the SRAM like any other write. The mode is implemented in rev1 gateware as part of the SoftCard (Milestone 6); the memory load and one-shot poke features (FR7.4) can reuse it later.

---

#### 2.2.1.5 Complete CPU Bus Timing Budget

Timing parameters are evaluated against the WDC W65C02S datasheet specifications at $V_{DD} = 3.3\text{ V} \pm 10\%$ across all operational speeds up to 7.16 MHz ($t_{CYC} = 139.7\text{ ns}$):

| Parameter | Symbol | WDC Spec (3.3 V, 8 MHz) | Actual at 7.16 MHz | Actual at 1.023 MHz | Timing Margin |
| :--- | :---: | :---: | :---: | :---: | :---: |
| Cycle Time | $t_{CYC}$ | $\ge 125\text{ ns}$ | $139.7\text{ ns}$ | $977.8\text{ ns}$ | $+14.7\text{ ns}$ (12% margin) |
| Clock Pulse Width Low | $t_{PWL}$ | $\ge 63\text{ ns}$ | $69.8\text{ ns}$ | $488.9\text{ ns}$ | $+6.8\text{ ns}$ |
| Clock Pulse Width High | $t_{PWH}$ | $\ge 62\text{ ns}$ | $69.8\text{ ns}$ | $488.9\text{ ns}$ | $+7.8\text{ ns}$ |
| Address Setup Time | $t_{ADS}$ | $\le 40\text{ ns}$ | $\le 40\text{ ns}$ | $\le 40\text{ ns}$ | Datasheet limit ($\sim 30\text{ ns}$ remaining before PHI2 rise at 7.16 MHz) |
| Read Data Setup Time | $t_{DSR}$ | $\ge 15\text{ ns}$ | $\ge 54.7\text{ ns}$ | $\ge 440\text{ ns}$ | $\mathbf{+39.7\text{ ns}}$ (3.6x requirement) |
| Read Data Hold Time | $t_{DHR}$ | $\ge 10\text{ ns}$ | $17.5\text{ ns}$ | $17.5\text{ ns}$ | $+7.5\text{ ns}$ (FPGA extends `OE#` and data drive 2 ticks after PHI2 falls) |
| Write Data Delay Time | $t_{MDS}$ | $\le 40\text{ ns}$ | $\le 25\text{ ns}$ | $\le 25\text{ ns}$ | $+15.0\text{ ns}$ |
| Write Data Hold Time | $t_{DHW}$ | $\ge 10\text{ ns}$ | $\ge 10\text{ ns}$ | $\ge 10\text{ ns}$ | Meets specification |
| Available Memory Access | $t_{ACC}$ | $70\text{ ns}$ | $\mathbf{84.7\text{ ns}}$ | $458.9\text{ ns}$ | Uses 10 ns SRAM $\rightarrow \mathbf{>74\text{ ns}}$ margin |

**Calculation of Read Margin at 7.16 MHz:**
$$\text{Available Access Time } t_{ACC} = t_{CYC} - t_{ADS} - t_{DSR} = 139.7\text{ ns} - 40\text{ ns} - 15\text{ ns} = \mathbf{84.7\text{ ns}}$$
With the ISSI IS61WV1288EEBLL-10TLI access time of $t_{AA} \le 10\text{ ns}$ and PCB trace delay $t_{PROP} \approx 0.5\text{ ns}$, memory read data is stable on the CPU data bus within $10.5\text{ ns}$ from address stabilization, leaving over **$74\text{ ns}$ of excess timing margin**.

**Address Setup and Decoding Slack at 7.16 MHz:**
During `PHI2` low ($t_{PWL} \approx 69.8\text{ ns}$), the W65C02S guarantees address setup within $t_{ADS} \le 40\text{ ns}$ (datasheet max). This leaves $69.8\text{ ns} - 40.0\text{ ns} = 29.8\text{ ns}$ of low phase before `PHI2` rises for the FPGA to evaluate MMU soft-switches, drive `A16` and `SRAM_A12`, assert `SRAM_CE#`, and detect I/O stretch. With combinational decode path $<10\text{ ns}$, settling completes $\sim 20\text{ ns}$ before `PHI2` rises.

**Read Data Hold ($t_{DHR}$):**
The W65C02S requires read data to be held for $t_{DHR} \ge 10\text{ ns}$ after the falling edge of `PHI2`. The FPGA holds `SRAM_OE#` LOW and keeps its internal data bus drivers active for 2 master clock ticks ($\approx 17.5\text{ ns}$ @ 114.5 MHz) after the falling edge of `PHI2` before tri-stating, satisfying the $10\text{ ns}$ requirement with a $+7.5\text{ ns}$ safety margin.

---

#### 2.2.1.6 Power Decoupling & PCB Layout Guidelines

1. **Decoupling Network:**
   * **Local High-Frequency Decoupling:** One $100\text{ nF}$ X7R ceramic capacitor (`C16`, `C19`, 0402, top side beside the socket, placed by JLCPCB) is placed immediately adjacent to each CPU $V_{DD}$ pin (PLCC Pin 9 and Pin 37) with low-inductance via pairs directly into Layer 2 (Ground) and Layer 3 (Power Plane). The SRAM (`U11`) is decoupled by two $100\text{ nF}$ 0805 capacitors (`C17` and `C18`, bottom side under the chip) placed directly across its $V_{DD}$/$GND$ pin pairs (Pins 8/9 and 24/25).
   * **Bulk Decoupling:** None required directly at the CPU or SRAM; the 65C02 draws only a few mA at 3.3 V and shares the module's already heavily filtered `+3V3_FPGA` rail (which carries multiple 10 µF and 22 µF ceramic bulk capacitors on the SOM).
2. **Trace Length Matching & Crosstalk Isolation:**
   * Address lines $A_0..A_{15}$ and data lines $D_0..D_7$ must be routed over an unbroken reference plane (impedance is not controlled in rev1, see 2.2.2.5).
   * Total trace length mismatch across the 16 address lines must not exceed $\pm 5\text{ mm}$ ($< 35\text{ ps}$ skew).
   * Maintain a minimum trace-to-trace spacing of $2\times$ trace width ($2W$ rule) between the `PHI2` clock trace and adjacent data/address lines to prevent capacitive clock crosstalk.

---
### 2.2.2 Fast Primary Asynchronous SRAM Subsystem (IS61WV1288)

The Q2e memory subsystem utilizes an external high-speed asynchronous CMOS Static RAM (**ISSI IS61WV1288EEBLL-10TLI**, 128K words $\times$ 8 bits, 10 ns access time, 32-pin 400-mil TSOP-II package, 1.27 mm pitch for hand soldering). It replaces the 16 discrete dynamic RAM chips of the original Apple //e motherboard and Extended 80-Column Text Card, providing single-chip storage for both Main 64 KB RAM and Auxiliary 64 KB RAM with zero refresh cycles and ultra-low power consumption.

```
                              +-------------------------------------------+
                              |    Gowin GW2A-LV18 FPGA (Banks 0, 1, 3, 7)|
                              +-------------------------------------------+
                                |               |           |          |
      Address Bus A0..A15       |               | A16 Bank  | SRAM_CE# | SRAM_OE#
      (Snoop / DMA Bus)         |               | (Ball E15)| (Ball G15)| (Ball D14)
                                v               v           v          v
   +--------------------+   +---------------------------------------------+
   |   WDC W65C02S      |   |        ISSI IS61WV1288EEBLL-10TLI           |
   |   Microprocessor   |   |        128Kx8 SRAM (128KB)                  |
   |   (3.3V LVCMOS)    |   |        (10 ns, TSOP-II-32, 3.3V LVCMOS)     |
   +--------------------+   +---------------------------------------------+
             |                                    ^                 ^
             |            8-Bit Data Bus D0..D7   |                 | SRAM_WE#
             +====================================+                 | (Ball F14)
             |                                                      |
             +------------------[ Shaped Write Strobe ]-------------+
```

---

#### 2.2.2.1 Complete 32-Pin TSOP-II Pin Mapping & Interconnect Table

The IS61WV1288EEBLL-10TLI pin-out below is taken from the ISSI datasheet (`docs/61_64WV1288EEBLL.pdf`, rev. B1, 32-pin 400-mil TSOP Type II, 1.27 mm pitch). The part is a true 128K x 8, so there are no byte enables and no upper byte. The `EE` variant has on-chip ECC with no extra pins; any 3.3 V, 10 ns 128K x 8 part in the JEDEC 32-pin TSOP-II pinout drops in. The PCB is the reference for the pin mapping.

| Pin # | Pin Name | Signal Type | Connects To | FPGA Ball / Pin | Description & Function |
| :---: | :--- | :---: | :--- | :---: | :--- |
| **1** | `A0` | Input | CPU `A5` & FPGA `A5` | `P6` / Pin 29 | Address Bus Bit 5 (on SRAM pin `A0`, see note) |
| **2** | `A1` | Input | CPU `A4` & FPGA `A4` | `T7` / Pin 33 | Address Bus Bit 4 (on SRAM pin `A1`, see note) |
| **3** | `A2` | Input | CPU `A3` & FPGA `A3` | `R8` / Pin 35 | Address Bus Bit 3 (on SRAM pin `A2`, see note) |
| **4** | `A3` | Input | CPU `A2` & FPGA `A2` | `T8` / Pin 39 | Address Bus Bit 2 (on SRAM pin `A3`, see note) |
| **5** | `CE#` | Input | FPGA `SRAM_CE#` | `G15` / Pin 91 | Active-LOW Chip Enable ($10\text{ k}\Omega$ pull-up to 3.3V, `R_SRAM_CE_PU`) |
| **6** | `I/O0` | Bi-Dir | CPU `D0` & FPGA `D0` | `M15` / Pin 73 | Data Bus Bit 0 |
| **7** | `I/O1` | Bi-Dir | CPU `D2` & FPGA `D2` | `F13` / Pin 77 | Data Bus Bit 2 (on SRAM pin `I/O1`, see note) |
| **8** | `VDD` | Power | `+3V3_FPGA` | — | +3.3 V supply ($100\text{ nF}$ ceramic bypass `C17`) |
| **9** | `GND` | Ground | System Ground (0 V) | — | Ground |
| **10** | `I/O2` | Bi-Dir | CPU `D4` & FPGA `D4` | `T15` / Pin 81 | Data Bus Bit 4 (on SRAM pin `I/O2`, see note) |
| **11** | `I/O3` | Bi-Dir | CPU `D6` & FPGA `D6` | `J14` / Pin 85 | Data Bus Bit 6 (on SRAM pin `I/O3`, see note) |
| **12** | `WE#` | Input | FPGA `SRAM_WE#` | `F14` / Pin 95 | Active-LOW Write Enable, shaped by the FPGA (no pull-up: `CE#` high already deselects the chip) |
| **13** | `A4` | Input | CPU `A15` & FPGA `A15` | `H13` / Pin 84 | Address Bus Bit 15 (on SRAM pin `A4`, see note) |
| **14** | `A5` | Input | CPU `A13` & FPGA `A13` | `K12` / Pin 78 | Address Bus Bit 13 (on SRAM pin `A5`, see note) |
| **15** | `A6` | Input | FPGA `SRAM_A12` | `J11` / Pin 154 | Address Bit 12 after the language-card remap $A_{12} \oplus (DXXX \cdot BANK1)$ (2.2.1.4); CPU `A12` is not connected here (on SRAM pin `A6`, see note) |
| **16** | `A7` | Input | CPU `A10` & FPGA `A10` | `B13` / Pin 115 | Address Bus Bit 10 (on SRAM pin `A7`, see note) |
| **17** | `A8` | Input | CPU `A9` & FPGA `A9` | `A14` / Pin 113 | Address Bus Bit 9 (on SRAM pin `A8`, see note) |
| **18** | `A9` | Input | CPU `A8` & FPGA `A8` | `B14` / Pin 109 | Address Bus Bit 8 (on SRAM pin `A9`, see note) |
| **19** | `A10` | Input | CPU `A7` & FPGA `A7` | `A15` / Pin 107 | Address Bus Bit 7 (on SRAM pin `A10`, see note) |
| **20** | `A11` | Input | CPU `A6` & FPGA `A6` | `T6` / Pin 27 | Address Bus Bit 6 (on SRAM pin `A11`, see note) |
| **21** | `A12` | Input | CPU `A11` & FPGA `A11` | `L13` / Pin 74 | Address Bus Bit 11 (on SRAM pin `A12`, see note) |
| **22** | `I/O4` | Bi-Dir | CPU `D7` & FPGA `D7` | `G14` / Pin 89 | Data Bus Bit 7 (on SRAM pin `I/O4`, see note) |
| **23** | `I/O5` | Bi-Dir | CPU `D5` & FPGA `D5` | `J16` / Pin 83 | Data Bus Bit 5 |
| **24** | `VDD` | Power | `+3V3_FPGA` | — | +3.3 V supply ($100\text{ nF}$ ceramic bypass `C18`) |
| **25** | `GND` | Ground | System Ground (0 V) | — | Ground |
| **26** | `I/O6` | Bi-Dir | CPU `D3` & FPGA `D3` | `G12` / Pin 79 | Data Bus Bit 3 (on SRAM pin `I/O6`, see note) |
| **27** | `I/O7` | Bi-Dir | CPU `D1` & FPGA `D1` | `M14` / Pin 75 | Data Bus Bit 1 (on SRAM pin `I/O7`, see note) |
| **28** | `OE#` | Input | FPGA `SRAM_OE#` | `D14` / Pin 103 | Active-LOW Output Enable (no pull-up: `CE#` high already deselects the chip) |
| **29** | `A13` | Input | CPU `A14` & FPGA `A14` | `K13` / Pin 80 | Address Bus Bit 14 (on SRAM pin `A13`, see note) |
| **30** | `A14` | Input | CPU `A1` & FPGA `A1` | `P8` / Pin 41 | Address Bus Bit 1 (on SRAM pin `A14`, see note) |
| **31** | `A15` | Input | FPGA `SRAM_A16` | `E15` / Pin 101 | Main / Aux RAM Bank Select (0=Main, 1=Aux) (on SRAM pin `A15`, see note) |
| **32** | `A16` | Input | CPU `A0` & FPGA `A0` | `F16` / Pin 97 | Address Bus Bit 0 (on SRAM pin `A16`, see note) |

**Note: address and data scramble.** All 17 address lines (CPU `A0`–`A11` and `A13`–`A15`, plus the FPGA outputs `SRAM_A12` and `SRAM_A16`) and all 8 data lines connect to the SRAM in a permuted order chosen for PCB routing (see the table). A static RAM does not care which pin carries which bit, as long as every access (CPU and FPGA) goes through the same wiring, which it does here (`SRAM_A12` is the one bit that the FPGA rewrites, deliberately, for the language card). The only things that see the scramble are a bench test that probes SRAM pins directly and any future DMA path that bypasses the bus nets. There is no `A17`: SO-DIMM pin 191 (`N8`) drives `EXP_PHI0` on `J_EXP_BUS` pin A47 (§4.1.3, §5.2.3).

---
#### 2.2.2.2 Memory Organization & Apple //e MMU Bank Switching

The 128 KB memory space is cleanly divided into two 64 KB banks controlled by the synthesized MMU in the Gowin FPGA driving the bank select `SRAM_A16` (on SRAM pin 31, see the scramble note). There is no bank bit above it: RamWorks-style expanded memory would need a larger part:

1. **Main 64 KB Bank ($A_{16} = 0$):**
   * `$0000–$00FF`: Main Zero Page
   * `$0100–$01FF`: Main Hardware Stack
   * `$0400–$07FF`: Primary Text / Low-Resolution Graphics Page 1
   * `$0800–$0BFF`: Text / Low-Resolution Graphics Page 2
   * `$2000–$3FFF`: Primary High-Resolution Graphics Page 1
   * `$4000–$5FFF`: High-Resolution Graphics Page 2
   * `$0800–$BFFF`: Main user program memory
   * `$D000–$DFFF`: Language Card RAM Bank 1 or Bank 2 (active when selected via `$C080–$C08F` soft-switches). Bank 2 is stored at physical `$D000–$DFFF`; Bank 1 is stored at physical `$C000–$CFFF` through the `SRAM_A12` remap (2.2.1.4), exactly as on the //e
   * `$E000–$FFFF`: High Language Card RAM (12 KB contiguous)
2. **Auxiliary 64 KB Bank ($A_{16} = 1$):**
   * `$0000–$01FF`: Auxiliary Zero Page & Stack (switched by `ALTZP` soft-switch at `$C008` off / `$C009` on)
   * `$0400–$07FF`: 80-Column Display / Aux Text Page 1 (accessed when `80STORE` is ON and `PAGE2` is ON)
   * `$2000–$3FFF`: Double Hi-Res Graphics Page 1 (accessed when `80STORE` is ON, `HIRES` is ON, and `PAGE2` is ON)
   * `$0200–$BFFF`: Aux RAM space (switched for reads by `RAMRD` at `$C002`/`$C003` and writes by `RAMWRT` at `$C004`/`$C005`)
   * `$D000–$FFFF`: Aux Language Card RAM (Bank 1/2 and High RAM selected when `ALTZP` is ON); aux Bank 1 is stored at aux physical `$C000–$CFFF`, as in main

---

#### 2.2.2.3 Phase-Split Asynchronous Timing Protocol

Because the W65C02S address bus transitions on the **falling edge of `PHI2`** (during the `PHI1` low phase), the memory interface exploits **phase-split decoding** to maximize timing margins:

```
               <------------------- Cycle Period tCYC ------------------->
                      PHI2 Low (PHI1 Phase)         PHI2 High (PHI2 Phase)
               +-----------------------------+-----------------------------+
CLK PHI2       |                             |/////////////////////////////|
               +-----------------------------+-----------------------------+
               ^                             ^
Address A0..15 [=== CPU Addresses Settle ===][=============================]
               |<----- tADS <= 40 ns ------->|
FPGA A16       [== MMU Evaluates Bank Select ][=============================]
SRAM_CE#       [== Decoded Active LOW ======][=============================]
                                             |
SRAM_OE#       ------------------------------+              +--------------
                                             |//////////////| (Read Cycle)
Data D0..D7    ==============================[=== SRAM Valid ===]===========
                                             |<-- tAA=10ns ->|
                                             ^               ^
                                        OE# Asserted   PHI2 Falling Edge
                                                       (Data Sampled by CPU)
                                             |<-- Setup Margin > 50 ns --->|
```

1. **Phase 1 (`PHI2` Low) — Address Decode & Setup:**
   * Address lines $A_0..A_{15}$ transition immediately upon `PHI2` falling ($t_{ADS} \le 40\text{ ns}$ datasheet max).
   * During this low period ($t_{PWL} \approx 70\text{ ns}$ at 7.16 MHz, $\approx 489\text{ ns}$ at 1.023 MHz), the FPGA decodes the MMU soft-switch state and sets $A_{16}$, `SRAM_A12` and `SRAM_CE#`.
   * When `PHI2` rises, the address bus and chip enable are already fully stabilized.
2. **Phase 2 (`PHI2` High) — Read Execution:**
   * On read cycles (`RWB = 1`), the FPGA asserts `SRAM_OE#` LOW synchronously with `PHI2` rising.
   * With the 10 ns access time ($t_{AA} \le 10\text{ ns}$), valid memory read data appears on $D_0..D_7$ within **$10.5\text{ ns}$** of `PHI2` rising.
   * At 7.16 MHz ($t_{PWH} \approx 69.8\text{ ns}$), data is stable for **$>54\text{ ns}$** prior to the falling edge of `PHI2`, vastly exceeding the WDC 15 ns setup requirement ($t_{DSR}$).
   * When `PHI2` falls, the FPGA holds `SRAM_OE#` LOW for 2 master clock ticks ($\approx 17.5\text{ ns}$ @ 114.5 MHz) before tri-stating, ensuring compliance with the CPU read data hold requirement ($t_{DHR} \ge 10\text{ ns}$).
3. **Phase 2 (`PHI2` High) — Write Shaping:**
   * On write cycles (`RWB = 0`), the FPGA shapes the active-low write strobe `SRAM_WE#` using the synchronous 114.5 MHz master clock (8.73 ns tick):
     * Asserted LOW **2 ticks ($\approx 17.5\text{ ns}$)** after `PHI2` rises, guaranteeing that CPU write data and addresses are completely settled.
     * De-asserted HIGH **1 tick ($\approx 8.7\text{ ns}$)** before `PHI2` falls, satisfying the SRAM write setup ($t_{AS} \ge 0\text{ ns}$) and data hold ($t_{DH} \ge 0\text{ ns}$) times while completely eliminating address-transition write glitches.

---

#### 2.2.2.4 Bus Contention Prevention & Floating Bus Emulation

1. **Non-Overlapping Tri-State Guard:**
   * When the CPU accesses **internal ROM ($C100–$FFFF)** or **I/O registers ($C000–$C0FF)**, the FPGA drives the data bus ($D_0..D_7$) from its internal BRAMs.
   * To prevent simultaneous drive contention:
     * `SRAM_OE#` is forced HIGH (tri-stating the SRAM) unconditionally whenever ROM or I/O address decoding matches.
   * **Write gating:** writes are gated as well as reads. `SRAM_CE#` (and therefore any write) is held HIGH for every `$C000–$CFFF` access, for any access a Wing card claims with `EXP_INH_N`, and for writes to `$D000–$FFFF` while the language card is write-protected. Otherwise a soft-switch store or a write-protected language-card write would corrupt the RAM behind it (in particular Bank 1 at physical `$C000–$CFFF`). This mirrors the //e MMU's `CASEN` logic, which blocks the RAM strobe for `$Cxxx`, `INH`, ROM reads and writes to a write-protected language card.
     * The FPGA data bus output drivers are enabled only during `PHI2` high with an internal 1-clock (8.7 ns @ 114.5 MHz) non-overlapping dead-band.
2. **Floating Bus Video Byte Emulation:**
   * When the CPU reads an unmapped address (such as an empty slot $C100–$C7FF or open video addresses), original Apple II hardware returns the video data byte fetched by the video scanner during the preceding `PHI1` cycle.
   * On any unclaimed read cycle, the FPGA forces `SRAM_OE#` HIGH and drives the current video raster byte onto $D_0..D_7$, ensuring cycle-accurate compatibility with games that synchronize to the beam via floating bus reads.
3. **Writes:** CPU writes complete in the external SRAM without wait states. There is no write snoop or DDR3 shadow of main RAM in Rev 1 (decision 35); the aux display windows are in DDR3 and the rest of aux RAM plus the language card are in U11.

---

#### 2.2.2.5 Power Decoupling & PCB Layout Guidelines

1. **Decoupling Network:**
   * Two **$100\text{ nF}$ 50V X7R 0805 ceramic capacitors** (`C17` and `C18`, LCSC `C49678`) on the bottom side under the chip, between $V_{DD}$/GND pin pairs 24/25 and 8/9 (the two supply pairs sit opposite each other mid-package), with short low-inductance vias directly to the ground and power planes. Bulk capacitance is supplied by the SOM's low-ESR ceramic rails.
2. **PCB Routing Rules:**
   * **Impedance:** Not controlled in rev1. The 17 address lines ($A_0..A_{16}$) and 8 data lines ($D_0..D_7$) use the 0.20 mm default width (about $67\,\Omega$ on the 3.4.6 stackup; $50\,\Omega$ would need about 0.36 mm, which does not fit the 0.6 mm SO-DIMM pitch). At a 14 MHz bus and runs under 100 mm the lines are electrically short. Keep them over the solid Layer 2 ground plane (or, for B.Cu sections, over one Layer 3 island without crossing a split).
   * **Length Matching:** Match trace lengths across the address and data buses to within $\pm 5\text{ mm}$ ($< 35\text{ ps}$ skew).
   * **Control Line Integrity:** Route `SRAM_CE#`, `SRAM_OE#`, and `SRAM_WE#` with ground shielding or at least $2W$ spacing from high-speed clock lines (`PHI2`, TMDS) to prevent capacitive crosstalk.

---
### 2.2.3 Power Architecture (Rev 1: simple 5 V input, 3.3 V logic)

Revision 1 is fed from a lab supply or a plain 5 V / 3 A USB-C source, so the input stage is minimal: one 5 V rail, fixed 5.1 kΩ CC pull-downs (`R_CC1`, `R_CC2`), no power sequencing, and no charger detection.

**The whole system is 3.3 V logic**, including the W65C02S, the SRAM and the ESP32-S3. The 5 V input feeds the Tang module (whose on-board bucks make `+3V3_FPGA`, `+1V5` and `+1V0`), the ESP32 LDO, HDMI pin 18, the status LED, `J_EXP_BUS`, and the Port 2 USB host switch (`U17`, TPS2051C) supplying `+5V_HOST`.

All +12 V and −12 V power generation is isolated on the **Iron Wing daughterboard** (§5.2), which is powered autonomously via a dedicated 12V DC barrel jack.

```
                       [ Port 1: USB-C 5.0 V input (or lab supply on VBUS) ]
                                          |
                      CC1, CC2: fixed 5.1 kΩ Rd pull-downs to GND
                                          |  VBUS_IN
                    [ Rocker main switch SW_PWR via J_PWR_PANEL ]
                                          |
                                  +5V_MAIN (switched, 3.0 A)
                                          |
        +------------------+--------------+----------------+
        |                  |              |                |
 [ LDO AMS1117-3.3 ]  Tang SOM pins 4-7   HDMI pin 18     J_EXP_BUS
 -> +3V3_ESP (1 A)         |              (PTC 200 mA)
 ESP32-S3, microSD,        v
 RTC, USB-UART        [ Tang Primer 20K SOM on-board bucks ]
                      +3V3_FPGA (1.5A)  +1V5 (1.5A, DDR3)  +1V0 (2.0A, core)
```

---

#### 2.2.3.1 Complete Mainboard System Power Rail Distribution

| Rail Name | Nominal Voltage | Tolerance | Sourced From / Regulator | Max Current | Target Loads / Destination |
| :--- | :---: | :---: | :--- | :---: | :--- |
| **`+5V_MAIN`** | **+5.0 V** | ±5% | Port 1 USB-C `VBUS` (or lab supply) through the rocker main switch `SW_PWR` (6 A, panel-mounted, wired to `J_PWR_PANEL`); no fuse or TVS in rev1 | 3.0 A | Tang Primer 20K SOM (pins 4–7), AMS1117 LDO, HDMI 5V (through `D2` and the 200 mA PTC `F1`), status LEDs and the NeoPixel, `J_EXP_BUS` (also feeds the Iron Wing Disk II logic), TPS2051C USB host switch; external PAM8403 module via `J13`/D4/F2 (`+5V_AMP`, up to ~1.2 A peak at 6 W output) |
| **`+5V_HOST`** | **+5.0 V** | ±3% | `+5V_MAIN` via **TI TPS2051C** load switch (`U17`) | 0.5 A limit | Port 2 USB host power (downstream keyboards and gamepads) |
| **`+3V3_ESP`** | **+3.3 V** | ±2% | **AMS1117-3.3** LDO from `+5V_MAIN` (1.7 V drop: about 0.3 W at 0.2 A, 0.85 W at a 0.5 A Wi-Fi peak; copper pour under the SOT-223 tab) | 1.0 A | ESP32-S3-WROOM-1-N16R8 module (RF peaks 0.5A), MicroSD socket `J_SD1`, USB-UART bridge, RTC |
| **`+3V3_FPGA`**| **+3.3 V** | ±3% | Tang Primer 20K SOM on-board buck (pins 22,24,164) | 1.5 A | W65C02S CPU, IS61WV1288 SRAM, 14.31818 MHz OSC, 74CBTLV3257 JTAG selector, HDMI TMDS bias (`HDMI_3V3` through `D3`), `J_EXP_BUS` pins, Banks 0/1/2/3/7 |
| **`+1V5`** | **+1.5 V** | ±3% | Tang Primer 20K SOM on-board buck (module-internal: **no pin on the SO-DIMM**) | 1.5 A | On-module DDR3 SDRAM and FPGA Banks 4 & 6 only. The mainboard cannot see or load this rail; Bank 4/6 pins are 1.5 V I/O, so nothing on the mainboard may pull them above 1.8 V |
| **`+1V0`** | **+1.0 V** | ±3% | Tang Primer 20K SOM on-board buck | 2.0 A | Gowin GW2A-LV18 internal FPGA core logic |

> [!NOTE]
> **Daughterboard Voltage Domains:** The `+12V_DISK` and `-12V_DISK` rails are completely eliminated from the mainboard and reside exclusively on the optional **Iron Wing add-on module** (§5.2).

---

#### 2.2.3.2 USB-C Input (Rev 1)

- **Port 1 (USB-C):** `CC1` and `CC2` each have a fixed 5.1 kΩ pull-down to GND (`R_CC1`, `R_CC2`, 0402), which makes the board a plain sink that any 5 V USB-C source will power. There is no CC controller, so the board cannot read the advertised current; a lab supply on `VBUS` also works.
- **Main power switch:** a rocker `SW_PWR` (KCD1-type, SPST, 6 A, LCSC `C6917320`) is **panel-mounted on the casing** and wired to the 6-pin JST PH front-panel header `J_PWR_PANEL` (`J1`, JST `B6B-PH-K-S` through-hole vertical, LCSC `C131342`, hand-soldered, 2.0 mm pitch, 2 A per contact: enough for the rev1 1.70 A peak (2.2.3.3); a fully loaded rev2 needs doubled power pins). Header pins: 1 = `VBUS_IN` (switch, from the USB-C `VBUS` pins), 2 = `+5V_MAIN` (switch), 3 = power LED anode (through `R_LED_PWR`, 470 Ω), 4 = `GND` (LED cathode and button common), 5 = `MENU_BTN`, 6 = `CAPTURE_BTN` (RESET is the on-board switch `SW3`; the two front buttons are casing-mounted and close to pin 4, 3.4.1). The switch is in series between `VBUS_IN` and `+5V_MAIN`. The USB side keeps `C_IN_BYP`; `C_IN_EL`, the SOM and everything else are behind the switch. The 3 mm green power LED (`L-132XGD`, LCSC `C19634104`) is also panel-mounted on the casing and lit whenever the switch is on. For bench use without a casing, link header pins 1 and 2 with a wire. The PH contacts are rated 2 A against the 1.7 A rev1 worst case; Wings that push the load past 2 A need a heavier connector or doubled power pins. Use 24 AWG (0.2 mm$^2$, the largest the `SPH-002T` crimp takes) for the two switch pins and keep the panel leads short.
- **Source requirement:** a solid 5 V / 3 A source. Rev1 does not protect against over-voltage or hot-plug ringing. With a lab supply, set the current limit to about 3 A.
- **Input decoupling (kept minimal):** at the USB-C input one 10 µF 50 V SMD electrolytic (`C_IN_EL`, `C5`, Panasonic `EEE-FK1H100UR` / `EEVF1H100UR`, `Capacitor_SMD:CP_Elec_5x5.8`, LCSC `C178547`, damps lab-lead and cable ringing) and one 100 nF (`C_IN_BYP`); 10 µF at the AMS1117 input (`C_LDO_IN`); nothing extra at the SOM 5 V entry (the Tang module has about 88 µF on its 5 V input and its own filtering on every rail). `+3V3_ESP` has the 10 µF 50 V SMD electrolytic output cap (`C_LDO_OUT`, `C2`, Panasonic `EEE-FK1H100UR`, its ESR keeps the AMS1117 stable) and 100 nF at the CH340; the ESP32 module's 3V3 pin has its own 10 µF (`C11`) and 100 nF (`C8`) beside it. Rail test points (`+5V_MAIN`, `+3V3_ESP`, `+3V3_FPGA`, two `GND`) are in the schematic but not placed in rev1 (2.2.5).
- **Connection kept:** `I2C_SDA` (GPIO 1) and `I2C_SCL` (GPIO 2) serve the RTC only.
- **Input devices in rev1:** Port 2 provides a USB-C host port (`J11`) powered by the TPS2051C switch (`U17`), but Rev 1 firmware has no USB or BLE HID stack. Input comes from the Web UI and the serial console (FR1.4); USB/BLE HID is a design target.
- **Pins stay reserved:** every ESP32 and FPGA pin assignment is unchanged from the full design, so rev2 can restore the removed circuits without pin conflicts. Do not reuse these pins for other rev1 functions.
- **Unused pins in Rev 1:** `MAIN_EN` (GPIO 45), `TUSB_INT` (GPIO 42), and `V5_SENSE` (GPIO 5) are unconnected on the Rev 1 board; firmware leaves them unused as plain inputs with internal pull-down enabled. `USB_HOST_EN` (GPIO 39), `USB_HOST_FLT` (GPIO 38), and `USB_D-` / `USB_D+` (GPIO 19/20) are active in Rev 1.

---

#### 2.2.3.3 Start Policy and Power Budget

There is no charger classification and no start gate in rev1. The Tang module and the ESP32 power up together when the rocker switch is turned on (5 V on the USB-C connector alone powers nothing but the CC pull-downs and the 100 nF `C_IN_BYP`), and the CPU is held in reset (`RESB` is pulled low by `R_RESB_PD` until the FPGA releases it, 2.2.3.5). Brown-out protection is not provided; the lab supply is assumed solid.

Power budget, 5 V side (estimates; open items O3 and O8 replace them with measurements):

| Load | Typical | Worst case | Basis |
|---|---|---|---|
| Tang module (FPGA, DDR3, bucks) | 0.50 A | 0.90 A | module datasheet 0.5 A figure; worst case assumes about 85% LUT use |
| CPU, SRAM, oscillator, status LEDs | 0.10 A | 0.20 A | |
| HDMI +5 V (pin 18) | 0.05 A | 0.20 A | 200 mA PTC |
| ESP32, microSD, USB-UART (through the 3.3 V LDO) | 0.10 A | 0.40 A | Wi-Fi transmit peaks about 0.5 A at 3.3 V |
| USB host Port 2 | 0.10 A | 0.50 A | TPS2051C 0.5 A limit; standard USB keyboard/gamepad draws ~50-100 mA |
| **Rev 1 total** | **0.85 A** | **2.20 A** | inside a 3 A source |

---

#### 2.2.3.4 Protection (Rev 1)

1. **None on the input.** Rev1 has no PTC fuse, no TVS and no supervisor. The HDMI 200 mA PTC remains.
2. **Damping:** the input electrolytic in parallel with ceramics (2.2.3.2) limits hot-plug ringing from a lab supply lead or a long USB-C cable.
3. **SO-DIMM Socket Safety Warning:**
   - Standard 204-pin DDR3 SO-DIMM horizontal right-angle SMT socket, 5.2 mm stack height: the JLCPCB-stocked **Foxconn AS0A621-H2S6-7H** (`C225721`, DDR3 204-pin, 5.2 mm).
   - The 5.2 mm stack height provides necessary vertical clearance ($\approx 2.4\text{ mm}$) for bottom-side decoupling capacitors and the on-module MicroSD socket.
   - Silkscreen next to the socket: `"TANG PRIMER 20K"` and `"DO NOT USE DDR3 RAM MODULE IN THIS SOCKET"`. (Pins 4–7 deliver 5 V to the SOM, which would destroy standard PC memory).

#### 2.2.3.5 Power-Up Sequence (Rev 1)

```
Apply 5 V (USB-C or lab supply)
        |
        v
[ Step 1: Everything powers ]
- +5V_MAIN -> AMS1117-3.3 -> +3V3_ESP; ESP32 boots (< 800 ms).
- The Tang module bucks start (+1V0, +1V5, +3V3_FPGA) and the FPGA configures from the SOM flash (about 80 ms); DONE goes high (ESP32 GPIO 40).
- RESB stays LOW (10 k pull-down) until the FPGA/ESP32 release it.  JTAG buffers tri-stated.
        |
        v
[ Step 2: Bitstream install (not automatic in Rev 1) ]
- ESP32 mounts the SD card and, if /fpga/sram holds a .fs file, loads it into FPGA SRAM once (volatile). There is no boot-time flash install and no Web UI offer in Rev 1; a flash install is the serial FPGA_FLASH command (4.2.5).
- After a failed boot the ESP32 pulses RECONFIG_N; the FPGA retries the image already in flash.
        |
        v
[ Step 3: SPI link, ROM, disks ]
- SPI slave starts only now (12.2 item 8).  ESP32 stages the ROM into BRAM, pushes settings and the RTC time,
  and re-mounts the saved disks (FR3.5).
        |
        v
[ Step 4: CPU release ]
- ESP32 sends OP_SYS_RESET (release).  The FPGA releases RESB after at least 64 ms.
- The Apple //e boots with HDMI video and 48 kHz audio.
        |
        v
[ Step 5 (Rev 2, optional): Wings ]
- The Wing scan (5.2.8) ran in step 3.  While running, Copper re-scans on WING_INT_N and once a second and
  warns in the Web UI and console when a Wing or its 12 V changes (applied at the next reset).  Wings gate their own 12 V; the
  FPGA enables the Iron Wing buffers (DII_BUFOE_N) only when a physical drive mode is selected (a fixed Rev 1 build option; the OSD is a non-goal, 19.2 item 10).
```

##### 2.2.3.5.1 Detailed Step-by-Step Sequencing Table

| Step | Action | Monitored Signal / Interlock | Failure Handling |
| :---: | :--- | :--- | :--- |
| **1** | **Power applied, ESP32 and FPGA boot**<br>AMS1117-3.3 feeds the ESP32; the Tang bucks start. | `FPGA_DONE` (GPIO 40) | If `FPGA_DONE` is not high after 500 ms the ESP32 pulses `FPGA_RECONFIG_N` twice, then enters recovery mode with the Error LED lit. |
| **2** | **Bitstream install from `/fpga`** (skipped when `/fpga` holds no `.fs` file; one-shot, 4.2.5)<br>ESP32 programs the SOM flash over JTAG (4.2.5). | flash verify, then `FPGA_DONE` after `RECONFIG_N` | On failure: error LED; the file stays in `/fpga` and is offered again at the next power-up (4.2.5). |
| **3** | **SPI link, ROM staging, disk re-mount**<br>ESP32 starts the SPI slave and `COPPER_IRQ`. | SPI handshake | Timeout: reported in the Web UI and console. |
| **4** | **CPU release**<br>`OP_SYS_RESET` release. | `USB_HOST_EN` asserted (GPIO 39) | Enables Port 2 5V power (`U17`); overcurrent fault `USB_HOST_FLT` monitored on GPIO 38. |
| **5** | **Optional Rev 2 Wings** (§5.2.8) | `WING_INT_N` (GPIO 6), 1 s Wing re-scan | Wing or 12 V change: Web UI/console warning, applied at the next reset. Unpowered or unconfigured Wings stay in high-Z isolation. |

##### 2.2.3.5.2 Key Design Points

1. **3.3 V logic, single 5 V input:**
   The CPU, SRAM and ESP32 all run at 3.3 V. The only 5 V consumers are the Tang module (which makes its own 3.3 V, 1.5 V and 1.0 V), the ESP32 LDO, HDMI pin 18 and the expansion bus. A 5 V / 3 A source covers the worst-case budget in 2.2.3.3.
2. **Isolated ESP32 RF Subsystem:**
   The ESP32-S3 Wi-Fi calibration transients (up to $500\text{ mA}$ pulses) are powered from their own dedicated **AMS1117-3.3** LDO, with a 10 µF 50 V SMD electrolytic on the output (`C2`, Panasonic `EEE-FK1H100UR` / `EEVF1H100UR`, $5\times 5.8\text{ mm}$, whose ESR keeps the AMS1117 stable) and ceramic bypass. A linear regulator adds no switching noise, which protects the 65C02 bus timing and the 14.31818 MHz master clock. It is a JLCPCB basic part.
3. **Physical Floppy & SmartPort Drive Protection via Daughterboard Isolation:**
   All high-voltage motor switching (+12 V at up to 0.9 A seek surges) and sensitive negative pre-amp bias (−12 V) are strictly segregated onto the optional Rev 2 Iron Wing (§5.2). Buffer enables (`74HCT245` / `74LVC125`) and soft-switches are held in high-impedance until the mainboard FPGA and ESP32 are fully operational.


---

### 2.2.4 Master System Clocking Subsystem & Distribution Architecture

The Apple //e mainboard uses one low-jitter fixed **14.31818 MHz NTSC master oscillator** (`Y_OSC1`) as its timing reference, and an internal FPGA **synchronous clock enable distribution tree** driving the cycle-accurate 65C02 bus and dynamic turbo state machine. There is no programmable clock generator.

```
                      [ Mainboard Clocking Subsystem ]

  +-----------------------+
  | Y_OSC1 (Fixed 3.3V)   |--[ R_CLK_DAMP: 22R ]--> SO-DIMM Pin 119 (Gowin LPLL1_T_in)
  | 14.31818 MHz SMD 3225 |                                |
  +-----------------------+                                v
                                                    +---------------+
                                                    | Gowin PLLL1   |
                                                    | x8 Multiplier |
                                                    +-------+-------+
                                                            |
                                          CLK_114M (114.545 MHz) Master Logic Clock
                                                            |
                                        +-------------------+-------------------+
                                        v                                       v
                                +---------------+                       +---------------+
                                | Synchronous   |                       | Glitch-Free   |
                                | Clock Enable  |                       | PHI2 Clock    |
                                | Generator     |                       | Stretcher     |
                                +-------+-------+                       +-------+-------+
                                        |                                       |
                           clken_14m, 7m, 3m5, 2m, 1m, q3            SO-DIMM Pin 28 (Gowin R16)
                                        v                                       v
                              Apple //e Bus State Machine          External W65C02S CPU Clock (PHI2)

  +-------------------------------------+
  | Tang Primer 20K SOM On-Board Clock  |
  | 27.000 MHz Oscillator (Ball H11)    |
  +------------------+------------------+
         +-----------+-----------+
         v                       v
  Gowin PLLR0 (HDMI)      Gowin PLLL0 (DDR3)
  135 MHz / 27 MHz        400 MHz DDR3-800 core
```

---

#### 2.2.4.1 Primary System Oscillator Circuitry (`Y_OSC1`)

1. **Component Specification:**
   - **Part:** Fixed 3.3 V LVCMOS active crystal oscillator, **Taitien `OXETGLJANF-14.31818MHZ`** (LCSC `C295523`, ±50 ppm). Pin-compatible 3225 alternatives: TXC `7W-14.318180MBB-T`, Abracon `ASDMB-14.31818MHZ-LC-T`.
   - **Footprint:** Industry-standard 4-pad SMD 3225 ($3.2 \times 2.5\text{ mm}$).
   - **Nominal Frequency:** $14.31818\text{ MHz} \pm 50\text{ ppm}$ ($4\times$ NTSC subcarrier $F_{SC} = 3.579545\text{ MHz}$).
   - **Output Logic Level:** 3.3 V LVCMOS ($V_{OH} \ge 2.97\text{ V}$, $V_{OL} \le 0.33\text{ V}$), 15 pF drive capability, rise/fall times $\le 5\text{ ns}$.
2. **Circuit Implementation & Power Conditioning:**
   - **Power Rail:** Sourced strictly from `+3V3_FPGA` (SO-DIMM Pins 22, 24, 164). This guarantees that whenever the FPGA main rail is unpowered, the oscillator is completely unpowered, eliminating any possibility of back-powering unpowered FPGA I/O clamp diodes.
   - **Bypass Decoupling:** Dedicated $100\text{ nF}$ X7R 0402 ceramic capacitor (`C_OSC1_BYP`, `C15`, on the top side above the oscillator) placed within $2.0\text{ mm}$ of Pin 4 ($V_{DD}$) with direct via to the mainboard ground plane.
   - **Output Enable (Pin 1 `OE` / `ST`):** Tied directly to `+3V3_FPGA` (no pull-down footprint), so the oscillator runs whenever `+3V3_FPGA` is up.
   - **Series Damping Resistor:** $22\,\Omega \pm 1\%$ 0805 resistor (`R_CLK_DAMP`, `R30`, bottom side) placed immediately at Pin 3 output. With the $\approx 18\,\Omega$ oscillator driver output impedance it roughly source-terminates the 0.20 mm trace (about $67\,\Omega$, not controlled in rev1), damping edge overshoot, undershoot ringing, and harmonic reflections over the trace to the SO-DIMM socket.
   - **Connection:** the output goes through `R_CLK_DAMP` straight to SO-DIMM pin 119 (`CLK_14M318`).

---

#### 2.2.4.2 Gowin GW2A-18 PLL Allocation & Clock Domains

The Gowin GW2A-LV18PG256 FPGA contains **four hard Phase-Locked Loops (PLLs)**: two on the left edge (`PLLL0`, `PLLL1`) and two on the right edge (`PLLR0`, `PLLR1`). The Q2e architecture allocates three PLLs, preserving one spare:

| PLL Block | Reference Input Source | Input Freq | VCO Frequency | Output Clocks & Frequencies | Destination & Function | Utilization |
| :---: | :--- | :---: | :---: | :--- | :--- | :---: |
| **`PLLL1`** | SO-DIMM Pin 119 (`LPLL1_T_in` / Ball `C12`) | $14.31818\text{ MHz}$ | $916.364\text{ MHz}$ | **`CLK_114M`**: $114.545\text{ MHz}$ ($8\times$ master, $0^\circ$) | Master logic clock for Apple //e bus state machine, SRAM timing, video shift registers, soft-switches | Active |
| **`PLLR0`** | SOM On-Board Oscillator (Ball `H11`) | $27.000\text{ MHz}$ | $675.000\text{ MHz}$ | **`TMDS_CLK_X5`**: $135.000\text{ MHz}$ ($5\times$ serial DDR)<br>**`TMDS_PIXCLK`**: $27.000\text{ MHz}$ ($1\times$ pixel clock) | CEA-861 VIC 2 ($720\times 480\text{p}$ @ 59.94 Hz) video serializer & 48 kHz audio data-island packet engine | Active |
| **`PLLL0`** | SOM On-Board Oscillator (Ball `H11`) | $27.000\text{ MHz}$ | $796.500\text{ MHz}$ | **`DDR3_FCLK`**: $398.250\text{ MHz}$ ($\approx 400\text{ MHz}$)<br>**`DDR3_CK`**: $398.250\text{ MHz}$ ($90^\circ$ phase shift)<br>**`DDR3_PCLK`**: $99.562\text{ MHz}$ ($1\times$ controller core) | Physical DDR3-800 SDRAM interface, DQS write-leveling, read-calibration, and command sequencer | Active |
| **`PLLR1`** | Unallocated / Internal routing | — | — | Spare PLL | Available for future expansion (e.g. a future audio synthesizer) | **Spare** |

*Note on DDR3 Clocking:* DS102 (Table 4-19) specifies maximum PLL output frequency of $400\text{ MHz}$ for speed grades C8/I7. The DDR3 reference design targets $398.25\text{ MHz}$ ($796.5\text{ Mbps}$), operating safely within timing margins.

---

#### 2.2.4.3 External 65C02 CPU Clock (`PHI2`) & Gateware Synchronous Clock Enables (`clocken`)

Rather than dividing clocks with ripple flip-flops and distributing multiple asynchronous clock trees through global buffers (which induces heavy clock skew, hold-time violations across timing arcs, and routing congestion), the Apple //e Silicon gateware implements a **single master clock domain** driven by `CLK_114M` ($114.545\text{ MHz}$) paired with a **synchronous clock enable generator (`clocken`)**:

1. **Synchronous Clock Enable Pulses (`clocken`):**
   - A master 7-bit modulo-112 synchronous counter clocked continuously by `CLK_114M` generates single-cycle active-high clock enable strobes:
     - **`clken_14m`**: High for 1 cycle every 8 cycles of `CLK_114M` ($14.31818\text{ MHz}$, video dot rate).
     - **`clken_7m`**: High for 1 cycle every 16 cycles of `CLK_114M` ($7.15909\text{ MHz}$, 7 MHz turbo rate / double hi-res pixel shift).
     - **`clken_3m5`**: High for 1 cycle every 32 cycles of `CLK_114M` ($3.579545\text{ MHz}$, 3.5 MHz turbo rate / NTSC color burst).
     - **`clken_2m`**: High for 1 cycle every 56 cycles of `CLK_114M` ($2.04545\text{ MHz}$, double-speed rate).
     - **`clken_1m`**: High for 1 cycle every 112 cycles of `CLK_114M` ($1.022727\text{ MHz}$, standard 6502 cycle), except the 65th cycle of each scanline, which lasts 128 cycles (16 master clocks, 2.2.1.2), so a line is exactly 7296 `CLK_114M` cycles and the CPU stays locked to NTSC colour phase.
     - **`clken_q3`**: Quadrature phase strobe, asserted 28 cycles ($90^\circ$) after `clken_1m`, providing exact Apple II timing for video latching and IOU soft-switch latching.
2. **Physical 65C02 CPU Clock (`PHI2`):**
   - Driven out of FPGA SO-DIMM Pin 28 (Gowin ball `R16`, Bank 1) directly to CPU Pin 41 (`PHI2`).
   - Driven by an FPGA I/O primitive with high-speed slew rate and 8 mA drive strength, terminated with a $22\,\Omega$ series damping resistor on the mainboard to match the trace impedance to the CPU socket.
   - Generated by toggling the output register based on the selected speed mode:
     - 1.023 MHz standard: 56 cycles LOW, 56 cycles HIGH (exact 50% duty cycle, $489\text{ ns}$ pulse width); the 65th cycle of each line is 64 LOW, 64 HIGH.
     - 2.045 MHz turbo: 28 cycles LOW, 28 cycles HIGH ($244\text{ ns}$ pulse width).
     - 3.58 MHz turbo: 16 cycles LOW, 16 cycles HIGH ($140\text{ ns}$ pulse width).
     - 7.16 MHz turbo: 8 cycles LOW, 8 cycles HIGH ($70\text{ ns}$ pulse width).
3. **Glitch-Free Dynamic Speed Switching:**
   - Switching CPU speed via the F11 shortcut or software soft-switches must **never** truncate a high or low pulse. Truncating `PHI2` below the W65C02S-14 minimum high-pulse duration ($t_{PWH} \ge 62\text{ ns}$ at 3.3 V, table in 2.2.1.5) violates internal dynamic register retention and crashes the processor.
   - **Synchronous Phase Transition:** Clock switching requests are registered and held until the current `PHI2` cycle reaches its **LOW phase**. The divider reloads its new period strictly during `PHI2 = 0`, ensuring that every high phase completes its full duration without glitches or runt pulses.
4. **Automatic Cycle-Accurate I/O Slowdown:**
   - Vintage software relies on cycle counts for software delay loops, speaker clicks (`$C030`), paddle discharge timing (`$C070`), and Disk II read/write timing loops.
   - Gateware address-decoding logic snoops the CPU address bus `A[15:0]`. Whenever the CPU accesses I/O space (`$C000`–`$C0FF`) or active peripheral slot space (`$C100`–`$CFFF`), the clock generator dynamically **stretches the current `PHI2` cycle to standard 1.023 MHz timing** (112 master clocks). This also covers every address the Carbon Wing answers (5.2.5), so its CPLD only ever sees Apple-speed cycles. As soon as the instruction fetch returns to RAM/ROM space, the clock immediately resumes turbo speed.
5. **CPU Wait-State & Bus Halting (`RDY` & `BE`):**
   - **`RDY` (SO-DIMM Pin 42 / Gowin Ball `N14`):** Open-drain from the FPGA, pulled up on the mainboard via $4.7\text{ k}\Omega$ (wired-OR with Wing cards). Driven LOW by the FPGA during DDR3 cache-miss read stalls or SPI block transfers. On the W65C02S, driving `RDY` LOW during a read cycle cleanly halts the CPU internally at the end of the current phase, maintaining full static register contents indefinitely until DDR3 data is available.
   - **`BE` (SO-DIMM Pin 44 / Gowin Ball `L16`):** CPU Bus Enable. Held HIGH during normal execution. Driven LOW by the FPGA in bus-master mode (Z-80 SoftCard, 9.3; also later DMA features) to float the CPU address and data buses.

6. **Constant slot clock (`EXP_PHI0`):**
   - The FPGA drives `EXP_PHI0` (SO-DIMM 191, ball `N8`) to `J_EXP_BUS` A47: a continuous 1.023 MHz Apple `PHI0` built from `clken_1m`, including the long 65th cycle, in fixed phase with `EXP_7M` and `EXP_Q3`. It never changes with the CPU speed setting.
   - Gold and Neon Wings clock their slot `PHI0` / `PHI1` from it (5.2.3), so cards that time from `PHI0` (6522 timers, mouse and clock cards) keep Apple timing in turbo.
   - **Slot-cycle alignment:** when the CPU starts an access to a Wing-owned slot range (`$C090`–`$C0FF`, `$C100`–`$CFFF` per the slot map, 6.3.1), the clock generator holds `PHI2` low until the next `EXP_PHI0` falling edge, then runs that cycle as one full 112-clock Apple cycle in phase with `EXP_PHI0`, so the card's bus cycle and its own clock coincide. At 1.023 MHz the two are already in phase and this costs nothing; in turbo it adds up to one Apple cycle per slot access.

---

#### 2.2.4.4 PCB Layout & Routing Guidelines for Clock Nets

1. **Continuous Reference Plane:**
   - Traces for `CLK_14M318` (from `Y_OSC1` to SO-DIMM Pin 119) and `CPU_PHI2` (from SO-DIMM Pin 28 to CPU Pin 41) must be routed over an unbroken, continuous ground reference plane on the adjacent layer.
   - Under no circumstances should clock traces cross power plane splits or board cutouts. A B.Cu section references Layer 3, so it must stay over a single power island.
2. **Impedance Matching:**
   - Rev1 does not control $Z_0$: the clock lines use the 0.20 mm default width (about $67\,\Omega$). The series damping resistors below set the edge rate and absorb the reflection; keep the runs short.
   - Series damping resistors `R_CLK_DAMP` ($22\,\Omega$) and `R_PHI2_DAMP` ($22\,\Omega$) must be placed within $5\text{ mm}$ of the driver pins (`Y_OSC1` Pin 3 and SO-DIMM Pin 28).
3. **Trace Clearance & Crosstalk Prevention (3W Rule):**
   - Maintain at least $3\times$ the trace width spacing ($3W$) between clock lines and adjacent high-speed digital signals (e.g. SPI, SD card, data bus).
   - Route clock lines strictly away from analog nodes (audio filter, LT1054 charge pump, and ADC sense dividers).


---

### 2.2.5 Passive Components, Pull-Up/Pull-Down Networks & Protection Rules

Resistor and capacitor values are typical starting points. Check each against the device datasheet during schematic design.

**Pull-ups and pull-downs.** FPGA pins float while the bitstream loads, so every line that can do harm needs a defined state.

| Signal | Part | Why |
|---|---|---|
| CPU `RESB` | 10 kΩ pull-down, 1 kΩ series from the FPGA pin | Keeps the CPU in reset until the FPGA drives it high |
| CPU `BE`, `SOB` | 10 kΩ pull-up (SOB tied high) | Bus enabled, overflow input inactive |
| CPU `RDY` | 4.7 kΩ pull-up | CPU ready; open-drain from the FPGA, wired-OR with Wing cards |
| CPU `IRQB`, `NMIB` | 4.7 kΩ pull-up | Open-drain, active low; the FPGA must drive them open-drain (never push-pull high) because Wing cards pull the same nets |
| CPU `VPB`, `MLB`, `SYNC` | Leave open (SYNC to FPGA if used) | Outputs |
| SRAM `CE#` | 10 kΩ pull-up | Chip deselected, so no stray writes during configuration. `OE#` and `WE#` have no pull-up: with `CE#` high they cannot do anything |
| SPI `CS` (FPGA to ESP32) | 10 kΩ pull-up to ESP32 3.3V | Keeps CS inactive (high) while main rail is off; ESP32 slave driver stays uninitialized until `FPGA_DONE` is high (12.2) |
| SPI `COPPER_IRQ` | none; FPGA input uses its internal pull-down (`PULL_MODE=DOWN`) | Defined idle level while the ESP32 pin floats during reset |
| SPI `SCK`, `MOSI`, `MISO` | 22–33 Ω series, near the driver | Edge control |
| I2C SDA/SCL (DS3231 RTC) | 4.7 kΩ pull-up to 3.3 V | One pair for all devices |
| microSD `CMD`, `D0`-`D3` | 10 kΩ pull-up | Required by the SD interface: Espressif requires 10 kΩ on CMD and DAT0-DAT3, including `D1` and `D2`, which are unused in 1-bit mode; card-detect uses the ESP32 internal pull-up |
| Front buttons MENU, CAPTURE | none; ESP32 internal pull-up enabled in firmware | Static inputs; the 100 nF debounce cap stays |
| ESP32 EN | 10 kΩ pull-up to 3.3 V, 1 µF to GND | Clean power-on reset |
| ESP32 strapping pins | GPIO 0: button to ground (internal pull-up holds it high at boot). GPIO 45: unconnected on Rev 1 (leave floating input, module strapping default applies). GPIO 46: LED to ground. GPIO 3: unconnected | Each strapping pin sits at its required boot level |
| Unused inputs | FPGA/CPU: tied to 3.3 V or GND. Unconnected ESP32 pins: plain inputs with internal pull-down enabled in firmware | Avoids floating inputs |

**Decoupling and bulk capacitors.**
- 100 nF ceramic at every power pin of every IC, placed close to the pin.
- Bulk: 22 µF near the 5 V entry and the SO-DIMM 5 V pins, 10 µF near the 3.3 V regulator or module 3.3 V pins, and 10 µF plus 100 nF at the ESP32 module's 3V3 pin.
- SRAM: 100 nF per VDD/VSS pair.
- Fixed-oscillator pads: 100 nF each.

**Input protection.** Rev 1 has ESD protection on the HDMI, USB-C, and Port 2 USB-C connectors, and Port 2 USB host 5 V power is protected by the TPS2051C current-limiting switch (`U17`).

**Buttons** (the scheme and gestures are in FR6.5):

| Button | Connects to |
|---|---|
| RESET | FPGA Bank 4 pin 163 (Ball `T2`, 🟨 1.5 V), with the FPGA's internal pull-up enabled (the SO-DIMM has no 1.5 V supply pin, so there is no external pull-up) and the button to ground; the FPGA debounces and times the press. Never wired straight to the CPU |
| MENU | ESP32 GPIO 16, internal pull-up, to ground |
| CAPTURE | ESP32 GPIO 15, internal pull-up, to ground |

The mainboard also has development buttons BOOT (GPIO 0) and EN (reset) for the ESP32 module, not on the front edge, with a 10 kΩ pull-up and 1 µF capacitor on EN (the values on the DevKitC-1 schematic); GPIO 0 relies on its internal pull-up.

> [!IMPORTANT]
> **Rev 1: the four FPGA LEDs (`LED_RUN`, `LED_DRV1`, `LED_DRV2`, `LED_TURBO`) are no longer used.** Their FPGA pins share I/O blocks with DDR3 pins, and DDR3 takes priority, so the gateware does not drive them (PRD 4.1.4 erratum, PRD 17.2 decision 28). The parts stay on the board, unused; the status they would show was to go on the OSD, which is now a non-goal (19.2 item 10), so it is reported in the Web UI and console only.

**Status LEDs.** The FPGA-driven ones (CPU run, Drive 1, Drive 2, Turbo) are driven from 1.5 V Bank 4 and Bank 6 pins through MMBT3904 NPN transistors: low-side switches with the LED anodes on `+5V_MAIN` for Run and the two drive LEDs (the white emitter needs the headroom), and a data inverter with a 5 V pull-up for the Turbo NeoPixel (§3.4.3 & §4.1.4), freeing 3.3 V pins for general-purpose expansion. The rest run from their own pins through a 220 Ω–1 kΩ series resistor (`LED_PWR` from `+5V_MAIN`, the Status NeoPixel `LED2` from an ESP32 GPIO through an inverting NPN stage (`R14`, `Q11`, `R85`)). `LED_DONE` is not hung on the DONE pin: the SOM pulls DONE up with only 4.7 kΩ, so an LED load would clamp it near 2 V, below the ESP32's 2.48 V input-high threshold. Instead DONE drives an MMBT3904 (`Q10`) through 47 kΩ (`R76`, about 50 µA), which sinks the LED from `+5V_MAIN` through 1 kΩ (`R8`, about 3 mA); `DONE` and `READY` have their own dedicated lines:

| LED | Meaning |
|---|---|
| Power (green, panel-mounted) | 5 V present |
| FPGA done (amber) | Bitstream configured |
| CPU run (white) | System out of reset |
| Drive 1, Drive 2 (amber) | Disk activity, like the real Disk II LED |
| Turbo (NeoPixel) | Colour shows the CPU speed: off at 1 MHz, green 2 MHz, amber 3.58 MHz, red 7.16 MHz |
| Status (RGB NeoPixel, `STATUS_LED` / `LED2`) | ESP32 status: main rail off, loading, running, fault blink codes (FR6.4) |

**Test and debug points.**
- The Gowin JTAG header (4.2).
- Test points in the schematic (`TP1`, `TP3`-`TP20`): the rails (`+5V_MAIN`, `+3V3_ESP`, `+3V3_FPGA`, `GND`) and the hard-to-reach signals `PHI2`, `RESB`, `SYNC`, `RDY`, `MLB`, `VPB` (CPU pins are inside the PLCC socket), the four SPI lines, `COPPER_IRQ`, the 14.318 MHz clock, `FPGA_DONE`, `FPGA_RECONFIG_N` and `FPGA_READY`. **Rev1:** 15 of the 19 are fitted as 1.5 mm top-side copper pads (`TP11` is 1.0 mm), each a short stub off its net with the signal name in the part value and no BOM entry: `TP1` GND (the mounting holes are also GND, so a second GND test point was dropped); `TP3` `+5V_MAIN`; `TP4` `+3V3_ESP`; `TP5` `+3V3_FPGA`; `TP6` `FPGA_RECONFIG_N`; `TP7` `FPGA_DONE`; `TP8`-`TP11` `SPI_SCK`, `SPI_MOSI`, `SPI_MISO`, `SPI_CS`; `TP12` `COPPER_IRQ`; `TP13` `PHI2`; `TP14` `CLK_14M318`; `TP16` `RDY`; `TP17` `RESB`. The other four (`TP15` `SYNC`, `TP18` `FPGA_READY`, `TP19` `MLB`, `TP20` `VPB`) and `J_STATUS1` stay schematic-only (not on the board): probe `MLB`/`VPB` at the CPU socket pins, and `SYNC` and `FPGA_READY` at their driver pins.
- The mainboard's USB-C port (through the CH340C USB-UART bridge, UART0) is the ESP32's console and flashing connection; the ESP32 native USB pins (GPIO 19/20) connect directly to Port 2 USB-C (`J11`) for the USB OTG host interface.

