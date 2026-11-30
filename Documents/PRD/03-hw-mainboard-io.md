# 3. Mainboard: HDMI, SD, RTC, UI, BOM

> Part of the Q2e PRD, see [index](00-index.md).

## 3.1 HDMI Video & Digital Audio Hardware Interface Circuitry

The mainboard implements a broadcast-compliant **HDMI Type-A video and digital audio output interface** operating at **720×480p @ 59.94 Hz (CEA-861 VIC 2)**. The physical design is directly derived from and fully pin-compatible with the Sipeed Tang Primer 20K Dock reference design (`Tang_Primer_20K_Dock_3714_Schematics.pdf`, Sheet 5, "HDMI_TX/RX"), verified against Gowin GW2A-LV18 Bank 0 and Bank 1 3.3 V I/O capabilities.

```
              [ FPGA Bank 0 & 1 (3.3V LVCMOS, TMDS) + Bank 4 (1.5V, HPD_N) ]
                                              |
                   +--------------------------+--------------------------+
                   |                                                     |
       [ 4x TMDS Differential Pairs ]                             [ Control Signals ]
         (Data 0, Data 1, Data 2, Clock)                         (HPD only; CEC & DDC omitted)
                   |                                                     |
      +------------+------------+                                        |
      | Parallel: 100 Ω (across)|                                        |
      | AC-coupled: 100 nF      |                                        |
      | Bias: 49.9 Ω to HDMI_3V3|                                        |
      +------------+------------+                                        |
                   |                                                     |
                                                  [ HPD divider + NPN to 1.5 V ]
                                                     (10k / 10k / 220nF / Q_HPD)
                                                      (one MMBT3904, inverted)
                   |                                                     |
                   |                                             [ USBLC6-2SC6    ]
                   |                                               ESD Clamp Array
                   |                                                     |
                   +--------------------------+--------------------------+
                                              |
                                              v
                               [ 19-Pin HDMI Type-A Receptacle ]
                               - Pins 1..12: TMDS Lanes & Shield Grounds
                                - Pins 13..16: NC (CEC & DDC omitted)
                                - Pin 17: HDMI Ground
                               - Pin 18: +5V Power (via B5817WS & 200mA PTC)
                               - Pin 19: Hot Plug Detect (HPD)
```

---

> **Fixed output mode (rev1):** the mainboard produces one video mode only, **720×480p at 59.94 Hz (CEA-861 VIC 2)** with 48 kHz audio. There is no mode selection, scaling or EDID-driven negotiation, so the DDC/EDID channel (pins 15/16) and CEC (pin 13) are not routed and nothing in firmware reads the display's capabilities. A sink that cannot show VIC 2 will show nothing; plug in a different display rather than expecting a fallback mode. Pin 18 (+5 V) and HPD are still provided because sinks use them to detect the source (3.1.3, 3.1.4).

---

### 3.1.1 Complete 19-Pin HDMI Type-A Signal Mapping

The 4 TMDS pairs route from Gowin true differential I/O pins located in **Bank 0** (Data 0, Data 1, Clock) and **Bank 1** (Data 2). Control lines route to Bank 0 and Bank 1 LVCMOS pins:

| HDMI Pin | Signal Name | SO-DIMM Pin | Gowin Ball | I/O Bank | Function & Electrical Characteristics |
| :---: | :--- | :---: | :---: | :---: | :--- |
| **1** | `TMDS Data 2+` | 52 | `K14` | Bank 1 | TMDS differential positive data lane 2 (Red) |
| **2** | `TMDS Data 2 Shield`| GND | GND | PCB GND | Dedicated ground shield for Data 2 |
| **3** | `TMDS Data 2−` | 50 | `K15` | Bank 1 | TMDS differential negative data lane 2 (Red) |
| **4** | `TMDS Data 1+` | 58 | `J15` | Bank 0 | TMDS differential positive data lane 1 (Green) |
| **5** | `TMDS Data 1 Shield`| GND | GND | PCB GND | Dedicated ground shield for Data 1 |
| **6** | `TMDS Data 1−` | 56 | `K16` | Bank 0 | TMDS differential negative data lane 1 (Green) |
| **7** | `TMDS Data 0+` | 64 | `H14` | Bank 0 | TMDS differential positive data lane 0 (Blue + HSYNC/VSYNC) |
| **8** | `TMDS Data 0 Shield`| GND | GND | PCB GND | Dedicated ground shield for Data 0 |
| **9** | `TMDS Data 0−` | 62 | `H16` | Bank 0 | TMDS differential negative data lane 0 (Blue + HSYNC/VSYNC) |
| **10** | `TMDS Clock+` | 68 | `G16` | Bank 0 | TMDS differential positive pixel clock (27.0 MHz) |
| **11** | `TMDS Clock Shield` | GND | GND | PCB GND | Dedicated ground shield for Clock lane |
| **12** | `TMDS Clock−` | 70 | `H15` | Bank 0 | TMDS differential negative pixel clock (27.0 MHz) |
| **13** | `NC (CEC omitted)` | NC | — | — | Unconnected / unrouted; displays auto-standby/wake on TMDS clock activity |
| **14** | `UTILITY / HEC` | NC | — | — | Unconnected / reserved in rev1 |
| **15** | `NC (DDC Clock omitted)` | NC | — | — | Unconnected / unrouted to keep TMDS diff pair routing clean; EDID read bypassed |
| **16** | `NC (DDC Data omitted)` | NC | — | — | Unconnected / unrouted to keep TMDS diff pair routing clean; EDID read bypassed |
| **17** | `HDMI Ground` | GND | GND | PCB GND | Ground reference for HPD signaling and connector shield |
| **18** | `+5V Power Output` | — | — | `+5V_MAIN` | Sourced from `+5V_MAIN` via B5817WS Schottky + 200mA PTC fuse |
| **19** | `Hot Plug Detect (HPD)`| 165 | `T3` | Bank 4 (1.5 V) | Driven high (2.4–5.3 V) by the display; the 10k/10k divider (`R46`/`R50`) drives the base of NPN `Q_HPD`, whose collector is the inverted FPGA input `HPD_N` (internal pull-up to 1.5 V) |

---

### 3.1.2 TMDS Transmission & Termination Network

1. **Differential Impedance & Coupling:**
   - The GW2A-LV18 drives the 4 TMDS pairs using true LVDS/differential output buffers (`LVDS25` / `LVDS33`) clocked at $5 \times$ the pixel clock ($135.0\text{ MHz}$ double-data-rate serializers yielding $270\text{ Mbps}$ per lane).
   - Each differential pair incorporates a **$100\,\Omega \pm 1\%$ parallel resistor** (`R42` clock, `R47` D0, `R41` D1, `R53` D2) placed on the FPGA side to control differential transmission reflections.
   - Signal coupling: **AC-coupled**, copied from the Tang Primer 20K Dock (Sheet 5): each line has a **$100\text{ nF}$ series capacitor** (`C24`/`C23` clock P/N, `C26`/`C25` D0, `C28`/`C27` D1, `C30`/`C29` D2) between the 100 Ω termination (FPGA side) and the ESD array (connector side). The FPGA's LVDS outputs idle at about 1.2 V common mode, while the sink terminates each line with $50\,\Omega$ to its own $+3.3\text{ V}$, so a direct (DC) connection would drag the driver's common mode to about 3 V and back-power the FPGA I/O bank from a powered display when the computer is off. The capacitors block both.
   - Each connector-side line has a **$49.9\,\Omega \pm 1\%$ pull-up to `HDMI_3V3`** (`R66`/`R67` clock P/N, `R68`/`R69` D0, `R70`/`R71` D1, `R72`/`R73` D2) that re-biases the AC-coupled line to the 3.3 V level the sink expects (Dock R15–R22).
   - `HDMI_3V3` is fed from `+3V3_FPGA` through a **1N5819WS** Schottky (`D3`, Dock D4) so a powered display cannot back-feed `+3V3_FPGA`, with **$10\,\mu\text{F}$** and **$100\text{ nF}$** bypass (`C31`, `C32`).
   - The Dock's $0\,\Omega$ series links (R115–R124) are placeholders and are omitted.
2. **Ultra-Low Capacitance Flow-Through ESD Protection:**
   - Two **TI TPD4E02B04DQA** 4-channel ESD arrays (`U15`, `U13`) in USON-10 (0.5 mm pitch) ($2.5 \times 1.0\text{ mm}$) packages clamp high-voltage spikes:
     - `U15`: Clamps `TMDS Data 2` and `TMDS Data 1`.
     - `U13`: Clamps `TMDS Data 0` and `TMDS Clock`.
   - **Flow-Through Geometry:** Pin layout allows the $100\,\Omega$ differential PCB traces to route straight through the package pads without creating capacitive stubs or requiring vias, strictly maintaining $100\,\Omega \pm 10\%$ differential trace impedance with an ultra-low loading capacitance of only **$0.3\text{ pF}$**.

---

### 3.1.3 Control Lines & Level Translation (HPD; CEC & DDC Omitted)

```
     5.0V HDMI Connector Domain                            1.5V FPGA Domain (Bank 4)
            (HDMI Pin 19: HPD)
                    |
             [USBLC6 (U14)]  -> Clamped to GND / HDMI_5V
                    |
                 [10 kΩ] (R46)
                    |                         +------------> FPGA Ball T3 (Pin 165), HPD_N
                    +------------+            |              LVCMOS15 input, internal pull-up
                    |            |       C    |              (LOW = display connected)
           (R50) [10 kΩ] ‖ [220 nF] (C33)  B--|  Q_HPD (MMBT3904)
                    |            |       E    |
                   GND          GND           GND
```

1. **CEC & DDC Omission for Maximum Signal Integrity and Simplicity:**
   - Both Consumer Electronics Control (Pin 13) and DDC lines (`SCL` Pin 15, `SDA` Pin 16) are deliberately **omitted and unrouted** on the mainboard PCB.
   - *Auto-Wake/Standby:* Modern PC monitors and televisions automatically power on / wake from low-power standby upon detecting active TMDS pixel clock and data transitions, and return to standby when TMDS transmission ceases. Standby pinging via CEC is completely unneeded for a retrocomputer video source.
   - *Broadcast Fixed Raster:* The Gowin video engine outputs a rock-solid, fixed CEA-861 VIC 2 ($720 \times 480\text{p} @ 59.94\text{ Hz}$) digital raster with embedded 48 kHz stereo audio. All HDMI sinks natively sync to VIC 2 without requiring EDID handshaking. Because the output mode is fixed, an EDID read would not change anything the FPGA sends, so DDC would add pins, an I²C master and pull-ups for no benefit. The only residual risk is a sink that refuses a source it cannot read an EDID from (some AV receivers and capture cards); if a display shows no signal, that is the first thing to suspect.
   - *Transistor Reduction:* Omitting CEC and DDC eliminates the three 2N7002 level-shifting MOSFETs and six pull-up resistors that the Dock design uses. The only active part left in the HDMI control path is the HPD level-shifting NPN `Q_HPD`.
   - *Signal Integrity & Spare Recovery:* FPGA ball `L12` (SO-DIMM pin 152) is freed (it now carries `EXP_IOSTROBE_N`, 4.1.3). SO-DIMM pins 67 and 69 remain unrouted on the mainboard directly opposite TMDS Clock, ensuring a 100% clean RF corridor with zero stubs or digital switching noise.
2. **Hot Plug Detect (HPD) Detection:**
   - The sink display drives Pin 19 high when connected, powered, and ready to receive TMDS data. The HDMI specification allows that high level to be anywhere from about 2.4 V to 5.3 V; the low level is below 0.8 V.
   - **Why a transistor:** HPD sits on 1.5 V pin 165 (ball `T3`, Bank 4), moved from 3.3 V pin 154 so that pin can carry `SRAM_A12` (the language-card remap, 2.2.1.4). A plain divider cannot serve a 1.5 V input: reading 2.4 V as high (LVCMOS15 $V_{IH} \approx 0.98\text{ V}$) needs a ratio of at least 0.41, while keeping 5.3 V under 1.5 V needs at most 0.28. An NPN open-collector stage removes the conflict, because only the FPGA's own 1.5 V pull-up ever reaches the pin.
   - **Circuit:** the **$10\text{ k}\Omega$** high-side (`R46`) and **$10\text{ k}\Omega$** low-side (`R50`) divider drives the base of an MMBT3904 (`Q_HPD`, the same part as the status-LED drivers). Emitter to GND; collector to FPGA ball `T3` (SO-DIMM pin 165), pulled up by the FPGA's internal pull-up (`PULL_MODE=UP`, as for `SW_RESET`; the SO-DIMM has no 1.5 V supply pin). The former 22 Ω damping resistor `R48` is deleted.
   - **Levels:** the divider's Thevenin source is 5 kΩ, so the base starts to conduct at about 1.3 V of HPD, well above the 0.8 V maximum low. At the 2.4 V minimum high the base current is about $(1.2 - 0.65)\text{ V} / 5\text{ k}\Omega \approx 110\,\mu\text{A}$, which saturates the transistor against the weak internal pull-up with a large margin. At 5.3 V it is about 400 µA, harmless. No display or HPD low: `Q_HPD` off, pin reads HIGH. Display connected: `Q_HPD` on, pin reads LOW. Gateware treats `HPD_N` as active-low.
   - **Filtering and debounce:** the 220 nF capacitor (`C33`) across `R50` gives an RC of about 1.1 ms (5 kΩ source impedance) at the base, which filters contact chatter; the transistor's gain turns the slow base ramp into a fast collector edge. The FPGA synchronises `HPD_N` through two flip-flops (enable input hysteresis on the pin if the Gowin tools offer it on Bank 4) and qualifies it in logic: **connected** after HPD has been asserted and stable for about 10 ms, **disconnected** only after HPD has been deasserted for at least 100 ms. A shorter low pulse is how a sink signals an EDID change or input re-handshake, not an unplug, so TMDS keeps running through it. The FPGA begins TMDS transmission unconditionally once HPD is qualified as connected.
