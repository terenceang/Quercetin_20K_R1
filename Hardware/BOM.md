# Project Quercetin //e 20K (Q2e) Mainboard — Bill of Materials (BOM)

**Project:** Project Quercetin //e 20K (Q2e) — Apple //e FPGA Reproduction on Sipeed Tang Primer 20K (Gowin GW2A-LV18)
**Author:** Terence Ang (motionfxdesign - [www.terenceang.com](https://www.terenceang.com))
**Document Version:** 1.6 (0603 JLCPCB PCBA codes; Pure 5.0 V Native Mainboard Architecture, Polarized Shrouded IDC Headers & Modular Rev 2 Wing Ecosystem)
**Target Manufacturing:** JLCPCB / LCSC / Mouser / DigiKey compatible

---

## 1. Summary of Voltage Domains (Rev 1 Mainboard)

| Domain | Voltage | Regulator / Source | Max Rating | Purpose |
| :--- | :---: | :--- | :---: | :--- |
| `VBUS` | 5.0 V | Port 1 USB-C with fixed 5.1 kΩ Rd on CC1/CC2 (`R_CC1`, `R_CC2`); the TUSB320LAI CC controller is rev2 | 3.0 A | Primary board power input (lab supply or a 5 V / 3 A source); net `VBUS_IN`, switched onto `+5V_MAIN` by the panel rocker via `J_PWR_PANEL` |
| `+5V_MAIN` | +5.0 V | `VBUS` through the panel rocker switch (rev1: no fuse, TVS or electronic power switch; `Q_PWR_MAIN` is rev2) | 3.0 A | Tang SOM (pins 4–7), AMS1117 LDO, status LEDs and NeoPixel, HDMI 5V, expansion bus `J_EXP_BUS` (also feeds the Iron Wing Disk II logic) |
| `+5V_HOST` | +5.0 V | `+5V_MAIN` via TI TPS2051C load switch (`U17`) | 0.5 A limit | Port 2 USB Host power (downstream keyboards and gamepads) |
| `+3V3_ESP` | +3.3 V | AMS1117-3.3 LDO from `+5V_MAIN` | 1.0 A | ESP32-S3-WROOM-1-N16R8 module & MicroSD socket (always-on) |
| `+3V3_FPGA` | +3.3 V | Tang Primer 20K SOM on-board buck (pins 22,24,164) | 1.5 A | 65C02 CPU, SRAM, 14.31818 MHz OSC, FPGA Banks 0,1,2,3,7 |
| `+1V5` | +1.5 V | Tang Primer 20K SOM on-board buck (module-internal, **not on the SO-DIMM**) | 1.5 A | DDR3 SDRAM and Gowin Banks 4 & 6 only; no mainboard load |
| `+1V0` | +1.0 V | Tang Primer 20K SOM on-board buck | 2.0 A | Gowin GW2A-LV18 core logic |

*Note:* All high-voltage (+12 V) and negative-voltage (−12 V) components, buck converters, charge pumps, level shifters, dedicated protection and USB-PD negotiation silicon are strictly relocated to the optional Rev 2 Wing modules (Iron §3, Gold §4, Carbon §5). The Rev 1 mainboard is a native 5.0 V system that routes only the expansion signals and the shared +5 V / +3.3 V / GND rails; it fits nothing for the Wings.

---

## 1a. JLCPCB Sourcing Notes (LCSC codes checked against the live JLCPCB catalogue, 2026-10)

Every LCSC code below matches the `LCSC` field of the symbols and footprints in `Hardware/mainboard/kicad` and was checked against the JLCPCB parts library for package and stock. JLCPCB **Basic parts** carry a **$0 component loading fee**, while **Extended parts** incur a per-unique-line reel loading fee (~$1.50–$3.00).

> **Assembly:** the rev1 board is laid out for **JLCPCB PCBA**. Top-side resistors and capacitors are **0402** (except the ten 25 V 10 µF caps, which stay 0603; `C11`, 10 µF on `+3V3_ESP` at the ESP32 module, is a 6.3 V 0402); indicator LEDs are **0603**; the few **bottom-side passives left are 0805** for hand soldering. Parts sit on both sides, but **JLCPCB assembles the top side only, with Standard PCBA** (order plan, 2026-10-19: **5 boards, Standard PCBA**, chosen so JLC solders the 0.6 mm pitch, Standard-only SO-DIMM socket `J6`; the Standard quote below was for the 34 lines before `J6` was added, and `J6` adds one $1.55 feeder line plus about $1.01 per socket. For comparison, the Economic option without `J6` was the JLC quote of 2026-10-19: **$92.91 total** before shipping (about $18.60 per board) = PCB $36.10 (engineering fee $25.00 + boards $11.10) + Economic PCBA $56.81 (setup $8.24, stencil $1.55, components (34 lines) $23.63, Extended loading $18.54 for the 6 fee-charged Extended lines (3 more lines are Preferred, no fee), SMT assembly $3.94, nitrogen reflow $0.91); 3-day PCB + 3–4-day assembly; shipping weight 1.26 kg; the same 34 lines on Standard PCBA quote **$155.66** (setup $25.75, stencil $8.27, feeder loading $52.70 = all 34 lines x $1.55, since Standard loads every part, Basic and Preferred included), so Economic would have saved about $63 but leaves `J6` to hand-solder): the bottom side is still hand-fitted: the 8 bottom-side parts (7 0805 passives that sit under the ESP32 module, the SRAM and the SOM, plus the oscillator `Y1` on its hand-soldering footprint) are **hand-soldered**. Their footprints are flagged *exclude from position files*, so the CPL holds only top-side parts; their LCSC codes are kept for ordering the loose parts. **Fabrication:** 4 layers, 1.6 mm FR4 (JLC7628 stack-up), 150.0 x 120.0 mm with 3.0 mm corner radiuses (the `J_EXP_BUS` socket `J8` overhangs the right edge by about 11 mm), 0.2 mm minimum track and space, 0.3 mm via drill (a few 0.2 mm). No gold fingers or bevel: `J_EXP_BUS` is a straddle-mount socket, so the Wings carry the fingers.
>
> **Production update (2026-10-18):** JLC places **161** parts on 35 lines (on 2026-10-19 `F2` moved to hand-fit and `J6` moved to JLC assembly); since 2026-10-19 **no part is marked DNP on the board**, so the Fabrication Toolkit plugin exports all **188** parts into `kicad/production/bom.csv` (57 lines) and `positions.csv`; the **27 hand-fit parts** (`U2`, `U5`, `U9`, `U19`, `J4`, `F1`, `F2`, `J12`, `J13`, `U6`, `U11`, `U12`, `J8`, `J1`, `J3`, `J5`, `JP1`, `C2`, `C5`, `C7`, `C9`, `C17`, `C18`, `R11`, `R30`, `R36`, `Y1`) are unticked in the JLC BOM page (the hand-fit list lives here, not on the board). Keep one line per LCSC code: JLC sets qty 0 on duplicate-code lines. The fee figures above were rechecked against JLC's BOM match on 2026-10-19.

- **Rev 1 Assembly Breakdown** (final production board, 2026-10-18: **209 footprints total = 188 electrical + 14 test-point pads `TP3`–`TP14`, `TP16`, `TP17` (copper only, not in the BOM; `TP1` and `TP2` were removed from the layout) + 7 mounting holes `H1`–`H7`**):
  - **Fitted parts on PCB:** **188 electrical components**; the production BOM/positions (`kicad/production/bom.csv`, `positions.csv`) list all 188. **27 are hand-fitted or ordered loose** (not marked DNP on the board; untick them in the JLC order): `U2` CH340C, `U5` DS3231MZ, `U9` 74CBTLV3257, `U19` PCM5102A, `J4` microSD, `F1` HDMI PTC, `F2` +5V_AMP PTC, `J12` audio out, `J13` PAM8403 power out, `U6` ESP32 module, `U11` SRAM, `U12` CPU, `J8` expansion socket, `J1`, `J3`, `J5`, `JP1` THT headers, `C2`, `C5` electrolytics, and bottom-side `C7`, `C9`, `C17`, `C18`, `R11`, `R30`, `R36`, `Y1`.
  - **JLC-placed set:** **161 parts / 35 lines** (all 188 minus the 27 hand-fit parts). `jlcpcb_fab/bom_jlcpcb.csv` + `cpl_jlcpcb.csv` is now only an audit export of every top-side SMD part (175), hand-fit ICs included.
  - **Basic/Preferred/Extended fee split:** of the 35 JLC lines, **25 are Basic**, **3 Preferred** (`C7420329` B5817WS, `C89811` amber LED, `C7420353` MMBT3904) and **7 Extended** (listed below, including `J6`). On Standard PCBA every line pays the $1.55 feeder fee whatever its library type; Basic and Preferred are only free to load on Economic. The per-line LCSC codes in the tables below remain the sourcing reference for the hand-fit/loose order.
- **Basic Part Standardizations Applied:**
  - 0402 1% resistors (top): `22R` (`C25092`, 7 pcs, includes `R81`, `R82` and the I²S `R88`–`R90`), `33R` (`C25105`, includes `R26`), `100R` (`C25076`), `49.9R` (`C25120`), `470R` (`C25117`), `1k` (`C11702`, includes `R65`, `R85`), `47k` (`C25792`, `R76`, `R83`, `R84`), `2.2k` (`C25879`, includes `R14`, `R60`), `4.7k` (`C25900`), `5.1k` (`C25905`), `10k` (`C25744`, includes `R80`, `R86`, `R87`, `R91`), `100k` (`C25741`, `R93`, `R95`) (`15k` `C22809` is rev2 only).
  - MLCC capacitors (top): `100nF` 0402 (`C1525`, 27 pcs, includes `C39`, `C40`, `C42`, `C43`, `C48`), `220nF` 0402 (`C16772`, 1 pc, `C33` HPD filter), `1uF` 25 V 0402 (`C52923`, 4 pcs: `C45`-`C47`), `10uF` 25 V 0603 (`C96446`, 10 pcs, includes `C41`, `C44`, `C49`, `C51`, `C53`), `4.7nF` 50 V 0402 (`C1538`, 2 pcs: `C50`, `C52` DAC output filter), `10uF` 6.3 V 0402 (`C15525`, 1 pc, `C11` on `+3V3_ESP`).
  - Bottom side, 0805, hand-soldered (Basic codes for the loose-part order): `100nF` `C49678` (4 pcs: `C7`, `C9`, `C17`, `C18`), `10k` `C17414` (2 pcs: `R11`, `R36`), `22R` `C17561` (1 pc: `R30`).
  - Ferrite bead: 600 Ω @ 100 MHz C1002 (FB1, 0603).
  - Discretes: MMBT3904 NPN (`C7420353`, Preferred, 9 pcs: `Q1`, `Q2`, `Q4`, `Q5`, `Q8`, `Q9`, `Q10`, `Q11`, `Q12`), 1N5819WS Schottky (`C191023`, `D3`), B5817WS Schottky (`C7420329`, Preferred; `D2` pin-18 blocking diode), AMS1117-3.3 LDO (`C6186`, `U1`), AO3401A P-FET (`C15127`, basic; not fitted on rev1, `Q_PWR_MAIN` is rev2 only); rev2 only: 2N7002 N-FET (`C8545`).
  - Pushbuttons: 2 front-panel buttons (`SW_MENU`, `SW_CAPTURE`), casing-mounted and off-board, wired to `J_PWR_PANEL` (`J1`); + 3 on-board XUNPU TS-1088-AR02016 3.9 x 3.0 x 2.0 mm 2-pin SMD tactile switches (`SW_RESET` / `SW3`, `SW_BOOT` / `SW2`, `SW_EN` / `SW1`; LCSC `C720477`, Basic).
  - LEDs: White `C2290` (basic, 1 pc for CPU run `LED6`), yellow/amber NCD0603Y2 `C89811` (Preferred, 3 pcs for Done `LED1`, Drive 2 `LED4`, Drive 1 `LED7`). Status (`LED2`) and Turbo (`LED5`) LEDs are 2.7 x 2.4 mm WS2812C-2427 NeoPixels (`C4154872`, Extended, 2 pcs, placed by JLCPCB under Economic PCBA).
- **Extended Part Consolidations:**
  - `C_GATE_SS` (AO3401A soft start, rev2): 100nF Basic (`C14663`), $\tau \approx 1\text{ ms}$.
- **The 6 fee-charged Extended lines placed by JLCPCB (rev1)** (plus the 3 Preferred lines above, which have no loading fee):
  1. `C2827654` (TECH PUBLIC USBLC6-2SC6 ESD clamp, 9 pcs fitted on rev1: `U3`, `U4`, `U7`, `U8`, `U10`, `U14`, `U16`, `U18`, `U20`; $0.045 vs $0.18 for the ST `C7519`)
  2. `C106794` (TI TPD4E02B04DQAR 4-channel TMDS ESD, USON-10, 2 pcs)
  3. `C427307` (Amphenol 10029449-111RLF HDMI Type-A, 1 pc; matches the footprint)
  4. `C165948` (HRO TYPE-C-31-M-12 USB-C 16P receptacle, 2 pcs: Port 1 `J2` and Port 2 host `J11`)
  5. `C4154872` (Worldsemi WS2812C-2427 NeoPixel, 2.7 x 2.4 mm, `LED2` and `LED5`, 2 pcs; Economic-capable, unlike the 5 x 5 mm XL-5050RGBC-2812B it replaced)
  6. `C129581` (TI TPS2051CDBVR USB power load switch, SOT-23-5, `U17`, 1 pc)
- **Extended parts hand-fitted on rev1** (LCSC codes kept for the loose-part order):
  1. `C113206` (SOFNG TF-015 microSD push-push socket with card-detect, `J4`, 1 pc; 19,413 in stock at $0.131 as of 2026-10-15; pin-compatible alternates `HMT-MR01A-01211` `C53121346` and `MR01A-01211` `C479742` (out of stock))
  2. `C35456` (Bourns MF-MSMF020-2 200 mA PTC fuse 1812, `F1`, 1 pc)
  3. `C546455` (Nexperia 74CBTLV3257PW TSSOP-16 JTAG selector mux, `U9`, 1 pc)
  4. `C84681` (CH340C USB-UART SOP-16, `U2`, 1 pc)
  5. `C107410` (DS3231MZ+TRL RTC, SOIC-8, `U5`, 1 pc)
  6. `C107671` (TI PCM5102APWR stereo I²S DAC, TSSOP-20, `U19`, 1 pc; 2.1 Vrms line-out)
  7. `C160389` (JST BM03B-SRSS-TB 3-pin SH1.0 vertical SMD line input, `J12`, 1 pc; pin 1 L, pin 2 GND, pin 3 R)
  8. `C131337` (JST B2B-PH-K-S 2-pin PH2.0 vertical THT +5 V output, `J13`, 1 pc; pin 1 +5V_AMP, pin 2 GND)
  9. `C49318452` (YTL 1812L150/16V 1.5 A hold PTC, 1812, `F2`, 1 pc; +5V_AMP branch; hand-fitted from 2026-10-19 to save its loading fee)
- The audio-branch parts `D4` SS34 (`C8678`), `C53` 10 µF (`C96446`) and `C50`/`C52` 4.7 nF (`C1538`; replaces the Extended 2.2 nF `C1531`, since JLC has no Basic 2.2 nF 0402) are Basic and JLC-placed.
- **Standard-only Extended parts:**
  1. `C225721` (FOXCONN AS0A621-H2S6-7H 204-pin DDR3 SO-DIMM socket `J6`, 1 pc; 0.6 mm pitch; **JLC-placed** on the Standard order)
  2. `C2913202` (ESP32-S3-WROOM-1-N16R8 module, 1 pc; hand-fitted; buy loose from LCSC with the JLC order)
- **Rev2 only (not fitted in rev1):** `C132554` (TUSB320LAIRWBR), `C69689` (3 A PTC), `C78395` (VBUS TVS), `C52146029` (MAX803 supervisor).
- **Hand-fit (order separately):** the hand-fitted Extended parts above (including the ESP32 module: solder its ground pad with hot air or a hot plate), the W65C02S CPU and its PLCC-44 SMD socket (`U12` footprint; Adam Tech PLCC-44-AT-SMT from Mouser, not stocked at JLCPCB), the SRAM `U11` (TSOP-II-32, 1.27 mm pitch; buy it from Mouser, as LCSC has no stock, so it has no LCSC field), every bottom-side part (8, including `Y1` `C295523`), the Sipeed Tang Primer 20K SOM plug-in module, the Samtec PCIe x8 straddle socket (`J8`, `C5016197`), the two 10 µF 50 V SMD aluminum electrolytics (`C2`, `C5`, `CP_Elec_5x5.8`, LCSC `C178547`; hand-soldered on `F.Cu`; mind polarity), and the through-hole headers (`J1` JST PH B6B-PH-K-S `C131342`, `J3` Molex PicoBlade 53047-0210 `C114130`, `J5` 2x5 IDC header, `JP1` 1x3 jumper). (`J9` and `J10` are schematic-only stubs, unplaced on PCB).

---

## 2. Rev 1 Mainboard Bill of Materials

### 2.1 Core Modules, Sockets & Processors

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `MOD1` | 1 | Tang Primer 20K Core Module | Sipeed | GW2A-LV18PG256C8/I7 SOM | 204-pin DDR3 SO-DIMM Card Edge | Sipeed / LCSC | Gowin FPGA, 128 MB DDR3, 32 Mb Flash, 3x DC-DC bucks. Plug-in module: **DNP on mainboard SMT PCBA** |
| 2 | `J_SOM1` | 1 | 204-Pin DDR3 SO-DIMM Socket | FOXCONN | AS0A621-H2S6-7H | Q2e:DDR3-SMD_AS0A621-H2S6-7H | LCSC: C225721 (hand-soldered; Standard PCBA only at JLCPCB) | Physical mainboard SMT socket for Tang Primer 20K SOM. 204-pin DDR3 SO-DIMM, Standard Key, 5,864 pcs in stock at JLCPCB |
| 3 | `U_CPU1` | 1 | 8-Bit Microprocessor | Western Design Center (WDC) | W65C02S6TPLG-14 (Rev 1)<br>W65C02S6TQG-14 (Prod) | PLCC-44 (Rev 1)<br>QFP-44 (Prod) | Mouser: [955-W65C02S6TPLG-14](https://www.mouser.com/ProductDetail/955-W65C02S6TPLG-14) | Physical Apple //e CPU; 3.3 V LVCMOS (1.023 MHz to 7.16 MHz). Rev 1 uses socketed PLCC-44; production transitions to soldered QFP-44 |
| 3a| `J_CPU_SKT1` (`U12` footprint) | 1 | 44-Pin PLCC IC Socket, SMD | Adam Tech | PLCC-44-AT-SMT | 44-pin PLCC SMD, 1.27 mm (`Package_LCC:PLCC-44_SMD-Socket`; check its pads against the Adam Tech land pattern) | Mouser: [PLCC-44-AT-SMT](https://www.mouser.sg/en/ProductDetail/Adam-Tech/PLCC-44-AT-SMT?qs=WZRMhwwaLl8Y%252B75E0%252BxTvA%3D%3D) (not stocked at JLCPCB; hand-fit) | Surface-mount or through-hole socket for W65C02S microprocessor |
| 4 | `U_RAM1` | 1 | 128K x 8 High-Speed SRAM | ISSI | IS61WV1288EEBLL-10TLI | TSOP-II-32 (400 mil, 1.27 mm) | Mouser: [870-61WV1288ELL10TLI](https://www.mouser.com/ProductDetail/870-61WV1288ELL10TLI) (hand-fit, not in the JLCPCB order; LCSC has no stock). Any 3.3 V, 10 ns or faster 128K x 8 part in the JEDEC 32-pin TSOP-II pinout; check the pinout of any alternate against PRD 2.2.2.1 | 3.3 V, 10 ns asynchronous SRAM with ECC. Address and data pins are permuted for routing. Pin-out in PRD 2.2.2.1 |
| 5 | `MOD_ESP1`| 1 | Wi-Fi / BLE / USB MCU Module | Espressif Systems | ESP32-S3-WROOM-1-N16R8 | SMD-41 module ($18 \times 25.5\text{ mm}$) | LCSC: C2913202 (hand-fit, loose part with the JLC order) | Dual-core 240 MHz, 16 MB Flash, 8 MB octal PSRAM (GPIO 35-37 used by the PSRAM; SD on GPIO 3/7/8); -40 to +65 °C; native USB OTG host & SPI bridge |

---

### 2.2 Power Delivery & Voltage Regulation

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 2 | `U_LDO1` | 1 | 3.3 V 1 A LDO (5 V -> 3.3 V) | Advanced Monolithic Systems | AMS1117-3.3 | SOT-223 | LCSC: C6186 (basic) | Dedicated 3.3 V for the ESP32 and MicroSD. About 1.7 V drop: 0.3 W typical, 0.85 W at the 0.5 A Wi-Fi peak, so give the SOT-223 tab a copper pour. Needs the 22 µF electrolytic output capacitor (item 8b) for stability |
| 8a | `C_LDO_IN` (`C1`) | 1 | 10 µF 25 V X5R ceramic | Samsung | CL10A106MA8NRNC | 0603 SMD | LCSC: C96446 (basic) | AMS1117 input capacitor |
| 8b | `C_LDO_OUT` (`C2`) | 1 | 10 µF 50 V aluminium electrolytic | Generic (LCSC) | 10uF 50V SMD | SMD 5x5.8 mm (`Capacitor_SMD:CP_Elec_5x5.8`) | LCSC: C178547 (hand-soldered SMD on `F.Cu`; same part as `C5` `C_BULK_VBUS`) | AMS1117 output capacitor: the ESR keeps the regulator stable, so do not replace it with a ceramic |
| 8d | `R_CC1`, `R_CC2` | 2 | 5.1 kΩ ±1% | Uni-Royal | 0402WGF5101TCE | 0402 SMD | LCSC: C25905 (basic) | Rev1 CC1/CC2 pull-downs to GND (Rd): any 5 V USB-C source or lab supply on `VBUS` powers the board |

---

### 2.3 USB Host Subsystem (Port 2 — Dedicated USB-C for Keyboard & Gamepad)

Port 2 provides native USB OTG host support from the ESP32-S3 (GPIO 19/20) for standard wired USB keyboards and gamepads, alongside wireless BLE input.

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `U_HOST1` (`U17`) | 1 | USB Current-Limited Power Switch | Texas Instruments | TPS2051CDBVR | SOT-23-5 | LCSC: C129581 (extended) | 0.5 A fixed current limit, auto-discharge, thermal protection; enabled by ESP32 GPIO 39 (`USB_HOST_EN`) |
| 2 | `J_USBC2` (`J11`) | 1 | USB-C 16-Pin Receptacle (USB 2.0) | Korean Hroparts | TYPE-C-31-M-12 | SMT + 4 shell pins | LCSC: C165948 (extended, JLC-placed; same part as Port 1 `J2`) | Port 2 host connector for wired keyboards/gamepads (USB-C to A adapter or USB-C devices). VBUS from `+5V_HOST`, D+/D- via `R81`/`R82`, SBU1/SBU2 unconnected |
| 14a | `R_CC_H1`, `R_CC_H2` (`R83`, `R84`) | 2 | 47 kΩ ±1% | Uni-Royal | 0402WGF4702TCE | 0402 SMD | LCSC: C25792 (basic) | Host-port CC1/CC2 pull-ups (Rp) to `+5V_HOST`. Default USB power is 56 kΩ ±20 % (44.8-67.2 kΩ); 47 kΩ is inside that band (CC ≈ 0.49 V with a 5.1 kΩ Rd, worst case 0.59 V < 0.66 V) and is a Basic part. Both CC pins need their own Rp |
| 3 | `D_TVS_HOST` (`U18`) | 1 | High-Speed USB ESD Protection | TECH PUBLIC / ST | USBLC6-2SC6 | SOT-23-6 | LCSC: C2827654 (extended) | Ultra-low capacitance ($0.35\text{ pF}$) ESD clamp on `USB_D+`, `USB_D-`, and `+5V_HOST` ($\pm 15\text{ kV}$ air / $\pm 8\text{ kV}$ contact) |
| 4 | `C_HOST_BULK` (`C38`) | 1 | $47\,\mu\text{F}$ 6.3V X5R Ceramic | Samsung Electro-Mechanics | CL21A476MQYNNNE | 0805 SMD | LCSC: C16780 (basic) | USB 2.0 Host mandated droop-control bulk capacitor (prevents VBUS sag $>330\text{ mV}$ on hot-plug) |
| 5 | `C_HOST_HF` (`C39`) | 1 | $100\text{ nF}$ 50V X7R Ceramic | Samsung / Yageo | CL05B104KO5NNNC | 0402 SMD | LCSC: C1525 (basic) | High-frequency RF bypass capacitor right at the VBUS pins of `J_USBC2` (`J11`) |
| 6 | `R_USB_DP`, `R_USB_DM` (`R81`, `R82`) | 2 | $22\,\Omega \pm 1\%$ 1/16W Resistor | Uni-Royal | 0402WGF220JTCE | 0402 SMD | LCSC: C25092 (basic) | Series termination resistors on `USB_D+` (GPIO 20) and `USB_D-` (GPIO 19) for edge rate & impedance matching |
| 7 | `R_HOST_EN` (`R79`) | 1 | $100\text{ k}\Omega \pm 1\%$ 1/16W Resistor | Uni-Royal | 0402WGF1003TCE | 0402 SMD | LCSC: C25741 (basic) | Pull-down resistor on TPS2051C `EN` pin (keeps host power safely OFF during MCU boot) |
| 8 | `R_HOST_FLT` (`R80`) | 1 | $10\text{ k}\Omega \pm 1\%$ 1/16W Resistor | Uni-Royal | 0402WGF1002TCE | 0402 SMD | LCSC: C25744 (basic) | Pull-up resistor on TPS2051C open-drain `FLT_N` flag to `+3V3_ESP`; monitored by ESP32 GPIO 38 (`USB_HOST_FLT`) |
| 9 | `L_CMC_HOST`*(opt)* | 1 | USB Common Mode Choke (90 $\Omega$ @ 100MHz) | Wurth / TDK | 744230220 / ACM2012-900-2P | 0603 SMD (4-pad) | optional, not populated: no code checked | Optional EMI filter choke on D+/D- differential pair with parallel $0\,\Omega$ jumper pads |
| 10 | `R_PD_DP`, `R_PD_DM`*(opt)* | 2 | $15\text{ k}\Omega \pm 1\%$ 1/10W Resistor | Yageo / UniOhm | RC0603FR-0715KL | 0603 SMD | LCSC: C22809 (basic) | Hardware D+/D- pulldown pads to GND per USB 2.0 Host spec (unpopulated if using ESP32 internal pulldowns) |

---

### 2.4 HDMI Video & Digital Audio Subsystem

The HDMI interface generates CEA-861 VIC 2 ($720\times 480\text{p}$ @ $59.94\text{ Hz}$) digital video and 48 kHz 16-bit L-PCM audio data-island packets. Circuitry matches the Tang Primer 20K Dock reference design (§4.10):

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `J_HDMI1` | 1 | HDMI Type A 19-Pin Female Receptacle | Amphenol ICC | 10029449-111RLF | Connector_Video:HDMI_A_Amphenol_10029449-x01xLF_Horizontal | LCSC: C427307 (extended; the part the footprint is drawn for) | Main digital video + 48 kHz digital audio output port |
| 2 | `U_ESD_TMDS1`, `U_ESD_TMDS2` | 2 | Ultra-Low Capacitance 4-Ch TVS | Texas Instruments | TPD4E02B04DQAR | USON-10 (2.5 x 1.0 mm) | LCSC: C106794 (extended) | Ultra-low capacitance ($0.33\text{ pF}$) flow-through ESD clamp for TMDS Data 0/1/2/Clock pairs |
| 3 | `U_ESD_CTRL` | 1 | 2-Channel Low Capacitance TVS | TECH PUBLIC / ST | USBLC6-2SC6 | SOT-23-6 | LCSC: C2827654 | ESD protection for the HDMI control lines: `I/O1` on HPD, `I/O2` spare, `VBUS` pin on `HDMI_5V` (CEC and DDC are not routed) |
| 4 | `D_HDMI_PWR`| 1 | 20V 1A Schottky Barrier Diode | MCC / Diodes Inc | B5817WS | SOD-323 | LCSC: C7420329 (preferred) | Prevents reverse-current back-feeding from an externally powered TV/switch into `+5V_MAIN` |
| 5 | `F_HDMI_PWR`| 1 | 200 mA PTC Resettable Fuse | Bourns | MF-MSMF020-2 | 1812 SMD | LCSC: C35456 (extended) | Short-circuit protection for HDMI Pin 18 5V power output (standard requires $\le 500\text{ mA}$) |
| 6 | `R_TMDS_PAR`| 4 | $100\,\Omega \pm 1\%$ 1/16W Resistor | Yageo / UniOhm | 0402WGF1000TCE | 0402 SMD | LCSC: C25076 (basic) | Parallel differential termination placed across P/N lanes at the FPGA side |
| 7 | `R_TMDS_PU`| 8 | $49.9\,\Omega \pm 1\%$ 1/16W Resistor | UNI-ROYAL | 0402WGF499JTCE | 0402 SMD, top side | LCSC: C25120 (basic) | Pull-up to `HDMI_3V3` on the connector side of each TMDS coupling capacitor (Dock R15–R22) |
| 8 | `C_TMDS_AC`| 8 | $100\text{ nF}$ 16V X7R Ceramic | Samsung | CL05B104KO5NNNC | 0402 SMD | LCSC: C1525 (basic) | Series AC coupling on each TMDS line (Dock C25–C32) |
| 9 | `D_HDMI_3V3`| 1 | 40V 1A Schottky Barrier Diode | MCC / Diodes Inc | 1N5819WS | SOD-323 | LCSC: C191023 (basic) | Feeds `HDMI_3V3` from `+3V3_FPGA`; blocks back-feed from a powered display (Dock D4) |
| 10 | `C_HDMI3V3_BULK`, `C_HDMI3V3_HF`| 2 | $10\,\mu\text{F}$ 25V X5R / $100\text{ nF}$ 16V X7R Ceramic | Samsung | CL10A106MA8NRNC / CL05B104KO5NNNC | 0603 / 0402 SMD, top side | LCSC: C96446 / C1525 (basic) | `HDMI_3V3` bypass |
| 11 | `R_HPD_DIV1`| 1 | $10\text{ k}\Omega \pm 1\%$ 1/10W Resistor | Uni-Royal | 0402WGF1002TCE | 0402 SMD | LCSC: C25744 (basic) | High-side resistor for the Hot Plug Detect (HPD) divider that drives the base of `Q_HPD` |
| 12 | `R_HPD_DIV2`| 1 | $10\text{ k}\Omega \pm 1\%$ 1/10W Resistor | Uni-Royal | 0402WGF1002TCE | 0402 SMD | LCSC: C25744 (basic) | Low-side resistor for the HPD divider; drives the base of `Q_HPD` (with `C33` across it, about 1.1 ms) |
| 13 | `Q_HPD` | 1 | NPN Transistor (HPD level shifter) | Hongjiacheng | MMBT3904 | SOT-23 | LCSC: C7420353 (preferred) | Base driven by the HPD divider (`R_HPD_DIV1`/`R_HPD_DIV2`); collector is the inverted 1.5 V input `HPD_N` on FPGA ball `T3` (SO-DIMM pin 165), internal pull-up. Replaces the former 22 Ω `R_HPD_DAMP` (`R48`), which is deleted; pin 154 / `J11` is now `SRAM_A12` (PRD 3.1.3) |
| 14 | `C_HDMI_BULK`| 1 | $10\,\mu\text{F}$ 25V X5R Ceramic | Murata / Samsung | CL10A106MA8NRNC | 0603 SMD | LCSC: C96446 (basic) | Bulk decoupling capacitor on HDMI Pin 18 5V power output |
| 15 | `C_HDMI_HF` (`C22`) | 1 | $100\text{ nF}$ X7R Ceramic | Yageo / Samsung | 0402 X7R 100 nF | 0402 SMD | LCSC: C1525 (basic) | High-frequency RF bypass capacitor right at Pin 18 of `J_HDMI1` |

---

### 2.5 Board-Level Protection, TVS & Fuses

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `D_TVS1` (rev2 only, not fitted in rev1) | 1 | 5.8 V Bidirectional TVS Diode | Brightking | P6SMB6.8CA (SMBJ5.8CA class) | SMB (DO-214AA) | LCSC: C78395 (basic) | $V_{RWM} = 5.8\text{ V}$, breakdown $6.45\text{ V}$, clamping $10.5\text{ V}$ on the VBUS input |
| 2 | `F_VBUS1` (rev2 only, not fitted in rev1) | 1 | 3.0 A PTC Resettable Fuse | Bourns / Bel Fuse | TLC-MSMD300 (6 V 3 A hold, 1812, 12 mΩ) | 1812 SMD | LCSC: C262035 | 3.0 A hold current, 6.0 A trip, 24 V rating; primary VBUS short-circuit protection |
| 3 | `D_TVS_USB1` | 1 | High-Speed USB ESD Array | TECH PUBLIC / ST | USBLC6-2SC6 | SOT-23-6 | LCSC: C2827654 (same part as item 15) | Ultra-low capacitance ESD protection for Port 1 USB-UART D+/D- lines |
| 4 | `D_TVS_SD1` | 2 | 2-Channel Low Capacitance TVS | TECH PUBLIC / ST | USBLC6-2SC6 | SOT-23-6 | LCSC: C2827654 | ESD protection for MicroSD CLK, CMD, DAT0, DAT3 (`VBUS` pins on `+3V3_ESP`); about 0.35 pF per line, fine at 20 MHz |

---

### 2.6 Interface Bridges, Level Shifters & Buffers

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `U_UART1` (`U2`) | 1 | USB-to-UART Bridge Controller | WCH | CH340C | SOP-16 | LCSC: C84681 (extended) | Port 1 USB-UART bridge for ESP32 console/flashing with auto-boot circuit |
| 2 | `Q_BOOT1`, `Q_BOOT2` (`Q1`, `Q2`) | 2 | NPN Transistor | Hongjiacheng | MMBT3904 | SOT-23 | LCSC: C7420353 (preferred) | Auto-download circuit (DTR/RTS to ESP32 `EN` and `GPIO0`) |
| 3 | `U_JTAG_SEL` (`U9`) | 1 | Quad 1-of-2 FET Bus Switch (JTAG source selector) | Texas Instruments / Nexperia | 74CBTLV3257PW (`74CBTLV3257PW,118`) | TSSOP-16 | LCSC: C546455 (extended) | Connects the FPGA JTAG lines to either the ESP32 (OTA) or the cable header `J5`, never both; select pin driven by `JP1`, default cable via `R25`; powered by `+3V3_FPGA` |
| 50b| `JP_JTAG_SEL` (`JP1`) | 1 | $1 \times 3$ Pin Header with Shunt (2.54 mm) | Generic | PinHeader_1x03_P2.54mm_Vertical | 1x3 2.54mm THT | Hand-soldered THT | JTAG source selector: shunt 1-2 = ESP32 (OTA), 2-3 = cable (`J5` / SOM); no shunt = cable (`R25` pull-up) |
| 50c| `J_JTAG1` (`J5`) | 1 | $2 \times 5$ Pin Shrouded / Box Header (2.54 mm) | Generic | IDC-Header_2x05_P2.54mm_Vertical | 2x5 2.54mm THT | Hand-soldered THT | Mainboard external JTAG programming header. **Official Gowin USB download cable only** (no generic 3.3 V dongles); board powered and `JP1` fitted before connecting |
| 4 | `U_ESD_JTAG` (`U8`, `U10`, `U16`) | 3 | High-Speed Low Capacitance TVS Diode Array | TECH PUBLIC / ST | USBLC6-2SC6 | SOT-23-6 | LCSC: C2827654 (extended) | ESD protection on JTAG lines: TCK, TMS, TDI, TDO |

---

### 2.7 Clocking & Master Oscillator

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `Y_OSC1` | 1 | 14.31818 MHz 3.3V CMOS Oscillator | Taitien | OXETGLJANF-14.31818MHZ (Taitien, 3.3 V, ±50 ppm) | SMD 3.2 x 2.5 mm (4-pad) | LCSC: C295523 | Master Apple //e system clock; feeds FPGA left PLL input pin 119 (`LPLL1_T_in`) |
| 2 | `C_OSC1_BYP` | 1 | $100\text{ nF}$ 50V X7R Ceramic | Samsung | CL05B104KO5NNNC | 0402 SMD, top side above the oscillator | LCSC: C1525 (basic) | Local power bypass capacitor right at Pin 4 ($V_{DD}$) of `Y_OSC1` |
| 3 | `R_CLK_DAMP` | 1 | $22\,\Omega \pm 1\%$ 1/10W Resistor | Uni-Royal | 0805W8F220JT5E | 0805 SMD, bottom side (`R30`), hand-soldered | LCSC: C17561 (basic) | Series damping resistor on `CLK_14M318` trace near oscillator output to eliminate ringing |

---

### 2.8 Power Inductors & Specialized Passives

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `C_BULK_VBUS` (`C5`) | 1 | $10\,\mu\text{F}$ 50 V aluminium electrolytic | Generic (LCSC) | 10uF 50V SMD | SMD 5x5.8 mm (`Capacitor_SMD:CP_Elec_5x5.8`) | LCSC: C178547 (hand-soldered SMD on `F.Cu`; same part as `C2`) | Damping capacitor on VBUS entry to eliminate inductive hot-plug cable LC ringing |
| 2 | `R_ADC_V1`, `R_ADC_V2` (rev2 only, not fitted in rev1) | 0 | $10\text{ k}\Omega \pm 1\%$ 1/10W Resistor | Yageo / UniOhm | RC0603FR-0710KL | 0603 SMD | LCSC: C25804 (basic) | Symmetrical 2:1 voltage divider monitoring 5.0 V VBUS rail into ESP32 ADC (scales 5.0 V input to 2.50 V) |

---

### 2.9 Connectors & Headers

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `J_USBC1` | 1 | USB-C 16-Pin Receptacle | Korean Hroparts / GCT | TYPE-C-31-M-12 / USB4105 | Mid-mount or Top SMT | LCSC: C165948 (checked: TYPE-C-31-M-12) | Port 1: Main standard 5.0 V power input (rev1: fixed 5.1 kΩ Rd `R_CC1`/`R_CC2`; the TUSB320LAI CC controller is rev2) + CH340C USB-UART |
| 2 | `J_SD1` | 1 | MicroSD Push-Push Socket with Card Detect | SOFNG | TF-015 | SMT (2 mm) | LCSC: C113206 (19,413 in stock at $0.131 as of 2026-10-15; pin-compatible alternates `HMT-MR01A-01211` `C53121346` and `MR01A-01211` `C479742`, out of stock 2026-10); project footprint `Q2e:MicroSD_MR01A-01211` (3D STEP attached) | Storage for Apple //e ROMs, ProDOS disk images, firmware; card-detect (CD) on pin 9 |
| 73a| `J_EXP_BUS` (`J8`) | 1 | 98-Pin PCIe x8 Straddle-Mount Edge Socket ($1.0\text{ mm}$ pitch, accepts a 1.60 mm card) | Samtec | `PCIE-098-02-F-D-EMS2` | `Q2e:SAMTEC_PCIE-098-02-X-D-EMS2` (straddles the right board edge; side A pads on the bottom, side B on the top) | Fitted on V1 PCB (hand-soldered; buy from DigiKey [PCIE-098-02-F-D-EMS2](https://www.digikey.sg/en/products/detail/samtec-inc/PCIE-098-02-F-D-EMS2/6678480) or LCSC C5016197; hand-solder both rows, straddle-mount cannot go through Economic PCBA) | Coplanar expansion bus: exposes the CPU bus (`A0..15`, `D0..7`, control, `+5V_MAIN`, `+3V3_FPGA`, `GND`), Gold Wing clocks/strobes (`EXP_7M`, `EXP_Q3`, `EXP_PHI0`, `EXP_IOSTROBE_N`, `EXP_INH_N`), Carbon Wing serial (`WING_TX`/`WING_RX`), Wing ID I²C & interrupt (`WING_SDA`, `WING_SCL`, `WING_INT_N`), and the 11 Disk II / SmartPort signals; the Iron, Gold and Carbon Wings plug their `J_BUS_IN` card-edge fingers straight in. All bus buffers, level shifters, pull-up/pull-down termination resistors, series damping, address decoders, and other support circuitry are implemented on the Wings side. |
| 3 | `J_STATUS1` | 0 | $2 \times 3$ Pin Male Header ($2.54\text{ mm}$) | Generic | — | Unshrouded Pin Header (6-pin) | Schematic only (unplaced on rev1 PCB) | 3 spare 3.3 V FPGA I/O signals (pins 1-3), pin 4 NC, `+3V3_FPGA` (pin 5) and GND (pin 6) for a logic analyzer or scope ground |
| 4 | `J_EXP1V5` | 0 | $2 \times 4$ Pin Header Footprint | Generic | — | Not fitted ($2 \times 4$) | Schematic only (unplaced on rev1 PCB) | Test access to the spare Gowin 1.5 V pin `E8` (SO-DIMM 160); `T4` (SO-DIMM 169) is also spare, unconnected; `T3` (SO-DIMM 165) is now `HPD_N` |

---

### 2.10 Pushbuttons, Switches & Status Indicators

| Item # | Designator | Qty | Value / Component | Manufacturer | Manufacturer Part Number (MPN) | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `SW_RESET` (`SW3`) | 1 | SMD tactile switch 3.9 x 3 x 2 mm, SPST-NO | XUNPU | TS-1088-AR02016 | Button_Switch_SMD:SW_SPST_TS-1088-xR020 | LCSC: C720477 (basic) | Apple //e Reset button to FPGA pin 163 (Bank 4; internal pull-up, no external resistor) (short=warm, 2s=cold) |
| 2 | `SW_MENU` | 1 | Panel momentary push button, normally open (off-board, on the casing) | - | - | - (wired to `J_PWR_PANEL` pins 5 and 4) | - | OSD Menu button to ESP32 GPIO 16 |
| 3 | `SW_CAPTURE` | 1 | Panel momentary push button, normally open (off-board, on the casing) | - | - | - (wired to `J_PWR_PANEL` pins 6 and 4) | - | Capture / Screenshot button to ESP32 GPIO 15 |
| 4 | `SW_BOOT`, `SW_EN` (`SW2`, `SW1`) | 2 | SMT 2-Pin Tactile Switch ($3.9 \times 3.0\text{ mm}$, 2.0 mm) | XUNPU | TS-1088-AR02016 | Button_Switch_SMD:SW_SPST_TS-1088-xR020 | LCSC: C720477 (basic) | Development buttons for ESP32-S3 `GPIO0` and `EN` (reset); standard DevKit 2-leg micro pushbuttons |
| 72a | `J_PWR_PANEL` (`J1`) | 1 | 6-pin 2.0 mm JST PH through-hole header, vertical (2 A per contact) | JST | B6B-PH-K-S(LF)(SN) | Connector_JST:JST_PH_B6B-PH-K_1x06_P2.00mm_Vertical | LCSC: C131342 (hand-soldered THT) | Front panel to the casing: rocker (pins 1-2), power LED (3 anode, 4 cathode/GND), buttons MENU/CAPTURE (5/6, closing to pin 4); RESET is the on-board `SW3`. Mating JST `PHR-6` housing (`C157952`) + 6 x `SPH-002T-P0.5S` crimp terminals (`C111515`, 24-30 AWG; use 24 AWG on pins 1-2) are the cable side, not assembled |
| 72b | `SW_PWR` | 1 | Panel rocker switch SPST, 6 A 250 V, 21 x 15 mm cut-out (off-board, on the casing) | HX | KCD1-2P-X | - (panel mount, 6.3 mm quick-connect lugs) | LCSC: C6917320 | Main power switch between USB-C VBUS and `+5V_MAIN`, wired to `J_PWR_PANEL` pins 1-2 |
| 5 | `LED_PWR` | 1 | 3 mm green LED, diffused (off-board, panel-mounted) | L-132XGD | L-132XGD | - (wired to `J_PWR_PANEL` pins 3-4) | LCSC: C19634104 | Lights when the rocker switch is on; `R_LED_PWR` 470 R stays on the board |
| 6 | `LED_DONE` (`LED1`) | 1 | Amber LED (FPGA Done) | Foshan NationStar | NCD0603Y2 | 0603 SMD | LCSC: C89811 (preferred) | Bitstream loaded. Switched by `Q_LED_DONE` (`Q10`, MMBT3904 `C7420353`), whose base is driven from Gowin `DONE` (SO-DIMM 136 / ball C13) through 47 kΩ `R76` (`C25792`); anode from `+5V_MAIN` through 470 Ω `R8`. The LED never loads DONE directly (the SOM's 4.7 kΩ pull-up could not hold it above the ESP32 input threshold) |
| 7 | `LED_STATUS` (`LED2`) | 1 | WS2812-protocol NeoPixel RGB LED, 2.7 x 2.4 mm (Status / Ready / Error; pins 1 DIN, 2 VDD, 3 DOUT, 4 GND) | Worldsemi | WS2812C-2427 | Q2e:LED_WS2812C-2427_2.7x2.4mm | LCSC: C4154872 (extended, JLC-placed) | One-wire 800 kHz data on `DIN` from ESP32 GPIO 17 (`STATUS_LED`) through an inverting NPN stage: `R14` 2.2 kΩ base resistor (`C25879`), `Q11` MMBT3904 (`C7420353`) and `R85` 1 kΩ `DIN` pull-up to `+5V_MAIN` (`C11702`), as for the Turbo NeoPixel; firmware inverts the stream. `VDD` is `+5V_MAIN` with 100 nF decoupling capacitor `C40` (`C1525`); `DOUT` is not connected. Replaces previous discrete white Ready (`LED2`) and red Error (`LED3`) LEDs, freeing GPIO 46 |
| 8 | *(Deleted)* | - | Formerly `LED_ERR` (Red 0603 LED on GPIO 46); combined into Status NeoPixel `LED2` | - | - | - | - | Removed; see FR6.4. |
| 9 | `LED_DRV1` (`LED7`) | 1 | Yellow/Amber LED (Disk 1 Active) | Foshan NationStar | NCD0603Y2 | 0603 SMD | LCSC: C89811 (preferred) | Physical / virtual Disk 1 activity (stepper / motor on) via NPN `Q8` and ballast resistor `R57` (470 Ω) |
| 10 | `LED_DRV2` (`LED4`) | 1 | Yellow/Amber LED (Disk 2 Active) | Foshan NationStar | NCD0603Y2 | 0603 SMD | LCSC: C89811 (preferred) | Physical / virtual Disk 2 activity via NPN `Q9` and ballast resistor `R58` (470 Ω) |
| 11 | `LED_TURBO` (`LED5`) | 1 | WS2812-protocol NeoPixel RGB LED, 2.7 x 2.4 mm (CPU speed; pins 1 DIN, 2 VDD, 3 DOUT, 4 GND) | Worldsemi | WS2812C-2427 | Q2e:LED_WS2812C-2427_2.7x2.4mm | LCSC: C4154872 (extended, JLC-placed) | One-wire 800 kHz data on `DIN` from FPGA ball `D7` (SO-DIMM 159) through the `Q_LED_TRB` (`Q4`) inverter with the `R_LED_TRB` (`R65`) 1 k pull-up to `+5V_MAIN` (the gateware must send the inverted WS2812 stream and idle high). `VDD` is `+5V_MAIN`; `DOUT` is not connected. Colour shows the speed (gateware choice; suggested: off at 1.023 MHz, green 2.045, amber 3.58, red 7.16). Replaces the previous red + yellow 0603 pair |
| 79a | `LED_RUN` (`LED6`) | 1 | White LED (CPU Running) | Hubei KENTO | KT-0603W | 0603 SMD | LCSC: C2290 (basic) | CPU running; driven by FPGA Bank 6 (1.5 V) through NPN `Q5` and ballast resistor `R59` (470 Ω) |
| 79b| `Q_LED_RUN`, `Q_LED_DRV1`, `Q_LED_DRV2`, `Q_LED_TRB` (`Q5`, `Q8`, `Q9`, `Q4`) | 4 | NPN Transistor (LED low-side switch; `Q4` is the NeoPixel data inverter) | Hongjiacheng | MMBT3904 | SOT-23 | LCSC: C7420353 (preferred) | Base driven by the 1.5 V pins 157, 158, 171 and 159 through 2.2 kΩ resistors `R64`, `R55`, `R63`, `R60`. Pin 169 is spare and unconnected; pin 165 is `HPD_N` (collector of `Q12`, item 37) |
| 79c| `R_LED_B1`..`R_LED_B4` (`R55`, `R60`, `R63`, `R64`) | 4 | 2.2 kΩ ±1% 0402 | Uni-Royal | 0402WGF2201TCE | 0402 SMD | LCSC: C25879 (basic) | Base resistors for the LED transistors (about 0.3 mA base current) |
| 79d| `R_LED_TRB` (`R65`) | 1 | 1 kΩ ±1% 0402 | Uni-Royal | 0402WGF1001TCE | 0402 SMD | LCSC: C11702 (basic) | Pull-up of the NeoPixel `DIN` line (collector of `Q4`) to `+5V_MAIN` |

---

### 2.10a Analog Audio Output (PCM5102A)

The PCM5102A line-out runs in parallel with HDMI audio; both are fed from the same 48 kHz / 16-bit stereo mixer. `J12` feeds the L/G/R input of an external PAM8403 6 W module; `J13` supplies its +5 V rail through D4 (SS34 Schottky, backfeed block) and F2 (1.5 A PTC). `R88`–`R90` are the 22 Ω I²S series resistors placed at J6. See PRD 3.5, 4.1.5 and 7.6.

| Item # | Designator | Qty | Value / Component | Manufacturer | MPN | Package / Footprint | LCSC / Source | Notes & Function |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| 1 | `U19` | 1 | Stereo I²S DAC, 2.1 Vrms line-out | Texas Instruments | PCM5102APWR | TSSOP-20 | LCSC: C107671 (extended) | `I2S_BCK/LRCK/DIN` from SO-DIMM 51 (BCK) / 53 (DIN) / 57 (LRCK); `SCK` grounded, internal PLL |
| 2 | `U20` | 1 | Dual-line ESD clamp | TECH PUBLIC / ST | USBLC6-2SC6 | SOT-23-6 | LCSC: C2827654 (extended) | Clamps `AUDIO_L`/`AUDIO_R` at J12 |
| 3 | `J12` | 1 | 3-pin SH1.0 line input, vertical | JST | BM03B-SRSS-TB(LF)(SN) | `Connector_JST:JST_SH_BM03B-SRSS-TB_1x03-1MP_P1.00mm_Vertical` | LCSC: C160389 (extended) | Pin 1 L, pin 2 GND, pin 3 R; to PAM8403 input |
| 4 | `J13` | 1 | 2-pin PH2.0 power output, vertical THT | JST | B2B-PH-K-S(LF)(SN) | `Connector_JST:JST_PH_B2B-PH-K_1x02_P2.00mm_Vertical` | LCSC: C131337 (extended) | Pin 1 +5V_AMP, pin 2 GND; output only |
| 5 | `D4` | 1 | 3 A 40 V Schottky | MDD | SS34 | SMA | LCSC: C8678 (basic) | Series backfeed block, +5V_MAIN → +5V_AMP_D |
| 6 | `F2` | 1 | 1.5 A hold / 3 A trip PTC, 16 V | YTL | 1812L150/16V | 1812 | LCSC: C49318452 (extended, hand-fit) | +5V_AMP branch protection |
| 7 | `C53` | 1 | 10 →F 25 V X5R | Samsung | CL10A106MA8NRNC | 0603 | LCSC: C96446 (basic) | +5V_AMP bypass |
| 8 | `FB1` | 1 | Ferrite bead 600 Ω @ 100 MHz | Sunlord | GZ1608D601TF | 0603 SMD | LCSC: C1002 (basic) | `+3V3_FPGA` → `AVDD` isolation |
| 9 | `R88`–`R90` | 3 | 22 Ω ±1% | Uni-Royal | 0402WGF220JTCE | 0402 SMD | LCSC: C25092 (basic) | I²S series damping at J6 |
| 10 | `R91` | 1 | 10 kΩ ±1% | Uni-Royal | 0402WGF1003TCE | 0402 SMD | LCSC: C25744 (basic) | `XSMT` pull-up to `+3V3_FPGA` |
| 11 | `R92`, `R94` | 2 | 470 Ω ±1% | Uni-Royal | 0402WGF4700TCE | 0402 SMD | LCSC: C25117 (basic) | Output series resistors |
| 12 | `R93`, `R95` | 2 | 100 kΩ ±1% | Uni-Royal | 0402WGF1003TCE | 0402 SMD | LCSC: C25741 (basic) | Output bleed to GND |
| 13 | `C41`, `C44`, `C49`, `C51` | 4 | 10 µF 25 V X5R/X7R | Samsung / Murata | CL05A106KA5NNNC class | 0603 SMD | LCSC: C96446 (basic) | AVDD/DVDD bulk and output AC coupling |
| 14 | `C42`, `C43`, `C48` | 3 | 100 nF 25 V X7R | Samsung | CL05B104KO5NNNC | 0402 SMD | LCSC: C1525 (basic) | Decoupling |
| 15 | `C45`–`C47` | 3 | 1 µF 25 V X7R | Samsung | CL05A105KA5NQNC | 0402 SMD | LCSC: C52923 (basic) | CAPP-CAPM, VNEG, LDOO |
| 16 | `C50`, `C52` | 2 | 4.7 nF 50 V X7R | FH | 0402B472K500NT | 0402 SMD | LCSC: C1538 (basic) | Output RC filter to GND (470 R + 4.7 nF, f<sub>c</sub> about 72 kHz, -0.3 dB at 20 kHz) |

### 2.11 Standard Passive Components (Resistors & Capacitors Summary)

Quantities count both sides. The bottom-side instances are 0805 with the codes in §1a; the top-side ones are 0402 (the 10 µF caps are 0603).

| Component Description | Value / Rating | Qty (Est.) | Suggested Part / Footprint | Purpose / Locations |
| :--- | :--- | :---: | :--- | :--- |
| Ceramic Decoupling / Filter Cap | $100\text{ nF}$ 16V X7R, LCSC C1525 (basic) | 16 | 0402 SMD | See the schedule in 2.11a: 10 decoupling (includes `C40`), 2 button debounce (MENU, CAPTURE), `C_IN_BYP`, `C_HOST_HF` (`C39`), items 42 and 53 (the ADC sense filter, supervisor and TUSB320 caps are rev2) |
| Ceramic Bulk Capacitor | $10\,\mu\text{F}$ 25V X5R, LCSC C96446 (basic) | 6 | 0603 SMD | SRAM, ESP32, SD card, LDO input, HDMI pin 18, `HDMI_3V3` (the Tang module has its own 3.3 V and 5 V filtering, so none is added at the socket) |
| Ceramic Bulk Capacitor | $47\,\mu\text{F}$ 6.3V X5R, LCSC C16780 (basic) | 1 | 0805 SMD | Port 2 USB host droop bulk capacitor (`C38`) |
| Ceramic Misc | $1\,\mu\text{F}$ 25V X5R, LCSC C52923 (basic) | 1 | 0402 SMD | ESP32 `EN` reset capacitor |
| Series Damping Resistor | $22\,\Omega$ (C25092) / $33\,\Omega$ (C25105) | 8 / 6 | 0402 SMD (`R30` 0805, bottom) | 22 Ω: master clock, `PHI2`, `SD_CLK`, USB D+/D- (`R81`, `R82`), I²S at J6 (`R88`–`R90`); 33 Ω: SPI SCK/MOSI/MISO, JTAG buffer outputs (TCK, TMS, TDI) |
| 10 kΩ Resistor (C25744) | $10\text{ k}\Omega \pm 1\%$ | 18 | 0402 SMD | Pull-ups: SRAM `CE#`, CPU `BE`, `SOB`, SPI `CS`, ESP32 `EN`, microSD `CMD`/`DAT0`-`DAT3`, JTAG `TMS`/`TDI`, `JTAG_SEL`, USB host fault `R80`; `RESB` pull-down; HPD divider (2); CH340 auto-reset base resistors (2) |
| Discrete Pull-Up Resistor | $4.7\text{ k}\Omega \pm 1\%$ (C25900) | 8 | 0402 SMD | I2C SDA/SCL, CPU `RWB`, `IRQB`, `NMIB`, `RDY`, Wing ID I²C `WING_SDA` / `WING_SCL` (`R74`, `R75`) |
| Pull-Down Resistor | $100\text{ k}\Omega \pm 1\%$ (C25741) | 1 | 0402 SMD | `R_HOST_EN` (`R79`) pulldown on TPS2051C enable (ESP32 GPIO 39) |
| LED Current Limiter Resistor | $470\,\Omega - 1\,\text{k}\Omega \pm 1\%$ | 5 | 0402 SMD | 470 Ω: Power, Run, Drive 1, Drive 2; 1 kΩ: Done |

### 2.11a Decoupling and Bulk Capacitor Schedule (Rev 1 mainboard)

Every powered IC pin group gets a 100 nF ceramic as close to the pin as possible, plus the bulk capacitor shown. The Tang module carries its own FPGA, DDR3 and buck decoupling, so none is added for the FPGA pins. `Y_OSC1`, `C_HOST_HF`, `C_HDMI_HF`, `C_LDO_IN`, `C_LDO_OUT` and `C_BULK_VBUS` are separate numbered items above.

| Location | 100 nF (C1525 0402 top, C49678 0805 bottom) | 10 µF (C96446 25 V 0603 top, C15850 25 V 0805 bottom; `C11` C15525 6.3 V 0402 on `+3V3_ESP`) | 47 µF 6.3 V (C16780 0805) | Other |
| :--- | :---: | :---: | :---: | :--- |
| W65C02S CPU (VDD pins 9 and 37) | 2 | | | |
| IS61WV1288 SRAM (VDD pins 8 and 24) | 1 | 1 (under the chip) | | |
| ESP32-S3 module 3V3 pin | 1 (`C8`) | 1 (`C11`) | | 1 µF (C52923) on `EN`; `C13` (10 µF) is extra bulk on the same plane island |
| AMS1117-3.3 LDO | | | | 10 µF input (item 8a, `C_LDO_IN`) and 22 µF electrolytic output (item 8b, `C_LDO_OUT`); no extra 100 nF (the ESP32 and CH340 have their own) |
| CH340C (`VCC`) | 1 | | | |
| 74CBTLV3257PW (`U_JTAG_SEL`) | 1 | | | |
| MAX803 supervisor (rev2 only, not fitted in rev1) | 1 | | | |
| `HDMI_3V3` (TMDS bias rail, after `D3`) | 1 | 1 | | |
| MicroSD socket (`C_SD_BYP` `C34`, `C_SD_BULK` `C35`) | 1 | 1 (same plane island as pin 4, by the SD ESD arrays) | | |
| SO-DIMM socket, 3.3 V pins | | | | none: the Tang module filters its own rails |
| SO-DIMM socket, 5 V pins | | | | none: the module has 4 x 22 µF on 5 V plus a 10 µF per buck input |
| USB-C 5 V input (`C_IN_BYP` 100 nF, `C_IN_EL`) | 1 | | | `C_IN_EL`: 22 µF 50 V radial electrolytic (C47344185, same part as item 8b, hand-soldered), damps lab-lead ringing |
| Port 2 USB host 5 V (`C38`, `C39`) | 1 (`C39`) | | 1 (`C38`, 47 µF 0805) | |
| HDMI pin 18 (items 41, 42) | (item 42) | (item 41) | | |
| Button debounce (MENU, CAPTURE; RESET, BOOT and EN have none) | 2 | | | |
| TUSB320 decoupling (`C_TUSB_BYP`) & `V5_SENSE` filter (rev2 only, not fitted in rev1) | 2 | | | |
| DS3231MZ RTC `U_RTC` (`U5`, fitted, `C107410`) | 1 (`C6`, within 4 mm) | | | |
| **Totals (fitted)** | **11 here + 2 debounce + `C_IN_BYP` + items 42, 53 = 16** | **6 including items 8a and 41** | **1** | 2 x 22 µF electrolytic (`C_IN_EL`, item 8b) |

The 100 nF debounce capacitors are 25 V in the PRD; the 50 V basic part replaces them. `USBLC6` ESD arrays and the LEDs need no capacitor.


---

## 3. Optional Disk II Add-On Module (Rev 2 "Iron Wing" Daughterboard BOM)

When physical vintage drive support is required (Apple 5.25" Disk II A2M0003, UniDisk, Apple 3.5", or external DB-19 daisy-chain), this optional modular daughtercard ("Iron Wing", PRD §5.2.2) mates directly with the shared expansion bus `J_EXP_BUS` (`J8`) on the mainboard and provides a `J_BUS_OUT` socket for daisy-chaining additional Wings.

**Design Rationale:** Real physical Disk II floppy drives are owned by a small minority of retro collectors; physical drive support is a desirable retro option ("nice to have"), but completely **non-essential** for normal system use since 100% of software runs virtually from the onboard MicroSD card via `.dsk`, `.woz`, and SmartPort volumes. Keeping all 12 V power generation, motor switching, and level translation isolated on this optional daughtercard allows the main mainboard to remain simple, cool, low-cost, and purely 5.0 V native.

For simplicity and rugged reliability, the daughterboard is powered directly by a standard **12.0 V DC barrel jack ($5.5\text{ mm} \times 2.5\text{ mm}$, center-positive `+`)** with reverse-polarity protection, eliminating any requirement for complex USB-PD negotiation silicon.

### 3.1 Active Silicon & Transistors (Daughterboard)

| Item # | Designator | Qty | Description | Manufacturer | Manufacturer Part # | Package / Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| D0a | `U_WING_MCU` | 1 | 32-Bit RISC-V Wing Management MCU (I²C Slave, ADC) | WCH | `CH32V003F4P6` / `J4M6` | TSSOP-20 / SOP-8 | LCSC: C5322039 / C5322038 | Wing ID & live status I²C slave (`0x58` on `WING_SDA`/`WING_SCL`), open-drain `WING_INT_N`, monitors +12V / −12V via ADC, and gates `Q_DISK2` when $+12\text{ V} \ge 10.8\text{ V}$ (PRD §5.2.8). |
| D0 | `Q_POLARITY_12V` | 1 | P-Channel Power MOSFET (-30V, -4.1A, $44\,\text{m}\Omega$) | Alpha & Omega Semi | `AO3401A` | SOT-23-3 | LCSC: C15127 (basic) | Reverse-polarity protection switch on 12V barrel jack input (`J_DC12`), drops $< 40\text{ mV}$ under 0.9A seek load. |
| D1 | `U_BUF_DII1` | 1 | Octal Bus Transceiver (3.3V $\rightarrow$ 5.0V Level Shifter) | Texas Instruments | `SN74HCT245PWR` | TSSOP-20 | LCSC: C6779 | Hardwired unidirectional ($A \rightarrow B$) driver for 8 output signals: `PH0..3`, `WRREQ*`, `WRDATA`, `/ENABLE1`, `/ENABLE2`. $V_{CC} = 5.0\text{ V}$. $\Delta V_H = 1.1\text{ V}$. $\pm 35\text{ mA}$ drive. |
| D2 | `U_BUF_DII2` | 1 | Quad 5V-Tolerant Buffer (5.0V $\rightarrow$ 3.3V Level Shifter) | Texas Instruments / Nexperia | `74LVC125APWR` | TSSOP-14 | LCSC: C6059 | 5V-tolerant level shifter for drive input signals: `RDDATA` (Pin 16) and `/WRPROT` (Pin 20). $V_{CC} = 3.3\text{ V}$. Propagation delay $< 3.8\text{ ns}$. |
| D3 | `Q_DISK1` | 1 | P-Channel Power MOSFET (-30V, -4.1A, $44\,\text{m}\Omega$) | Alpha & Omega Semi | `AO3401A` | SOT-23-3 | LCSC: C15127 (basic) | High-side power switch gating 12V barrel jack power to drive spindle/stepper motor rail `+12V_DISK`. |
| D4 | `Q_DISK2` | 1 | N-Channel Small-Signal MOSFET (60V, 115mA) | Diodes Inc. / Onsemi | `2N7002` | SOT-23-3 | LCSC: C8545 (basic) | Gate driver for `Q_DISK1`. Driven by the Wing management MCU (CH32V003, PRD 5.2.8); on only while the 12 V input is at least 10.8 V. |
| D5 | `U_PUMP1` | 1 | Switched-Capacitor Inverting Voltage Regulator | Analog Devices / TI | `LT1054CS8#PBF` | SOIC-8 | LCSC: C579622 (about $15 each: the dearest part on the Wings) | Inverts $+12\text{ V}$ to $-12\text{ V}$ ($100\text{ mA}$ max) for vintage Disk II (A2M0003) MC3470 read pre-amp bias. |
| D6 | `Q_M12_SD`| 1 | N-Channel Small-Signal MOSFET (60V, 115mA) | Diodes Inc. / Onsemi | `2N7002` | SOT-23-3 | LCSC: C8545 (basic) | Soft-switch shutdown clamp on LT1054 Pin 1 (`FB/SD`). Gate pulled HIGH to +3.3V by `R_M12_PU` (shutdown by default; the FPGA drives the gate low via `DII_BUFOE*` only when a physical drive mode is selected in the OSD). |

### 3.2 Circuit Protection & Clamps (Daughterboard)

| Item # | Designator | Qty | Description | Manufacturer | Manufacturer Part # | Package / Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| D7 | `U_ESD_DII1` | 1 | 4-Channel Low-Capacitance TVS Diode Array | Semtech / ProTek | `SRV05-4 (MSKSEMI)` | SOT-23-6 | LCSC: C2836319 | ESD protection clamp on drive interface pins: `PH0`, `PH1`, `PH2`, `PH3`. |
| D8 | `U_ESD_DII2` | 1 | 4-Channel Low-Capacitance TVS Diode Array | Semtech / ProTek | `SRV05-4 (MSKSEMI)` | SOT-23-6 | LCSC: C2836319 | ESD protection clamp on drive interface pins: `WRREQ*`, `WRDATA`, `/ENABLE1`, `RDDATA`. |
| D9 | `D_TVS_DISK12` | 1 | Unidirectional TVS Diode (15V Stand-Off, 400W) | Littelfuse / SMC | `SMAJ15A` | DO-214AC (SMA) | LCSC: C113958 | Inductive kickback and surge clamp across `+12V_DISK` to GND, protecting against motor disconnect spikes. |
| D10 | `D_CLAMP_M12` | 1 | Schottky Barrier Diode (40V, 1A, $V_F = 0.38\text{V}$) | Diodes Inc. | `1N5819WS` | SOD-323 | LCSC: C191023 (basic) | Substrate latch-up clamp: Anode to `-12V_DISK`, Cathode to GND. Clamps Pin 5 $\le +0.3\text{ V}$. |
| D11 | `F_DISK_5V` | 1 | Resettable PTC Fuse (500mA Hold, 1000mA Trip) | Bourns | `MF-MSMF050-2` | 1812 SMD | LCSC: C17313 (Bourns 500 mA 1812) | Protects mainboard `+5V_MAIN` rail against reversed or misaligned ribbon cable short circuits. |
| D11a| `F_DISK_12V`| 1 | Resettable PTC Fuse (1.5A Hold, 3.0A Trip) | Bourns / Bel Fuse | `MF-MSMF150-2` | 1812 SMD | LCSC: C142805 (Littelfuse 1.5 A 1812) | Protects 12V barrel jack input against motor stalls and cable short circuits. |

### 3.3 Connectors & Hardware (Daughterboard)

| Item # | Designator | Qty | Description | Manufacturer | Manufacturer Part # | Package / Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| D12 | `J_BUS_IN` | 1 | PCIe x8 98-Pin Card Edge Fingers ($1.0\text{ mm}$ pitch, 1.60 mm board) | PCB Etched / hard gold | N/A (PCB Feature) | Connector_PCBEdge:BUS_PCIexpress_x8 (staggered: short signal fingers) | $0.00 (PCB Gold Fingers) | Coplanar bus input: plugs into the mainboard `J_EXP_BUS` socket (or the preceding Wing's `J_BUS_OUT` socket), carrying the Apple //e CPU bus and the Disk II / SmartPort signals. Replaces the former 16-pin mainboard header. |
| D12a| `J_BUS_OUT` | 1 | 98-Pin PCIe x8 Straddle-Mount Edge Socket ($1.0\text{ mm}$ pitch, accepts a 1.60 mm card) | Samtec | `PCIE-098-02-F-D-EMS2` | Same footprint as the mainboard `J8` | LCSC: C5016197 | Coplanar daisy-chain bus output socket: passes all expansion bus signals straight through to the next Wing's `J_BUS_IN` fingers (PRD §5.2.7). |
| D13 | `J_DISK1` | 1 | 20-Pin ($2 \times 10$) Shrouded Box Header, 2.54mm | Wurth / Amphenol | `61202021621` | $2 \times 10$ Shrouded Box Header | LCSC: C9039 (BOOMELE 2x10 box header) | Apple II 20-pin ribbon cable connector with center polarization notch. |
| D14 | `J_DB19` | 1 | DB-19 Right-Angle D-Sub Connector (Apple II Drive) | NorComp / IEC | DB-19 (Apple II Disk Port) | Through-Hole R/A | Vintage Sourcing | External Apple 5.25 / UniDisk 3.5 daisy-chain drive port. |
| D15 | `J_DC12` | 1 | 5.5mm x 2.5mm DC Barrel Jack, Right-Angle | Korean Hroparts / CUI | `DC-005` (2.5mm pin) / `PJ-002BH` | Through-Hole R/A | LCSC: C7507454 (SHOU HAN, 2.5 mm pin) | Primary autonomous 12V DC power input (center-positive `+`) for vintage floppy drive motors. |
| D16 | `JP_MINUS12` | 1 | $1 \times 2$ (2-Pin) Male Pin Header with Shunt | Wurth / Multicomp | `61300211121` | $1 \times 2$ 2.54mm Header + Shunt | LCSC: C32713268 | Physical air-gap jumper in series with Pin 9 (`-12V_DISK`). Remove when connecting Floppy Emu or Apple 3.5" drives. |

### 3.4 Passives & Resistor Networks (Daughterboard)

| Item # | Designator | Qty | Description | Value / Rating | Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- |
| D17 | `C_PUMP1`, `C_PUMP2` | 2 | Ceramic Flying & Reservoir Capacitors | $10\,\mu\text{F}$ 25V X7R | 0805 SMD | LCSC: C15850 (basic) | LT1054 charge pump flying capacitor and output reservoir filter. |
| D18 | `C_BYP_DII1`, `C_BYP_DII2` | 2 | Ceramic Decoupling Capacitors | $100\text{ nF}$ 50V X7R | 0805 SMD | LCSC: C49678 (basic) | Local supply decoupling for `U_BUF_DII1` (+5V) and `U_BUF_DII2` (+3.3V). |
| D19 | `C_SOFT_START` | 1 | Gate Slew-Rate Capacitor | $100\text{ nF}$ 25V X7R | 0805 SMD | LCSC: C49678 (basic) | Sets $\approx 10\text{ ms}$ soft-start ramp on `Q_DISK1` gate to eliminate motor inrush voltage sag. |
| D20 | `C_BULK_12V` | 1 | Aluminum / Tantalum Bulk Capacitor | $47\,\mu\text{F}$ 25V / 35V | SMD 6.3 mm (or 3528 B) | LCSC: C2836440 (47 µF 35 V, 6.3 x 5.4 mm) | Input bulk filter capacitor on `J_DC12` 12V entry to absorb motor seek transients. |
| D21 | `RA_DII_TERM1`, `RA_DII_TERM2` | 2 | Isolated Resistor Arrays ($10\text{ k}\Omega \times 4$) | $10\text{ k}\Omega \pm 5\%$ Array | 0805 SMD | use 4 discrete 10 kΩ 0805, C17414 (basic) | Fail-safe termination pull-ups (`WRREQ*`, `/ENABLE1/2`, `RDDATA`, `/WRPROT`) and pull-downs (`PH0..3`, `WRDATA`). |
| D22 | `RA_DII_DAMP1`, `RA_DII_DAMP2` | 2 | Isolated Resistor Arrays ($22\,\Omega \times 4$) | $22\,\Omega \pm 5\%$ Array | 0805 SMD | use 4 discrete 22 Ω 0805, C17561 (basic) | Series damping resistors placed on 8 buffer output lines near `J_DISK1` to suppress ribbon ringing. |
| D23 | `R_POLARITY_PU` | 1 | Resistor | $100\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C149504 (basic) | Gate pull-down to GND for reverse-polarity P-FET `Q_POLARITY_12V` (keeps switch ON under positive voltage). |
| D24 | `R_DISK_PU` | 1 | Resistor | $100\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C149504 (basic) | Pull-up from `Q_DISK1` gate to 12V DC input rail (keeps switch OFF until `Q_DISK2` turns ON). |
| D25 | `R_DISK_GATE` | 1 | Resistor | $100\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C149504 (basic) | Series resistor between `Q_DISK2` drain and `Q_DISK1` gate (forms RC filter with `C_SOFT_START`). |
| D26 | `R_M12_PU` | 1 | Resistor | $100\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C149504 (basic) | Pull-up from `Q_M12_SD` gate to `+3V3_FPGA` (holds LT1054 in shutdown mode by default). |
| D27 | `R_DII_BUFOE_PU` | 1 | Resistor | $10\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C17414 (basic) | Pull-up on `DII_BUFOE_N` to `+3V3_FPGA`; keeps the 74HCT245 / 74LVC125 buffers tri-stated until the FPGA enables them. Lives on the Wing, not the mainboard. |
| D28 | `R_DISK_GATE_PD` | 1 | Resistor | $100\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C149504 (basic) | Pull-down on the `Q_DISK2` gate; keeps the Iron Wing 12 V high-side switch OFF until the Wing MCU enables it (and whenever the mainboard is off). Lives on the Wing, not the mainboard. |

---

## 4. Optional Daisy-Chainable Apple //e Gold Wing (Rev 2 Daughterboard BOM)

When physical vintage expansion cards are required (Mockingboard stereo audio, Super Serial Card, CP/M Z80 SoftCard, Grappler+ printer interface, or vintage Disk II controller cards), this modular daughtercard ("Gold Wing", PRD §5.2.3) connects to socket `J_EXP_BUS` (`J8`) on the mainboard.

Multiple Gold Wings can be **daisy-chained** coplanar on the PCIe x8 bus: each Wing's `J_BUS_IN` fingers plug into the mainboard `J8` socket or the previous Wing's `J_BUS_OUT` socket. Each Gold Wing features an authentic **50-pin Apple II card edge connector**, a **3-position slot number jumper (`JP_SLOT`, Slot 1–7)**, autonomous onboard address decoding qualified by `EXP_IOSTROBE_N`, a gated dual-supply data bus translator (`SN74LVC8T245PWR`) that prevents daisy-chain bus contention, open-drain control buffering (`74LVC07`), a Wing management MCU (`CH32V003`), and an autonomous multi-rail power delivery system (+5V, +12V, −12V, −5V). The mainboard supplies this Wing with only the bus signals and the shared +5 V / +3.3 V rails; the −12 V, −5 V, level translation, decoding, buffering and protection are all on the Wing.

### 4.1 Active Silicon, Decoders & Transceivers (Gold Wing)

| Item # | Designator | Qty | Description | Manufacturer | Manufacturer Part # | Package / Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| S0 | `U_WING_MCU` | 1 | 32-Bit RISC-V Wing Management MCU (I²C Slave, ADC) | WCH | `CH32V003F4P6` / `J4M6` | TSSOP-20 / SOP-8 | LCSC: C5322039 / C5322038 | Wing ID & live status I²C slave (`0x50 + JP_SLOT` on `WING_SDA`/`WING_SCL`), open-drain `WING_INT_N`, monitors +12V / −12V and `JP_5V_SRC` (PRD §5.2.8). |
| S1 | `Q_POLARITY_S12` | 1 | P-Channel Power MOSFET (-30V, -4.1A, $44\,\text{m}\Omega$) | Alpha & Omega Semi | `AO3401A` | SOT-23-3 | LCSC: C15127 (basic) | Reverse-polarity protection switch on 12V barrel jack (`J_DC12_SLOT`), drops $< 40\text{ mV}$ under 1.0 A card load. |
| S2 | `U_DATA_BUF` | 1 | Octal Dual-Supply Translating Bus Transceiver (3.3V Bus $\leftrightarrow$ 5.0V Card) | Texas Instruments | `SN74LVC8T245PWR` | TSSOP-24 | LCSC: C16106 | Dual-supply (`VCCA = 3.3V`, `VCCB = +5V_SLOT`) bidirectional data translator between bus `D[7:0]` and slot `D[7:0]`. Direction set by `R/W`; `/OE` strictly gated by onboard slot address match and `EXP_IOSTROBE_N` (PRD §5.2.3 item 4). |
| S2a| `U_OD_BUF` | 1 | Hex Open-Drain Buffer with 5V-Tolerant Inputs | Texas Instruments / Nexperia | `SN74LVC07APWR` | TSSOP-14 | LCSC: C70303 | Drives bus open-drain lines (`IRQB`, `NMIB`, `RDY`, `EXP_INH_N`) from card-side `/IRQ`, `/NMI`, `RDY`, `/INH`; powered from Wing 3.3 V (PRD §5.2.3 item 4). |
| S2b| `U_LDO33` | 1 | 3.3 V Low-Dropout Linear Regulator (600 mA) | Diodes Inc. | `AP2112K-3.3TRG1` | SOT-23-5 | LCSC: C51118 | Local 3.3 V rail for `U_DATA_BUF` (`VCCA`), `U_OD_BUF`, and decoder logic (PRD §5.2.3 item 4). |
| S2c| `U_BUCK5` | 1 | 12 V $\rightarrow$ 5.0 V 2 A Synchronous Step-Down Converter | TI / Silergy | `TPS562201DDCR` | SOT-23-6 | LCSC: C99502 | Supplies local +5.0 V slot power when `JP_5V_SRC` is set to `LOCAL` for high-current cards (PRD §5.2.3 item 5). |
| S3 | `U_ADDR_BUF1`, `U_ADDR_BUF2` | 2 | Octal Non-Inverting Buffer / Line Driver | Texas Instruments | `SN74HCT541PWR` | TSSOP-20 | LCSC: C436096 | Buffers address lines `A[15:0]` and clocks (`PHI0`, `7M`, `Q3`) to isolate CPU/FPGA from vintage card capacitive trace loading. |
| S4 | `U_DEC_COMP` | 1 | 8-Bit Magnitude / Identity Comparator | Texas Instruments | `SN74HC688PWR` | TSSOP-20 | LCSC: C132045 (HC part: its inputs are driven by 5 V HCT541 outputs) | Onboard address comparator: matches `A[15:8]` to `$C0` for I/O space decoding, qualified by `EXP_IOSTROBE_N`. |
| S5 | `U_DEC_SLOT` | 1 | 3-to-8 Line Decoder / Demultiplexer | Texas Instruments | `SN74HCT138PWR` | TSSOP-16 | LCSC: C8115 | Generates local `/DEVICE_SELECT` (Pin 41, 16 bytes) and `/IO_SELECT` (Pin 1, 256 bytes) matched against jumper `JP_SLOT` and gated by `EXP_IOSTROBE_N`. |
| S6 | `U_PUMP_S12` | 1 | Switched-Capacitor Inverting Voltage Regulator | Analog Devices / TI | `LT1054CS8#PBF` | SOIC-8 | LCSC: C579622 (about $15 each: the dearest part on the Wings) | Inverts $+12.0\text{ V}$ to $-12.0\text{ V}$ ($100\text{ mA}$ max) for vintage RS-232 drivers (MC1488) and op-amp filters. |
| S7 | `U_REG_M5` | 1 | 3-Terminal Negative Voltage Regulator (-5.0V, 100mA) | ON Semi / TI | `L79L05ABUTR` (negative, SOT-89) | SOIC-8 / SOT-89 | LCSC: C157452 | Regulates $-12.0\text{ V}$ down to $-5.0\text{ V}$ for vintage expansion cards with 4116 DRAMs or substrate-biased analog ICs. |

### 4.2 Circuit Protection & Clamps (Gold Wing)

| Item # | Designator | Qty | Description | Manufacturer | Manufacturer Part # | Package / Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| S8 | `D_TVS_SLOT12` | 1 | Unidirectional TVS Diode (15V Stand-Off, 400W) | Littelfuse / SMC | `SMAJ15A` | DO-214AC (SMA) | LCSC: C113958 | Transient overvoltage and inductive kickback clamp across `+12V_SLOT` to GND. |
| S9 | `D_CLAMP_SM12` | 1 | Schottky Barrier Diode (40V, 1A, $V_F = 0.38\text{V}$) | Diodes Inc. | `1N5819WS` | SOD-323 | LCSC: C191023 (basic) | Substrate latch-up protection diode for LT1054 Pin 5. Clamps Pin 5 to $\le +0.3\text{ V}$. |
| S10| `F_SLOT_5V` | 1 | Resettable PTC Fuse (1.5A Hold, 3.0A Trip) | Bourns / Bel Fuse | `MF-MSMF150-2` | 1812 SMD | LCSC: C142805 (Littelfuse 1.5 A 1812) | Protects mainboard `+5V_MAIN` rail against slot card short circuits. |
| S11| `F_SLOT_12V` | 1 | Resettable PTC Fuse (1.5A Hold, 3.0A Trip) | Bourns / Bel Fuse | `MF-MSMF150-2` | 1812 SMD | LCSC: C142805 (Littelfuse 1.5 A 1812) | Protects 12V barrel jack power input against expansion card motor/amplifier short circuits. |

### 4.3 Connectors & Hardware (Gold Wing)

| Item # | Designator | Qty | Description | Manufacturer | Manufacturer Part # | Package / Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- | :--- |
| S12| `J_SLOT_EDGE` | 1 | 50-Pin ($2 \times 25$) 0.100" Card Edge Connector Socket | EDAC / Sullins | `345-050-520-202` / `EBC25DREH` | 50-Pin Edge Socket (2.54mm pitch) | Mouser: 587-345-050-520-202 | Standard Apple II/IIe expansion card slot connector for vintage peripheral cards. |
| S13| `J_BUS_IN` | 1 | PCIe x8 98-Pin Card Edge Fingers ($1.0\text{ mm}$ pitch, 1.60 mm board) | PCB Etched / hard gold | N/A (PCB Feature) | Connector_PCBEdge:BUS_PCIexpress_x8 (staggered: short signal fingers) | $0.00 (PCB Gold Fingers) | Coplanar bus input: plugs into the mainboard `J_EXP_BUS` socket or the preceding Wing's `J_BUS_OUT` socket. |
| S14| `J_BUS_OUT` | 1 | 98-Pin PCIe x8 Straddle-Mount Edge Socket ($1.0\text{ mm}$ pitch, accepts a 1.60 mm card) | Samtec | `PCIE-098-02-F-D-EMS2` | Same footprint as the mainboard `J8` | LCSC: C5016197 | Coplanar daisy-chain bus output socket: passes all signals straight through to the next Wing's `J_BUS_IN` fingers. |
| S15| `J_DC12_SLOT` | 1 | 5.5mm x 2.5mm DC Barrel Jack, Right-Angle | Korean Hroparts / CUI | `DC-005` (2.5mm pin) / `PJ-002BH` | Through-Hole R/A | LCSC: C7507454 (SHOU HAN, 2.5 mm pin) | Autonomous 12.0 V DC power input (center-positive `+`) for expansion card motors/audio amps. |
| S16| `JP_SLOT` | 1 | $2 \times 3$ (6-Pin) Male Header with 3 Shunts | Harwin / Wurth | `M20-9980346` + `M7566-05` | $2 \times 3$ 2.54mm Header + Shunts | no 2x3 header found at JLCPCB: through-hole, source elsewhere | 3-position binary slot selection jumper (configures daughtercard for Slot 1 through 7). |
| S17| `JP_PWR_LINK` | 1 | $1 \times 2$ (2-Pin) Male Pin Header with Shunt | Harwin / Wurth | `M20-9990246` + `M7566-05` | $1 \times 2$ 2.54mm Header + Shunt | LCSC: C32713268 | Auxiliary 12V/GND power link jumper to daisy-chain 12V power to adjacent low-power Gold Wings. |
| S17a| `JP_5V_SRC` | 1 | $1 \times 3$ (3-Pin) Male Pin Header with Shunt | Harwin / Wurth | `M20-9990346` + `M7566-05` | $1 \times 3$ 2.54mm Header + Shunt | LCSC: C2337 | Selects slot +5V source: `BUS` (`+5V_MAIN` from `J_BUS_IN`) or `LOCAL` (onboard 12V $\rightarrow$ 5V buck `U_BUCK5`, PRD §5.2.3 item 5). |

### 4.4 Passives & Resistor Networks (Gold Wing)

| Item # | Designator | Qty | Description | Value / Rating | Footprint | Sourcing / LCSC | Electrical & Functional Role |
| :---: | :--- | :---: | :--- | :--- | :--- | :--- | :--- |
| S18| `C_BULK_SLOT12` | 1 | Aluminum / Tantalum Bulk Capacitor | $47\,\mu\text{F}$ 25V / 35V | SMD 6.3 mm (or 3528 B) | LCSC: C2836440 (47 µF 35 V, 6.3 x 5.4 mm) | Input bulk filter capacitor on `J_DC12_SLOT` entry. |
| S19| `C_PUMP_S1`, `C_PUMP_S2` | 2 | Ceramic Flying & Reservoir Capacitors | $10\,\mu\text{F}$ 25V X7R | 0805 SMD | LCSC: C15850 (basic) | LT1054 charge pump flying capacitor and −12V output reservoir filter. |
| S20| `C_OUT_M5` | 1 | Ceramic Output Filter Capacitor | $2.2\,\mu\text{F}$ 25V X7R | 0805 SMD | LCSC: C277470 (extended, 2.2 µF 25 V) | Output smoothing filter capacitor for −5.0V linear regulator `U_REG_M5`. |
| S21| `C_BYP_SLOT` | 6 | Ceramic Decoupling Capacitors | $100\text{ nF}$ 50V X7R | 0805 SMD | LCSC: C49678 (basic) | Local high-frequency bypass decoupling at $V_{CC}$ of each active buffer, decoder, and edge slot. |
| S22| `RA_SLOT_PU` | 1 | Isolated Resistor Array ($4.7\text{ k}\Omega \times 4$) | $4.7\text{ k}\Omega \pm 5\%$ Array | 0805 SMD | use 4 discrete 4.7 kΩ 0805, C17673 (basic) | Pull-up resistors to `+5V_SLOT` **on the card side only** (before `U_OD_BUF`) for slot control lines: `/IRQ`, `/NMI`, `RDY`, `/INH` (no pull-ups on the 3.3V bus side; PRD §5.2.3 item 4). |
| S23| `R_POLARITY_PU` | 1 | Resistor | $100\text{ k}\Omega \pm 5\%$ | 0805 SMD | LCSC: C149504 (basic) | Gate pull-down to GND for reverse-polarity P-FET `Q_POLARITY_S12`. |
| S24| `RA_SLOT_JPU` | 1 | Isolated Resistor Array ($10\text{ k}\Omega \times 4$) | $10\text{ k}\Omega \pm 5\%$ Array | 0805 SMD | use 4 discrete 10 kΩ 0805, C17414 (basic) | Pull-up resistors on 3-bit slot configuration jumper inputs `JP_SLOT`. |

