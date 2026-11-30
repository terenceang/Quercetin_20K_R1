# 4. FPGA SOM, Pinout & JTAG

> Part of the Q2e PRD, see [index](00-index.md).


## 4.1 Sipeed Tang Primer 20K SOM, SO-DIMM Pinout & Silicon I/O Allocation
The Sipeed datasheet (`Documents/Datasheets`) lists 103 user I/O on the SO-DIMM, including 8 input-only 1.5 V I/O, 4 JTAG I/O and 1 reset I/O; counting the pins in the SOM schematic gives 104 candidates. After removing JTAG and the configuration and boot pins, **81 safe 3.3 V I/O pins remain** on the SO-DIMM edge, alongside **8 1.5 V pins** in Bank 4 and Bank 6 (§4.1.4). This assumes a custom mainboard that takes them from the SO-DIMM edge connector, not the Dock. All used primary system banks run at 3.3 V, and the pins are assigned in §4.1.2.

| Group | Pins | Voltage |
|---|:---:|:---:|
| CPU/SRAM address A0–A15 (bidirectional at the FPGA, for future DMA) + A16 bank select and `SRAM_A12` language-card remap (FPGA out) | 18 | 3.3 V |
| Data bus D0–D7 | 8 | 3.3 V |
| CPU control: PHI2 out, R/W, RES, RDY, IRQ, NMI, SYNC, BE | 8 | 3.3 V |
| SRAM CE, OE, WE | 3 | 3.3 V |
| HDMI (4 TMDS pairs; HPD is on the 1.5 V bank, CEC & DDC omitted) | 8 | 3.3 V |
| SPI to Copper (SCK, MOSI, MISO, CS, IRQ) | 5 | 3.3 V |
| Disk II / SmartPort signals, routed to `J_EXP_BUS` (PH0–3, /WREQ, /ENABLE for 2 drives, RD, WR, WPROT, buffer enable) | 11 | 3.3 V |
| 14.31818 MHz master clock in (left PLL reference, pin 119; see 4.1.2) | 1 | 3.3 V |
| Gold Wing dedicated bus lines (EXP_7M, EXP_Q3, EXP_PHI0, EXP_IOSTROBE_N, EXP_INH_N; see §4.1.3 & §5.2.3) | 5 | 3.3 V |
| Carbon Wing serial link (`WING_TX`, `WING_RX`; see §4.1.3 & §5.2.5) | 2 | 3.3 V |
| Wing ID I²C bus (`WING_SDA`, `WING_SCL`; see §4.1.3 & §5.2.8) | 2 | 3.3 V |
| Audio I²S to PCM5102A (`I2S_BCK`, `I2S_LRCK`, `I2S_DIN`; see §4.1.5) | 3 | 3.3 V |
| General-purpose 3.3 V spare pins (7: 5 remaining HDMI RF guard + 2 debug UART; see §4.1.3) | 7 | 3.3 V |
| **Total 3.3 V safe user I/O on SO-DIMM** | **81** | **3.3 V** |
| Status LEDs (CPU run, Drive 1, Drive 2, and the Turbo NeoPixel data line) driven via NPN transistor bases (see §4.1.4); pin 169 is spare and unconnected | 5 | 🟨 1.5 V |
| HDMI Hot Plug Detect, inverted by NPN `Q_HPD` (`HPD_N`, pin 165, Bank 4; see §3.1.3 & §4.1.4) | 1 | 🟨 1.5 V |
| RESET button (the FPGA times the press: short = warm, 2 s = cold; pin 163, Bank 4) | 1 | 🟨 1.5 V |
| 1.5 V spare pin (`J_EXP1V5` is DNP, not on the board; see §4.1.4) | 1 | 🟨 1.5 V |
| **Total 1.5 V user I/O on SO-DIMM** | **8** | **🟨 1.5 V** |

Slots 2, 3, 4, 6 and 7 (and 5 in rev2) are implemented inside the FPGA, so no external slot connector pins are needed in rev1.

### 4.1.1 How the pin plan was made, and what to check