3. **Control Line ESD Clamp:**
   - The active line (`HPD` on the connector side of `R46`, plus connector `+5V`) connects through an **ST USBLC6-2SC6** TVS array (`U14`, SOT-23-6; `I/O1` on `HPD`, `I/O2` spare, `VBUS` pin on `HDMI_5V`) clamping transients to GND and `HDMI_5V` per IEC 61000-4-2 Level 4 ($\pm 15\text{ kV}$ air, $\pm 8\text{ kV}$ contact).

---

### 3.1.4 Connector Power Supply & Reverse Blocking (Pin 18)

- Per the HDMI Specification, Pin 18 must supply $+5.0\text{ V}$ ($4.7\text{ V} - 5.3\text{ V}$) at a minimum of $55\text{ mA}$ (max $500\text{ mA}$) to power the sink's EDID EEPROM while the monitor is in standby. Rev1 has no DDC, but pin 18 is kept: many TVs, AV receivers and switches only assert HPD or switch input once they see +5 V from the source, and a compliant source must supply it.
- **Power Sourcing:** Sourced from `+5V_MAIN` through:
  1. **Reverse-Current Blocking:** **B5817WS** Schottky barrier diode (`D2`; 20 V, about 0.45 V at 1 A and so roughly 0.2 V at the 55 mA load; chosen over the 1N5819WS to keep the pin-18 voltage up, and over the BAT54C, which drops more) prevents back-feeding into the mainboard from actively powered TVs or HDMI switches when the computer is off.
  2. **Short-Circuit Protection:** **Bourns MF-MSMF020-2** ($200\text{ mA}$ hold current, 1812/1206 SMD PTC resettable fuse) prevents damage if an HDMI cable or port is shorted.
  3. **Local Filtering:** **$10\,\mu\text{F}$ 25V 0603** (`C21`) and **$100\text{ nF}$ 0402** (`C22`) MLCC bypass capacitors placed immediately adjacent to Pin 18.

---

### 3.1.5 High-Speed PCB Layout & Routing Guidelines

1. **Controlled Differential Impedance:**
   - TMDS differential pairs must be routed as **$100\,\Omega \pm 10\%$ edge-coupled differential microstrips** (or striplines) referenced to a continuous, unbroken ground plane directly beneath the signal layer.
2. **Length Matching & Skew Budget:**
   - **Intra-Pair Skew (P to N within a pair):** Matched to within **$< 0.5\text{ mm}$ ($< 3\text{ ps}$)** using phase-compensation serpentines placed immediately near the mismatch source.
   - **Inter-Pair Skew (Pair to Pair / Clock to Data):** Matched to within **$< 2.0\text{ mm}$ ($< 15\text{ ps}$)** across the 4 lanes.
3. **Layer Transitions (Via Minimization):**
   - Rev1 routes the pairs on the top layer from the SO-DIMM's upper (even) pin row straight up through the 100 Ω terminations and AC-coupling capacitors, the TPD4E02B04DQA arrays and into the HDMI connector. Because the SO-DIMM pins run N-then-P and the capacitors P-then-N, the P line of D0, D1 and D2 swaps sides with one bottom-layer via hop between the capacitors and the terminations; the clock pair needs none. The 49.9 Ω bias resistors sit on the top layer between the ESD arrays and the capacitors, in two staggered rows (P lines biased from the left, N lines from the right), with the four pairs spread to a 2.55 mm pitch there to make room; each resistor reaches the `HDMI_3V3` bus on the bottom layer through its own via, so the connector-side lines have no vias.
   - The bottom-layer hops reference Layer 3, so the `+3V3_FPGA` island extends under the whole TMDS corridor (no split crossing). Place a ground stitching via within about $1.2\text{ mm}$ of each signal via where there is room.
   - Width: 0.25 mm over 91 % of the length (about $100\text{-}110\,\Omega$ differential at the pair spacings used), necked to 0.20 mm only at the ESD-array and SO-DIMM pins and at the hops. Measured on the routed board (path length from SO-DIMM pad to connector pad, stubs excluded): lane lengths are 25.2-27.2 mm (inter-pair spread 1.99 mm, just inside the 2.0 mm budget; D2 is the longest because its pair is spread furthest) and intra-pair skew is 0.05 mm (clock), 0.06 mm (D0), 0.09 mm (D1) and 0.31 mm (D2), all inside the 0.5 mm target (D1 N and D2 N each carry one 45° jog after the capacitor for this). At 270 Mb/s the HDMI limit is about 0.15 bit times (about 0.55 ns), so these figures leave a large margin.
4. **Connector Shield Grounding:**
   - The HDMI receptacle's mechanical ground tabs and TMDS shield pins (2, 5, 8, 11, 17) must solder directly into low-impedance ground copper with multiple vias tied directly to the chassis/digital ground planes. Rev1 lays this out as two 0.6 mm vias per shell tab (8 in total), each on a 2.28 mm stub off the tab and landing on the layer-2 GND plane, plus the 5-via row under the TMDS ground pins 2, 5, 8, 11 and 17. The eight shell vias are 0.6 mm pads on 0.3 mm drills, reached by 2.28 mm `F.Cu` stubs.


---

## 3.2 Primary Mainboard MicroSD Storage Subsystem (`J_SD1`)

The Q2e architecture implements external storage across two distinct physical domains to optimize data throughput, avoid pin multiplexing contention, and protect system integrity.

```
+---------------------------------------------------------------------------------------------------+
|                                  STORAGE SUBSYSTEM ARCHITECTURE                                   |
|                                                                                                   |
|  [ PRIMARY SYSTEM STORAGE: REV 1 & BEYOND ]         [ SECONDARY STORAGE: REV 2 FUTURE EXPANSION ] |
|                                                                                                   |
|       +------------------------------------+             +------------------------------------+   |
|       |         ESP32-S3 Coprocessor       |             |          Gowin GW2A-18 SOM         |   |
|       |    1-Bit SDMMC Host Controller     |             |       Bank 2 (3.3V Dedicated)     |   |
|       |  (CLK, CMD, DAT0, CD_SW @ 40 MHz)  |             |  (CLK, CMD, DAT0..3, CD @ 25 MHz)  |   |
|       +------------------------------------+             +------------------------------------+   |
|                         |                                                  |                      |
|                         | Damping & ESD Clamp                              | Direct SOM Traces    |
|                         v                                                  v                      |
|       +------------------------------------+             +------------------------------------+   |
|       |     J_SD1: Mainboard MicroSD Socket  |             |      J2: SOM Bottom-Side Socket    |   |
|       |    (HMT-MR01A-01211 push-push)     |             |     (Direct to FPGA Hard IP Core)  |   |
|       +------------------------------------+             +------------------------------------+   |
|                         |                                                  |                      |
|                         v                                                  v                      |
|       - Apple //e System ROMs (.bin)                     - Raw ProDOS Block Hard Disk (Slot 5)    |
|       - Virtual Floppies (.dsk, .woz, .nib)              - Direct FPGA DMA Streaming              |
|       - Virtual Hard Disks (.2mg, .hdv)                  - Zero-CPU Latency ProDOS Transfers      |
|       - Web UI Assets, Firmware & Bitstreams             - (Unpopulated / Dormant in Rev 1)       |
+---------------------------------------------------------------------------------------------------+
```

---

### 3.2.1 Architectural Overview & Dual-Socket Disambiguation

1. **Mainboard Primary Storage (`J_SD1`):**
   - The primary storage socket `J_SD1` is physically mounted on the left edge of the mainboard, below the ESP32 (the card opens to the left) and interfaced exclusively to the **ESP32-S3 coprocessor via its native 1-bit SDMMC host peripheral**.
   - **Operational Role:** Houses the primary FAT32/exFAT filesystem containing Apple //e system ROMs, character generator ROMs, peripheral slot option ROMs, virtual floppy images (`.dsk`, `.woz`, `.nib`), ProDOS hard disk volume images (`.2mg`, `.hdv`), Web UI gzip archives, ESP32 application firmware updates, and FPGA bitstream files (`.fs`).
   - **Bus Protocol & Clocking:** Operates in **1-bit SDMMC mode**. The clock target is 20 MHz (up to 40 MHz only if the Milestone 4 signal-integrity test allows it); the sustained rate planned for (10.2) is about 1.3 MB/s. That is enough because floppy images are pushed whole at mount time (about 0.2 s each) and tracks are then served from DDR3, while ProDOS volumes are cached in 4 KB pages (10.2). A 4-bit bus is not worth the extra pins and routing congestion (13).
   - **Power Domain:** Powered strictly from the always-on **`+3V3_ESP`** supply rail (sourced from the dedicated AMS1117-3.3 LDO). This guarantees that inserting, removing, or accessing the MicroSD card never induces transient voltage sags or brownouts on the FPGA core or CPU rails.

2. **Tang Primer 20K SOM On-Module Socket (`J2`):**
   - The Sipeed Tang Primer 20K SOM features an integrated MicroSD push-pull socket (`J2`, Molex 104031-0811) mounted directly on the **bottom underside of the SOM module**.
   - **FPGA Bank 2 Dedicated Routing:** All signals from `J2` (`SD_CLK`, `SD_CMD`, `SD_D0`..`SD_D3`, `SD_CD`) are hardwired directly on the SOM to Gowin GW2A-18 Bank 2 balls (`N10`, `R14`, `M8`, `M7`, `M10`, `N11`, and `D15`). **None of these signals route to the 204-pin SO-DIMM edge connector**, meaning they consume zero pins of the mainboard's 81-pin FPGA I/O budget.
   - **Rev 1 vs Rev 2 Allocation:**
     - In **Rev 1**, this on-module socket is left completely **unpopulated and unused** in gateware.
     - In **Rev 2 (Milestone 11 / FR3.4)**, this socket is activated by an FPGA SPI/SDMMC gateware core to provide a **Slot 5 raw ProDOS block storage device**.
   - **Mechanical Mainboard Keep-Out:**
     - Because `J2` is located on the underside of the SOM facing the mainboard PCB, the mainboard layout must implement a **strict mechanical keep-out zone** directly beneath the socket body ($14.0\text{ mm} \times 17.0\text{ mm}$ socket body; the full keep-out with clearance is $20.0\text{ mm} \times 18.0\text{ mm}$, 3.4.6).
     - No through-hole component leads, tall surface-mount parts, test points, or protruding solder bumps may be placed within this zone. The $5.2\text{ mm}$ SO-DIMM socket stack height provides $\approx 2.4\text{ mm}$ of vertical clearance, allowing an SD card to be inserted and extracted freely from the SOM without contacting the mainboard.

---

### 3.2.2 Pinout & Electrical Interconnect Matrix (`J_SD1`)

The primary mainboard MicroSD socket (`J_SD1`, HMT-MR01A-01211 push-push socket on the project footprint `Q2e:MicroSD_MR01A-01211`) connects to the ESP32-S3 coprocessor as follows:

| Socket Pin # | Signal Name | Net Name | Connected To | Pull-Up / Passive Network | ESD Clamp Channel | Functional Role & Electrical Operating Margins |
| :---: | :--- | :--- | :--- | :--- | :---: | :--- |
| **1** | `DAT2` | `SD_DAT2` | — | $10\text{ k}\Omega$ pull-up to `+3V3_ESP` (`R_SD_PU2`, `R86`) | — | Unused in 1-bit SDMMC mode; pulled up so it never floats (Espressif requires 10 kΩ on CMD and DAT0-DAT3). |
| **2** | `CD/DAT3` | `SD_DAT3` | — | $10\text{ k}\Omega$ pull-up to `+3V3_ESP` (`R_SD_PU3`) | Channel 4 | Card Detect / Data 3. Must be held HIGH at power-up to keep the card in native SD mode (preventing entry into legacy SPI mode). |
| **3** | `CMD` | `SD_CMD` | ESP32 GPIO 3 (Module Pin 15) | $10\text{ k}\Omega$ pull-up to `+3V3_ESP` (`R_SD_PU_CMD`) | Channel 2 | Bidirectional Command / Response line. SDMMC host drives commands; card returns status tokens and response packets. |
| **4** | `VDD` | `+3V3_ESP` | Power Rail | $10\,\mu\text{F}$ 0603 + $100\text{ nF}$ 0402 Ceramic Caps | — | Primary +3.3 V card supply ($V_{DD} = 3.3\text{ V} \pm 5\%$, peak current up to $150\text{ mA}$ during Flash write-erase cycles). |
| **5** | `CLK` | `SD_CLK` | ESP32 GPIO 8 (Module Pin 12) | $22\,\Omega$ Series Resistor (`R_SD_CLK_DAMP`) | Channel 1 | High-speed SD Clock. Sourced from ESP32 SDMMC host (programmable $400\text{ kHz}$ identification, $20 - 40\text{ MHz}$ data transfer). |
| **6** | `VSS` | `GND` | Ground Plane | Direct via connection to Layer 2 Ground | Ground Pin | Digital ground return. |
| **7** | `DAT0` | `SD_DAT0` | ESP32 GPIO 7 (Module Pin 7) | $10\text{ k}\Omega$ pull-up to `+3V3_ESP` (`R_SD_PU0`) | Channel 3 | Bidirectional Data Bit 0. Transfers all read and write data blocks in 1-bit mode. Slew-rate matched to ESP32 pad. |
| **8** | `DAT1` | `SD_DAT1` | — | $10\text{ k}\Omega$ pull-up to `+3V3_ESP` (`R_SD_PU1`, `R87`) | — | Unused in 1-bit SDMMC mode; pulled up so it never floats (Espressif requires 10 kΩ on CMD and DAT0-DAT3). |
| **9** | `CD_SW` | `SD_CD` | ESP32 GPIO 4 (Module Pin 4) | ESP32 internal pull-up (no external resistor) | Channel 5 (opt) | Card Detect mechanical switch. Contact closes to GND when card is fully seated (**Active-LOW Card Detect**). Triggers ESP32 mount interrupt. |
| **Shell** | `SHIELD` | `GND` | Ground Plane | 4x Solder Retention Tabs to Chassis GND | — | Metal shielding shell for mechanical retention, EMI suppression, and ESD strike dissipation to the ground plane. |

---

### 3.2.3 Electrostatic Discharge (ESD) Protection (`U_ESD_SD1`, `U_ESD_SD2`)

Because the MicroSD card slot is an externally accessible user port subject to direct human contact during card insertion and extraction, robust electrostatic discharge protection is mandatory:

1. **Component Selection:**
   - Two **`USBLC6-2SC6`** 2-channel TVS arrays (`U4`, `U7`; SOT-23-6, the TECH PUBLIC second source `C2827654`, the same part as the USB-C and HDMI HPD clamps, so no extra line): `U4` covers `SD_CLK` and `SD_CMD`, `U7` covers `SD_DAT0` and `SD_DAT3`. The `VBUS` pin of each goes to `+3V3_ESP`.
   - **Electrical Characteristics:**
     - Input Capacitance: about $3.5\text{ pF}$ per line, acceptable for a $20\text{ MHz}$ 1-bit SD clock (check the Milestone 4 signal-integrity test before going to $40\text{ MHz}$).
     - Reverse Working Voltage: $V_{RWM} = 3.3\text{ V} - 5.5\text{ V}$.
     - Breakdown Voltage: $V_{BR} = 6.0\text{ V}$ minimum.
     - ESD Immunity: Exceeds **IEC 61000-4-2 Level 4** ($\pm 15\text{ kV}$ air discharge, $\pm 8\text{ kV}$ direct contact discharge).
2. **Channel Assignment & Routing:**
   - Channel 1: `SD_CLK` (Socket Pin 5)
   - Channel 2: `SD_CMD` (Socket Pin 3)
   - Channel 3: `SD_DAT0` (Socket Pin 7)
   - Channel 4: `SD_DAT3` (Socket Pin 2)
   - Cathode / $V_{CC}$ pin tied to `+3V3_ESP`; Anode / GND pin tied directly to Layer 2 Ground.
3. **Physical Placement Rules:**
   - `U_ESD_SD1` and `U_ESD_SD2` must be placed **immediately behind the socket pins** ($< 3.0\text{ mm}$ trace distance) before the signals route towards the ESP32 coprocessor.
   - The TVS ground pin must connect with two parallel micro-vias directly into the solid chassis ground plane, minimizing parasitic trace inductance and clamping overvoltage spikes within $< 1.0\text{ ns}$.

---

### 3.2.4 Hot-Plug Inrush Control & Decoupling Architecture

1. **The Live Insertion Transient:**
   - When a MicroSD card is hot-plugged while the system is running, the uncharged internal capacitive decoupling of the card ($C_{card} \approx 10\,\mu\text{F} - 22\,\mu\text{F}$) presents an instantaneous near-short-circuit to the socket's $V_{DD}$ pin.
   - In poorly decoupled systems, this inrush surge causes a momentary supply drop ($\Delta V > 500\text{ mV}$) on the +3.3V rail, triggering brownout resets in nearby microcontrollers or corrupting FPGA block RAM.
2. **Mitigation Implementation:**
   - **Dedicated Rail Isolation:** `J_SD1` is supplied from `+3V3_ESP`, completely separated from the FPGA and CPU's `+3V3_FPGA` rail.
   - **Local Bulk Reservoir:** A ceramic capacitor pair on the same `+3V3_ESP` (south) plane island as socket Pin 4, which drops to the plane through a via beside the pad (rev1: the pair sits about 11 mm from the pin, by the SD ESD arrays; on a solid plane that distance adds well under 1 nH, so the inrush charge is unaffected):
     - One **$10\,\mu\text{F}$ 25V X5R 0603** ceramic bulk capacitor (`C_SD_BULK`, `C35`) to supply instantaneous inrush charge.
     - One **$100\text{ nF}$ X7R 0402** ceramic capacitor (`C_SD_BYP`, `C34`) to bypass high-frequency switching noise during Flash programming cycles.
   - **Voltage Sag Margin:** This local reservoir limits the transient dip on `+3V3_ESP` to $< 75\text{ mV}$ for $< 1.5\,\mu\text{s}$, remaining comfortably within the ESP32-S3 operating voltage window ($3.0\text{ V} - 3.6\text{ V}$) and completely eliminating any possibility of CPU or FPGA disturbance.

---

### 3.2.5 PCB Layout & High-Speed Routing Guidelines

1. **Reference Plane (impedance not controlled in rev1):**
   - Route `SD_CLK`, `SD_CMD`, and `SD_DAT0` at the 0.20 mm default width (about $67\,\Omega$; the run is electrically short at 20 MHz) over an unbroken reference: the Layer 2 ground plane, or one Layer 3 island for B.Cu sections.
2. **Trace Length Matching & Skew:**
   - Match trace lengths across the active signal group (`SD_CLK`, `SD_CMD`, `SD_DAT0`) to within $\pm 2.0\text{ mm}$ ($\Delta t_{skew} < 14\text{ ps}$).
   - The total routing distance between ESP32-S3 and `J_SD1` should stay under $80\text{ mm}$ (see the 3.4.6 floorplan) and the clock stays at 20 MHz unless the Milestone 4 test allows more.
3. **Series Termination:**
   - Place the $22\,\Omega \pm 1\%$ series damping resistor `R_SD_CLK_DAMP` within $5.0\text{ mm}$ of ESP32 GPIO 8 (Module Pin 12) to damp transmission-line reflections and suppress electromagnetic radiation.
4. **Crosstalk Separation (3W Rule):**
   - Maintain at least $3\times$ trace width spacing ($3W$) between `SD_CLK` and adjacent data/command lines to eliminate capacitive coupling and clock jitter.
   - Never route analog audio traces, switching regulator nodes (SW), or 12V motor traces beneath the MicroSD socket or its routing channel.

---
## 3.3 Battery-Backed Hardware I2C Real-Time Clock (DS3231MZ on the Mainboard, Battery on PicoBlade 1.25)


While the default system synchronizes time over Wi-Fi via SNTP and maintains time while powered, many retro-computing scenarios require **100% offline operation** (vintage computer festivals, air-gapped demo booths, classrooms, or environments with captive Wi-Fi portals). To ensure instant, rock-solid timekeeping across power-down states without internet access, the mainboard carries a soldered battery-backed I2C hardware RTC, the **Maxim / Analog Devices DS3231MZ+** (SOIC-8, `U_RTC`). There is no coin-cell holder on the board. The backup battery, a CR2032, plugs into the 2-pin Molex PicoBlade 1.25 mm connector `J_RTC_BAT` through a cable.

```
+---------------------------------------------------------------------------------------------------------------+
|                                    I2C HARDWARE RTC SUBSYSTEM                                                 |
|                                                                                                               |
|  +-------------------------------------+             +-----------------------------------------------------+  |
|  |       ESP32-S3 SUPERVISOR           |             |           HARDWARE RTC (3.3V)                       |  |
|  |                                     |  I2C_SDA    |                                                     |  |
|  |  - GPIO 1: I2C_SDA (4.7kΩ PU)       |<----------->| - DS3231MZ MEMS (Addr: 0x68, ±5 ppm / ~1 min/yr)    |  |
|  |  - GPIO 2: I2C_SCL (4.7kΩ PU)       |  (GPIO 1)   |                                                     |  |
|  |                                     |             | - DS3231MZ soldered on board (U_RTC)                |  |
|  |  - Boot: Probes 0x68                |  I2C_SCL    |   on the shared I2C bus (0x68)                      |  |
|  |    --> Reads Battery Time           |------------>|                                                     |  |
|  |                                     |  (GPIO 2)   | - Battery: off-board CR2032 on                      |  |
|  |  - Online: SNTP syncs UTC           |             |   MX1.25 2-pin J_RTC_BAT                            |  |
|  |    --> Writes/Disciplines RTC       |             |                                                     |  |
|  |                                     |             | - (no coin-cell holder on mainboard)                |  |
|  |                                     |             |                                                     |  |
|  +------------------+------------------+             +-----------------------------------------------------+  |
|                     |                                                                                         |
|                     | SPI Opcode 0x25 (OP_RTC_SYNC)                                                           |
|                     v                                                                                         |
|  +-----------------------------------------------------+                                                      |
|  |                 FPGA SILICON                        |                                                      |
|  | - Dallas DS1216 / DS1315 No-Slot Clock in ROM Space |                                                      |
|  | - ProDOS 8 / 16 / GS/OS automatic file stamping     |                                                      |
|  +-----------------------------------------------------+                                                      |
+---------------------------------------------------------------------------------------------------------------+
```

1. **Hardware Interfacing Options on Mainboard:**
   - **Onboard RTC (`U_RTC`, soldered):**
     - **Maxim/Analog Devices DS3231MZ+** in SOIC-8 (internal MEMS resonator, $\pm 5\text{ ppm}$ temperature stability from $-40^\circ\text{C}$ to $+85^\circ\text{C}$, $\approx 1\text{ minute/year}$ drift), powered from `+3V3_ESP` and wired to the shared I2C bus (`I2C_SDA` ESP32 GPIO 1, `I2C_SCL` ESP32 GPIO 2, with the onboard $4.7\text{ k}\Omega$ pull-ups to `+3V3_ESP`).
   - **Backup Battery Connector (`J_RTC_BAT`, PicoBlade 1.25 mm):**
     - Polarized 2-pin $1.25\text{ mm}$ pitch Molex PicoBlade connector (`J_RTC_BAT`, `J3`, Molex `53047-0210`, LCSC C114130, vertical through-hole, hand-soldered):
       - Pin 1: `RTC_VBAT` (battery positive, to the DS3231 `VBAT` pin)
       - Pin 2: `GND` (battery negative)
     - Takes a standard **CR2032 $3.0\text{ V}$ lithium coin cell** ($220\text{–}240\text{ mAh}$) mounted off the board, for example in a holder with a PicoBlade (MX1.25) lead. With the DS3231's ultra-low timekeeping current ($I_{BAT} \approx 1.5\,\mu\text{A}$) one cell lasts **$> 15\text{ to }20\text{ years}$** of offline operation.
     - **No battery fitted:** the DS3231 runs from `+3V3_ESP` while powered, but its `VBAT` pin then floats. The DS3231 datasheet says an unused `VBAT` pin should be connected to ground (confirm against the datasheet before the first build), so with no cell plugged in, put a 2-pin jumper shunt across `J_RTC_BAT` (`RTC_VBAT` to `GND`). Remove the shunt when a cell is fitted.
     - Use a primary (non-rechargeable) cell. The connector has no charging circuit, so there is no charging voltage on the pins.
   - **Bus Conflict-Free Coexistence:**
     - The I2C address space is strictly non-overlapping:
       - DS3231MZ RTC: `0x68`