- **Source:** the SO-DIMM pin numbers and FPGA balls come from the Sipeed SOM schematic (`Documents/Datasheets/Tang_Primer_20K_SOM-3961_Schematic.pdf`, the "204P SODIMM golden finger" block). The text was read from the PDF and **checked the pins used here against the rendered schematic image** (pins 27-70, 73-131, 135-177 and 175-200). The FPGA ball is the reliable key: a few labels in the Sipeed sheet carry a wrong I/O name next to the right ball (for example pin 52 reads `IOT4A/K14` where the Dock sheet says `IOT30A/K14`). The function flags (global clock, PLL pin) come from the FPGA symbol in the same schematic.
- **Bank voltages (from the schematic):** banks 0, 1 and 7 run at 3.3 V by default (`VCCO0&1`, `VCCO7` from +3V3 through R5 and R9), and the schematic shows `VCCO2` and `VCCO3` tied to +3V3. Banks 4 and 6 (pins 163–171 in Bank 4, pins 157–160 in Bank 6) operate strictly at 1.5 V, tied to the on-module DDR3 rail. Every primary system signal (CPU, SRAM, HDMI, SPI, Clocks, Disk II, Gold Wing) sits in a 3.3 V bank.
- **On-module peripherals do not conflict:** the module's microSD slot, SPI LCD, SPI flash and 27 MHz oscillator use FPGA balls (for example R14, N10, M8, M10, N11, M7, H11, L10) that are **not** on the SO-DIMM connector.
- **The module's own microSD slot is wired to the FPGA, not to the ESP32.** From the SOM schematic: the Molex 1040310811 socket (J2) connects CLK, CMD, DAT0-DAT3 and card-detect to FPGA balls N10, R14, M8, M7, M10, N11 and D15 (4-bit capable, 10 kOhm pull-ups, 3.3 V banks), and these balls are not on the SO-DIMM edge, so they cost none of the 81 pins. The iBOM file (`Documents/Datasheets/Tang_Primer_20K_3690_ibom.html`) puts J2 on the module's **bottom** side near one short end, with a body of about 13.7 x 16.3 mm. In a SO-DIMM socket the bottom side faces the mainboard, so the mainboard needs a **keep-out with no parts under J2 and enough socket standoff to slide a card in**; check this against the module's 3D model before layout. The slot is unused in rev1 and becomes a raw ProDOS hard disk in rev2 (FR3.4).
- **Counts:** 104 candidate I/O balls reach the connector. Not used for primary 3.3 V system signals: 8 are 1.5 V I/O pins (pins 157, 158, 159, 160, 163, 165, 169, 171) used for transistor-switched status LEDs, the RESET button input, the transistor-inverted HDMI HPD input, the `J_EXP1V5` test footprint and one unconnected spare (§4.1.4); 4 are JTAG (143, 147, 149, 153); 9 have a configuration or boot function (RECONFIG_N 96, READY 98, DONE 136, FASTRD/D3 183, SI/D2 15, SSPI_CS_N/D0 181, SCLK 135, DIN 45, DOUT 47). That leaves **81 safe 3.3 V I/O pins**: 62 for core system signals, 5 dedicated to the Gold Wing bus (`EXP_7M`, `EXP_Q3`, `EXP_PHI0`, `EXP_IOSTROBE_N`, `EXP_INH_N`), 2 for the Carbon Wing serial link (`WING_TX`, `WING_RX`), 2 for the Wing ID I²C bus (`WING_SDA`, `WING_SCL`), 3 for the PCM5102A I²S bus (`I2S_BCK`, `I2S_LRCK`, `I2S_DIN`; §4.1.5), and 7 general-purpose spare pins, of which 5 (59, 63, 65, 67, 69) are held static as the remaining HDMI RF guard and 2 (1, 11) are reserved for the module debug UART (§4.1.3).
- **Special pins used as board signals, not counted in the 81:** 96 (`RECONFIG_N`) to the ESP32 (GPIO 41, menu entry "Reload FPGA") (probe it at ESP32 module pin 34); pin 15 is not used: it is ball T10 (`IOR35B/D2`), a dual-purpose configuration pin that the module wires to its reset net `FPGA_RST`. It is an ordinary I/O after configuration and does not hardware-reset the FPGA (the only hardware reconfigure is `RECONFIG_N`), but it is skipped so nothing disturbs configuration, and the RESET button uses 1.5 V pin 163 in Bank 4 instead (checked against the SOM schematic), 136 (`DONE`) to an ESP32 input and an LED, 98 (`READY`) to an optional LED, 143/147/149/153 to a JTAG header, and 1/11 are the module's debug UART (`T13`/`M11`, also on the SOM's own JTAG & UART connector J1 pins 6/7). Both are **reserved and not used** (`FPGA_DBG_RX` on pin 1, `FPGA_DBG_TX` on pin 11; table in 4.1.3): the gateware leaves them as inputs and no board signal is ever assigned to them, so a cable on SOM J1 cannot fight a board net. Pins 1, 11 and 15 are not candidates for any signal.
- **Pins 1/11 provenance (verified against `docs/Tang_Primer_20K_SOM-3961_Schematic.png`, SOM-3691 Rev 1.2):** Gowin defines T13/M11 as ordinary Bank-2 user I/O; no UART or download function exists in the silicon. The debug-UART role is Sipeed module wiring: the SOM carries no USB-to-UART/JTAG bridge chip (module ICs are only the GW2A, DDR3, W25Q128 flash, 27 MHz oscillator and power bucks — there is no USB connector on the module), and `J1` is a passive breakout whose pins 6/7 (`FPGA_RXO`/`FPGA_TXO`) are the same T13/M11 balls. The `BL616_*` net names on the SOM sheet route to the golden finger for the Sipeed Dock's BL616 (Dock-side), not an on-module chip. Nothing on the module drives T13/M11 at power-up; contention is only possible if a UART adapter is plugged into `J1` while the board runs. The "do not assign" rule is therefore design-conservative, not a hardware requirement; any future reassignment should add a `J1` silkscreen note and 22–33 Ω series resistors.
- **Clock pins:** only `CLK_14M318` needs a mainboard pin (pin 119, `LPLL1_T_in`, the left PLL reference). The 27 MHz HDMI clock comes from the module's own oscillator (ball H11), which is not on the SO-DIMM, and audio needs no clock input, so global-clock pin 81 (`RPLL1_T_in`) serves as D4 and pin 148 (`GCLKT_7`) serves as `ENABLE1_N`. PLL feedback pins 113 and 115 (A9, A10) are used as plain I/O, which is fine while the PLL uses internal feedback.
- **Differential pairs:** many pins are halves of LVDS pairs. They work as ordinary single-ended 3.3 V I/O when used separately (as the Dock does for its LVDS_RX pins), except the HDMI pairs, which are true differential outputs.
- **CST check (done):** all used signals (and the spare and guard pins) were put through Gowin EDA 1.9.12 place and route with a CST generated from `Code/RTL/tools/pins.csv` (`Code/RTL/src/q2e.cst`, `Code/RTL/src/pin_check_all.cst`). Every ball is legal for its signal, there is no bank voltage conflict (Bank 6 and Bank 4 hold only LVCMOS15; the rest LVCMOS33), the TMDS pairs resolve to the N balls listed here, and no used signal sits on an HDMI guard pin. Bank 7 is full (16 of 16: A7–A10, Disk II 6, Gold Wing 3, Carbon Wing 2, master clock 1). The 2026-10 routing remap moved signals between balls of the same set, and the later SPI move put `SPI_MISO` and `COPPER_IRQ` on G11/H12 and `WING_SDA`/`WING_SCL` on L9/M6, so rerun the Gowin pin check (`tools/run_pin_check_all.tcl`) before trusting this paragraph for the new map. The master clock pin (C12) is a PLL input, not a global clock pin, so it must feed the PLL (`LPLL1_T_in`).
- **DDR3 I/O-block sharing (missed in the pin plan, found 2026-10-31):** the CST check above used a pin-only stub, without the DDR3 controller. With the DDR3 IP in the design, the four LED outputs are rejected because each shares an I/O logic block with a DDR3 command or address pin (4.1.4 erratum). Inputs on such pins (`SW_RESET`, `HPD_N`) are fine.
- **Pending checks:** confirm the bus timing in place-and-route; confirm the 3.3 V level of banks 2 and 3 and the 1.5 V level of Banks 4 and 6 on a built module, and that the module really allows LVCMOS15 outputs on pins 157-160.

### 4.1.2 SO-DIMM Pin Plan

**CPU bus and SRAM (36 pins; banks 0, 1, 2, 3 and 7)**

| Signal | Dir | SO-DIMM pin | Ball | Bank |
|---|---|---|---|---|
| D0 | bi | 73 | M15 | 1 |
| D1 | bi | 75 | M14 | 1 |
| D2 | bi | 77 | F13 | 0 |
| D3 | bi | 79 | G12 | 0 |
| D4 | bi | 81 | T15 | 2 |
| D5 | bi | 83 | J16 | 0 |
| D6 | bi | 85 | J14 | 0 |
| D7 | bi | 89 | G14 | 0 |
| PHI2 | out | 28 | R16 | 1 |
| RWB | in/out | 46 | L14 | 1 |
| RESB | out | 34 | P16 | 1 |
| RDY | out | 42 | N14 | 1 |
| IRQB | out | 40 | N16 | 1 |
| NMIB | out | 30 | P15 | 1 |
| SYNC | in | 36 | N15 | 1 |
| BE | out | 44 | L16 | 1 |
| A0 | bi (output only in bus-master mode) | 97 | F16 | 0 |
| A1 | bi (output only in bus-master mode) | 41 | P8 | 3 |
| A2 | bi (output only in bus-master mode) | 39 | T8 | 3 |
| A3 | bi (output only in bus-master mode) | 35 | R8 | 3 |
| A4 | bi (output only in bus-master mode) | 33 | T7 | 3 |
| A5 | bi (output only in bus-master mode) | 29 | P6 | 3 |
| A6 | bi (output only in bus-master mode) | 27 | T6 | 3 |
| A7 | bi (output only in bus-master mode) | 107 | A15 | 7 |
| A8 | bi (output only in bus-master mode) | 109 | B14 | 7 |
| A9 | bi (output only in bus-master mode) | 113 | A14 | 7 |
| A10 | bi (output only in bus-master mode) | 115 | B13 | 7 |
| A11 | bi (output only in bus-master mode) | 74 | L13 | 1 |
| A12 | bi (output only in bus-master mode) | 76 | K11 | 1 |
| A13 | bi (output only in bus-master mode) | 78 | K12 | 1 |
| A14 | bi (output only in bus-master mode) | 80 | K13 | 1 |
| A15 | bi (output only in bus-master mode) | 84 | H13 | 0 |
| A16 | out | 101 | E15 | 1 |
| SRAM_A12 | out | 154 | J11 | 1 |
| SRAM_CE | out | 91 | G15 | 0 |
| SRAM_OE | out | 103 | D14 | 1 |
| SRAM_WE | out | 95 | F14 | 0 |

Notes: the address pins are inputs, except in bus-master mode (Z-80 SoftCard, 9.3), when the FPGA drives them with `BE` LOW; `RWB` is then an output too. `IRQB`, `NMIB` and `RDY` are open-drain outputs because Wing cards pull the same nets. `RESB` goes through a 1 kΩ series resistor (2.2.1.3). `SRAM_WE` is shaped by the FPGA (2.2.2.3). A16 is the output that selects main or aux. `SRAM_A12` drives SRAM address bit 12 (on SRAM pin 15, the CPU `A12` net no longer reaches the SRAM): it is `A12 xor (Dxxx and BANK1)`, the Apple //e MMU's `MA12` remap that stores language-card Bank 1 at physical `$C000`–`$CFFF` (2.2.1.4, 6.3). It is combinational from the `A12` input (`K11`, same bank) and also driven in bus-master mode. The bus pins were assigned for PCB routing, not by bank: the SO-DIMM is between the CPU (left) and `J_EXP_BUS` (right), so A1–A6 and the CPU control lines sit at the left end of the connector (pins 27–46, nearest the CPU's left-side pins), the data bus is on the odd row next to them (73–89), A11–A15 on the even row (74–84), A7–A10 and the SRAM controls further right (91–115), and the Disk II and Gold Wing lines at the right end (121–200, nearest `J_EXP_BUS`). The order on `J_EXP_BUS` follows the same left-to-right order (§5.2.3). The SRAM address pins are scrambled to match (2.2.2): a 6502 address bit does not drive the SRAM pin of the same number, which is harmless for a RAM.

**HDMI (9 pins; banks 0 and 1), TMDS balls match Sipeed Dock**

| Signal | SO-DIMM pins (P / N) | Balls (P / N) | Bank | Notes |
|---|---|---|---|---|
| TMDS data 0 | 64 / 62 | H14 / H16 | 0 | True differential pair |
| TMDS data 1 | 58 / 56 | J15 / K16 | 0 | True differential pair |
| TMDS data 2 | 52 / 50 | K14 / K15 | 1 | True differential pair |
| TMDS clock | 68 / 70 | G16 / H15 | 0 | True differential pair |
| HPD_N | 165 | T3 | 4 | Hot Plug Detect, inverted (1.5 V bank, via NPN `Q_HPD`; §3.1.3). Pin 154 / `J11` is now `SRAM_A12` |

*Note on CEC and DDC Removal:* Both CEC (Consumer Electronics Control on SO-DIMM pin 152 / ball `L12`) and DDC (I2C EDID on SO-DIMM pins 67 and 69) have been omitted from the HDMI interface. Modern displays automatically wake from standby when a valid pixel clock / TMDS activity is detected, and enter low-power standby when the signal stops, rendering CEC standby signaling redundant. The video engine transmits standard CEA-861 VIC 2 ($720 \times 480\text{p} @ 59.94\text{ Hz}$) unconditionally upon sensing HPD HIGH. Eliminating CEC and DDC frees SO-DIMM pin 152 (now `EXP_IOSTROBE_N`, §4.1.3) and leaves SO-DIMM pins 67 and 69 unrouted opposite TMDS Clock to complete an unbroken 8-pin continuous RF guard shield (pins 51, 53, 57, 59, 63, 65, 67, 69) directly facing the 4 TMDS pairs.

**Disk II / SmartPort signals (11 pins; banks 0, 3 and 7; routed to `J_EXP_BUS`)**

| Signal | Dir | SO-DIMM pin | Ball |
|---|---|---|---|
| PHASE0 (drive pin 2) | out | 131 | A11 |
| PHASE1 (pin 4) | out | 130 | E16 |
| PHASE2 (pin 6) | out | 132 | F15 |
| PHASE3 (pin 8) | out | 140 | D16 |
| /WREQ (pin 10) | out | 146 | C9 |
| /ENABLE drive 1 (pin 14) | out | 148 | A9 |
| /ENABLE drive 2 (pin 14, second connector) | out | 180 | D11 |
| WR write data (pin 18) | out | 182 | D10 |
| Buffer output enable | out | 200 | L8 |
| RD read data (pin 16) | in_pu | 186 | E10 |
| WPROT (pin 20) | in_pu | 142 | E14 |