2. **Firmware Initialization & Synchronization Hierarchy:**
   ESP32 Copper firmware implements a prioritized time source hierarchy:
   ```
   [ Power On / Reset ]
            |
            v
   [ Probe I2C Bus ] ---> Found 0x68 (DS3231)?
            |                         |
       NO   |                    YES  |
            v                         v
   [ Read NVS Saved Time ]   [ Read Hardware DS3231 RTC ]
            |                         |
            +------------+------------+
                         |
                         v
             [ Set ESP32 System Time ]
                         |
                         v
          [ Send OP_RTC_SYNC to FPGA ]
        (Dallas No-Slot Clock populated)
                         |
                         v
   [ Wi-Fi Connected? ] ---> NO: Continue running autonomously
            |
       YES  |
            v
   [ SNTP Sync with NTP Pool ]
            |
            +---> 1. Update ESP32 System Clock
            +---> 2. Update Hardware DS3231 RTC to discipline drift
            +---> 3. Send refreshed OP_RTC_SYNC to FPGA No-Slot Clock
   ```
   - **Cold Boot with RTC fitted:** Copper sends the DS3231's time to the FPGA (`OP_RTC_SYNC`) before the CPU is released, then every second (8.5). Even if never connected to Wi-Fi, ProDOS files created seconds after power-up have genuine calendar timestamps. The system clock is SNTP's alone and is only used to set the DS3231.
- **Time zone:** the DS3231 holds local wall-clock time. Copper applies the time zone when it writes the DS3231, and a time set from SNTP always rewrites it.
   - **Network Disciplining:** When Wi-Fi is active, SNTP periodically synchronizes the system clock (every 60 minutes) and automatically recalibrates the hardware DS3231 chip, compensating for any crystal aging.
   - **Status Display:** the Web UI System and Network pages report the active timekeeper status:
     - `"RTC: DS3231 (Battery OK, Drift: 0s)"`
     - `"RTC: SNTP Only (No Hardware RTC Fitted)"`

---
## 3.4 User Interface Subsystem: Buttons, LEDs, Diagnostic Headers & Mechanical Stackup

The Q2e provides intuitive tactile controls, comprehensive status indicators, logic analyzer diagnostic test points, and bulletproof boot strapping circuitry to deliver a commercial-grade user experience and frictionless bench development.

```
+---------------------------------------------------------------------------------------------------+
|                            USER INTERFACE & DIAGNOSTIC SUBSYSTEM                                  |
|                                                                                                   |
|  [ TACTILE BUTTONS ]               [ STATUS INDICATORS ]              [ LOGIC ANALYZER HEADER ]   |
|                                                                                                   |
|  SW_RESET  (System Reset)          LED_PWR   (+5V Main)               J_STATUS1 (2x3 6-Pin)       |
|  SW_MENU   (Setup/Menu button)     LED_DONE  (FPGA Configured)        - 3x FPGA Spare I/O Lines   |
|  SW_CAPT   (Screen Snapshot)       LED_STATUS (Ready/Fault)           - (no LEDs on header)       |
|  SW_BOOT   (ESP32 Flashing)        (GPIO 46 left unconnected)         - +3.3V & Ground References |
|                                    LED_DRV1  (Drive 1 Active)                                     |
|  (MENU/CAPT: ESP32 pull-up+100nF; LED_DRV2  (Drive 2 Active)         [ 1.5V LAB DEBUG HEADER ]   |
|   RESET: FPGA pull-up, no cap)     LED_TURBO (CPU > 1.023 MHz)        J_EXP1V5 (DNP, not on board)|
+---------------------------------------------------------------------------------------------------+
```

---

### 3.4.1 Tactile Pushbuttons & Hardware Debounce Networks

Two front-panel momentary push buttons (`SW_MENU`, `SW_CAPTURE`) are **off-board, mounted on the casing** and wired to `J_PWR_PANEL` pins 5-6, each closing to pin 4 (`GND`). RESET is the on-board switch `SW_RESET` (`SW3`) from SO-DIMM pin 163 to `GND`, in the back-right corner with the status LEDs. It and the two development switches `SW_BOOT` and `SW_EN` beside the ESP32 are the same 2-pin micro tactile part ($3.9 \times 3.0\text{ mm}$, XUNPU `TS-1088-AR02016`, 2.0 mm high, LCSC `C720477`, Basic):

| Switch Designator | Switch Name | Target Connection | Pull-Up / Debounce Passive Network | Function & Operational Behavior |
| :---: | :--- | :--- | :--- | :--- |
| **`SW_RESET`** | Master System Reset | FPGA Bank 4 (SO-DIMM 163, ball `T2`, 🟨 1.5 V) only | Internal FPGA pull-up on ball `T2` (no external resistor: the SO-DIMM has no 1.5 V supply pin) | **Reset:** the FPGA debounces and times the press. Short press: warm reset (like Ctrl-Reset). Hold 2 s: cold reset, signalled to Copper (`OP_SYS_RESET`), which reloads the ROM and re-mounts the disks (FR6.5). Native 1.5 V LVCMOS input; frees SO-DIMM 27 as a 3.3 V spare. Never wired directly to the CPU or supervisor. |
| **`SW_MENU`** | Setup / Menu button | ESP32 GPIO 16 (Module Pin 9) | ESP32 internal pull-up (no external resistor), $100\text{ nF}$ 25V X7R ceramic cap (`C_DB_MENU`) | **Menu button (FR6.5):** the OSD menu it was specified for is a non-goal (19.2 item 10), so a short press has no action today. **Diagnostic boot override:** holding `SW_MENU` while plugging in USB-C stops the boot with the CPU held in reset and the machine waiting in its Web UI/console setup state. (Must be 3.3 V for ESP32 $V_{IH}$). |
| **`SW_CAPTURE`** | Screen Capture / Snapshot | ESP32 GPIO 15 (Module Pin 8) | ESP32 internal pull-up (no external resistor), $100\text{ nF}$ 25V X7R ceramic cap (`C_DB_CAPT`) | **Capture (FR6.5, FR7.1):** menu closed: short press saves a BMP of the DDR3 front frame buffer to `/captures`; long press opens the Capture menu. Menu open: short press = Back one level, long press = close all menus. (Must be 3.3 V for ESP32 $V_{IH}$). |
| **`SW_BOOT`** | ESP32 Bootloader Trigger | ESP32 GPIO 0 (Module Pin 27) | ESP32 GPIO 0 internal pull-up (no external resistor) | **ROM Serial Flashing Mode:** Holding `SW_BOOT` LOW while cycling power or asserting `ESP_EN` forces the ESP32-S3 into its internal ROM UART/USB download bootloader, enabling un-bricking and recovery flashing over Port 1 USB-UART. (Mandatory 3.3 V boot strap). |

#### Hardware Debounce Circuit Topology:
Mechanical tactile switch contacts exhibit contact bounce lasting $1.0\text{ ms} - 4.5\text{ ms}$ upon closure. To prevent spurious multi-trigger interrupts or false button clicks:
* `SW_MENU` and `SW_CAPTURE` use the ESP32's internal pull-up (about $45\text{ k}\Omega$) and a $100\text{ nF}$ X7R capacitor across the switch (`C_DB_MENU`, `C_DB_CAPT`): $\tau \approx 4.5\text{ ms}$ on release, which also gives the weak pull-up some noise immunity on the front-panel wiring. Firmware still debounces (a 20 ms stable-level rule) and measures long presses.
* `SW_BOOT` and `SW_EN` have no filter: they are only used at reset. `SW_RESET` goes to the FPGA, which debounces it in gateware.
* `SW_RESET` is a 1.5 V Bank 4 input with a short on-board trace to `SW3`: nothing else may connect to it (never an illuminated switch or anything powered; see the 1.8 V limit in 3.4.5).

---

### 3.4.2 ESP32-S3 Strapping Pin Integrity & Protection Rules

The ESP32-S3 samples four critical strapping pins on the rising edge of `CHIP_PU` to latch its operational hardware configuration. Any improper external pull-up, pull-down, or peripheral loading on these pins will cause boot failure, wrong flash voltages, or bricked behavior.