These pins reach the optional Iron Wing through the shared `J_EXP_BUS` PCIe x8 connector (§5.1.1); the mainboard has no separate Disk II header. All buffers, 3.3 V↔5 V level shifters, pull-up and pull-down resistors, series damping, $\pm 12\text{ V}$ power switching, and ESD protection are implemented on the Wings side (the FPGA provides internal pull-ups on `RDDATA`, `WPROT`, `EXP_INH_N`, and `WING_RX` when no Wing is fitted).

**Clock (1 pin)**

| Signal | SO-DIMM pin | Ball | Special function |
|---|---|---|---|
| 14.31818 MHz master | 119 | C12 | `LPLL1_T_in` (left PLL reference) |

**Copper link (5 pins; banks 0 and 3)**

| Signal | Dir | SO-DIMM pin | Ball |
|---|---|---|---|
| SPI CS (to ESP32) | out | 86 | J12 |
| SPI MOSI | out | 192 | R7 |
| SPI MISO | in | 92 | G11 |
| SPI SCK | out | 194 | P7 |
| `COPPER_IRQ`: ready/attention from Copper (12.2) | in | 90 | H12 |

`SPI_CS` sits at pin 86 (nearer the ESP32, clustered with `SPI_MISO` on pin 92 and `COPPER_IRQ` on pin 90). `SPI_MOSI` and `SPI_SCK` remain at the right end (192, 194). `SPI_MISO` and `COPPER_IRQ` were moved to pins 92 and 90, nearer the ESP32, which cuts their routes from about 93 and 83 mm (9 and 2 vias) to about 60 and 51 mm (3 and 2 vias). Moving `SPI_CS` to pin 86 cuts its route from about 90 mm to about 45 mm (2 vias to 1). The freed pin 191 now carries `EXP_PHI0` on the right end nearer `J_EXP_BUS`. The freed pins 193 and 198 now carry the Wing ID I²C bus (`WING_SDA` and `WING_SCL` on `J_EXP_BUS` A48/A49, §4.1.3 & §5.2.8).

Schematic net names for the pins in this chapter differ in a few places. The pins are the same. `PHI2`, `RESB`, `SPI_MOSI` and `SPI_SCK` are `PHI2_F`, `RESB_F`, `SPI_MOSI_F` and `SPI_SCK_F` on the FPGA side of the series resistors. `SRAM_CE`, `SRAM_OE` and `SRAM_WE` are `SRAM_CE_N`, `SRAM_OE_N` and `SRAM_WE_N`. `WREQ`, `ENABLE1` and `ENABLE2` are `WREQ_N`, `ENABLE1_N` and `ENABLE2_N`, and `LED_TURBO` is `LED_TRB_B` (the transistor base).

### 4.1.3 Dedicated Gold Wing Bus Lines, Carbon Wing Link & 3.3 V Spare Pins

With system status LEDs and `SW_RESET` migrated to the 1.5 V domain (§4.1.4), debug strobes eliminated, and HDMI CEC and DDC removed, the Gold Wing expansion bus receives **5 dedicated 3.3 V FPGA pins** directly routed to `J_EXP_BUS` (eliminating the need for pin sharing or $0\,\Omega$ jumper stuffing options), two pins for the Carbon Wing serial link, and two pins for the Wing ID I²C bus, while leaving **10 general-purpose 3.3 V pins** (3 are used by the PCM5102A I²S bus in §4.1.5, 5 are held static as the remaining HDMI RF guard and 2 are reserved for the module debug UART, below). The 11 Disk II / SmartPort signals (§4.1.2) are routed to `J_EXP_BUS` as well, so every Wing uses that one connector.

**Dedicated Gold Wing Bus Pins (Direct to `J_EXP_BUS`, §5.2.3):**

| Signal | Dir | SO-DIMM pin | Ball | Bank | Voltage | Description & Function |
|---|:---:|:---:|:---:|:---:|:---:|---|
| `EXP_7M` | out | 125 | C11 | 7 | 3.3 V | Dedicated 7.16 MHz Apple II master reference clock |
| `EXP_Q3` | out | 129 | B11 | 7 | 3.3 V | Dedicated 2.0 MHz asymmetric auxiliary clock |
| `EXP_PHI0` | out | 191 | N8 | 3 | 3.3 V | Constant 1.023 MHz Apple `PHI0` for slot cards, phase-locked to `EXP_7M` / `EXP_Q3`; never turbo (5.2.3, 2.2.4.3) |
| `EXP_IOSTROBE_N` | out | 152 | L12 | 1 | 3.3 V | Active-low Wing cycle enable & shared `$C800`–`$CFFF` ROM select strobe (6.3.1, 5.2.3) |
| `EXP_INH_N` | in_pu | 176 | F10 | 7 | 3.3 V | Dedicated Memory Inhibit input from slot cards (internal FPGA pull-up; wired-OR open-drain) |

Other Gold Wing bus signals require no extra dedicated pins: `A0..A15`, `D0..D7`, `RWB`, `PHI2`, `/RES`, `/IRQ`, `/NMI`, and `/RDY` tap directly into the main CPU bus nets (`/IRQ`, `/NMI`, `/RDY` are open-drain, wired-OR). Dedicated system LEDs: `LED_DONE` (SO-DIMM 136, FPGA configured), `LED_PWR` (+5V rail), and `LED_READY` (ESP32 GPIO 17) per §3.4.3.

**Carbon Wing Serial Link (Direct to `J_EXP_BUS` pins B33 and B34, §5.2.5):**

| Signal | Dir | SO-DIMM pin | Ball | Bank | Voltage | Description & Function |
|---|:---:|:---:|:---:|:---:|:---:|---|
| `WING_TX` | out | 121 | B12 | 7 | 3.3 V | FPGA to Carbon Wing serial data, 1 Mbaud 8N1 (12.4) |
| `WING_RX` | in_pu | 123 | A12 | 7 | 3.3 V | Carbon Wing to FPGA serial data, 1 Mbaud 8N1, internal FPGA pull-up (12.4) |

**Wing ID I²C Bus (Direct to `J_EXP_BUS` pins A48 and A49, §5.2.8):**

| Signal | Dir | SO-DIMM pin | Ball | Bank | Voltage | Description & Function |
|---|:---:|:---:|:---:|:---:|:---:|---|
| `WING_SDA` | od | 193 | L9 | 3 | 3.3 V | Wing ID I²C data, open drain, 4.7 kΩ pull-up `R74` to `+3V3_FPGA` |
| `WING_SCL` | od | 198 | M6 | 3 | 3.3 V | Wing ID I²C clock (100 kHz), open drain, 4.7 kΩ pull-up `R75` to `+3V3_FPGA` |

**Reserved: module debug UART (SOM `J1` pins 6 and 7, §4.2.1), not used by the mainboard or gateware:**

| Signal | Dir | SO-DIMM pin | Ball | Bank | Voltage | Description & Function |
|---|:---:|:---:|:---:|:---:|:---:|---|
| `FPGA_DBG_RX` | reserved | 1 | T13 | 2 | 3.3 V | Module debug UART receive, from SOM `J1` pin 6 (`FPGA_RXO`); do not use (net only reaches the DNP `J_STATUS1` pin 1) |
| `FPGA_DBG_TX` | reserved | 11 | M11 | 2 | 3.3 V | Module debug UART transmit, to SOM `J1` pin 7 (`FPGA_TXO`); do not use, not routed |

**Pin rules for the Wings:** the address and data bus pins (4.1.2) are not changed by any Wing, and Wings only tap those nets as in 5.2.3 item 7. SO-DIMM pins 51, 53 and 57 carry the PCM5102A I²S bus (`I2S_BCK` on 51, `I2S_DIN` on 53, `I2S_LRCK` on 57) and are a controlled deviation from the static HDMI guard; pins 59, 63, 65, 67 and 69 remain the static HDMI RF guard opposite the TMDS pairs and must not be assigned, driven or toggled. The free spares are 1 and 11 (the module debug UART).

**General-Purpose 3.3 V Pins (15 pins: 2 used by the Carbon Wing, 2 used by the Wing ID I²C bus, 1 used as `EXP_PHI0`, 3 used by the PCM5102A I²S bus, 2 reserved for the module debug UART, 5 held static as the remaining HDMI RF guard; none free):**

| Signal Name | SO-DIMM pin | Ball | Bank | Voltage | Special Capability / Notes |
|---|:---:|:---:|:---:|:---:|---|
| `I2S_BCK` | 51 | P11 | 2 | 3.3 V | PCM5102A I²S bit clock; 22 Ω series at J6; controlled deviation from the static HDMI guard (§4.1.5) |
| `I2S_DIN` | 53 | T11 | 2 | 3.3 V | PCM5102A I²S data; 22 Ω series at J6; controlled deviation (§4.1.5) |
| `I2S_LRCK` | 57 | R11 | 2 | 3.3 V | PCM5102A I²S word clock; 22 Ω series at J6; controlled deviation (§4.1.5) |
| `SPARE_3V3_3` | 59 | T12 | 2 | 3.3 V | Static RF guard shield opposite TMDS Data 1+ |
| `SPARE_3V3_4` | 63 | R12 | 2 | 3.3 V | Static RF guard shield opposite TMDS Data 0- |
| `SPARE_3V3_5` | 65 | P13 | 2 | 3.3 V | Static RF guard shield opposite TMDS Data 0+ |
| `SPARE_3V3_6` | 67 | R13 | 2 | 3.3 V | Static RF guard shield opposite TMDS Clock- (unrouted for pristine differential pairs) |
| `SPARE_3V3_7` | 69 | T14 | 2 | 3.3 V | Static RF guard shield opposite TMDS Clock+ (unrouted for pristine differential pairs) |
| `SPARE_3V3_8` | 121| B12 | 7 | 3.3 V | Used: `WING_TX` (Carbon Wing serial out) |
| `SPARE_3V3_9` | 123| A12 | 7 | 3.3 V | Used: `WING_RX` (Carbon Wing serial in) |
| `SPARE_3V3_10`| 1  | T13 | 2 | 3.3 V | Reserved, do not use: `FPGA_DBG_RX` (module debug UART receive, SOM J1 pin 6) |
| `SPARE_3V3_11`| 193 | L9 | 3 | 3.3 V | Used: `WING_SDA` (Wing ID I²C data) |
| `SPARE_3V3_12`| 198 | M6 | 3 | 3.3 V | Used: `WING_SCL` (Wing ID I²C clock) |
| `SPARE_3V3_13`| 191 | N8 | 3 | 3.3 V | Used: `EXP_PHI0` (constant slot clock, `J_EXP_BUS` A47) |
| `SPARE_3V3_14`| 11 | M11 | 2 | 3.3 V | Reserved, do not use: `FPGA_DBG_TX` (module debug UART transmit, SOM J1 pin 7); not routed |

> [!NOTE]
> **Candidate FPGA Pins for Future Expansion Bus Video (`SERO`, `14M`, `HSYNC`, `VSYNC`, `MODE0`, `MODE1`):**
> To support the Argon Wing (analog CRT / RGB / composite video out, §5.2.6), 6 signals must be routed to `J_EXP_BUS`:
> - `SERO` (raw serialized video bitstream)
> - `14M` (14.31818 MHz master pixel clock)
> - `HSYNC` (horizontal sync)
> - `VSYNC` (vertical sync)
> - `MODE0`, `MODE1` (2-bit display mode state)
>
> In rev1, all 81 safe 3.3 V pins are assigned. For rev2/future revisions, these 6 signals can be sourced by reallocating pins from the 5 remaining static HDMI RF guard pins (`SPARE_3V3_3`..`SPARE_3V3_7` on balls T12, R12, P13, R13, T14) plus 1 additional pin (e.g. from the debug UART or Bank 2/3), then routing them to Side A ground pins (`A13`–`A18`) on `J_EXP_BUS`.

### 4.1.4 🟨 1.5 V Status LED Drivers, RESET Button & 1.5 V Spare Pins