| Strapping GPIO | Default Internal State | Required Boot Level | Mainboard Assignment | Circuit Implementation & Strapping Compliance Guarantee |
| :---: | :---: | :---: | :--- | :--- |
| **GPIO 0** | Weak Pull-Up | **HIGH** for SPI Boot from Flash (LOW for ROM Download Mode) | `SW_BOOT` button | Held HIGH by the GPIO 0 internal pull-up (no external resistor). Button connects to GND only when physically pressed by the user. Guarantees normal boot across 100% of power cycles. |
| **GPIO 45** | Weak Pull-Down | **LOW** for 3.3V Flash / PSRAM ($V_{DD\_SPI} = 3.3\text{ V}$) | `MAIN_EN` (power switch enable) | **Rev1: not connected** (the pin's internal weak pull-down gives the required low level; leave it unconnected). Rev2: connected to the enable input of the mainboard power switch with a $100\text{ k}\Omega$ pull-down (`R_MAIN_EN_PD`). At reset the pin is low, which satisfies the strap (3.3 V flash) and keeps `+5V_MAIN` off; firmware drives it high only after the charger check (2.2.3.3). Never add an external pull-up: driven HIGH at reset it would select 1.8 V flash and crash the 3.3 V flash chip (`W25Q128JV`). |
| **GPIO 46** | Weak Pull-Down | **LOW** (Selects normal boot & enables ROM boot log printing) | Not connected (rev1) | Left unconnected: the internal weak pull-down gives the required low level at reset. The former `LED_ERR` was merged into the Status NeoPixel `LED2` (GPIO 17). |
| **GPIO 3** | 10 kΩ pull-up (`SD_CMD`) | **HIGH** (ignored: the JTAG-source strap is only read when the `STRAP_JTAG_SEL` eFuse is burned, which it is not) | `SD_CMD` (microSD, 1-bit) | Carries the SD command line; its pull-up sets the strap high, which is harmless with default eFuses (13). |

---

### 3.4.3 Dedicated System Status Indicators (LEDs)

The board carries four 0603 indicator LEDs and two 2.7 x 2.4 mm WS2812C-2427 NeoPixels (Status `LED2` and Turbo `LED5`); the power LED is panel-mounted on the casing.

> [!IMPORTANT]
> **Rev 1: the four FPGA LEDs (`LED_RUN`, `LED_DRV1`, `LED_DRV2`, `LED_TURBO`) are no longer used.** Their FPGA pins share I/O blocks with DDR3 pins, and DDR3 takes priority, so the gateware does not drive them (PRD 4.1.4 erratum, PRD 17.2 decision 28). The parts stay on the board, unused; the status they would show was to go on the OSD, which is now a non-goal (19.2 item 10), so it is reported in the Web UI and console only.

To conserve the 3.3 V pin budget, the FPGA activity LEDs (`LED_RUN`, `LED_DRV1`, `LED_DRV2`, and `LED_TURBO` data line) are driven from **1.5 V pins (Banks 4 and 6)** through NPN transistor low-side switches (`Q_LED_RUN`, `Q_LED_DRV1`, `Q_LED_DRV2`, `Q_LED_TRB` — MMBT3904 NPN, JLCPCB Preferred). Each FPGA 1.5 V output drives the base through a $2.2\text{ k}\Omega$ resistor (about 0.3 mA, plenty for a 3 mA LED); the collector sinks the LED cathode to GND, with the LED anode fed from `+5V_MAIN` through the ballast resistor. `+5V_MAIN` is used instead of `+3V3_FPGA` because the white emitter has $V_F$ up to 3.1 V, which leaves almost no headroom on a 3.3 V rail:

| LED Designator | Color | Nominal Wavelength | Forward Voltage ($V_F$) | Ballast Resistor Value | Operating Current ($I_F$) | Power / Control Source | Functional Indication & Diagnostic Meaning |
| :---: | :---: | :---: | :---: | :---: | :---: | :--- | :--- |
| **`LED_PWR`** | Green, 3 mm, off-board (panel-mounted, `L-132XGD`) | 568 nm | 2.5 V | $470\,\Omega$ (`R_LED_PWR`) | $\approx 5\text{ mA}$ | `+5V_MAIN` rail, via `J_PWR_PANEL` pins 3 and 4 | **Main System Power:** Illuminates steady green whenever the rocker switch is on. |
| **`LED_DONE`** | Amber | 590 nm | 2.0 V | $1.0\text{ k}\Omega$ (`R_LED_DONE`, `R8`), from `+5V_MAIN` | $\approx 2.9\text{ mA}$ | Gowin DONE Pin (SO-DIMM 136 / Ball `C13`) via NPN `Q_LED_DONE` (`Q10`, 47 kΩ base resistor `R76`); the LED must not load DONE directly (4.7 kΩ SOM pull-up, see 2.2 Status LEDs) | **FPGA Configured:** Illuminates steady amber when the GW2A-18 has successfully loaded its bitstream from flash or JTAG and entered user mode. |
| **`LED_STATUS`** (`LED2`) | RGB NeoPixel (WS2812C-2427, 2.7 x 2.4 mm) | R/G/B, 24-bit | `VDD` = `+5V_MAIN` | $2.2\text{ k}\Omega$ base resistor `R14`, $1\text{ k}\Omega$ `DIN` pull-up `R85` | n/a (driver-controlled) | ESP32 GPIO 17 (`STATUS_LED`) via NPN `Q11` (MMBT3904), inverted, pulled up to `+5V_MAIN`; the firmware sends the inverted WS2812 stream and idles low (RMT output invert) | **System Status:** replaces the former white `LED_READY` and red `LED_ERR`. Off: main rail off. Slow blink: main rail on and the CPU is held in reset (loading). Steady: machine running. Fault blink codes and steady-on meaning are defined in FR6.4 (1 Hz: default-power charger; three quick blinks: brownout; steady: a fault is reported in the Web UI and serial log). |
| **`LED_RUN`** | White | - | 2.9 V | $470\,\Omega$ (`R_LED_RUN`), from `+5V_MAIN` | $\approx 4.4\text{ mA}$ | FPGA Ball `C7` (SO-DIMM 157, 🟨 1.5 V) via NPN `Q_LED_RUN` | **CPU Running:** Illuminates white whenever 65C02 CPU is active and PHI2 clock is toggling. |
| **`LED_DRV1`** | Amber | 590 nm | 2.0 V | $470\,\Omega$ (`R_LED_DRV1`), from `+5V_MAIN` | $\approx 6.4\text{ mA}$ | FPGA Ball `E9` (SO-DIMM 158, 🟨 1.5 V) via NPN `Q_LED_DRV1` | **Drive 1 Active:** Illuminates amber whenever Virtual or Physical Floppy Drive 1 spindle motor is energized. |
| **`LED_DRV2`** | Amber | 590 nm | 2.0 V | $470\,\Omega$ (`R_LED_DRV2`), from `+5V_MAIN` | $\approx 6.4\text{ mA}$ | FPGA Ball `T5` (SO-DIMM 171, 🟨 1.5 V) via NPN `Q_LED_DRV2` | **Drive 2 Active:** Illuminates amber whenever Virtual or Physical Floppy Drive 2 spindle motor is energized. |
| **`LED_TURBO`**| RGB NeoPixel (WS2812C-2427, 2.7 x 2.4 mm) | R/G/B, 24-bit | `VDD` = `+5V_MAIN` | $1\text{ k}\Omega$ `DIN` pull-up (`R_LED_TRB`) | n/a (driver-controlled) | FPGA Ball `D7` (SO-DIMM 159, 🟨 1.5 V) via NPN `Q_LED_TRB`, inverted, pulled up to `+5V_MAIN` | **CPU Speed:** one-wire 800 kHz data (the gateware sends the inverted WS2812 stream and idles high). The suggested colour map is off at 1.023 MHz, green at 2.045 MHz, amber at 3.58 MHz, red at 7.16 MHz; any colour is possible. Pin 169 is spare and left unconnected (`SPARE_1V5_1`); pin 165 is `HPD_N` (3.1.3). |

---

### 3.4.4 Status & Spare Header (`J_STATUS1`)

> **Rev1 for now:** `J_STATUS1` is not placed (excluded from the board and DNP; the schematic symbol and the `FPGA_DBG_RX`, `WING_SDA` and `WING_SCL` nets are kept).

Three routed general-purpose 3.3 V user I/O pins from the Gowin GW2A-18 FPGA are brought out to a dedicated **6-pin ($2 \times 3$, 2.54 mm pitch) header (`J_STATUS1`)**, with `+3V3_FPGA` and `GND` for a logic analyzer or scope ground:

```
                                    +---------------+
          (Pin 1)  FPGA_DBG_RX[T13] | [ ] [ ] | (Pin 2) WING_SDA[L9]     
          (Pin 3)  WING_SCL[M6]     | [ ] [ ] | (Pin 4) NC
          (Pin 5)  +3V3_FPGA        | [ ] [ ] | (Pin 6) GND
                                    +---------------+
```

1. **Header Functionality & RF Ground Guarding:**
   - **General-Purpose 3.3 V Spares:** Debug strobes have been removed; 3 pins (the reserved, unused module debug UART receive `FPGA_DBG_RX`, and the Wing ID I²C pair `WING_SDA` / `WING_SCL`) are routed to `J_STATUS1`, available for laboratory test clips, logic analyzers, or future expansion.
   - **Remaining RF Shield Corridor (`SPARE_3V3_3`-`SPARE_3V3_7`):** SO-DIMM pins 59 (ball `T12`), 63 (ball `R12`), 65 (ball `P13`), 67 (ball `R13`) and 69 (ball `T14`) are deliberately kept **100% unrouted** on the mainboard PCB. They form a continuous 5-pin RF guard shield opposite the TMDS Data 0 and Clock pairs (SO-DIMM even pins 62..70), preserving the original RF corridor next to the fastest lanes.
   - **Controlled I²S deviation:** the former guard pins 51 (`P11`), 53 (`T11`) and 57 (`R11`) now carry `I2S_BCK`, `I2S_DIN` and `I2S_LRCK` to the PCM5102A (§3.5, PRD 4.1.5). Each has a 22 Ω series resistor at J6 and routes away from the TMDS corridor. No other guard pin may be assigned, driven or toggled.
   - **HDMI guard rule:** SO-DIMM pins 59-65 and 67, 69 are the remaining HDMI RF guard and are **not routed at all** (no-connect flags on the SOM sheet), and none of them is on this header, so no stub runs beside the TMDS pairs.
   - **Carbon Wing Link:** `WING_TX` and `WING_RX` (SO-DIMM 121 and 123, Bank 7) go to `J_EXP_BUS` pins B33 and B34 (§5.2.3, §5.2.5), not to this header.
   - **Wing ID I²C:** `WING_SDA` and `WING_SCL` (SO-DIMM 193 and 198, Bank 3) go to `J_EXP_BUS` pins A48 and A49 with 4.7 kΩ pull-ups `R74` / `R75` (top side, 0402) to `+3V3_FPGA` (§5.2.8).
   - **Dedicated Gold Wing Lines:** Note that Gold Wing bus signals (`EXP_7M`, `EXP_Q3`, `EXP_PHI0`, `EXP_IOSTROBE_N`, and `EXP_INH_N`) are routed directly to dedicated FPGA pins (SO-DIMM 125, 129, 86, 152, 176) with zero pin-sharing and no $0\,\Omega$ jumper links (§5.2.3).
2. **Default Gateware Signal Mapping:**

| Header Pin | FPGA Signal | Gowin Ball | SO-DIMM Pin | Gowin I/O Cell & Bank | Special Silicon Feature | Suggested Gateware Diagnostic Function |
| :---: | :--- | :---: | :---: | :---: | :---: | :--- |
| — | `I2S_BCK` | `P11` | 51 | `IOR24B` (Bank 2) | User I/O | Used: PCM5102A I²S bit clock (22 Ω `R88` at J6; §3.5) |
| — | `I2S_DIN` | `T11` | 53 | `IOR24A` (Bank 2) | User I/O | Used: PCM5102A I²S data (22 Ω `R89` at J6; §3.5) |
| — | `I2S_LRCK` | `R11` | 57 | `IOR17A` (Bank 2) | User I/O | Used: PCM5102A I²S word clock (22 Ω `R90` at J6; §3.5) |
| — | `SPARE_3V3_3` | `T12` | 59 | `IOR17B` (Bank 2) | User I/O | Unrouted on PCB (Static RF Shield opposite TMDS D1+) |
| — | `SPARE_3V3_4` | `R12` | 63 | `IOR11A` (Bank 2) | User I/O | Unrouted on PCB (Static RF Shield opposite TMDS D0-) |
| — | `SPARE_3V3_5` | `P13` | 65 | `IOR11B` (Bank 2) | User I/O | Unrouted on PCB (Static RF Shield opposite TMDS D0+) |
| — | `SPARE_3V3_6` | `R13` | 67 | `IOR20A` (Bank 2) | User I/O | Unrouted on PCB (Static RF Shield opposite TMDS CLK-) |
| — | `SPARE_3V3_7` | `T14` | 69 | `IOR20B` (Bank 2) | User I/O | Unrouted on PCB (Static RF Shield opposite TMDS CLK+) |
| — | `SPARE_3V3_8` | `B12` | 121| `IOL7B` (Bank 7)  | User I/O | Used by the Carbon Wing (`WING_TX`); not on this header |
| — | `SPARE_3V3_9` | `A12` | 123| `IOL13B` (Bank 7) | User I/O | Used by the Carbon Wing (`WING_RX`); not on this header |
| **1** | `FPGA_DBG_RX`| `T13` | 1  | `IOR8B`  (Bank 2) | Reserved | Module debug UART receive (SOM J1 pin 6, §4.2.1); not used |
| **2** | `WING_SDA` | `L9` | 193 | `IOR40B` (Bank 3) | Open drain | Wing ID I²C data (also on `J_EXP_BUS` A48, §5.2.8) |
| **3** | `WING_SCL` | `M6` | 198 | `IOR44A` (Bank 3) | Open drain | Wing ID I²C clock (also on `J_EXP_BUS` A49, §5.2.8) |
| — | `SPARE_3V3_13`| `J12` | 86 | `IOT18B` (Bank 0) | User I/O | Used: `EXP_PHI0` (constant 1.023 MHz slot clock, `J_EXP_BUS` A47); not on this header |
| **4** | Unconnected | — | — | — | — | Reserved |
| **5** | `+3V3_FPGA` | — | — | Power Rail | Current Limited | 3.3 V Reference Supply for active logic analyzer pods |
| **6** | `GND` | — | — | Ground Plane | Solid Return | Common system diagnostic ground |

---

### 3.4.5 🟨 1.5 V Transistor LED Drivers, RESET Button & 1.5 V Spare Footprint (`J_EXP1V5`)

The Tang Primer 20K SOM routes 8 FPGA I/O pins from Banks 6 and 4 to SO-DIMM pins 157–171. Because this bank shares its $V_{CCO}$ power domain with the on-module DDR3 SDRAM memory bus operating at strictly **+1.5 V**, it cannot interface with 3.3 V or 5.0 V logic without damaging the FPGA silicon.

1. **1.5 V LED Low-Side Drivers (Banks 4 and 6):**
   - Pins 157, 158, 159 and 171 (Gowin Balls `C7`, `E9`, `D7`, `T5`) drive, through $2.2\text{ k}\Omega$ base resistors, the MMBT3904 NPN transistors (`Q_LED_RUN`, `Q_LED_DRV1`, `Q_LED_DRV2`, `Q_LED_TRB`). Three sink current for `LED_RUN`, `LED_DRV1` and `LED_DRV2`; `Q_LED_TRB` inverts the `LED_TURBO` NeoPixel data line. Pin 165 (`T3`) is the HDMI `HPD_N` input (3.1.3); pin 169 (`T4`) is spare and unconnected. The three LEDs draw their anode current from `+5V_MAIN` through the ballast resistor (the white LED's $V_F$ of up to 3.1 V leaves too little headroom on `+3V3_FPGA`).
2. **1.5 V Master System Reset Button (Bank 4):**
   - Pin 163 (Gowin Ball `T2`, SO-DIMM Pin 163) connects to `SW_RESET`. The SO-DIMM carries no 1.5 V supply, so the pin uses the Gowin internal pull-up (to the Bank 4 $V_{CCO}$ of 1.5 V, the same rail as the DDR3). Pressing the button pulls the pin to GND; releasing lets the pull-up return it to 1.5 V, satisfying 1.5 V LVCMOS input thresholds. The FPGA debounces in gateware; no capacitor is fitted.
3. **1.5 V Spare Footprint (`J_EXP1V5`, Bank 6):**
   - Pin 160 (Gowin Ball `E8`) stays a **1.5 V SPARE** (`SPARE_1V5_0`) for `J_EXP1V5`; pin 169 (`SPARE_1V5_1`) is also spare and carries a no-connect flag. `J_EXP1V5` ($2 \times 4$, 2.54 mm) is kept in the schematic as **DNP and excluded from the board** (rev1): it is not on the PCB, so pin 160 is unconnected too.
4. **Electrical Isolation & Safe Usage:**
   - **Footprint Default:** Not on the rev1 board (DNP, excluded from board).
   - **Strict Voltage Limit:** Signals connected to `J_EXP1V5` must **never exceed 1.8 V**. Exposure to 3.3 V or 5.0 V will forward-bias internal clamp diodes directly into the +1.5 V DDR3 power plane, risking catastrophic destruction of both the FPGA and the DDR3 SDRAM chips.

---


### 3.4.6 Mechanical Form Factor, 4-Layer PCB Stackup & Enclosure Constraints

#### 1. Board Dimensions & Mounting Grid
- **PCB Dimensions:** $150.00\text{ mm} \times 120.00\text{ mm}$ (rev1, whole-number standard) with $3.0\text{ mm}$ corner radiuses, a plain rectangle (X: 65.6625 to 215.6625 mm, Y: 43.000 to 163.000 mm); the `J_EXP_BUS` socket `J8` (Samtec `PCIE-098-02-F-D-EMS2`, straddle mount) sits across the right edge (x = 215.6625 mm) and its body overhangs it by about 11 mm. The board grew for the horizontal expansion bus and the front-edge JTAG/USB-C subsystem. Fabrication: 4 layers, 1.6 mm, JLC7628 stack-up, 0.2 mm minimum track/space, 0.3 mm via drill (a few 0.2 mm); no gold fingers or bevel on the mainboard. Layout (rev1): the SO-DIMM socket lies along x in the upper middle with the module toward the back edge; the expansion bus runs as straight top-layer lines from the `J_EXP_BUS` socket on the right edge, under the SO-DIMM, to the CPU, which terminates it at the left end (rotated 90° so its control side faces away from the bus); the SRAM sits above the bus between the CPU and the SO-DIMM (rotated 90°, its 18-bus-pin row facing the bus) and taps it from the bottom layer through vias, as the SO-DIMM does. The status LEDs (`LED_RUN`, `LED_DRV1`, `LED_DRV2`, `LED_TURBO`), their MMBT3904 drivers and the RESET button `SW3` sit together at the back-right corner, right of the HDMI connector, shifted right to leave room for the `J12` 3-pin SH1.0 line input and `J13` 2-pin PH2.0 amplifier power output; the microSD socket is on the left edge.
- **Mounting Holes:** Six M3 plated mounting holes ($3.2\text{ mm}$ drill diameter, $6.0\text{ mm}$ annular copper keep-out zone) with pads tied to GND:
  - Back-edge pair: `H1` at (69.66, 47.00) and `H2` at (211.66, 47.00) mm (4.0 mm in from back and side edges).
  - Mid-board rail support pair: `H3` at (69.66, 142.35) and `H4` at (211.66, 142.35) mm (preserving the $95.35\text{ mm}$ pitch from H2 to H4 that aligns with the common enclosure support rail shared with Expansion Wings).
  - Front-edge pair: `H5` at (69.66, 159.00) and `H6` at (211.66, 159.00) mm (4.0 mm in from front and side edges, securing the extended front edge carrying the JTAG and USB-C headers).
- **Z-Height Clearance Envelope:**
  - Maximum Top-Side Component Height: $15.0\text{ mm}$ (dictated by the Tang Primer 20K SOM seated in the Foxconn AS0A621-H2S6-7H SO-DIMM socket).
  - Maximum Bottom-Side Component Height: $3.5\text{ mm}$ (dictated by the SMD passives).
- **SOM Bottom-Side Keep-Out:** A dedicated $20.0\text{ mm} \times 18.0\text{ mm}$ keep-out zone on the mainboard top side directly beneath the SOM's J2 MicroSD socket guarantees clearance for sliding cards in and out. The SOM's J2 slot is **unused in rev1** (rev1 uses the mainboard `J_SD1`), so the `SOM_J2_microSD_keepout` rule area is **not required on the rev1 production board**; it was dropped during the bus re-layout and must be restored before rev2 uses the module SD (FR3.4). The parts under the module are ≤1.0 mm top-side passives.
- **Space under the SOM:** the socket leaves about 2.4 mm between the mainboard and the module, and the module's own underside passives take up to about 0.6 mm of it. Top-side parts under the module (outline on F.Fab) must be 1.0 mm tall or less (0603/0402 passives, SOD-323, USON), must stay out of the J2 keep-out and the shadows of the module's underside ICs, and must leave about 3 mm behind the even (front) pin row free for fan-out. The bottom side under the socket and module has no SOM limit (only the 3.5 mm bottom-side height). Rev1 uses it for the 14.318 MHz oscillator (`Y1` and its series resistor `R30`, right under SO-DIMM pin 119; hand-soldered, JLCPCB assembles the top side only, `BOM.md` §1a) and the SO-DIMM bus-tap vias and lanes. The oscillator's 100 nF (`C15`), the `BE` pull-up (`R33`) and the SPI series resistors (`R26`, `R27`) are 0402 parts on the top side under the module.
- **SO-DIMM rows:** pin 1 is at the left end and pin 204 at the right. Even pins (upper row) are under the module, which lies toward the back edge; odd pins (lower row) face the expansion bus. The TMDS pairs are on even pins and leave upward; each lane swaps P/N with one bottom-layer via hop. This is a deliberate deviation from the no-via TMDS rule below. Every bus pin and the boxed-in GND pins drop through a via in the gap between the rows (0.6 mm lane pitch).

#### 2. 4-Layer Impedance-Controlled PCB Stackup
The mainboard uses a standard 4-layer FR4 stackup ($1.6\text{ mm}$ nominal thickness, $1\text{ oz} / 35\,\mu\text{m}$ finished copper outer/inner):

```
+---------------------------------------------------------------------------------------------------------+
| Layer 1 (Top Signal):     TMDS (100-ohm diff), horizontal J_EXP_BUS lines, CPU fan-in, clocks          |
| ---------------------------------- Prepreg: 0.21 mm (FR4, Er = 4.2) ---------------------------------- |
| Layer 2 (Inner Ground):   Solid, Continuous Unbroken Ground Plane (100% PCB coverage)                   |
| ------------------------------------ Core: 1.00 mm (FR4, Er = 4.4) ----------------------------------- |
| Layer 3 (Inner Power):    Split Power Plane: +5V_MAIN, +3V3_FPGA, +3V3_ESP Copper Islands               |
| ---------------------------------- Prepreg: 0.21 mm (FR4, Er = 4.2) ---------------------------------- |
| Layer 4 (Bottom Signal):  SO-DIMM/SRAM bus-tap lanes, low-speed control, bottom-side parts, GND pour   |
+---------------------------------------------------------------------------------------------------------+
```

#### 3. Connector Placement & I/O Edge Arrangement (floorplan, 150.0 x 120.0 mm with 3.0 mm corner radiuses)
Orientation used below: **back** is the edge facing away from the user, **front** faces the user, and the Wing plugs onto the **right** edge.

```
BACK    USB-C (J2) + J_PWR_PANEL (J1) | ESP32 antenna overhangs | RTC + J_RTC_BAT | HDMI | J12 audio connector, J13 amp power | status LEDs + RESET SW3
        (left to right)                                                                 (back-right corner)
left    CH340C, AMS1117, USB ESD, BOOT/EN buttons, READY/ERR LEDs below the ESP32; JTAG buffer U9 left of the socket
edge    microSD J4 on the LEFT edge (slot opening outward) with its ESD arrays and pull-ups
mid     SO-DIMM socket along x, module toward the BACK; pin 1 end LEFT, pin 204 end RIGHT; HDMI TMDS parts above it
lower   horizontal J_EXP_BUS band (48 lines, 1.0 mm pitch) from the socket to the CPU at the left end;
half    SRAM above the bus left of the socket; pull-up/series-resistor block between SRAM and socket
right   J_EXP_BUS Samtec PCIe x8 straddle-mount socket J8
FRONT   no user parts (bus band, mounting holes H3 / H4); MENU / CAPTURE / power switch are off-board via J_PWR_PANEL
```
- **Rear edge (external I/O):** from left to right: Port 1 USB-C (power and console UART), the 6-pin JST PH (2.0 mm) header `J_PWR_PANEL` (panel rocker, 3 mm power LED, MENU and CAPTURE, wired to the casing), the ESP32-S3 antenna overhanging the edge, the RTC with `J_RTC_BAT`, the HDMI Type-A receptacle (opens to the back), the `J13` 2-pin PH2.0 amplifier-power output at the lower-right (`J12` is at the audio block) (§3.5), and in the back-right corner the status LEDs with their drivers and the RESET button `SW3`. Port 2 USB-C (`J11`) is located adjacent to the front-right edge for keyboard and gamepad connection.
- **Status LEDs and RESET:** `LED_RUN`, `LED_DRV1`, `LED_DRV2`, `LED_TURBO`, their MMBT3904 drivers and `SW3` sit together at the back-right corner, shifted right of the audio block, over a layer-3 `+5V_MAIN` area fed by the top-edge strip. `LED_DONE` sits by the RTC; `LED_READY` and `LED_ERR` sit below the ESP32 with the BOOT and EN buttons. The front edge carries no user parts.
- **Right edge (Expansion Wings):** `J_EXP_BUS`: a PCIe x8 98-pin ($1.0\text{ mm}$ pitch) straddle-mount socket (`J8`, Samtec `PCIE-098-02-F-D-EMS2`, LCSC `C5016197`) across the right edge, into which the Iron, Gold and Carbon Wings plug their `J_BUS_IN` card-edge fingers coplanar with the mainboard. Side B (top-side pads) carries all 48 bus signals, including the Disk II / SmartPort signals (`B37`–`B49`, `WING_INT_N` on `B32`; 5.1.1, 5.2.8); side A (bottom-side pads) carries power, ground, `EXP_PHI0` and the Wing ID I²C pair. Keep the strip behind the socket free of parts.
- **Left edge:** the microSD socket `J4` (card slot opening to the left edge), its ESD arrays and pull-ups just inside it. The ESP32-S3 antenna overhangs the back edge, not the left.
- **Board interior:** the 204-pin DDR3 SO-DIMM socket for the Tang Primer 20K SOM, the socketed PLCC-44 W65C02S at the left end of the bus, the SRAM, the JTAG subsystem (`J5`, `JP1`, `R25`, `U9`, `U8`, `U10`, `U16`), and the HDMI TMDS termination. `J_STATUS1` (`J10`), `J_EXP1V5` (`J9`), and test points `TP15`, `TP18`, `TP19`, `TP20` are schematic-only stubs not placed on the PCB layout; the other 16 test points `TP1`–`TP14`, `TP16`, `TP17` are unpopulated top-side copper pads (no BOM entry); all 158 electrical footprints on the PCB are fitted in Rev 1.

**Placement and routing rules**
- SO-DIMM orientation: pin 1 on the left (the CPU/SRAM end of the bus), pin 204 on the right. The ESP32-bound pins (SPI 191-194, JTAG 143-153, `DONE` 136) leave from the right half and reach the ESP32 across the area above the module, while `SPI_MISO` and `COPPER_IRQ` (92, 90) and `FPGA_RECONFIG_N` (96) leave from the middle; the CPU-bus pins sit at the left half, closest to the CPU and SRAM.
- The CPU socket (about 4.5 mm tall) must stay **outside** the area covered by the module (only about 2.4 mm clearance); no part under the module's J2 microSD keep-out ($20 \times 18\text{ mm}$).
- ESP32 antenna: **it overhangs the back edge, and the overhang was investigated and deliberately left in place for rev1.** `U6` sits at `(121.64, 50.03)` mm and its 18 × 25.5 mm module body spans y 37.28..62.78 mm, while the back `Edge.Cuts` is at y 43.0 mm — so roughly **5.7 mm of the antenna end hangs off the PCB**. All 40 pads sit inside the outline (nearest at y 44.77 mm), so the module still solders; what is affected is the antenna having no board under it and no copper keep-out around it. A marker keepout `ESP32_ANT` used to encode that intent, but every revision of it sat entirely in the off-board overhang (last at x 97.64..145.64 / y 31.28..37.28 mm, north of the y 43.0 mm edge) and constrained nothing, so it was **removed on 2026-10-14**; the module footprint's own courtyard still reserves the antenna clearance band on the drawing layers. **If the placement is ever revisited** — moving `U6` south or extending the back `Edge.Cuts` north — re-add the keepout together with the move and widen it to the full 15 mm Espressif keep-out across all four copper layers (inner planes included).
- ESP32 GPIO placement follows the module sides (chapter 13): the CH340 / BOOT / EN / READY / ERR group sits below its lower-left pins, SPI/JTAG leave toward the SO-DIMM, and the microSD pins head to the left-edge socket.
- microSD to ESP32 at most about 80 mm (the socket is on the left edge, below the ESP32); keep the SD clock at 20 MHz, add the 22 Ω damping resistor at the ESP32, and check it in the Milestone 4 signal-integrity test. If it fails, move the ESP32 toward the socket. `SD_CLK`, `SD_CMD`, `SD_DAT0` length-matched within 2 mm. TMDS pairs on the top layer, at most about 30 mm, 0.25 mm wide (about 100-110 Ω differential on this stack-up), necked to 0.2 mm only at the ESD-array and SO-DIMM pins and at the one P/N via hop per lane (about 9 % of the length). Keep 3 W spacing from clocks. CPU/SRAM bus on layer 1 over the solid layer-2 ground.
- `VBUS_IN` / `+5V_MAIN`: the USB-C VBUS pins feed a 1.4 mm run (0.8 mm for the last 5 mm into `J1` pin 1, around the SMD header's mounting tab) to the rocker header `J_PWR_PANEL` (3 A at about 10 °C rise; the A4/B9 pin has a 1.6 mm, 0.2 mm neck between the SBU2 pad and the connector's locating hole, the A9/B4 pin a 0.4-0.8 mm branch), and `J_PWR_PANEL` pin 1 joins the layer-3 `+5V_MAIN` island with a solid (no-spoke) connection plus two vias; the AMS1117 tab goes on a copper pour. SO-DIMM pins 51-69 (HDMI RF guard) stay unrouted.
- **Layer-3 islands (rev1 layout):** `+5V_MAIN` (about 35 % of the board) is one continuous island: the power-entry corner (USB-C, `J_PWR_PANEL` pin 2, the USBLC6 VBUS pin, the bulk electrolytics), a band along the back edge that feeds the status-LED / RESET corner at the back right, a column along the left edge (under the microSD body) and a strip along the front edge under the expansion bus. `+3V3_FPGA` (about 35 %) covers everything else (including the whole HDMI TMDS corridor and the 14.318 MHz oscillator): the SO-DIMM 3V3 pins, the JTAG buffer pocket, the CPU, SRAM and the whole expansion bus. `+3V3_ESP` (about 8 %) has two islands — north (ESP32, CH340C, RTC; x 85.7–141.0 mm) and south (AMS1117 output, its capacitors and the microSD section; x 71.5–97.8 mm) — joined by a 0.8 mm bottom-layer link from the AMS1117 output; they are deliberately **not** merged on Layer 3, because the corridor between them carries the `+5V_MAIN` plane feed (they connect through `F.Cu` links and vias instead). Zone priority order on Layer 3 is `+3V3_ESP` (3), then `+3V3_FPGA` (2), then `+5V_MAIN` (1). Splits are 0.5 mm, and Layer 4 adds a bottom GND pour (about 75 % of the board) under the split plane. Power stubs are at least **0.25 mm** wide, and the branch stubs are 0.4 mm (the 0.2 mm power stubs were widened on 2026-10-14; 0.2 mm remains fine for signal necks). The `J_EXP_BUS` +5V pins (`A2`-`A5`) run on 0.5 mm bottom-layer traces to vias in the bottom +5V strip; the `+3V3_FPGA` pins (`A11`, `A12`) take vias in the key-slot gap; the side-A GND pins share the bottom-layer GND pour stitched to Layer 2 above, below and in the key gap of the bus. The HDMI 5 V diode is fed by a trace. Signals crossing an island boundary run on Layer 1 over the ground plane, not on Layer 4.
- **Ground stitching (as of 2026-10-14):** Layer 2 is one unbroken GND plane (about 94 % of the board) carrying **240 GND vias**: the component returns plus an 8 mm stitch grid densified around `U6` (ESP32), `J7` (HDMI), `J6` (SO-DIMM), `U1` (AMS1117), `U12` (CPU) and `U11` (SRAM). Stitch vias are 0.5 mm pads on 0.25 mm drills and keep their copper at least 0.75 mm inside the outline (0.5 mm edge clearance + 0.25 mm pad radius); with the 3 mm corner radiuses, near-corner stitches are checked against the corner arcs, not just the straight-edge inset. `board_check.py` enforces all of this.

---

## 3.5 Analog Audio Output (PCM5102A)

The mainboard keeps the existing HDMI audio path and adds a second, **simultaneously active** output: a PCM5102APWR stereo line-out feeding an external **PAM8403 6 W stereo amplifier module**. Both outputs are fed from the same 48 kHz / 16-bit stereo mixer; neither is muted or switched when the other is in use. The PAM8403 module and its speakers are off-board; `J12` carries the line-level L/G/R input and `J13` supplies the module's +5 V rail.

### 3.5.1 Circuit

- **DAC:** `U19` **PCM5102APWR** (TSSOP-20, TI, LCSC `C107671`), 2.1 Vrms stereo line driver with an internal PLL.
- **Power:** `+3V3_FPGA` → `FB1` 600 Ω @ 100 MHz ferrite bead → `AVDD`; `DVDD`/`CPVDD` from `+3V3_FPGA`. `C41`/`C44` 10 µF and `C42`/`C43` 100 nF decouple the rails. `AGND`/`DGND`/`CPGND` return to the main GND plane through a local analog ground pour.
- **Charge pump:** `C45` 1 µF between `CAPP` and `CAPM`; `C46` 1 µF from `VNEG` to `AGND`; `C47` 1 µF from `LDOO` to `AGND`.
- **Configuration:** `SCK`, `FMT`, `DEMP` and `FLT` tied to GND (I²S, de-emphasis off, normal latency, internal PLL from BCK). `XSMT` pulled to `+3V3_FPGA` through `R91` 10 kΩ with `C48` 100 nF for a soft unmute.
- **Output filter:** `OUTL`/`OUTR` → `R92`/`R94` 470 Ω → `C50`/`C52` 4.7 nF to GND (cutoff about 72 kHz, -0.3 dB at 20 kHz; 4.7 nF rather than TI's 2.2 nF because JLC has no Basic 2.2 nF 0402) → `C49`/`C51` 10 µF AC coupling → J12; `R93`/`R95` 100 kΩ bleed to GND. `U20` USBLC6-2SC6 clamps the J12-side L/R lines.
- **PAM8403 power interface:** `J13` supplies `+5V_AMP` to the external module. `D4` **SS34** Schottky (anode `+5V_MAIN`, cathode `+5V_AMP_D`) blocks backfeed from an externally powered module; `F2` **1812L150/16V** resettable PTC (1.5 A hold, 3 A trip) protects the lead; `C53` 10 µF bypasses `+5V_AMP`. The module sees about 4.5 V after the diode and PTC drops.
- **I²S:** `I2S_BCK`, `I2S_LRCK`, `I2S_DIN` from SO-DIMM 51 (BCK) / 53 (DIN) / 57 (LRCK) through 22 Ω `R88`–`R90` at J6. 16-bit stereo, MSB-first I²S; BCLK = 3.072 MHz (64 × 48 kHz), LRCK = 48 kHz. The DAC `SCK` pin is grounded; no MCLK is routed.

### 3.5.2 Connector and placement

- **`J12` (line input):** 3-pin JST SH1.0 vertical connector, **JST BM03B-SRSS-TB(LF)(SN)** (LCSC `C160389`), beside the audio block. Pin 1 = left, pin 2 = GND, pin 3 = right; pins 4/5 are mechanical tabs. It mates with the PAM8403 module's L/G/R input.
- **`J13` (amplifier power):** 2-pin JST PH2.0 vertical THT connector, **JST B2B-PH-K-S(LF)(SN)** (LCSC `C131337`), next to `J12` at the audio block. Pin 1 = `+5V_AMP`, pin 2 = GND. It is an **output only**; do not feed power into it. The PAM8403 module's power lead plugs in here; the module's audio input lead runs separately to J12.
- Place `U19` and its passives in the pocket below J12; route the three I²S lines on the side away from the TMDS corridor, with the 22 Ω resistors at J6. Keep the analog L/R traces short and ground-guarded.
- The enclosure needs **speaker openings and a mounting/ventilation area for the PAM8403 module**, not a panel cut-out for J12/J13 (both are internal connections).
### 3.5.3 Output level and caveat

The PCM5102A is a **2.1 Vrms line driver, not a headphone amplifier**. `J12` feeds the line input of the external PAM8403 module; use the module's input potentiometer to set the listening level. Do not connect headphones or passive speakers directly to `J12`. The PAM8403 module drives the speakers, and its output power is limited by the ~4.5 V rail after the D4/F2 drops (about 2.5 W per channel into 4 Ω at full volume).
### 3.5.4 Audio Bill of Materials

| Ref | Part | Package | LCSC | Notes |
| --- | --- | --- | --- | --- |
| `U19` | PCM5102APWR | TSSOP-20 | `C107671` | Stereo I²S DAC, 2.1 Vrms line-out |
| `U20` | USBLC6-2SC6 | SOT-23-6 | `C2827654` | ESD clamp on L/R at J12 |
| `J12` | JST BM03B-SRSS-TB | SMD 3-pin SH1.0, vertical | `C160389` | Line out to PAM8403: pin 1 L, pin 2 GND, pin 3 R |
| `J13` | JST B2B-PH-K-S | THT 2-pin PH2.0, vertical | `C131337` | +5 V power out to PAM8403: pin 1 +5V_AMP, pin 2 GND |
| `D4` | SS34 | SMA | `C8678` | +5V_AMP backfeed block |
| `F2` | 1812L150/16V PTC | 1812 | `C49318452` | +5V_AMP branch protection |
| `C53` | 10 µF 25 V | 0603 | `C96446` | +5V_AMP bypass |
| `FB1` | 600 Ω @ 100 MHz ferrite bead | 0603 | `C1002` | AVDD isolation |
| `R88`–`R90` | 22 Ω 1% | 0402 | `C25092` | I²S series damping at J6 |
| `R91` | 10 kΩ 1% | 0402 | `C25744` | XSMT pull-up |
| `R92`, `R94` | 470 Ω 1% | 0402 | `C25117` | Output series |
| `R93`, `R95` | 100 kΩ 1% | 0402 | `C25741` | Output bleed |
| `C41`, `C44` | 10 µF 25 V | 0603 | `C96446` | AVDD/DVDD bulk |
| `C42`, `C43`, `C48` | 100 nF 25 V | 0402 | `C1525` | Decoupling |
| `C45`–`C47` | 1 µF 25 V | 0402 | `C52923` | Charge pump / LDOO |
| `C49`, `C51` | 10 µF 25 V | 0603 | `C96446` | Output AC coupling |
| `C50`, `C52` | 4.7 nF 50 V | 0402 | `C1538` | Output RC filter |

---

## 3.6 Mainboard Major Parts List (Bill of Materials)


| Category | Component / Reference | Part Number / Specs | Package | Function / Notes |
| :--- | :--- | :--- | :--- | :--- |
| **SOM & Socket** | FPGA System-on-Module | **Sipeed Tang Primer 20K Core Module** | 204-pin DDR3 SO-DIMM | Gowin GW2A-LV18PG256C8/I7 + 128 MB DDR3 + 32 Mbit SPI Flash + 3x DC-DC bucks |
| | SO-DIMM Socket | **Foxconn AS0A621-H2S6-7H** (`C225721`) | 204-pin R/A SMT (5.2 mm height) | Gold-plated contacts; provides 2.4 mm clearance for bottom-side parts |
| **Processors & RAM** | Main Microprocessor | **WDC W65C02S6TPLG-14** (PLCC-44; the DIP-40 part is `W65C02S6TPG-14`, check the suffix when ordering) | PLCC-44 (or DIP-40) | Physical 8-bit CPU, operated at 3.3 V LVCMOS (1.023 MHz to 7.16 MHz) |
| | Main Static RAM | **ISSI IS61WV1288EEBLL-10TLI** | TSOP-II-32 (400 mil, 1.27 mm) | 128K x 8, 3.3 V, 10 ns asynchronous SRAM. Hand-soldered, not in the JLCPCB order (bought from Mouser; LCSC has no stock); pin-compatible alternates in `BOM.md` item 4 |
| | Supervisor MCU | **Espressif ESP32-S3-WROOM-1-N16R8** | Module (SMD-41) | Dual-core Xtensa LX7 @ 240 MHz, 16 MB Flash, 8 MB octal PSRAM, Wi-Fi 4, BLE 5.0, USB OTG Host |
| **Power & Regulation** | Mainboard Power Gating Switch | **AO3401A** + **2N7002** | SOT-23 / SOT-23-6 | **Rev2 only (not fitted in rev1):** primary power switch from `5V_AON` to `+5V_MAIN`, enable `MAIN_EN` (ESP32 GPIO 45) (3.0 A rating, $R_{DS(on)} < 44\,\text{m}\Omega$; TPS22810 is only a 2 A part, do not substitute) |
| | Secondary 3.3V ESP LDO | **AMS1117-3.3** (JLCPCB basic `C6186`, `U1`) | SOT-223 | 5.0 V -> +3.3 V @ 1 A, dedicated to the ESP32 and MicroSD; 10 µF 50V SMD aluminum electrolytic output capacitor `C2` |
| | Hardware Voltage Supervisor | **TECH PUBLIC MAX803MEXR (Maxim MAX803M compatible)** | SOT-323 | **Rev2 only (not fitted in rev1):** 4.38 V threshold, active-low open-drain, powered from `+5V_MAIN`; drives `SUPERVISOR_PG` and clamps CPU `RESB` through Schottky `D_RST1` |
| | Input TVS Diode | **Brightking P6SMB6.8CA** (SMBJ5.8CA class, JLCPCB basic `C78395`) | SMB | $V_{RWM} = 5.8\text{ V}$, breakdown $6.45\text{ V}$, peak clamping $10.5\text{ V}$, bidirectional, on VBUS. **Rev2 only (not fitted in rev1)** |
| | Input Polyfuse | **Bourns MF-MSMF300/24X** | 1812 SMD | **Rev2 only (not fitted in rev1):** 3.0 A hold, 24 V rating PTC resettable fuse |
| **USB Host Subsystem (Port 2)** | USB Host 5V Power Switch | **TI TPS2051CDBVR** (`U17`, `C129581`) | SOT-23-5 | 0.5 A current-limited switch with auto-discharge and fault flag (Port 2, GPIO 39 enable, GPIO 38 fault flag) |
| | USB Host Receptacle | **HRO TYPE-C-31-M-12** (`J11`, `C165948`, same part as Port 1 `J2`) | USB-C 16P SMT | USB-C host port for USB keyboards and gamepads (USB-C to A adapter for retro USB-A devices); 47 kΩ Rp pull-ups `R83`/`R84` to `+5V_HOST` on CC1/CC2 (default USB power: within the 56 kΩ ±20 % band, matches the 0.5 A limit of `U17`; 47 kΩ is a JLCPCB Basic part) |
| | USB Host Bulk Droop Cap | **Murata GRM21BR61A476ME15L** (`C38`, 0805 `C16780`) | 0805 SMD | $47\,\mu\text{F}$ 10V X5R; suppresses VBUS droop $<330\text{ mV}$ on hot-plug per USB 2.0 |
| | USB Host ESD Protection | **ST USBLC6-2SC6** (`U18`, `C2827654`) | SOT-23-6 | Ultra-low capacitance ($3.5\text{ pF}$) ESD clamp for D+, D-, and `+5V_HOST` |
| | USB Host Termination Resistors | **Uni-Royal 0402WGF220JTCE** (`R81`, `R82`, `C25092`) | 0402 SMD | $22\,\Omega \pm 1\%$ series damping on `USB_D+` (GPIO 20) and `USB_D-` (GPIO 19) |
| | USB Host Enable Pull-Down | **Uni-Royal 0402WGF1003TCE** (`R79`, `C25741`) | 0402 SMD | $100\text{ k}\Omega \pm 1\%$ pull-down on `USB_HOST_EN` (holds power off at boot) |
| **HDMI Subsystem** | HDMI Receptacle | **Amphenol 10029449-111RLF** (`J7`, `C427307`) | HDMI Type A R/A SMT | Main 720x480p digital video + 48 kHz digital audio output port |
| | TMDS Flow-Through ESD | **TI TPD4E02B04DQAR** (x2, `U13`, `U15`, `C106794`) | USON-10 (2.5 x 1.0 mm) | Ultra-low capacitance ($0.33\text{ pF}$) ESD clamp for TMDS Data 0/1/2/Clock pairs |
| | Control Lines ESD Array | **USBLC6-2SC6** (`U14`, TECH PUBLIC `C2827654`) | SOT-23-6 | Low capacitance ESD clamp for HPD and +5V rail (CEC & DDC omitted) |
| | Reverse-Current Schottky | **B5817WS** (`D2`, `C7420329`) | SOD-323 | Prevents back-feeding from powered display into `+5V_MAIN` |
| | HDMI 5V Polyfuse | **Bourns MF-MSMF020-2** (`F1`, `C35456`) | 1812 SMD | 200 mA hold current PTC resettable fuse for HDMI Pin 18 5V power output |
| | TMDS Termination Resistors | **Yageo RC0402FR-07100RL** (x4, `R41`, `R42`, `R47`, `R53`, `C25076`) | 0402 SMD | $100\,\Omega \pm 1\%$ parallel termination across differential P/N pairs at FPGA side |
| | TMDS AC-Coupling Capacitors | **Samsung CL05B104KO5NNNC** (x8, `C23`–`C30`, `C1525`) | 0402 SMD | $100\text{ nF}$ series coupling on each TMDS line (Dock topology) |
| | TMDS Bias Pull-ups | **UNI-ROYAL 0402WGF499JTCE** (x8, `R66`–`R73`, `C25120`) | 0402 SMD, top | $49.9\,\Omega \pm 1\%$ pull-ups to `HDMI_3V3` on the connector side of each coupling capacitor |
| | HDMI_3V3 Reverse Blocking | **MCC 1N5819WS** (`D3`, `C191023`) + $10\,\mu\text{F}$ 0603 (`C31`) / $100\text{ nF}$ 0402 (`C32`) bypass | SOD-323 / 0603 / 0402, top | Feeds `HDMI_3V3` from `+3V3_FPGA`; blocks back-feed from a powered display |
| | HPD Divider & Level Shifter | **Uni-Royal 10 kΩ (`R46`, `R50`); MMBT3904 (`Q12`); 220 nF (`C33`)** | 0402 SMD / SOT-23 | Divider drives the base of NPN `Q12`, whose collector is inverted 1.5 V input `HPD_N` (SO-DIMM 165); `C33` filter ($\tau \approx 1.1\text{ ms}$) |
| **I/O & Bridges** | USB-to-UART Bridge (Port 1) | **WCH CH340C** (`U2`, `C84681`, internal oscillator) | SOP-16 | ESP32 flashing/console UART with auto-reset circuit (DTR/RTS via `Q1`/`Q2`) |
| | JTAG Source Selector | **74CBTLV3257PW** (`U9`, LCSC `C546455`) | TSSOP-16 | Quad 1-of-2 FET bus switch: connects the FPGA JTAG lines to the ESP32 or to `J5`, chosen by the `JP1` jumper (§4.2) |
| **Clocking & Clock Enables**| Master System Clock | **Taitien OXETGLJANF-14.31818MHZ** (`Y1`, `C295523`) | SMD 3.2 x 2.5 mm | Fixed 14.31818 MHz 3.3 V CMOS oscillator (bottom side); feeds FPGA pin 119 (`LPLL1_T_in`) |
| | Master Clock Series Damping | **Uni-Royal 0805W8F220JT5E** (`R30`, `C17561`) | 0805 SMD, bottom | $22\,\Omega \pm 1\%$ series damping on `CLK_14M318` trace to eliminate ringing |
| **Connectors & Headers** | Port 1: Power & Console | **HRO TYPE-C-31-M-12** 16-pin USB-C receptacle (`J2`, `C165948`) | SMT | Standard 5.0 V USB-C power input (CC Rd: fixed 5.1 kΩ pull-downs `R2`/`R5` in rev1; TI TUSB320LAI in rev2) + CH340C USB-UART |
| | Storage | **MicroSD Push-Push Socket (SOFNG TF-015 / MR01A-01211)** | SMT | Dedicated to ESP32-S3 1-bit SDMMC host (`J4`, `C113206`) |
| | Hardware RTC Chip | **Maxim / ADI DS3231MZ+** (`U5`, `C107410`) | SOIC-8 | High-precision I2C RTC with internal MEMS resonator, soldered on the mainboard (§3.3) |
| | RTC Battery Connector | **Molex PicoBlade 1.25 mm 2-pin vertical header** (`J3`, `C114130`) | Molex `53047-0210` THT | 2-pin polarized connector (Pin 1: battery +, Pin 2: GND) for an off-board CR2032 coin cell |
| | Expansion Bus Socket (Rev 1/2)| **Samtec `PCIE-098-02-F-D-EMS2`** (98-pin PCIe x8, $1.0\text{ mm}$ pitch, `J8`, `C5016197`) | Straddle-mount edge socket | Fitted in V1 (hand-soldered); sits across the right board edge; the Wings plug in their PCIe x8 card-edge fingers; single shared bus for the Iron, Gold and Carbon Wings, and also carries the Disk II / SmartPort signals |
| | FPGA JTAG access | **Mainboard JTAG header (`J5`) & SOM `J1`** | IDC 2x5 2.54mm (`J5`) / JST SH 8-pin (`J1`) | Dual external JTAG access: on-board 2x5 IDC `J5` with the ESP32 / cable selector `JP1` (via mux `U9`), and SOM `J1` connector (§4.2) |
| | Status & Diagnostic Header | **$2 \times 3$ Pin Header ($2.54\text{ mm}$ pitch)** | Header (`J10`) | Schematic only, not on PCB: 3 spare 3.3 V FPGA I/O pins (SO-DIMM 1, 193, 198) + `+3V3_FPGA` + `GND` |
| | 1.5V Lab Test Footprint | **$2 \times 4$ Pin Header Footprint (`J9`)** | Header footprint | Schematic only, not on PCB: Test access to the spare Gowin 1.5 V pin (SO-DIMM 160) |
| **Passives & Protection**| Input Ringing Damping Cap | **10 µF 50V Aluminum SMD Electrolytic** (`C5`, `C178547`, same part as `C2`) | `Capacitor_SMD:CP_Elec_5x5.8` (top side, hand-soldered) | $10\,\mu\text{F}$ 50V SMD electrolytic; suppresses hot-plug cable LC ringing |
| | Port 1 USB ESD Array | **USBLC6-2SC6** (`U3`, TECH PUBLIC `C2827654`) | SOT-23-6 | High-speed ESD protection for Port 1 USB-UART |
| | MicroSD ESD Array | **USBLC6-2SC6** (x2, `U4`/`U7`, TECH PUBLIC `C2827654`) | SOT-23-6 | Low capacitance ESD clamp for MicroSD CLK, CMD, DAT0, DAT3 |
| | JTAG ESD Array | **USBLC6-2SC6** (x3, `U8`/`U10`/`U16`, TECH PUBLIC `C2827654`) | SOT-23-6 | High-speed ESD clamp for JTAG TCK, TMS, TDI, TDO lines |
| **Analog Audio** | Stereo I²S DAC + line-out | **TI PCM5102APWR** (`U19`, `C107671`) + **JST BM03B-SRSS-TB** 3-pin SH1.0 line out (`J12`, L/GND/R, `C160389`) + **JST B2B-PH-K-S** 2-pin PH2.0 +5 V out to the PAM8403 (`J13`, `C131337`) + **USBLC6-2SC6** ESD (`U20`, `C2827654`) | TSSOP-20 / SH1.0 / PH2.0 / SOT-23-6 | Dual output with HDMI: 2.1 Vrms stereo line-out from the same 48 kHz mixer; I²S on SO-DIMM 51 (BCK) / 53 (DIN) / 57 (LRCK) with 22 Ω at J6 (§3.5) |
| **Buttons & Indicators**| Front Buttons | Casing-mounted momentary push buttons (x2, off-board) + on-board 4 x 3 mm RESET switch `SW3` (TS-1088, Basic `C720477`) | MENU/CAPTURE on `J1` pins 5-6; RESET on SO-DIMM 163 | User controls: `RESET` (`SW3`), `MENU` (ESP32 GPIO 16), `CAPTURE` (ESP32 GPIO 15) |
| | Dev Tactile Switches | **XUNPU TS-1088-AR02016 2-pin micro tactile switch** (x2, `SW1` / `SW2`, `C720477`) | $3.9 \times 3.0\text{ mm}$ SMT (2 legs) | ESP32 `BOOT` (`SW2`, GPIO 0) and `EN` (`SW1`, Reset) buttons |
| | Status & Activity LEDs | **Foshan NationStar / Hubei KENTO / Worldsemi**: Done `LED1` (Amber), Status `LED2` (WS2812C NeoPixel), Drive 2 `LED4` (Amber), Turbo `LED5` (WS2812C NeoPixel), Run `LED6` (White), Drive 1 `LED7` (Amber) | 0603 SMD / 2.7 x 2.4 mm NeoPixel | Diagnostic indicators: Done (`LED1`), Status (`LED2`), Drive 2 (`LED4`), Turbo (`LED5`), CPU Run (`LED6`), Drive 1 (`LED7`); plus casing Power LED via `J1` |