The 8 pins in FPGA Banks 4 and 6 (pins 157-160 are in Bank 6, pins 163-171 in Bank 4) operate strictly in the **🟨 1.5 V I/O domain** (`VCCO4` and `VCCO6` tied to the SOM's on-board DDR3 +1.5V rail).

To preserve the 3.3 V pin budget for expansion and slot interfacing, both the system status LEDs and the master `SW_RESET` button are assigned to the 1.5 V domain:

1. **Status LEDs (Bank 4 and Bank 6 outputs via NPN transistors), not used on Rev 1:** the pins clash with DDR3 (erratum below, decision 28), so the LEDs stay dark. Standard SMD LEDs (Amber $V_F \approx 2.0\text{ V}$, White $V_F \approx 2.9\text{ V}$) require $V_F > 1.5\text{ V}$ and cannot be driven directly by 1.5 V outputs. Each 1.5 V output drives, through a $2.2\text{ k}\Omega$ resistor, the base of an MMBT3904 NPN transistor (JLCPCB Preferred). For Run and the two drive LEDs the collector sinks the LED cathode from the `+5V_MAIN` rail; for the Turbo NeoPixel it inverts the data onto a 1 kΩ pull-up to `+5V_MAIN`.
2. **Master Reset Button (`SW_RESET`, Bank 4 Input):** Sampled directly by the Gowin FPGA in Bank 4 (SO-DIMM Pin 163 / Ball `T2`) using native 1.5 V LVCMOS input levels (the Gowin internal pull-up to the Bank 4 $V_{CCO}$; the SO-DIMM has no 1.5 V supply pin, so there is no external pull-up). The FPGA debounces it in gateware.
3. **HDMI Hot Plug Detect (`HPD_N`, Bank 4 Input):** HPD moved here from 3.3 V pin 154 to free that pin for `SRAM_A12` (the language-card remap, 2.2.1.4). A sink's HPD high can be anywhere from 2.4 V to 5.3 V, which no single resistor divider can map into a 1.5 V input, so the existing `R46`/`R50` divider drives the base of an MMBT3904 (`Q_HPD`) whose collector is the 1.5 V input on SO-DIMM pin 165 / ball `T3`, pulled up by the FPGA's internal pull-up. Only the FPGA's own 1.5 V pull-up ever reaches the pin. The signal is inverted (LOW = display connected); see §3.1.3 for the circuit and the debounce rule.
4. **ESP32 Buttons Remain 3.3 V:** The other hardware buttons (`SW_MENU` on GPIO 16, `SW_CAPTURE` on GPIO 15, `SW_BOOT` on GPIO 0, and `SW_EN` on `CHIP_PU`) connect directly to the ESP32-S3 and **remain on the +3.3 V domain** (`+3V3_ESP`). The ESP32-S3 input buffer requires $V_{IH(min)} = 0.75 \times 3.3\text{ V} = 2.475\text{ V}$; a 1.5 V signal would be read as constant logic-0. Furthermore, keeping `SW_MENU` on the ESP32 allows catching the diagnostic boot-override hold during power-on before the FPGA bitstream has initialized.

**1.5 V Status LED Drivers & Reset Input:**

| Signal Name | Dir | SO-DIMM Pin | FPGA Ball | Gowin Cell & Bank | Voltage | Status Indication & Driver Destination |
|:---|:---:|:---:|:---:|:---:|:---:|:---|
| `LED_RUN` | Out | 157 | `C7` | `IOL40B` (Bank 6) | 🟨 1.5 V | **CPU Running / PHI2 Active:** drives the base of `Q_LED_RUN`; **not used** (DDR3 clash, decision 28).
| `LED_DRV1` | Out | 158 | `E9` | `IOL38B` (Bank 6) | 🟨 1.5 V | **Floppy Drive 1 Active:** drives the base of `Q_LED_DRV1`; **not used** (DDR3 clash, decision 28).
| `LED_DRV2` | Out | 171 | `T5` | `IOB54B` (Bank 4) | 🟨 1.5 V | **Floppy Drive 2 Active:** drives the base of `Q_LED_DRV2`; **not used** (DDR3 clash, decision 28).
| `LED_TURBO` | Out | 159 | `D7` | `IOL53B` (Bank 6) | 🟨 1.5 V | **Turbo NeoPixel data:** drives the base of `Q_LED_TRB`, which inverts it onto the 5 V `DIN` line; **not used** (DDR3 clash, decision 28).
| `SPARE_1V5_1` | — | 169 | `T4` | `IOB45B` (Bank 4) | 🟨 1.5 V | **SPARE** (unconnected) |
| `HPD_N` | In | 165 | `T3` | `IOB52B` (Bank 4) | 🟨 1.5 V | **HDMI Hot Plug Detect, inverted:** collector of NPN `Q_HPD` (MMBT3904), internal FPGA pull-up (no external resistor); LOW = display connected (§3.1.3) |
| `SW_RESET` | In | 163 | `T2` | `IOB48B` (Bank 4) | 🟨 1.5 V | **Master System Reset:** internal FPGA pull-up (no external resistor), button to GND |

**1.5 V Spare Header Footprint (`J_EXP1V5`) (1 Pin):**

Pin 160 is the 1.5 V spare wired to the test header `J_EXP1V5` (pin 169 is spare too, with a no-connect flag, in the table above). The header is DNP and excluded from the rev1 board, so the pin is unconnected:

| Header Pin | Signal Name | SO-DIMM Pin | FPGA Ball | Gowin Cell & Bank | Voltage | Status / Notes |
| :---: | :--- | :---: | :---: | :---: | :---: | :--- |
| `J_EXP1V5` Pin 8 | `SPARE_1V5_0` | 160 | `E8` | `IOL45B` (Bank 6) | 🟨 1.5 V | **SPARE** (DNP, not on the rev1 board) |

> [!CAUTION]
> **Voltage Restriction:** All pins in Bank 4 and Bank 6 connect directly to the SOM's +1.5 V domain. Never connect 3.3 V or 5 V signals to these pins. Exposure to voltages $> 1.8\text{ V}$ will forward-bias internal ESD clamp diodes into the +1.5 V rail and risk permanently damaging the DDR3 SDRAM or FPGA.

> [!WARNING]
> **Rev 1 erratum: the four LED outputs cannot be driven while the DDR3 controller is in the bitstream.** On the Tang Primer 20K every 1.5 V SO-DIMM pin is the B half of an FPGA I/O logic block (IOL) whose A half is a DDR3 pin. The Gowin DDR3 IP drives its command and address pins through an OSER in that block, which takes the whole block, so the B pin can no longer be an output. Place and route rejects it (`PR2034`, Gowin EDA 1.9.12, DDR3 IP plus these pins, 2026-10-31):
>
> | Mainboard pin | Ball (IOL) | Shares the block with | With DDR3 |
> | :--- | :--- | :--- | :--- |
> | `LED_RUN` (out) | `C7` (IOL40B) | `DDR3_A11` (`B7`) | **blocked** |
> | `LED_DRV1` (out) | `E9` (IOL38B) | `DDR3_A7` (`D8`) | **blocked** |
> | `LED_DRV2` (out) | `T5` (IOB54B) | `DDR3_CAS#` (`R6`) | **blocked** |
> | `LED_TURBO` (out) | `D7` (IOL53B) | `DDR3_A5` (`E6`) | **blocked** |
> | `SW_RESET` (in) | `T2` (IOB48B) | `DDR3_ODT` (`R3`) | works (input) |
> | `HPD_N` (in) | `T3` (IOB52B) | `DDR3_RAS#` (`R4`) | works (input) |
> | `SPARE_1V5_0` | `E8` (IOL45B) | `DDR3_A0` (`F7`) | input only |
> | `SPARE_1V5_1` | `T4` (IOB45B) | `DDR3_DQ12` (`P4`) | input only |
>
> DDR3 is required (aux RAM, disk caches, ProDOS volumes, PRD 17.2 decision 28), so in Rev 1 gateware that uses DDR3 the design cannot drive these LEDs; whether they then sit off or glow (a weak pull-up on the base would turn the NPN on) has to be checked on the board. **Decided (decision 28): the LEDs are given up; they stay dark in DDR3 gateware.** Inputs still place there, so DDR3 gateware constrains the four LED pins as inputs with `PULL_MODE=DOWN`: left unconstrained, Gowin makes an unused pin an input with the weak pull-up on, which feeds the NPN base and can light the LED (`selftest` does this). Only `som_test` (no DDR3) still drives them; `selftest` tests DDR3 instead. The DDR3 pins are the Sipeed reference (`TangPrimer-20K-example/DDR-test/.../ddr3.cst`); the block pairs come from the SOM schematic (`Documents/Datasheets/som_schematic_text.txt`).
>
> **Rule for later boards:** an FPGA output must never sit on the partner pin of an I/O block whose other pin is used by DDR3 (or any OSER/IDES/DDR-register interface). Check the block pairing of every planned output against the memory interface's pins before the pin plan is frozen, and run place and route with the real memory IP in the design, not only a pin-only CST.

---

### 4.1.5 Audio I²S Bus to the PCM5102A (Dual HDMI + Analog Output)

The mainboard keeps the existing HDMI audio path and adds a second, simultaneously active output: a **PCM5102APWR stereo line-out DAC** (`U19`, §3.5). Both outputs are fed from the same 48 kHz / 16-bit stereo mixer; neither output is muted or switched when the other is in use.

| Signal | Dir | SO-DIMM pin | Ball | Bank | Series | Destination |
| --- | :---: | :---: | :---: | :---: | :---: | --- |
| `I2S_BCK` | out | 51 | `P11` | 2 | 22 Ω `R88` at J6 | PCM5102A pin 13 (BCK), 3.072 MHz |
| `I2S_DIN` | out | 53 | `T11` | 2 | 22 Ω `R89` at J6 | PCM5102A pin 14 (DIN), 16-bit MSB-first I²S |
| `I2S_LRCK` | out | 57 | `R11` | 2 | 22 Ω `R90` at J6 | PCM5102A pin 15 (LRCK), 48 kHz |

- **Controlled guard deviation:** pins 51, 53 and 57 were three of the eight static HDMI RF guard pins. They now carry the low-rate I²S bus. The remaining guard pins **59, 63, 65, 67 and 69 stay static and unrouted**; no other guard pin may be assigned. The 22 Ω series resistors sit at J6, and the I²S traces route away from the TMDS corridor on the mainboard.
- **Format:** 3-wire I²S, 16-bit stereo, 48.000 kHz. BCLK = 64 × 48 kHz = 3.072 MHz. The PCM5102A `SCK` pin is tied low and its internal PLL derives the system clock from BCK; no MCLK is routed.
- **Gateware:** the mixer output feeds both the HDMI audio data-island packetizer and the new I²S transmitter. The HDMI packetizer and HDMI audio are unchanged.
- **Verification:** the guard-pin test in chapter 16 now applies to 59/63/65/67/69 only; I²S activity on 51/53/57 is expected. Validate the HDMI link with the I²S bus active on several sinks/cables.

---

## 4.2 FPGA JTAG Programming Subsystem: SOM JTAG Connector & ESP32 OTA Link

The FPGA JTAG pins (SO-DIMM 143 TMS, 147 TDO, 149 TCK, 153 TDI) have two programming paths:
1. **External Programmer Cables:**
   - **Mainboard Header (`J5`, `J_JTAG1`):** standard $2 \times 5$ 2.54 mm boxed IDC header fitted on the mainboard with ESD arrays `U8`/`U10`/`U16` (`USBLC6-2SC6`, `C2827654`) and the source selector `JP1` (`JP_JTAG_SEL`, 1×3 header). **For the official Gowin USB download cable only.** Its pinout matches `J5` (1 TCK, 2 GND, 3 TDI, 5 TDO, 6 VCC reference, 9 TMS) and it takes its I/O level from pin 6, so it cannot back-power the board. Do not use generic 3.3 V JTAG dongles (FT2232, CH347 and similar): they drive fixed 3.3 V logic or source power on pin 6, which back-powers `+3V3_FPGA` through the `USBLC6` clamps when the board is off. The FPGA must be powered to be programmed. Order: board on, `JP1` on `JTAG` (shunt 2-3, or no shunt), plug in the cable, program, unplug the cable, board off.
   - **SOM On-Board Connector (`J1`):** JST SH 1.0 mm 8-pin connector directly on the Tang Primer 20K module top side.
2. **Autonomous ESP32-S3 OTA programming link:** Copper reaches the same four lines through the selector mux `U9` (`74CBTLV3257PW`, `C546455`) when `JP1` is on `ESP`, enabling in-system flash updates from SD card or Wi-Fi without external hardware. Only one source is ever connected: `JP1` is the single programming-mode switch, with no software control (a development feature).

### 4.2.1 SOM JTAG & UART Connector (module `J1`, JST SH 8-pin)

| `J1` pin | Signal | SO-DIMM pin / ball | Notes |
| :---: | :--- | :--- | :--- |
| 1 | `+5V` | module 5 V input | Do not feed 5 V from the cable; the board powers the module. Connect the adapter's VREF to 3.3 V I/O, not to this pin. |
| 2 | `JTAG_TMS` | 143 / `B8` | |
| 3 | `JTAG_TDO` | 147 / `C6` | FPGA output |
| 4 | `JTAG_TCK` | 149 / `A7` | |
| 5 | `JTAG_TDI` | 153 / `A6` | |
| 6 | `FPGA_RXO` | 1 / `T13` | Module debug UART receive; reserved, not used (`FPGA_DBG_RX`) |
| 7 | `FPGA_TXO` | 11 / `M11` | Module debug UART transmit; reserved, not used (`FPGA_DBG_TX`, not routed) |
| 8 | `GND` | | |

SO-DIMM pins 1 and 11 (`FPGA_DBG_RX` / `FPGA_DBG_TX`, 4.1.3) are reserved and not used by the mainboard or the gateware, so a JTAG + UART cable on `J1` can never drive into a board net. The FPGA console goes through Copper over the SPI link.

There is no UART/JTAG bridge chip on the SOM itself: `J1` is a passive breakout, and the USB JTAG/UART function comes from the Sipeed Dock's BL616, which reaches the FPGA through the golden finger. A UART cable on `J1` while the board is powered would drive into any board net assigned to pins 1/11 — currently none.

### 4.2.2 Source Selector (`74CBTLV3257`)

`U9` (`74CBTLV3257PW`, TSSOP-16, quad 1-of-2 FET bus switch, powered from `+3V3_FPGA`) connects the FPGA JTAG lines either to the ESP32 or to the programming cable, never both. The common (A) side goes to the FPGA; `B1` is the ESP32 and `B2` is the cable (`J5`).

| Channel | Common `A` (FPGA side) | `B1` (ESP32, `JP1` 1-2) | `B2` (cable, `JP1` 2-3) | Damping |
| :---: | :--- | :--- | :--- | :---: |
| **TCK** | Pin 4 (`1A`) to `FPGA_TCK` (SO-DIMM 149) | Pin 2 (`1B1`): GPIO 47 (`ESP_TCK`) | Pin 3 (`1B2`): `J5` pin 1 | `R24` 33 Ω on the FPGA side |
| **TMS** | Pin 7 (`2A`) to `FPGA_TMS` (SO-DIMM 143) | Pin 5 (`2B1`): GPIO 9 (`ESP_TMS`) | Pin 6 (`2B2`): `J5` pin 9 | `R20` 33 Ω |
| **TDI** | Pin 9 (`3A`) to `FPGA_TDI` (SO-DIMM 153) | Pin 11 (`3B1`): GPIO 18 (`ESP_TDI`) | Pin 10 (`3B2`): `J5` pin 3 | `R21` 33 Ω |
| **TDO** | Pin 12 (`4A`) to `FPGA_TDO` (SO-DIMM 147) | Pin 14 (`4B1`): GPIO 14 (`ESP_TDO`) | Pin 13 (`4B2`): `J5` pin 5 | Direct |
| **Select** | Pin 1 (`S`) = `JTAG_SEL` | low = `B1` (ESP32) | high = `B2` (cable) | `R25` 10 kΩ pull-up |
| **Enable** | Pin 15 (`~OE`) tied to GND | | | |

1. **Selector `JP1` (`JP_JTAG_SEL`, 1×3 header):** shunt 1-2 puts `JTAG_SEL` low (`ESP`), shunt 2-3 puts it high (`JTAG`, the cable). With **no shunt** `R25` pulls `JTAG_SEL` high, so the default is the cable.
2. **Exclusive by hardware:** the unselected side is open (FET switch off), so a cable can stay plugged in while `ESP` is selected, and the ESP32 is isolated while `JTAG` is selected. There is no GPIO control: GPIO 48 is not connected on rev1, and there is no software control for the selector.
3. **Power:** JTAG programming needs the board powered, so the ESP32 is powered too and there is no unpowered-ESP back-feed case to cover. With `+3V3_FPGA` off every switch is open.
4. **Idle bias:** `R19` and `R23` (10 kΩ) hold `TMS` and `TDI` high on the FPGA side, so the TAP stays in reset while no source drives it.
5. **Cable pin 4:** `J5` pin 4 (`NC` on the official Gowin cable) is not connected. The SOM's own connector `J1` goes straight to the FPGA and is not switched, so do not use it at the same time as the ESP32 (`JP1` on `ESP`).
6. **ESD protection:** three dual-channel low-capacitance ESD arrays `U8`, `U10`, `U16` (`USBLC6-2SC6`, `C2827654`) protect the TCK, TMS, TDI and TDO lines at the cable header.

---

### 4.2.5 ESP32 Flash Programming & Recovery

The FPGA always boots from the module's 4 MB SPI flash, which holds one bitstream. The ESP32 can program it over JTAG (the serial `FPGA_FLASH` command); in normal use the module boots whatever is already in flash. An external cable on the SOM's `J1` connector (4.2.1) can also load SRAM or write the flash, and a Tang Primer 20K Dock can reprogram the module off-board. There is no recovery image: a bad flash is fixed by flashing again.

1. **Source:** a packed Gowin `.fs` sent with `FPGA_FLASH` on the Port 1 serial console. `FPGA_SRAM` loads the same file into SRAM without touching flash. There is no Web UI upload and no boot-time `/fpga` install in Rev 1; a `.fs` in `/fpga/sram/` is loaded to SRAM once at boot (`main.c`).
2. **When:** when the `FPGA_FLASH` command is issued, not at boot. The command is the confirmation; there is no `OP_POST` and no Web UI dialog. A `.fs` in `/fpga` is left alone, so a design written with the Gowin cable is never overwritten by a boot.
3. **How:** the ESP32 drives JTAG with its SPI peripheral (`MOSI` to `ESP_TDI`, `SCK` to `ESP_TCK`, `ESP_TMS` bit-banged, 12-20 MHz for the data) and uses the Gowin flash-programming instructions to erase, write and verify the module flash, which takes tens of seconds (estimate, O5). The Status NeoPixel blinks amber/red meanwhile.
4. **Finish:** on a good verify the ESP32 moves the file to `/fpga/installed/` (replacing the previous one there), so `/fpga` is empty again, and pulses `FPGA_RECONFIG_N` (GPIO 41, SO-DIMM pin 96); the FPGA boots the new bitstream and raises `FPGA_DONE` (GPIO 40, SO-DIMM pin 136). The CPU stays in reset until Copper releases it with `OP_SYS_RESET`.
5. **Failure:** if the GW2A-18 IDCODE does not match, the header is wrong, or erase/program/verify fails, the ESP32 reports it on the console and shows the error blink code on the Status NeoPixel (`STATUS_LED` / `LED2`, GPIO 17) where possible. The FPGA being unconfigured does not matter, because JTAG works regardless.

**"Reload FPGA"** is not implemented in Rev 1 (no System menu and no boot reload). Re-send the bitstream with `FPGA_FLASH`, or pulse `RECONFIG_N` (the firmware does this after a failed boot). Supplying a correct bitstream is the user's responsibility; the ESP32 checks the header and IDCODE, not that the design is right. A Gowin cable on the SOM's `J1` connector always works (move `JP1` to the cable side first, 4.2.2).

A fallback (golden) image is not planned; it would have to fit the 4 MB module flash next to the production bitstream (O5).
