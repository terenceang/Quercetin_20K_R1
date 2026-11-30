# 5. Rev2 Expansion Wings

> Part of the Q2e PRD, see [index](00-index.md).


## 5.1 Disk II / SmartPort Interface (Disk II Signals on `J_EXP_BUS`) & Electrical Interconnect

The physical floppy and SmartPort interface is **modular**: the mainboard carries no Disk II connector of its own, and all Disk II / SmartPort signals are routed on the shared **`J_EXP_BUS` PCIe x8 expansion connector** (§5.2.3) that every Wing uses.

1. **Mainboard Provision (`J_EXP_BUS`):**
   The vast majority of retro users do not possess physical vintage 5.25" Disk II drives, and will run 100% of software via virtual floppies (`.dsk`, `.woz`, `.nib`, `.po`) and SmartPort hard drive volumes directly from the onboard MicroSD card and ESP32-S3 coprocessor. Physical vintage floppy drive support is an authentic "nice-to-have" capability for collectors, but is completely **non-essential** for the core system. Therefore the mainboard exposes the 11 FPGA Disk II / SmartPort signals (at 3.3 V LVCMOS) plus the `WING_INT_N` Wing interrupt line on the shared `J_EXP_BUS` connector, alongside the `+5V_MAIN`, `+3V3_FPGA` and `GND` rails it already carries. There is **no separate Disk II header**. The mainboard is completely freed from high-voltage ($\pm 12\text{V}$) switching, flyback risks, and charge pump components, operating natively and purely from standard 5.0 V USB-C (5.0 V @ 3.0 A). The mainboard contributes **no** Disk II components: all 3.3 V↔5 V translation, `±12 V` generation, termination and protection are on the Iron Wing, so `J_EXP_BUS` carries logic-level signals plus the shared +5 V / +3.3 V / GND rails only.
2. **Rev 2 / Modular Daughtercard ("Iron Wing"):**
   When physical vintage drive support is required by an enthusiast, the optional "Iron Wing" daughterboard mates directly with `J_EXP_BUS` using the same coplanar PCIe x8 card-edge fingers (`J_BUS_IN`) as the Gold Wing (§5.2.3), so it snap-connects to the mainboard or into the daisy-chain like any other Wing. The daughterboard is powered autonomously by its own dedicated **12V DC barrel jack (`J_DC12`, $5.5\text{ mm} \text{ OD} \times 2.5\text{ mm} \text{ ID}$, center-positive `+`)** with reverse-polarity protection, feeding the `AO3401A` +12V soft-start spindle motor switch, the `LT1054` −12V charge pump with `Q_M12_SD` soft-switch, inductive TVS clamps, level shifters (74HCT245/74LVC125), and physical drive connectors (**both a 20-pin shrouded IDC header and a DB-19 D-sub connector**). It drives authentic 5.25" Disk II drives, DuoDisk units, Apple 5.25 drives, 3.5" UniDisk 800 KB SmartPort drives, and modern hardware emulators (Floppy Emu, wDrive, FujiNet). If an aging vintage drive has a cable short, motor stall, or inductive kickback, the fault is 100% confined to the inexpensive daughterboard, completely safeguarding the main mainboard's FPGA, CPU, and SRAM.

```
+-----------------------------------------------------------------------------------------+
|                               MAINBOARD                                                 |
|                                                                                         |
|   [ Gowin GW2A-18 SOM ]                 [ ESP32-S3 ]          [ Power System ]          |
|    11x Disk II Signals                   GPIO 6                +5V_MAIN, +3V3_FPGA,     |
|    (3.3V LVCMOS Bank 7)                  (WING_INT_N)           GND                      |
|            |                                |                         |                 |
|            +--------------------------------+-------------------------+                 |
|                                             |                                           |
|                                             v                                           |
|                       +-------------------------------------------+                     |
|                       |  J_EXP_BUS (PCIe x8 98-Pin Socket, J8)    |                     |
|                       |  Shared by Gold / Carbon / Iron Wings     |                     |
|                       +-------------------------------------------+                     |
+---------------------------------------------|-------------------------------------------+
                                              | (Direct coplanar mating: each Wing's  
                                              v  J_BUS_IN card-edge fingers plug in)  
+-----------------------------------------------------------------------------------------+
|         REV 2 / MODULAR ADD-ON DAUGHTERCARD ("IRON WING")                                |
|                                                                                         |
|       +-----------------------+     +-----------------------+     +-------------------+ |
|       |     U_BUF_DII1        |     |     U_BUF_DII2        |     | High-Side Switch  | |
|       |     74HCT245PWR       |     |    74LVC125APWR       |     | AO3401A + 2N7002  | |
|       | (3.3V -> 5.0V Outputs)|     | (5.0V -> 3.3V Inputs) |     | (+12V Soft-Start) | |
|       +-----------------------+     +-----------------------+     +-------------------+ |
|                   |                             |                           |           |
|                   +-----------------------------+                           v           |
|                                 |                                 +-------------------+ |
|                                 v                                 | LT1054 Inverter   | |
|                 +-------------------------------+                 | Q_M12_SD Switch   | |
|                 | Termination & ESD Protection  |                 | (-12V Soft-Switch)| |
|                 | (10k Pulls, 2x SRV05-4 TVS,   |                 +-------------------+ |
|                 |  SMAJ15A, 1N5819, 500mA PTC)  |                           |           |
|                 +-------------------------------+                           v           |
|                                 |                                      [JP_MINUS12]     |
|                                 +---------------------+---------------------+           |
|                                                       |                                 |
|                                                       v                                 |
|                                    +-------------------------------------+              |
|                                    | Physical Drive Connectors:          |              |
|                                    | 1. J_DISK1: 20-Pin Shrouded IDC     |              |
|                                    | 2. J_DB19:  19-Pin D-Sub (Apple II) |              |
|                                    +-------------------------------------+              |
+-----------------------------------------------------------------------------------------+
```

---

### 5.1.1 Disk II Signal Pinout on the `J_EXP_BUS` Connector

The Disk II / SmartPort signals occupy twelve pins of the shared **`J_EXP_BUS` 98-pin PCIe x8 bus** (§5.2.3 §6). They sit at the top of side B (`B37`–`B49`, with the Wing interrupt `WING_INT_N` on `B32`), part of the single top-copper bus that carries every `J_EXP_BUS` signal on side B; the ground pins next to the `+5V` / `+3V3` rails and the key slot are kept.

| J_EXP_BUS Pin | Signal Name | Direction (Mainboard) | Source / Net | Function & Description |
| :---: | :--- | :---: | :--- | :--- |
| **B32** | `WING_INT_N` | Input (open drain) | ESP32 GPIO 6 | Wing interrupt: a Wing pulls it low on arrival or a status change (5.2.8) |
| **B37** | `PHASE0`     | Output | FPGA Ball `A11` (SO-DIMM 131) | Stepper motor phase 0 driver (3.3V LVCMOS) |
| **B38** | `PHASE1`     | Output | FPGA Ball `E16` (SO-DIMM 130) | Stepper motor phase 1 driver (3.3V LVCMOS) |
| **B39** | `PHASE2`     | Output | FPGA Ball `F15` (SO-DIMM 132) | Stepper motor phase 2 driver (3.3V LVCMOS) |
| **B40** | `PHASE3`     | Output | FPGA Ball `D16` (SO-DIMM 140) | Stepper motor phase 3 driver (3.3V LVCMOS) |
| **B41** | `WPROT_N`    | Input  | FPGA Ball `E14` (SO-DIMM 142) | Write protect notch sensor (LOW = Protected) |
| **B42** | `WREQ_N`     | Output | FPGA Ball `C9` (SO-DIMM 146) | Write Request (LOW = Write, HIGH = Read) |
| **B43** | `ENABLE1_N`  | Output | FPGA Ball `A9` (SO-DIMM 148) | Drive 1 Motor On / Select (Active LOW) |
| **B46** | `ENABLE2_N`  | Output | FPGA Ball `D11` (SO-DIMM 180) | Drive 2 Motor On / Select (Active LOW) |
| **B47** | `WRDATA`     | Output | FPGA Ball `D10` (SO-DIMM 182) | Write flux transition pulses ($\approx 4\,\mu\text{s}$) |
| **B48** | `RDDATA`     | Input  | FPGA Ball `E10` (SO-DIMM 186) | Read flux pulses from drive read pre-amp |
| **B49** | `DII_BUFOE_N`| Output | FPGA Ball `L8` (SO-DIMM 200) | Master buffer enable (Active LOW from FPGA) |

`+5V_MAIN` (`A2`-`A5`), `+3V3_FPGA` (`A11`/`A12`) and `GND` are the same shared bus power pins the Gold and Carbon Wings use.

> [!NOTE]
> **Wing-Side Buffers, Pull-Ups/Pull-Downs & Support Circuitry:** The mainboard routes these signals directly from the FPGA/CPU/ESP32 to `J_EXP_BUS` (`J8`) without mainboard buffers or Disk II / slot termination. All bus buffers, level shifters (`74HCT245`, `74LVC125A`, `SN74LVC8T245`, `74HCT541`, `74LVC541`, `74LVC07`), pull-up and pull-down termination resistors (`RA_DII_TERM1/2`, `R_DII_BUFOE_PU`, `RA_SLOT_PU`), series damping resistors, address decoders, $\pm 12\text{ V}$ / $-5\text{ V}$ power stages, and ESD/PTC protection are implemented **on the Wings side**.

---

#### 5.1.1.1 Detailed Signal Mapping & Direction Table

The 20-pin Disk II ribbon interface uses fixed unidirectional lines. Dedicated unidirectional buffer ICs eliminate direction-switching latency and prevent bus contention.

| Signal | Dir (Mainboard) | FPGA Ball | SO-DIMM Pin | Level Shifter Channel | Connector Pin | Termination / Idle State | Description & Timing |
| :--- | :---: | :---: | :---: | :--- | :---: | :--- | :--- |
| `PHASE0` | Output | `A11` | 131 | `U_BUF_DII1` (A1 $\rightarrow$ B1) | Pin 2 | $10\text{ k}\Omega$ pull-down to GND | Stepper motor phase 0 driver |
| `PHASE1` | Output | `E16` | 130 | `U_BUF_DII1` (A2 $\rightarrow$ B2) | Pin 4 | $10\text{ k}\Omega$ pull-down to GND | Stepper motor phase 1 driver |
| `PHASE2` | Output | `F15` | 132 | `U_BUF_DII1` (A3 $\rightarrow$ B3) | Pin 6 | $10\text{ k}\Omega$ pull-down to GND | Stepper motor phase 2 driver |
| `PHASE3` | Output | `D16` | 140 | `U_BUF_DII1` (A4 $\rightarrow$ B4) | Pin 8 | $10\text{ k}\Omega$ pull-down to GND | Stepper motor phase 3 driver |
| `WRREQ*` | Output | `C9` | 146 | `U_BUF_DII1` (A5 $\rightarrow$ B5) | Pin 10 | $10\text{ k}\Omega$ pull-up to `+5V_DISK` | Write Request (LOW = Write, HIGH = Read) |
| `WRDATA` | Output | `D10` | 182 | `U_BUF_DII1` (A6 $\rightarrow$ B6) | Pin 18 | $10\text{ k}\Omega$ pull-down to GND | Write flux transition pulses ($\approx 4\,\mu\text{s}$) |
| `/ENABLE1`| Output | `A9` | 148 | `U_BUF_DII1` (A7 $\rightarrow$ B7) | Pin 14 (`J_DISK1`) | $10\text{ k}\Omega$ pull-up to `+5V_DISK` | Drive 1 Motor On / Select (Active LOW) |
| `/ENABLE2`| Output | `D11` | 180 | `U_BUF_DII1` (A8 $\rightarrow$ B8) | Pin 14 (`J_DISK2` opt) | $10\text{ k}\Omega$ pull-up to `+5V_DISK` | Drive 2 Motor On / Select (Active LOW) |
| `RDDATA` | Input | `E10` | 186 | `U_BUF_DII2` (1A $\rightarrow$ 1Y) | Pin 16 | $10\text{ k}\Omega$ pull-up to `+5V_DISK` | Read flux pulses ($\approx 1\,\mu\text{s}$ active-low) from MC3470 |
| `/WRPROT`| Input | `E14` | 142 | `U_BUF_DII2` (2A $\rightarrow$ 2Y) | Pin 20 | $10\text{ k}\Omega$ pull-up to `+5V_DISK` | Write protect notch switch (LOW = Protected) |
| `DII_BUFOE*`| Output | `L8` | 200 | Direct from FPGA | — | $10\text{ k}\Omega$ pull-up to `+3V3_FPGA` | Active-low master buffer enable |

---

### 5.1.2 Level Shifter Selection & Electrical Operating Margins

1. **Outputs (FPGA 3.3V LVCMOS $\rightarrow$ Drive 5.0V TTL): `U_BUF_DII1` (74HCT245PWR, TSSOP-20)**
   - **Supply Voltage:** Connected directly to `+5V_MAIN` (5.0 V) with a local $100\text{ nF}$ X7R bypass capacitor.
   - **Direction Control (`DIR`, pin 1):** Tied permanently to `+5V_MAIN`. This hardwires all 8 channels in the $A \rightarrow B$ direction, completely preventing bus reversal contention.
   - **Output Enable (`OE*`, pin 19):** Controlled by `DII_BUFOE*` from FPGA SO-DIMM pin 200 (ball `L8`, `J_EXP_BUS` pin B49), pulled up to `+3V3_FPGA` via $10\text{ k}\Omega$ (`R_DII_BUFOE_PU`).
   - **Input Logic Compatibility:**
     - For 74HCT at $V_{CC} = 5.0\text{ V}$, minimum high-level input voltage is $V_{IH,min} = 2.0\text{ V}$.
     - The Gowin GW2A-18 Bank 7 drives 3.3 V LVCMOS with $V_{OH,min} = 2.4\text{ V}$ (typical $3.1\text{ V} - 3.3\text{ V}$).
     - **Noise Margin:** High-state input margin is $\Delta V_H = 3.1\text{ V} - 2.0\text{ V} = 1.1\text{ V}$.
   - **Output Drive Capability:**
     - 74HCT245 delivers up to $\pm 35\text{ mA}$ output drive with $V_{OH} \ge 4.4\text{ V}$ (typical $4.9\text{ V}$) and $V_{OL} \le 0.33\text{ V}$. This provides robust drive capability across unshielded $60\text{ cm}$ ribbon cables into the vintage drive's Darlington arrays and 74LS TTL receivers.
     - Series damping resistors ($22\,\Omega$, 0805) are placed on all 8 outputs near the connector to suppress transmission line ringing.

2. **Inputs (Drive 5.0V TTL $\rightarrow$ FPGA 3.3V LVCMOS): `U_BUF_DII2` (74LVC125APWR, TSSOP-14)**
   - **Supply Voltage:** Powered from `+3V3_FPGA` (3.3 V) with a local $100\text{ nF}$ X7R bypass capacitor.
   - **5V-Tolerant Inputs:**
     - The 74LVC family features overvoltage-tolerant input stages without parasitic diodes to $V_{CC}$, allowing input voltages up to $5.5\text{ V}$ when powered from a $3.3\text{ V}$ rail.
     - 5.0 V read data pulses (`RDDATA`) and switch levels (`/WRPROT`) are translated cleanly down to 3.3 V LVCMOS with zero risk of overvoltage stress on the FPGA I/O pins.
   - **Propagation Delay & Pulse Fidelity:**
     - Propagation delay through the 74LVC125A is $< 3.8\text{ ns}$ (compared to $> 20\text{ ns}$ for resistive level shifters or optocouplers), preserving exact sub-microsecond pulse widths from the MC3470 read pre-amplifier.
   - **Channel Allocation:**
     - Channel 1 (Pins 2/3): `RDDATA` (Pin 16) $\rightarrow$ FPGA Pin 186 (`E10`).
     - Channel 2 (Pins 5/6): `/WRPROT` (Pin 20) $\rightarrow$ FPGA Pin 142 (`E14`).
     - Channels 3 and 4: Spare (inputs tied to GND, outputs disabled).

---

### 5.1.3 Power Delivery, Inrush Control & Safety Interlocks

Physical Disk II drives require three power rails on the 20-pin connector:

1. **`+12V_DISK` (Pins 13, 15, 17, 19 — Spindle & Stepper Motors):**
   - Sourced from the Wing's own 12 V barrel jack (`J_DC12`, after the reverse-polarity clamp and PTC) via a P-channel power MOSFET (**AO3401A**, $V_{DS} = -30\text{V}$, $R_{DS(on)} = 44\,\text{m}\Omega$) driven by an N-channel control FET (**2N7002**).
   - **Soft-Start Inrush Limiting:** An RC slew-rate network ($100\text{ k}\Omega$ pullup, $100\text{ k}\Omega$ series gate resistor, and $100\text{ nF}$ gate-to-source capacitor) enforces a gentle $10\text{ ms}$ turn-on ramp. This prevents the initial spindle motor capacitive inrush ($0.9\text{ A}$ surge) from tripping the current limit of the 12 V wall adapter.
   - **Interlock Gating (self-gated):** the Wing management MCU (5.2.8) turns `Q_DISK2` on only while the 12 V input reads at least 10.8 V. The MCU runs from the bus `+3V3_FPGA` and the `Q_DISK2` gate has a 100 kΩ pull-down (`R_DISK_GATE_PD`), so the switch is off whenever the mainboard is off or the MCU is in reset. There is no enable line from the system: plugging in 12 V selects real-drive power, and leaving it out keeps the motors unpowered (solid-state emulators such as Floppy Emu run from `+5V_DISK` alone).

2. **`-12V_DISK` (Pin 9 — MC3470 Read Pre-Amplifier Bias):**
   - Sourced from `+12V_DISK` via an **Analog Devices / TI LT1054** switched-capacitor voltage inverter operating at $\approx 25\text{ kHz}$.
   - Delivers up to $100\text{ mA}$ (nominal load is only $2.4\text{ mA}$ across the MC3470 bias network). Requires only two $10\,\mu\text{F}$ 25V X7R ceramic capacitors (`C_PUMP1`, `C_PUMP2`).
   - **Dual-Tier −12V Protection System (Soft-Switch + Hardware Air-Gap):**
     - **Tier 1: Software Soft-Switch Shutdown (`Q_M12_SD`, 2N7002):** The LT1054 features a dual-function Feedback/Shutdown pin (Pin 1: `FB/SD`). When Pin 1 is pulled below $0.45\text{ V}$ to GND, the LT1054 enters low-power shutdown ($\approx 100\,\mu\text{A}$), the internal oscillator stops, and switching ceases, dropping Pin 5 ($V_{OUT}$) to **0.0 V (GND)**. A discrete N-channel MOSFET (`Q_M12_SD`, 2N7002) has its drain tied to Pin 1, source to GND, and gate pulled UP to the Wing's 3.3 V (`+3V3_FPGA`, `J_EXP_BUS` pins A11/A12) via a $100\text{ k}\Omega$ resistor (`R_M12_PU`). This ensures that **−12V is hardware-disabled and OFF by default at power-up and reset**. The gate is also tied to `DII_BUFOE_N` (`J_EXP_BUS` pin B49, from the FPGA). The FPGA drives `DII_BUFOE*` LOW only when a physical drive mode is selected (a fixed Rev 1 build option; the OSD that would have carried the selector is a non-goal, 19.2 item 10), which enables the buffers and releases the shutdown (and so enables −12.0 V) together. With the FPGA unconfigured, or in virtual-only mode, the pin is high and −12 V stays off.
     - **Tier 2: Physical Air-Gap Isolation Jumper (`JP_MINUS12`):** Placed directly in series with Pin 9 of `J_DISK1`. For users who exclusively run modern solid-state emulators (BMOW Floppy Emu, wDrive) or Apple 3.5" drives—where Pin 9 may be internally tied to +5 V or GND—removing this physical shunt guarantees 100% galvanic air-gap disconnect, completely eliminating any risk of a destructive 17-volt short circuit ($+5\text{ V} - (-12\text{ V}) = 17\text{ V}$) regardless of firmware state.
   - **Anti-Latchup Protection Diode (`D_CLAMP_M12`):** A **1N5819WS** (40V 1A Schottky) diode is installed between `-12V_DISK` (anode) and `GND` (cathode). The LT1054 internal substrate diode will latch up destructively if Pin 5 is ever pulled positive relative to ground. The Schottky clamp guarantees Pin 5 cannot rise above $+0.3\text{ V}$ during power-up transients or cable hot-plugging.

3. **`+5V_DISK` (Pins 11, 12 — Drive TTL Logic & Sequencer):**
   - Sourced from `+5V_MAIN` through a dedicated **Bourns MF-MSMF050-2** PTC resettable fuse ($500\text{ mA}$ hold, $1.0\text{ A}$ trip). If an unkeyed ribbon cable is accidentally misaligned by one row or reversed, the PTC trips, protecting the mainboard's primary 5V buck converter from destruction.

---

### 5.1.4 Fail-Safe Connector Termination Network

During system reset, FPGA bitstream reconfiguration, or operation on a 5.0 V-only USB supply, `DII_BUFOE*` is held HIGH, forcing all 74HCT and 74LVC buffer outputs into high impedance (tri-state). To ensure physical drive heads do not step uncontrollably, spin unexpectedly, or execute accidental write cycles while floating, a passive termination network is hardwired directly at the `J_DISK1` connector pins:

* **Write Lockout:** `WRREQ*` (Pin 10) is pulled to `+5V_DISK` via $10\text{ k}\Omega$. The drive remains unconditionally locked in **READ** mode.
* **Motor Disarm:** `/ENABLE1` (Pin 14) and `/ENABLE2` are pulled to `+5V_DISK` via $10\text{ k}\Omega$. Drives remain deselected and spindle motors remain off.
* **Stepper Coils De-energized:** `PHASE0` through `PHASE3` (Pins 2, 4, 6, 8) are pulled to `GND` via $10\text{ k}\Omega$. The ULN2003 / transistor Darlington bases in the drive are grounded, preventing continuous DC current through stepper motor windings.
* **Write Data Idle:** `WRDATA` (Pin 18) is pulled to `GND` via $10\text{ k}\Omega$.
* **Read / Protect Pull-Ups:** `RDDATA` (Pin 16) and `/WRPROT` (Pin 20) are pulled to `+5V_DISK` via $10\text{ k}\Omega$, ensuring stable logic-high levels when open-collector outputs or microswitches are open.
* **Bus-Side Fail-Safes (Wing):** `DII_BUFOE_N` is pulled up to `+3V3_FPGA` via $10\text{ k}\Omega$ (`R_DII_BUFOE_PU`) and the `Q_DISK2` gate is pulled down to `GND` via $100\text{ k}\Omega$ (`R_DISK_GATE_PD`, 12 V off until the Wing MCU enables it), both on the Iron Wing. The mainboard fits **no** Disk II termination, translation or protection parts (5.1); it only sources the signals.

---

### 5.1.5 Complete 20-Pin Connector (`J_DISK1`) Pinout & Layout Recommendations

The physical connector is a **$2 \times 10$ pin shrouded box header (2.54 mm pitch)** with a polarizing center key slot to prevent inverted ribbon cable insertion.

```
                            +---[ Polarization Notch ]---+
               GND  (Pin 1)  | [ ] [ ] | (Pin 2)  PHASE0
               GND  (Pin 3)  | [ ] [ ] | (Pin 4)  PHASE1
               GND  (Pin 5)  | [ ] [ ] | (Pin 6)  PHASE2
               GND  (Pin 7)  | [ ] [ ] | (Pin 8)  PHASE3
         -12V_DISK  (Pin 9)  | [ ] [ ] | (Pin 10) WRREQ*
          +5V_DISK  (Pin 11) | [ ] [ ] | (Pin 12) +5V_DISK
         +12V_DISK  (Pin 13) | [ ] [ ] | (Pin 14) /ENABLE1
         +12V_DISK  (Pin 15) | [ ] [ ] | (Pin 16) RDDATA
         +12V_DISK  (Pin 17) | [ ] [ ] | (Pin 18) WRDATA
         +12V_DISK  (Pin 19) | [ ] [ ] | (Pin 20) /WRPROT
                            +----------------------------+
```

* **Ground Plane Continuity:** Pins 1, 3, 5, and 7 provide dedicated ground returns between stepper phases, providing effective crosstalk interleaving in the flat ribbon cable.
* **Power Trace Widths:** Traces for `+12V_DISK` (pins 13, 15, 17, 19 tied in parallel) must be routed with at least $1.0\text{ mm}$ width on 1 oz copper to handle $1.0\text{ A}$ motor peaks with $<15\text{ mV}$ drop.
* **ESD Array Placement:** Two **SRV05-4-P-T7** (SOT-23-6) TVS clamp arrays (`U_ESD_DII1`, `U_ESD_DII2`) must be placed immediately adjacent to the `J_DISK1` header pins to divert electrostatic strikes to the ground plane before they enter the buffer ICs.
* **Flyback Clamp Placement:** The `SMAJ15A` TVS diode (`D_TVS_DISK12`) must be located directly across pins 13/15/17/19 and ground at the header footprint.


---

## 5.2 Modular Expansion Ecosystem & Daughtercard Specifications

To preserve mainboard simplicity, minimize manufacturing costs, and completely shield the core computing engine from vintage electromechanical noise and high voltages, the Q2e architecture implements a **modular daughtercard ("Wing") expansion ecosystem**. The mainboard contributes **only** the routed signals (the Apple //e CPU bus, the Disk II / SmartPort signals and the Carbon Wing serial link) plus the shared `+5V_MAIN`, `+3V3_FPGA` and `GND` rails; **every** Wing — Iron, Gold and Carbon — carries its own voltage translation, `±12 V` / `−5 V` generation, address decoding, bus buffering, termination and protection.

```
+-----------------------------------------------------------------------------------------------------------------------+
|                                                   Q2e EXPANSION ECOSYSTEM                                             |
|                                                                                                                       |
|    +-------------------------------------------------------------------------------------------------------------+    |
|    |                                         MAINBOARD                                                             |    |
|    |                                  Pure 5.0 V USB-C Input - Zero High Voltages                                |    |
|    |                             Gowin GW2A-18 SOM + W65C02S CPU (3.3V) + ESP32-S3                              |    |
|    +--------------------------------------------------+----------------------------------------------------------+    |
|                                                       |                                                               |
|                                                       v                                                               |
|                            [ J_EXP_BUS: PCIe x8 98-Pin Socket J8 ]                                                    |
|                Coplanar Edge Socket (A0..15, D0..7, Controls, Disk II signals, +5V, +3V3, GND)                        |
|                                       |                              |                                                  |
|                        (Direct Coplanar Mate)          (Direct Coplanar Mate / Daisy-Chain)                           |
|                                       v                              v                                                  |
|          +-------------------------------+          +-------------------------------+                                   |
|          |   WING #1: IRON WING          |          |   WING #2: GOLD WING (SLOT A) |                                   |
|          |   (Disk II / SmartPort)       |          | (Daisy-Chainable Exp. Slot)   |                                   |
|          | - PCIe x8 Fingers J_BUS_IN    |          | - PCIe x8 Fingers J_BUS_IN    |                                   |
|          | - 12V DC Barrel Jack (2.5mm+) |          | - 12V DC Barrel Jack (2.5mm+) |                                   |
|          | - LT1054 -12V Inverter & Clamp|          | - LT1054 (-12V) & 79L05 (-5V) |                                   |
|          | - 74HCT245 & 74LVC125 Shifters|          | - 3-Bit Jumper JP_SLOT (1..7) |                                   |
|          | - 20-Pin IDC & DB-19 Ports    |          | - 74LVC8T245 3V3/5V Translator|                                   |
|          | - Dual-Tier -12V Air-Gap Shunt|          | - 50-Pin Apple II Slot Socket |                                   |
|          +-------------------------------+          +---------------+---------------+                                   |
|                                                                     |  (J_BUS_OUT PCIe x8 Socket)                      |
|                                                                     v                                                  |
|                                                     +-------------------------------+                                   |
|                                                     |   WING: GOLD WING (SLOT B)    |                                   |
|                                                     | - Daisy-Chained to Next Wing  |                                   |
|                                                     | - Configured to Different Slot|                                   |
|                                                     | - Authentic Apple II Card     |                                   |
|                                                     +-------------------------------+                                   |
+-----------------------------------------------------------------------------------------------------------------------+
```

---

### 5.2.1 Architectural Rationale & Shared PCIe x8 Expansion Standard (`J_EXP_BUS`)

1. **Physical Drive Support is "Nice-to-Have", Not Essential:**
   - The overwhelming majority of users and retro enthusiasts do not own physical 1978 Apple Disk II drives, and will run 100% of their software, games, and operating systems virtually via `.dsk`, `.woz`, and 32 MB ProDOS SmartPort images on the onboard MicroSD card.
   - Physical Disk II support is an authentic retro "nice-to-have" capability for collectors, but is completely **non-essential** for the core machine.
   - Moving all high-voltage switching, charge-pump inversion, and flyback inductive clamping to an external daughtercard ensures that **the main mainboard remains simple, low-cost, cool, and 100% native 5.0 V** with zero traces >5.0 V. This is a blanket rule for every Wing: no wing-side translation, decoding, termination, protection or high-voltage part is fitted on the mainboard.
2. **Complete Failure Containment ("Blast Radius Isolation"):**
   - If an aging vintage drive exhibits a catastrophic short circuit, motor stall, inductive flyback spike, or ribbon misconnection, the failure is 100% contained within the inexpensive, user-replaceable daughterboard ($5 BOM cost), perfectly protecting the GW2A-18 FPGA, 65C02 CPU, and 10 ns asynchronous SRAM.
3. **Universal 5.0 V Plug-and-Play Mainboard Power:**
   - The main mainboard operates natively from a plain 5 V / 3 A USB-C supply (charger or power bank, no PD). Users who run virtual disks never need a bulky 12 V power supply or specialized USB-PD adapter.
4. **Physical Interconnect Standard:**
   - **Connector:** every Wing (Iron, Gold, Carbon) mates with the shared **98-pin PCIe x8 socket (`J_EXP_BUS`, mainboard `J8`, Samtec `PCIE-098-02-F-D-EMS2`)** by plugging in PCIe x8 card-edge fingers (**`J_BUS_IN`**) on the Wing side, coplanar with the mainboard. The Disk II signals ride on this same connector, so there is no separate mainboard Disk II header and no 16-conductor IDC ribbon.
   - **Daisy-Chaining:** each Wing also carries a `J_BUS_OUT` socket (the same Samtec `PCIE-098-02-F-D-EMS2` as the mainboard) so Wings snap together coplanarly in series, exactly as the Gold Wings do.
   - **Identification:** every Wing carries a small management MCU on the Wing ID I²C bus (`J_EXP_BUS` A48/A49) and can raise `WING_INT_N` (B32), so the system knows which Wings are attached and whether their 12 V is present (§5.2.8).

---

### 5.2.2 Add-On Board #1: Iron Wing: Universal Disk & SmartPort (Rev 2 Modular Daughtercard)

The **Iron Wing** daughtercard interfaces directly to the shared `J_EXP_BUS` expansion connector to provide complete plug-and-play support for the entire Apple II physical disk drive ecosystem, spanning vintage 5.25" Disk II drives, dual-drive DuoDisk enclosures, external 5.25" drives, 3.5" 800 KB UniDisk SmartPort drives, and modern hardware emulators.

#### 1. Supported Physical Drive Devices & Hardware Emulators:
The daughtercard hosts both an internal 20-pin IDC header (`J_DISK1`) and an external DB-19 female port (`J_DB19`), supporting all vintage Apple and modern third-party storage hardware:

| Category | Device Model | Media / Interface | Supported Connector | Functional Role & Notes |
| :--- | :--- | :--- | :---: | :--- |
| **Vintage 5.25" Drives** | **Apple Disk II** (A2M0003) | 5.25" Floppy (140 KB) | `J_DISK1` (20-pin IDC) | Authentic 1978 original Disk II with flat rainbow ribbon cable; requires −12V bias via `JP_MINUS12`. |
| | **Apple DuoDisk** (A9M0108) | Dual 5.25" Floppy ($2 \times 140\text{ KB}$) | `J_DB19` (DB-19 Port) | Integrated dual-drive metal enclosure; drives Drive 1 and Drive 2 from a single DB-19 cable. |
| | **Apple Disk //c** (A2M4050) | 5.25" Floppy (140 KB) | `J_DB19` (DB-19 Port) | Sleek external 5.25" drive originally designed for Apple //c. |
| | **Apple UniDisk 5.25"** (A9M0104) | 5.25" Floppy (140 KB) | `J_DB19` (DB-19 Port) | Platinum case 5.25" drive with rear daisy-chain pass-through port. |
| | **Apple 5.25 Drive** (A9M0107) | 5.25" Floppy (140 KB) | `J_DB19` (DB-19 Port) | Platinum Apple IIgs era drive; daisy-chainable with downstream 5.25" or 3.5" drives. |
| | **Third-Party 5.25" Drives** | 5.25" Floppy (140 KB) | `J_DISK1` or `J_DB19` | Micro-Sci A2/A3, Shugart SA400, Franklin ACE 10, Rana Elite, Laser 128 external floppy. |
| **Vintage 3.5" SmartPort**| **Apple UniDisk 3.5"** (A2M2052) | 3.5" Micro-Floppy (800 KB) | `J_DB19` (DB-19 Port) | Authentic "smart drive" with internal 65C02 CPU @ 2.0 MHz + IWM; communicates via SmartPort packets. |
| **Hardware Emulators** | **BMOW Floppy Emu** (Model A/B/C) | Solid-State SD Card Emulation | `J_DISK1` or `J_DB19` | Multi-mode hardware emulator: operates as 140 KB Disk II, 800 KB UniDisk 3.5, or SmartPort Hard Drive. |
| | **wDrive** | Solid-State SD Card Emulation | `J_DISK1` or `J_DB19` | Supports `.woz`, `.dsk`, and SmartPort hard drive images. |
| | **FujiNet Apple II** | SmartPort Network/Storage | `J_DB19` (DB-19 Port) | Wi-Fi-enabled multi-slot SmartPort device; serves disk images and network printing over DB-19. |

#### 2. Autonomous Daughterboard +12 V & −12 V Power Subsystem:
The daughtercard hosts its own dedicated power generation stage, freeing the main mainboard entirely from 12 V rails and complex USB-PD negotiation silicon:
* **Dedicated 12V DC Barrel Jack (`J_DC12`, 5.5mm OD x 2.5mm ID, Center-Positive `+`):**
  - Drive spindle and stepper motors are powered directly from ubiquitous external 12.0 V DC wall-adapter power supplies (rated 12V @ 1.5A–2.0A) through a standard **$5.5\text{ mm} \times 2.5\text{ mm}$ center-positive DC barrel jack (`J_DC12`)**.
  - Eliminates USB-PD negotiation silicon (no CH224A needed), making the daughtercard exceptionally simple, rugged, and inexpensive to assemble.
* **Reverse-Polarity Protection (`Q_POLARITY_12V`):**
  - A low-loss P-channel power MOSFET (**AO3401A**, $V_{DS} = -30\text{V}$, $R_{DS(on)} < 44\,\text{m}\Omega$) protects the daughterboard against accidentally plugging in an inverted or center-negative power adapter, dropping $< 40\text{ mV}$ during normal operation.
* **Input Protection & Bulk Transient Reservoir:**
  - 1.5 A PTC resettable fuse (**Bourns `MF-MSMF150-2`**) protects against stalled drive motors or cable shorts.
  - 15 V unidirectional TVS diode (**Littelfuse `SMAJ15A`**) clamps overvoltage surges and motor turn-off flyback spikes.
  - $47\,\mu\text{F}$ 25V/35V bulk reservoir capacitor (`C_BULK_12V`) absorbs head seek motor current surges (up to $0.9\text{ A}$ seek peaks).
* **Inrush-Controlled High-Side Power Switch (`Q_DISK1` / `Q_DISK2`):**
  - High-side P-channel power MOSFET (**AO3401A**) driven by an N-channel FET (**`2N7002`**).
  - An RC gate slew-rate filter ($100\text{ k}\Omega + 100\text{ nF}$) enforces a smooth $10\text{ ms}$ turn-on ramp, eliminating spindle motor inrush dips.
  - Self-gated by the Wing management MCU (5.2.8): on only while the 12 V input is at least 10.8 V and the mainboard is powered. No system enable line.
* **Inverting Charge Pump (−12 V Rail):**
  - **Analog Devices / TI `LT1054`** switched-capacitor voltage inverter operating at $\approx 25\text{ kHz}$.
  - Inverts $+12.0\text{ V}$ down to **$-12.0\text{ V} @ 25\text{ mA}$** for the vintage Disk II MC3470 read pre-amp bias pot (drawing only $2.4\text{ mA}$).
  - Uses two $10\,\mu\text{F}$ 25V X7R ceramic capacitors (`C_PUMP1`, `C_PUMP2`) and zero noisy inductors.
* **Two-Tier −12 V Safety Isolation System:**
  - **Tier 1 (Soft-Switch `Q_M12_SD`):** A 2N7002 FET on LT1054 Pin 1 (`FB/SD`) has its gate pulled HIGH to 3.3V by default via $100\text{ k}\Omega$ (`R_M12_PU`), locking the inverter in shutdown ($0.0\text{ V}$ output). The gate is tied to `DII_BUFOE*`, and the FPGA drives it LOW (releasing shutdown) only when a physical drive mode is selected (fixed in Rev 1; the OSD selector is a non-goal, 19.2 item 10).
  - **Tier 2 (Hardware Air-Gap Isolation Jumper `JP_MINUS12`):** Placed in series with Pin 9 of `J_DISK1`. When using modern Floppy Emu or Apple 3.5" drives (where Pin 9 is tied to +5V or GND), removing this physical shunt guarantees 100% galvanic air-gap disconnect, eliminating any risk of a destructive 17-volt short circuit ($+5\text{ V} - (-12\text{ V}) = 17\text{ V}$).
  - **Anti-Latchup Diode (`D_CLAMP_M12`):** A **1N5819WS** Schottky barrier diode (SOD-323) clamps Pin 5 to ground, guaranteeing Pin 5 cannot rise above $+0.3\text{ V}$ during transients and preventing destructive substrate latch-up.

#### 3. Logic Level Shifting:
* **Outputs (FPGA 3.3V LVCMOS $\rightarrow$ Drive 5.0V TTL):** **TI `SN74HCT245PWR`** (TSSOP-20). Powered from `+5V_MAIN`. Hardwired unidirectional ($A \rightarrow B$) driver for `PH0..3`, `WRREQ*`, `WRDATA`, `/ENABLE1`, `/ENABLE2`. High-state noise margin $\Delta V_H = 1.1\text{ V}$. Drives up to $\pm 35\text{ mA}$ across $60\text{ cm}$ ribbon cables.
* **Inputs (Drive 5.0V TTL $\rightarrow$ FPGA 3.3V LVCMOS):** **TI `74LVC125APWR`** (TSSOP-14). Powered from `+3V3_FPGA`. Features 5V-tolerant input stages without parasitic clamp diodes to $V_{CC}$, cleanly translating 5.0 V `RDDATA` pulses ($< 3.8\text{ ns}$ delay) and `/WRPROT` switch levels down to 3.3 V LVCMOS.

#### 4. Physical Drive Connectors & Termination:
* **`J_DISK1` (20-Pin Shrouded IDC Box Header):** Wurth `61202021621` with center key notch, matching vintage Disk II ribbon cables.
* **`J_DB19` (19-Pin D-Sub Port):** Right-angle female D-sub for daisy-chaining Apple 5.25 Drive (A9M0107) and UniDisk 3.5.
* **Termination & Damping:**
  - $10\text{ k}\Omega \times 4$ isolated resistor arrays (`RA_DII_TERM1/2`) ensure fail-safe write lockout and motor disarm when buffers are tri-stated.
  - $22\,\Omega \times 4$ series damping arrays (`RA_DII_DAMP1/2`) suppress ribbon reflections.
* **Circuit Protection:**
  - `Bourns MF-MSMF050-2` PTC resettable fuse ($500\text{ mA}$ hold) on `+5V_DISK`.
  - `Littelfuse SMAJ15A` TVS diode on `+12V_DISK` to suppress motor turn-off flyback spikes.
  - Two `SRV05-4-P-T7` 4-channel TVS arrays clamping all 8 drive interface pins against ESD strikes.

---

### 5.2.3 Add-On Board #2: Gold Wing — Daisy-Chainable Apple //e Expansion Slot Module (Rev 2)

The **Gold Wing** daughtercard brings physical 50-pin Apple //e expansion slots to the Q2e platform, allowing users to plug in authentic vintage peripheral cards (such as Mockingboard stereo sound cards, Super Serial Cards, CP/M Z80 SoftCards, Grappler+ parallel printer cards, or Disk II controllers).

Designed for modular expansion, Gold Wings connect directly and coplanarly to the mainboard or snap together in a coplanar chain. Each individual Gold Wing features a **3-position jumper (`JP_SLOT`)** configuring its slot ID ($s \in \{1..7\}$), onboard address decoding, bidirectional data bus gating (eliminating bus contention), and autonomous multi-rail power delivery.

#### 1. Master Interconnect & Daisy-Chaining Architecture:
Each Gold Wing provides coplanar PCIe x8 98-pin bus connections:
* **`J_BUS_IN` (98-Pin PCIe x8 Card Edge Gold Fingers, $1.0\text{ mm}$ pitch):** Plugs directly into the mainboard's coplanar expansion socket (`J_EXP_BUS`, `J8`) or into the `J_BUS_OUT` socket of the preceding Gold Wing in the chain. The Wing is a 1.60 mm board, the card thickness the Samtec `PCIE-098-02-F-D-EMS2` socket accepts.
* **`J_BUS_OUT` (98-Pin PCIe x8 Straddle-Mount Socket, Samtec `PCIE-098-02-F-D-EMS2`, LCSC `C5016197`):** Passes all address, data, timing, and control lines straight through on the opposite board edge, allowing adjacent Gold Wings to snap together coplanarly like building blocks.
* **Daisy-Chain Topology:** up to **4 Wings in total** (any mix of Iron, Gold, Neon and Carbon) snap together in series. The limit comes from the unbuffered CPU bus (item 7, bus loading). No extension cables. Zero connector cost is incurred on the mainboard.

#### 2. Apple //e 50-Pin Card Edge Connector (`J_SLOT_EDGE`):
* **Connector Part:** Standard 50-pin ($2 \times 25$, 0.100" / 2.54 mm pitch) edge connector socket (**EDAC `345-050-520-202`** or **Sullins `EBC25DREH`**).
* **Signal Pinout:** follows the Apple IIe 50-pin peripheral slot. Pins 19 and 35 exist only on slot 7 of a real IIe.
  - **Pin 1 (`/IO_SELECT`):** Active-low 256-byte slot I/O space ($Cs00–$CsFF, $s = 1..7$), generated by onboard decoder and gated by `EXP_IOSTROBE_N`.
  - **Pins 2–17 (`A0`–`A15`):** Buffered 16-bit address bus from `J_BUS_IN`.
  - **Pin 18 (`R/W`):** CPU Read/Write status (HIGH = Read, LOW = Write).
  - **Pin 19 (`SYNC`):** Not connected.
  - **Pin 20 (`/IO_STROBE`):** Active-low shared 2 KB expansion ROM select ($C800–$CFFF), generated when `EXP_IOSTROBE_N` is low and `A[15:11] == 5'b11001`.
  - **Pin 21 (`RDY`):** Wait-state ready line; reaches the bus through the open-drain buffer `U_OD_BUF` (item 4).
  - **Pin 22 (`/DMA`):** Pulled up ($4.7\text{ k}\Omega$); DMA is not supported.
  - **Pin 23 (`INT_OUT`) and pin 28 (`INT_IN`):** Tied together on the Wing (no interrupt priority chain; cards use `/IRQ`).
  - **Pin 24 (`DMA_OUT`) and pin 27 (`DMA_IN`):** Tied together on the Wing.
  - **Pin 25 (`+5V`):** Slot +5 V, from the source `JP_5V_SRC` selects (item 5), protected by 1.5 A PTC fuse `F_SLOT_5V`.
  - **Pin 26 (`GND`):** System ground.
  - **Pin 29 (`/NMI`):** Active-low non-maskable interrupt; through `U_OD_BUF` (item 4).
  - **Pin 30 (`/IRQ`):** Active-low maskable interrupt request; through `U_OD_BUF` (item 4).
  - **Pin 31 (`/RES`):** Active-low system reset, from `RESB` on the expansion bus.
  - **Pin 32 (`/INH`):** Active-low memory inhibit line; through `U_OD_BUF` (item 4).
  - **Pin 33 (`-12V`):** Analog negative rail from onboard LT1054 charge-pump inverter.
  - **Pin 34 (`-5V`):** Substrate bias rail from onboard 79L05 linear negative regulator.
  - **Pin 35 (`COLOR_REF`):** Not connected.
  - **Pin 36 (`7M`):** 7.16 MHz clock from the FPGA.
  - **Pin 37 (`Q3`):** 2.0 MHz asymmetric clock (25% duty cycle) from the FPGA.
  - **Pin 38 (`PHI1`):** Generated on the Wing as the inverse of `EXP_PHI0`.
  - **Pin 39 (`USER1`):** Not connected (a real IIe uses it to disable the motherboard's I/O decoding; not supported).
  - **Pin 40 (`PHI0`):** From `EXP_PHI0` (`J_EXP_BUS` A47): a constant 1.023 MHz Apple `PHI0` that **never runs at turbo speed**, so 6522 timers (Mockingboard), mouse, clock and timer cards keep Apple timing whatever the CPU speed. The FPGA aligns every slot cycle to an `EXP_PHI0` high phase (2.2.4.3 item 6).
  - **Pin 41 (`/DEVICE_SELECT`):** Active-low 16-byte slot I/O space ($C080 + s \times 16$, $s = 1..7$), generated by onboard decoder and gated by `EXP_IOSTROBE_N`.
  - **Pins 42–49 (`D0`–`D7`):** Bidirectional 8-bit data bus (pin 42 = D0, pin 49 = D7), buffered through gated transceiver `U_DATA_BUF`.
  - **Pin 50 (`+12V`):** High-power motor/analog rail from onboard 12V DC barrel jack, protected by 1.5 A PTC fuse `F_SLOT_12V`.

#### 3. Configurable Slot Selection Jumper (`JP_SLOT`) & Onboard Address Decoder:
* **Slot ID Configuration Header (`JP_SLOT`):**
  - A 3-bit binary jumper block ($2 \times 3$ pin header with mini shunts, or 3-position SPST DIP switch) encodes the slot index ($s \in \{1..7\}$):
    - `001`: Slot 1 (Standard: Parallel Printer / Uthernet II)
    - `010`: Slot 2 (Standard: Super Serial Card / MIDI)
    - `011`: Slot 3 (Standard: 80-Column Display / Extended Memory)
    - `100`: Slot 4 (Standard: Mockingboard Stereo Audio / Phasor / Mouse)
    - `101`: Slot 5 (Standard: RamFactor / Secondary Storage)
    - `110`: Slot 6 (Standard: 5.25" Disk II Controller Card)
    - `111`: Slot 7 (Standard: ProDOS Hard Disk / SmartPort)
* **Autonomous Hardware Address Decoding (Qualified by `EXP_IOSTROBE_N`):**
  - Rather than carrying 14 separate dedicated slot select wires on the bus, each Gold Wing snoops the 16-bit address bus `A[15:0]`, `PHI2`, and `EXP_IOSTROBE_N` (`B44`) directly from `J_BUS_IN`. The FPGA asserts `EXP_IOSTROBE_N` LOW during any cycle that a Wing slot card is permitted to answer (6.3.1 item 3: Wing-owned `$Cs00` when `INTCXROM` is off and `SLOTC3ROM` allows slot 3, Wing-owned `$C080+16·s`, or `$C800`–`$CFFF` when a Wing slot owns `$C800`).
  - Implemented using standard 74HCT logic (or a low-cost ultra-low-power micro CPLD / GAL16V8):
    - **`/DEVICE_SELECT` Decoding (Pin 41):** Asserted LOW when `A[15:8] == 8'hC0`, `A[7] == 1'b1`, and `A[6:4] == JP_SLOT[2:0]`, qualified by `PHI2 == 1` and `EXP_IOSTROBE_N == 0`. Decodes precisely 16 addresses for the selected slot (e.g., `$C0C0`–`$C0CF` for Slot 4) when assigned to a Wing in the Rev 2 slot map (a fixed build table in Rev 1).
    - **`/IO_SELECT` Decoding (Pin 1):** Asserted LOW when `A[15:12] == 4'hC` and `A[11:8] == {1'b0, JP_SLOT[2:0]}`, qualified by `PHI2 == 1` and `EXP_IOSTROBE_N == 0`. Decodes precisely 256 bytes of slot expansion ROM (e.g., `$C400`–`$C4FF` for Slot 4) while honoring `INTCXROM`, `SLOTC3ROM`, and the Rev 2 slot map.
    - **`/IO_STROBE` Support (Pin 20):** Asserted LOW during `$C800`–`$CFFF` (shared 2 KB space) when `A[15:11] == 5'b11001`, `PHI2 == 1`, and `EXP_IOSTROBE_N == 0`.

#### 4. Bus Buffering, Gating & Contention Prevention:
* **Gated Bidirectional Data Translator (`U_DATA_BUF`, TI `SN74LVC8T245PWR`, dual supply: A side `VCCA` = Wing 3.3 V on the bus, B side `VCCB` = slot +5 V on the card):**
  - Connects between bus `D[7:0]` and slot connector `D[7:0]`. Cards see full 5 V CMOS levels on writes (74HC inputs and CMOS 65C22 / 6551 need $V_{IH} \ge 3.5\text{ V}$); the bus never sees more than 3.3 V.
  - Direction control (`DIR`): Driven directly by CPU `R/W`:
    - `R/W = 1` (Read): Slot card drives the bus (B $\rightarrow$ A).
    - `R/W = 0` (Write): The bus drives the slot card (A $\rightarrow$ B).
  - Output Enable (`/OE`): Strictly gated by onboard address decode (all terms already qualified by `EXP_IOSTROBE_N == 0`):
    $$\overline{\text{OE}} = \overline{\text{DEVICE\_SELECT}} \land \overline{\text{IO\_SELECT}} \land \overline{\text{STROBE\_ENABLE}}$$
    - **Strict Isolation:** When the CPU addresses any other slot, an internal FPGA slot, or system RAM (or when `INTCXROM` is active), `/OE` is held HIGH, placing the transceiver into high-impedance (tri-state).
    - **Zero Daisy-Chain Bus Contention:** Guarantees that across multiple daisy-chained Gold Wings, only the single card whose slot jumper matches the active CPU transaction can drive the shared expansion data bus.
* **Address & Clock Buffering (`U_ADDR_BUF1`, `U_ADDR_BUF2`, TI `74HCT541`):**
  - Address lines `A[15:0]` and clocks (`PHI0`, `7M`, `Q3`) are buffered locally before reaching the edge connector socket. This keeps the vintage card and its slot wiring off the CPU bus, so each Wing adds only its buffer inputs (item 7, bus loading).
* **Wired-OR Open-Drain Control Lines:**
  - The card's `/IRQ`, `/NMI`, `/RDY` and `/INH` reach the bus only through an open-drain buffer (`U_OD_BUF`, 74LVC07, powered from the Wing 3.3 V; 5 V-tolerant inputs). Each card-side line has a $4.7\text{ k}\Omega$ pull-up to the slot +5 V **on the card side only**.
  - **No Wing pull-ups on the bus side:** the mainboard provides $4.7\text{ k}\Omega$ pull-ups to 3.3 V on `IRQB`, `NMIB`, and `RDY`, and `EXP_INH_N` uses the FPGA's internal pull-up to 3.3 V (5.2.8, 5.2.9). A 5 V pull-up on the bus would drive the 3.3 V CPU and FPGA pins above their rating, and one per Wing in parallel would overload the open-drain sinks.
* **3.3 V / 5 V Levels:** the CPU bus is 3.3 V. A 3.3 V LDO (`U_LDO33`, AP2112K-3.3) on each Wing powers the bus side of the data translator, the open-drain buffer and the decoder. The card side of `U_DATA_BUF` runs from the slot +5 V, so cards get true 5 V levels and the CPU side never sees more than 3.3 V. The 74HCT541 address and clock buffers run from 5 V and accept 3.3 V inputs (VIH 2.0 V).

#### 5. Multi-Rail Autonomous Power Subsystem:
Vintage Apple II expansion cards require multiple power rails (+5V, +12V, −12V, −5V) that are intentionally omitted from the pure 5.0 V mainboard:
* **+5.0 V Slot Rail (Pin 25), source set by `JP_5V_SRC`:**
  - **BUS** (default for low-current cards): from `J_BUS_IN` `+5V_MAIN`. Counts against the mainboard 5 V budget (2.2.3.3).
  - **LOCAL** (high-current cards, or several Gold Wings): from an onboard 12 V → 5 V 2 A buck (`U_BUCK5`) fed by the Wing's own 12 V jack. A Wing built for high-current cards is hard-wired to LOCAL and fits no jumper.
  - The Wing MCU reads the setting and reports it (5.2.8 status byte 38 bit 7). A LOCAL Wing without 12 V reports "no 12 V" and keeps the slot unpowered.
  - Wing logic (buffers, decoder, MCU) always runs from the bus `+5V_MAIN` / `+3V3_FPGA` (at most 100 mA per Wing).
  - Protected on the Gold Wing by a 1.5 A PTC resettable fuse (**Bourns `MF-MSMF150-2`**) and decoupled by a $10\,\mu\text{F}$ 10V X5R ceramic capacitor.
* **+12.0 V High-Power Motor & Audio Rail (Pin 50):**
  - Supplied autonomously via a dedicated **$5.5\text{ mm} \times 2.5\text{ mm}$ center-positive 12V DC barrel jack (`J_DC12_SLOT`)**.
  - **Reverse-Polarity Protection (`Q_POLARITY_S12`):** Low-loss P-channel power MOSFET (**AO3401A**, $V_{DS} = -30\text{V}$, $R_{DS(on)} < 44\,\text{m}\Omega$) drops $< 40\text{ mV}$ under 1.0 A card load.
  - **Circuit Protection:** 1.5 A PTC resettable fuse (**Bourns `MF-MSMF150-2`**) and 15 V unidirectional TVS diode (**Littelfuse `SMAJ15A`**).
  - **Bulk Reservoir:** $47\,\mu\text{F}$ 25V bulk capacitor (`C_BULK_SLOT12`) absorbs card power transients.
  - **Daisy-Chain Power Link (`JP_PWR_LINK`):** A 2-pin header allows distributing the +12V rail and GND to downstream Gold Wings via an auxiliary 2-wire jumper cable, powering multiple low-power cards from a single 12V DC wall adapter.
* **−12.0 V Analog Rail (Pin 33):**
  - Generated from +12V by an onboard **Analog Devices / TI `LT1054`** switched-capacitor charge-pump inverter, delivering up to **$-12.0\text{ V} @ 100\text{ mA}$** for RS-232 drivers (e.g. 1488) and op-amp filters.
  - Dual $10\,\mu\text{F}$ 25V X7R ceramic capacitors (`C_PUMP_S1`, `C_PUMP_S2`) and an anti-latchup Schottky diode (**1N5819WS**) clamping Pin 5 to ground ($\le +0.3\text{ V}$).
* **−5.0 V Substrate Bias Rail (Pin 34):**
  - Generated from the −12V rail via an onboard linear negative voltage regulator (**TI / ON Semi `MC79L05ACD`** in SOIC-8 or SOT-89), delivering **$-5.0\text{ V} @ 100\text{ mA}$** with $2.2\,\mu\text{F}$ output decoupling.
  - Provides authentic -5V power for early vintage expansion cards utilizing 4116 dynamic RAMs or analog ICs.

#### 6. PCIe x8 98-Pin Coplanar Daisy-Chain Bus Pinout (`J_BUS_IN` & `J_BUS_OUT`):
The bus uses standard PCIe x8 card-edge mechanical geometry (49 pins on Side A, 49 pins on Side B, $1.0\text{ mm}$ pitch, polarized key slot between pins 11 and 12). It carries the Apple //e CPU bus, the Carbon Wing serial link and the **Disk II / SmartPort signals** (5.1.1), so every Wing — Iron, Gold and Carbon — mates with this one connector. Side A is power and ground except `EXP_PHI0` (A47) and the Wing ID I²C pair (A48, A49); side B carries every other signal, with `B1` as ground. The per-signal description, direction and mainboard source are in 5.2.9. The signal order follows the mainboard routing (2026-10 remap): the lines that come only from the SO-DIMM or ESP32 (`B32`–`B49` and `A47`–`A49`: Disk II, Gold Wing, Carbon Wing, Wing ID I²C, and `WING_INT_N`) are at the top (nearest the SO-DIMM pins they leave from), and the CPU bus is below them (`B2`–`B31`), ordered to match the CPU and SRAM pin order so the traces do not cross:

| Pin | Side A (bottom copper, power) | Description | Pin | Side B (top copper, signals) | Description |
| :---: | :--- | :--- | :---: | :--- | :--- |
| **A1** | `GND` | Power & Shield Ground | **B1** | `GND` | Power & Shield Ground |
| **A2** | `+5V_MAIN` | Mainboard 5.0 V Supply | **B2** | `NMIB` | Non-Maskable Interrupt (Wired-OR) |
| **A3** | `+5V_MAIN` | Mainboard 5.0 V Supply | **B3** | `A0` | Address Bus Bit 0 |
| **A4** | `+5V_MAIN` | Mainboard 5.0 V Supply | **B4** | `A1` | Address Bus Bit 1 |
| **A5** | `+5V_MAIN` | Mainboard 5.0 V Supply | **B5** | `A2` | Address Bus Bit 2 |
| **A6** | `GND` | Power & Shield Ground | **B6** | `A3` | Address Bus Bit 3 |
| **A7** | `GND` | Power & Shield Ground | **B7** | `A4` | Address Bus Bit 4 |
| **A8** | `GND` | Power & Shield Ground | **B8** | `A5` | Address Bus Bit 5 |
| **A9** | `GND` | Power & Shield Ground | **B9** | `A6` | Address Bus Bit 6 |
| **A10** | `GND` | Power & Shield Ground | **B10** | `A7` | Address Bus Bit 7 |
| **A11** | `+3V3_FPGA` | Mainboard 3.3 V Logic Rail | **B11** | `A8` | Address Bus Bit 8 |
| — | **KEY SLOT** | Mechanical Polarization | — | **KEY SLOT** | Mechanical Polarization |
| **A12** | `+3V3_FPGA` | Mainboard 3.3 V Logic Rail | **B12** | `A9` | Address Bus Bit 9 |
| **A13** | `GND` | Power & Shield Ground | **B13** | `A10` | Address Bus Bit 10 |
| **A14** | `GND` | Power & Shield Ground | **B14** | `A11` | Address Bus Bit 11 |
| **A15** | `GND` | Power & Shield Ground | **B15** | `A12` | Address Bus Bit 12 |
| **A16** | `GND` | Power & Shield Ground | **B16** | `A13` | Address Bus Bit 13 |
| **A17** | `GND` | Power & Shield Ground | **B17** | `A14` | Address Bus Bit 14 |
| **A18** | `GND` | Power & Shield Ground | **B18** | `A15` | Address Bus Bit 15 |
| **A19** | `GND` | Power & Shield Ground | **B19** | `D7` | Data Bus Bit 7 |
| **A20** | `GND` | Power & Shield Ground | **B20** | `D6` | Data Bus Bit 6 |
| **A21** | `GND` | Power & Shield Ground | **B21** | `D5` | Data Bus Bit 5 |
| **A22** | `GND` | Power & Shield Ground | **B22** | `D4` | Data Bus Bit 4 |
| **A23** | `GND` | Power & Shield Ground | **B23** | `D3` | Data Bus Bit 3 |
| **A24** | `GND` | Power & Shield Ground | **B24** | `D2` | Data Bus Bit 2 |
| **A25** | `GND` | Power & Shield Ground | **B25** | `D1` | Data Bus Bit 1 |
| **A26** | `GND` | Power & Shield Ground | **B26** | `D0` | Data Bus Bit 0 |
| **A27** | `GND` | Power & Shield Ground | **B27** | `RWB` | CPU Read / Write Control |
| **A28** | `GND` | Power & Shield Ground | **B28** | `PHI2` | CPU Phase 2 Master Clock |
| **A29** | `GND` | Power & Shield Ground | **B29** | `RESB` | Active-Low System Reset |
| **A30** | `GND` | Power & Shield Ground | **B30** | `RDY` | CPU Ready / Wait (Wired-OR) |
| **A31** | `GND` | Power & Shield Ground | **B31** | `IRQB` | Maskable Interrupt (Wired-OR) |
| **A32** | `GND` | Power & Shield Ground | **B32** | `WING_INT_N` | Wing interrupt (open drain, 5.2.8) |
| **A33** | `GND` | Power & Shield Ground | **B33** | `WING_TX` | FPGA -> Carbon Wing Serial |
| **A34** | `GND` | Power & Shield Ground | **B34** | `WING_RX` | Carbon Wing -> FPGA Serial |
| **A35** | `GND` | Power & Shield Ground | **B35** | `EXP_7M` | 7.16 MHz Reference Clock |
| **A36** | `GND` | Power & Shield Ground | **B36** | `EXP_Q3` | 2.0 MHz Asymmetric Clock |
| **A37** | `GND` | Power & Shield Ground | **B37** | `PHASE0` | Disk II stepper phase 0 |
| **A38** | `GND` | Power & Shield Ground | **B38** | `PHASE1` | Disk II stepper phase 1 |
| **A39** | `GND` | Power & Shield Ground | **B39** | `PHASE2` | Disk II stepper phase 2 |
| **A40** | `GND` | Power & Shield Ground | **B40** | `PHASE3` | Disk II stepper phase 3 |
| **A41** | `GND` | Power & Shield Ground | **B41** | `WPROT_N` | Disk II write protect (from drive) |
| **A42** | `GND` | Power & Shield Ground | **B42** | `WREQ_N` | Disk II write request |
| **A43** | `GND` | Power & Shield Ground | **B43** | `ENABLE1_N` | Disk II drive 1 select (active low) |
| **A44** | `GND` | Power & Shield Ground | **B44** | `EXP_IOSTROBE_N` | Shared $C800–$CFFF Strobe |
| **A45** | `GND` | Power & Shield Ground | **B45** | `EXP_INH_N` | Memory Inhibit Line (Wired-OR) |
| **A46** | `GND` | Power & Shield Ground | **B46** | `ENABLE2_N` | Disk II drive 2 select (active low) |
| **A47** | `EXP_PHI0` | Constant 1.023 MHz slot clock | **B47** | `WRDATA` | Disk II write data |
| **A48** | `WING_SDA` | Wing ID I²C data (§5.2.8) | **B48** | `RDDATA` | Disk II read data (from drive) |
| **A49** | `WING_SCL` | Wing ID I²C clock (§5.2.8) | **B49** | `DII_BUFOE_N` | Disk II buffer enable (active low) |

#### 7. Mainboard-Side `J_EXP_BUS` and Electrical Limits
* **Pinout & Footprint:** `J_EXP_BUS` on the mainboard is a Samtec `PCIE-098-02-F-D-EMS2` straddle-mount socket (`J8`, footprint `Q2e:SAMTEC_PCIE-098-02-X-D-EMS2`, LCSC `C5016197`) with the 98-pin PCIe x8 pinout above; it sits across the right board edge, side A pads on the bottom and side B pads on the top. **Side B (top copper) carries every signal**, in one run at the 1.0 mm pin pitch: the 17 SO-DIMM expansion signals at the top (`B33`–`B49`: Disk II, `EXP_7M`, `EXP_Q3`, `EXP_IOSTROBE_N`, `EXP_INH_N`, `WING_TX` `B33`, `WING_RX` `B34`), `WING_INT_N` (`B32`), then the CPU bus in the order the CPU (`U12`, rotated so its control side faces away from the bus) takes it: `IRQB`, `RDY`, `RESB`, `PHI2` (`B31`–`B28`, wrapped round to the CPU's far side), `RWB` and `D0`..`D7` (`B27`–`B19`, CPU north side), `A15`..`A7` (`B18`–`B10`, straight into the east side, across the key slot), `A6`..`A0` and `NMIB` (`B9`–`B2`, south side); `B1` is GND. The CPU terminates the bus on the top layer with no crossovers; the SRAM (`U11`, above the bus) taps it from the bottom layer through vias, like the SO-DIMM, so its pin scramble is unchanged. **Side A (bottom copper) carries power and ground** (plus `EXP_PHI0` and the Wing ID I²C pair on `A47`–`A49`): `+5V_MAIN` on `A2`–`A5`, `+3V3_FPGA` on `A11`, `A12` (either side of the key slot, so their vias sit in the slot gap where no bus line runs), and GND on every other pin (tied together by a bottom-layer GND pour over the socket pads). On the mainboard each side-B pin continues as a straight horizontal top-copper bus line across the board; the SO-DIMM (and later the CPU and SRAM) taps each line from the bottom layer through a via (net class `EXP` for the 17 expansion nets). `A0..A15`, `D0..D7`, `RWB` and `PHI2` are the CPU bus nets (`PHI2` after its 22 Ω resistor, 2.2.4.3). `/RES` is the `RESB` net after the 1 kΩ series resistor. `/IRQ`, `/NMI` and `/RDY` are the CPU nets themselves (FPGA open-drain, 4.7 kΩ pull-ups on the mainboard). `/INH` connects directly to dedicated FPGA input `EXP_INH_N` (SO-DIMM 176, internal FPGA pull-up); `/IO_STROBE`, `7M` and `Q3` connect directly to dedicated FPGA outputs `EXP_IOSTROBE_N` (SO-DIMM 152), `EXP_7M` (SO-DIMM 125), and `EXP_Q3` (SO-DIMM 129) (§4.1.3). `WING_TX`/`WING_RX` are SO-DIMM pins 121 and 123 (Bank 7, 4.1.3).
* **Staggered fingers (hot-plug):** the mate-first / break-last order comes from the Wing's `J_BUS_IN` fingers, since the mainboard socket contacts are all the same length. On every Wing, each signal finger (side B except `B1`, plus `EXP_PHI0`, `WING_SDA` and `WING_SCL` on A47–A49) is 3.2 mm long and set back 1.1 mm from the edge, the length the stock footprint uses for the PCIe `PRSNT` pins. The `GND`, `+5V_MAIN` and `+3V3_FPGA` fingers stay 4.3 mm, so ground and power mate first and break last. The Wing's finger footprint therefore differs from the library footprint on purpose.
* **Coplanar Mating:** the mainboard carries the socket (`J8`, about $7; fitted in Rev 1, hand-soldered because its side A pads are on the bottom, sourced from DigiKey `PCIE-098-02-F-D-EMS2` or LCSC `C5016197`). Every Wing (Iron, Gold, Carbon) has PCIe x8 card-edge gold fingers (`J_BUS_IN`, hard gold, 45° bevel) that plug straight into it, extending horizontally coplanar with the mainboard.
* **FPGA behaviour:** `EXP_IOSTROBE_N` is asserted for `$C800–$CFFF` accesses when a Wing owns that space AND for Wing-owned `$Cs00–$CsFF` / `$C080+16·s` slot cycles (honoring `INTCXROM`, `SLOTC3ROM`, and the Rev 2 slot map, 6.3.1 item 3). `/INH` (`EXP_INH_N`) low makes the FPGA stop driving ROM data. A slot window is unmapped in the FPGA only when the Rev 2 slot map says a Wing owns it (Rev 1 has no editable slot map; the OSD is a non-goal, 19.2 item 10).
* **Timing:** accesses to `$C000–$CFFF` are stretched to 1.023 MHz timing and aligned to `EXP_PHI0` (2.2.4.3 items 4 and 6), so slot cards always see Apple-speed cycles in step with their own `PHI0`. The CPU bus runs unbuffered to the edge connector.
* **Bus loading (rule for every Wing):** at most 4 Wings in a chain. Each Wing may load each bus signal with at most 10 pF (one buffer input plus trace) and a stub of at most 25 mm from the `J_BUS_IN` finger to its buffer. `J_BUS_IN` to `J_BUS_OUT` runs straight through with no branches. Edge rates at the far end of a full chain are checked on the first build (18.1, O15).
* **Handling:** with no Wing fitted, J8 (and the last Wing's `J_BUS_OUT`) exposes `+5V_MAIN`, `+3V3_FPGA` and unprotected FPGA / CPU pins on recessed socket contacts. The enclosure fits an insulating cover over any open socket, and Wings feed their `J_BUS_OUT` power pins through their soft-start switch (5.2.8). Handle boards by the edges; the bus has no ESD protection on the mainboard.
* **Bus protection rules (every Wing):** `A0..A15`, `RWB` and `PHI2` enter a Wing only through input buffers (74LVC541 class, 33 Ω series on the connector side). `D0..D7` are driven only through a tri-state output buffer whose enable is true for the Wing's own read addresses, with `PHI2` high and `RWB` high; it is never enabled for a write and never for any other address. `/RES`, `/IRQ`, `/NMI`, `/RDY` and `/INH` are driven only by open-drain outputs. A Wing that does not follow these rules must not be connected. The mainboard does not change `A0..A15` or `D0..D7` (SO-DIMM pins in 4.1.2).
* **Not supported:** DMA, the INT and DMA priority chains, `USER1`, `SYNC` and the 3.58 MHz colour reference.
* **Mainboard scope:** apart from the `J8` socket and the shared power rails, the mainboard fits nothing for the Wings. Every Wing adds its own level translation, address decoding, bus buffering, termination and protection (5.2.1).

---

### 5.2.4 Add-On Board #3: Neon Wing: Mockingboard & Stereo Sound Synthesizer (Optional Hardware Expansion)

* **Architectural Context:** While Mockingboard stereo audio is natively integrated in FPGA gateware (Soft Mockingboard, §7) and output digitally over HDMI and the on-board PCM5102A SH1.0 line-out (§3.5), this optional hardware Wing provides physical DIP-40 silicon, its own 3.5 mm analog stereo headphone jack, RCA line-out jacks, and an analog volume potentiometer for users connecting to external analog stereos, mixers, or CRT speakers.
* **Chip Architecture:** Dual **Microchip/Yamaha AY-3-8910** or **YM2149F** programmable sound generators (6 audio channels + noise generators) paired with dual 6522 VIA controllers emulating the classic **Sweet Micro Systems Mockingboard "A" / "Sound II"**.
* **Audio Conditioning:** High-fidelity operational amplifier active 3rd-order Bessel low-pass reconstruction filter (**TI OPA2134** or **NE5532**) to eliminate digital aliasing noise.
* **Outputs:** 3.5 mm stereo headphone jack, RCA stereo line-out jacks, and an onboard logarithmic volume potentiometer.

---

### 5.2.5 Add-On Board #4: Carbon Wing (Apple //e Matrix Keyboard and Game/Paddle Port)

One optional Rev 2 board for users who want input as close to the real hardware as possible. A single CPLD decodes the original //e keyboard and game-I/O addresses from the bus and drives the data on those I/O addresses, as the original circuits do. The Wing plugs into the daisy-chain (`J_EXP_BUS`) beside Gold Wings, in any order. USB and BLE keyboards and gamepads on the ESP32 keep working at the same time. A mouse stays a non-goal (19.2). The mainboard adds nothing for it beyond the routed signals and the shared rails: the CPLD, bus buffers, LDO and protection are all on the Wing.

**Bus interface (protects the CPU bus).** The Wing follows the bus protection rules of 5.2.3 item 7:
- `A0..A15`, `RWB` and `PHI2` enter through 74LVC541-class input buffers with 33 Ω series resistors; nothing on the Wing drives them.
- `D0..D7` are driven only through a one-way tri-state output buffer (74LVC541 with 33 Ω series). The CPLD enables it only during a read of one of the Wing's own addresses (table below) with `PHI2` and `RWB` high. There is no path from the data bus into the Wing, so a write cycle can never be disturbed.
- `/RES` is pulled low only through an open-drain output, and only while the Ctrl-Reset chord is held.
- Everything bus-facing is 5 V-tolerant 74LVC logic powered from a 3.3 V LDO (AP2112K-3.3) on the Wing.
- Timing: accesses to `$C000-$C0FF` are stretched to 1.023 MHz timing (2.2.4.3), so the CPLD answers inside a 489 ns `PHI2` high window; the buffer, CPLD (10 ns class) and output buffer add well under 50 ns.

**What the CPLD answers**

| Address | R/W | Function | Wing drives |
|---|---|---|---|
| `$C000` | R | Keyboard data: bit 7 = strobe, bits 0-6 = ASCII | D7-D0 |
| `$C010` | R/W | Clear the strobe; a read returns bit 7 = any key down | D7 (read) |
| `$C040-$C04F` | R/W | `/C040` strobe output pulse (about 500 ns) | none |
| `$C058-$C05F` | R/W | Annunciators AN0-AN3 (even address = off, odd = on) | none |
| `$C061-$C063` | R | PB0, PB1, PB2 in bit 7 | D7 |
| `$C064-$C067` | R | Paddle timers GC0-GC3 in bit 7 | D7 |
| `$C070` | R/W | Paddle trigger | none |

While a section is enabled the FPGA does not drive the addresses that section owns. Where the Wing drives only D7, the FPGA keeps driving D6-D0 with the floating-bus byte (FR1.5). The FPGA keeps its own copy of AN3 (used inside the //e for double hi-res) by decoding the bus writes to `$C05E/$C05F`.

**Keyboard section (the AY-5-3600 and keyboard ROM job)**
- Connector `J_KBD1`: 26-pin 2x13 shrouded IDC for the Apple //e keyboard cable. The //e keyboard is an undecoded matrix with separate Control, Caps Lock, Open Apple, Solid Apple and Reset lines. The exact pin order, matrix size and polarity are not confirmed yet and must be taken from the Apple IIe Technical Reference (open item O11).
- The CPLD scans the matrix (open-drain column drive so unselected columns float), debounces (5-10 ms), applies two-key rollover and auto-repeat (about 0.5 s delay, then about 10 characters per second, adjustable in the CPLD), and looks up ASCII from key position plus Shift, Control and Caps Lock in a table held in the CPLD's on-chip user flash. The table is a project-authored US layout by default; a user can reprogram it through the JTAG header with their own keyboard ROM image (decision 19: the project ships no Apple ROM).
- It holds one strobe latch and the any-key-down flag, and answers `$C000` and `$C010` as in the table.
- Ctrl-Reset: while Control and Reset are both down the CPLD pulls `/RES` low through an open-drain output. The FPGA learns of it from the Wing's status byte (12.4) and resets its soft switches.

**Game section (the //e game I/O)**
- Connectors: `J_GAME1` 9-pin D-sub (IIe pinout: 1 PB1, 2 +5 V, 3 GND, 4 GC2, 5 GC0, 6 PB2, 7 PB0, 8 GC1, 9 GC3) and `J_GAME2` 16-pin header (1 +5 V, 2-4 PB0-PB2, 5 `/C040` strobe, 6 GC0, 7 GC2, 8 GND, 10 GC1, 11 GC3, 12-15 AN3-AN0). The pinouts are from the Apple II FAQ. Use one connector at a time.
- Paddle timing: an NE558 quad timer (5 V) with 0.022 µF capacitors, as on the real board. A `$C070` access pulses its triggers (through a 74HCT buffer), so all four paddles start together, and each timer output appears in bit 7 of `$C064-$C067` (about 11 µs per count, 2.8 ms full scale).
- Buttons: 74LVC14 Schmitt buffers; the NE558 timer outputs and any other 5 V input reach the CPLD through 74LVC buffers, because MAX II I/O is not 5 V tolerant; annunciator and strobe outputs go through 74HCT buffers; SRV05-4 ESD arrays on both connectors.

**Merging with the ESP32 (nothing is lost)**
- **Keys:** the FPGA sends keys from the ESP32 (USB/BLE) to the CPLD in a serial frame; the CPLD queues them into the same strobe latch, so there is still one latch, as on the real machine. Caps Lock state is shared.
- **Buttons:** PB0, PB1 and PB2 are the OR of the port button, the keyboard's Open Apple, Solid Apple and Shift lines, and the ESP32 button bits (Alt keys on a USB/BLE keyboard, gamepad buttons), as the real //e wires them. Only one device drives D7.
- **Paddle axes:** each axis comes from one source, chosen per axis: the analog port, or a gamepad axis value sent by the FPGA and counted by a digital timer in the CPLD.
- **Input capture:** the `0x52` capture flag (12.3) makes the Wing hold its keys and report them to the FPGA, which forwards them to Copper (`OP_KEY_EVENT`, 12.3). It was specified for driving the OSD menu, which is a non-goal (19.2 item 10); the register and the path stay, but nothing in Rev 1 sets the flag. The front buttons always work (FR6.5).

**Link, detection and soft switches**
- The Wing talks to the FPGA over a 1 Mbaud 8N1 serial link on bus pins B33 (`WING_TX`) and B34 (`WING_RX`) (frames in 12.4). On the mainboard these are SO-DIMM pins 121 and 123 in Bank 7 (4.1.3), far from the HDMI TMDS pairs; the HDMI RF guard pins (51-69) are not used.
- The FPGA detects the Wing from its frames (no frames for 15 ms means absent) and reports it in `OP_STATUS`. If a section is enabled but no Wing answers, the FPGA falls back to the ESP32 path at once and the Web UI and console log show a warning.
- Settings (Web UI Input Sources, saved in NVS, config registers `0x50-0x52`, 12.3): Wing keyboard on/off, USB/BLE keys on/off, Wing game port on/off, gamepad buttons on/off, and the source of each paddle axis.

**Parts and power**
- CPLD: Altera/Intel MAX II `EPM570T144` (570 logic elements, 8 Kbit user flash, 116 I/O, 3.3 V I/O, 1.8 V core from its internal regulator). The logic is expected to need about 220 macrocells and 75 or more I/O (open item O12). Programmed at manufacture through a 10-pin JTAG header (USB-Blaster compatible), no OTA. The key table lives in the on-chip user flash, so there is no EPROM. NE558, 74HCT and 74LVC parts, 3.3 V LDO, connectors `J_KBD1`, `J_GAME1`, `J_GAME2`, `J_BUS_IN`/`J_BUS_OUT`.
- Power: about 0.06 A typical and 0.12 A worst case from `+5V` (added to the budget in 2.2.3.3).


---

### 5.2.6 Add-On Board #5: Argon Wing: Analog Video & Genlock (Future Concept)

* **Triple High-Speed Video DAC:** **Analog Devices ADV7125** (330 MHz, triple 8-bit DAC) converting FPGA digital pixel streams into broadcast-quality analog video.
* **Outputs:**
  - **RCA Composite Video Jack:** True 1.0 Vp-p $75\,\Omega$ composite video with authentic NTSC analog chrominance subcarrier filtering.
  - **DB-15 Analog RGB Jack:** Compatible with AppleColor RGB Monitors and Sony PVM/BVM CRT monitors with selectable Sync-on-Green or Composite Sync.

> [!NOTE]
> **Expansion Bus Requirements for Analog Video (Argon Wing):**
> In order to support the Argon Wing (or an authentic CRT analog video output) without relying on an external active HDMI-to-analog converter, the expansion bus (`J_EXP_BUS`) must carry the raw video bitstream, timing, and mode signals from the FPGA:
> - **`SERO` (Serial Video Out):** Serialized pixel data bitstream from the Apple video shift register (equivalent to vintage `SEROUT*` on the //e Auxiliary Slot).
> - **`14M` (14.31818 MHz Master Clock):** Fundamental dot clock for pixel synchronization and NTSC color burst synthesis.
> - **`HSYNC`:** Horizontal synchronization strobe.
> - **`VSYNC`:** Vertical synchronization strobe.
> - **`MODE0`, `MODE1`:** Encoded video display state bits representing the active graphics/text mode (e.g. 40/80-column text, Lo-Res, Hi-Res, Double Hi-Res) so the DAC/Wing can correctly reconstruct RGB colors and luminance levels.
>
> In future board revisions, these 6 signals should be routed to `J_EXP_BUS` by reallocating 6 of the 34 unused Ground pins on Side A (e.g., `A13`–`A18`), matched with 6 FPGA I/O pins allocated from spare/guard pins.

---


### 5.2.7 Modular Add-On Daughtercards Major Parts List (BOM)

#### Rev 2 Modular Add-On Daughtercard ("Iron Wing") Components:
- **Wing management MCU:** WCH CH32V003 (I²C slave on `WING_SDA`/`WING_SCL`, open-drain `WING_INT_N`, ADC dividers on +12 V and −12 V, drives the `Q_DISK2` gate; 5.2.8) with a 1-wire SWIO programming pad.
- **Autonomous Power Delivery:** Dedicated 12V DC barrel jack ($5.5\text{ mm} \times 2.5\text{ mm}$, center-positive `+`, right-angle PCB mount `J_DC12`); reverse-polarity protection P-FET (`AO3401A`); 1.5A PTC fuse (`F_DISK_12V`); SMAJ15A TVS diode (`D_TVS_DISK12`); $47\,\mu\text{F}$ 25V bulk capacitor (`C_BULK_12V`). (No USB-PD sink controller required).
- **Level Shifting:** TI SN74HCT245PWR (TSSOP-20, 3.3V $\rightarrow$ 5.0V output driver) + TI 74LVC125APWR (TSSOP-14, 5.0V $\rightarrow$ 3.3V input buffer).
- **Power Switching & Inversion:** AO3401A (-30V P-FET) + 2N7002 gate driver (+12V soft-start switch); LT1054CS8 (-12V switched-capacitor inverter) + 2N7002 shutdown clamp (`Q_M12_SD`).
- **Protection & Clamps:** Bourns MF-MSMF050-2 PTC fuse (500mA hold on +5V_DISK); SMAJ15A TVS diode (+12V motor kickback); 1N5819WS Schottky diode (LT1054 anti-latchup); 2x SRV05-4-P-T7 TVS arrays.
- **Connectors:** 20-pin shrouded box header (`J_DISK1`); DB-19 right-angle port (`J_DB19`); 2-pin header + shunt (`JP_MINUS12`); PCIe x8 card-edge fingers `J_BUS_IN` plugging into `J_EXP_BUS` or the preceding Wing, plus a Samtec `PCIE-098-02-F-D-EMS2` socket `J_BUS_OUT` (LCSC `C5016197`) for the daisy-chain. There is no separate mainboard Disk II header.

#### Rev 2 Modular Add-On Daughtercard ("Carbon Wing") Components:
- **Wing management MCU:** WCH CH32V003 (ID, `WING_INT_N`; 5.2.8).
- **Logic:** Altera/Intel MAX II `EPM570T144C5N` CPLD (`U_CPLD1`, key table in its user flash) with a 10-pin JTAG header; AP2112K-3.3 LDO.
- **Bus Buffers:** 2x 74LVC541 (address and control inputs), 1x 74LVC541 (one-way data output), 33 Ω series resistor arrays, one open-drain buffer for `/RES`.
- **Game I/O:** NE558 quad timer with 4x 0.022 µF capacitors, 74LVC14 button buffers, 74LVC244 buffer on the NE558 outputs, 74HCT buffers for trigger, annunciators and strobe, 2x SRV05-4 ESD arrays.
- **Connectors:** 26-pin 2x13 shrouded IDC `J_KBD1`; 9-pin D-sub `J_GAME1`; 16-pin header `J_GAME2`; PCIe x8 card-edge fingers `J_BUS_IN`; Samtec `PCIE-098-02-F-D-EMS2` socket `J_BUS_OUT`.

#### Rev 2 Modular Add-On Daughtercard ("Gold Wing") Components:
- **Wing management MCU:** WCH CH32V003 (ID from `JP_SLOT`, +12 V / −12 V monitoring, `WING_INT_N`; 5.2.8).
- **Card Edge Connector:** 50-pin ($2 \times 25$, 0.100" / 2.54 mm pitch) edge connector socket (**EDAC `345-050-520-202`** or **Sullins `EBC25DREH`**).
- **Daisy-Chain Bus:** PCIe x8 card-edge fingers `J_BUS_IN` plug into the mainboard `J8` or the preceding Wing's `J_BUS_OUT` socket (Samtec `PCIE-098-02-F-D-EMS2`, LCSC `C5016197`); the PCIe key slot between positions 11 and 12 provides the polarization that the old IDC notch gave.
- **Slot Selection & Address Decode:** 3-position binary jumper block (`JP_SLOT`, $2 \times 3$ header with shunts) + TI SN74HCT688PWR / SN74HCT138PWR (or Microchip ATF16V8B / GreenPAK micro-CPLD).
- **Bus Transceiver & Buffers:** TI SN74LVC8T245PWR (gated dual-supply data translator, 3.3 V bus / 5 V card) + 74LVC07 (open-drain `/IRQ`, `/NMI`, `/RDY`, `/INH` to the bus) + 2x TI 74HCT541PWR (address and clock buffers) + Diodes AP2112K-3.3 LDO (3.3 V for the transceiver and decoder).
- **Autonomous Multi-Rail Power:** Dedicated 12V DC barrel jack ($5.5\text{ mm} \times 2.5\text{ mm}$, center-positive `+`, `J_DC12_SLOT`); AO3401A P-FET reverse-polarity clamp (`Q_POLARITY_S12`); 2x Bourns MF-MSMF150-2 PTC fuses (1.5A hold on +5V and +12V); Littelfuse SMAJ15A TVS diode; LT1054CS8 (-12V switched-capacitor inverter); 1N5819WS Schottky anti-latchup diode; ON Semi MC79L05ACD (-5V linear regulator); $47\,\mu\text{F}$ 25V bulk capacitor. Slot +5 V source: `JP_5V_SRC` jumper (BUS / LOCAL) and a 12 V → 5 V 2 A buck `U_BUCK5` (5.2.3 item 5).

---

### 5.2.8 Wing Identification, Status and Hot-Detect

Every Wing carries a small management MCU so the system can tell which Wings are on the bus (in any daisy-chain order), whether their 12 V is present, and when that changes.

1. **Bus:** `WING_SDA` / `WING_SCL` on `J_EXP_BUS` side A pins A48 / A49 (formerly two side-A ground pins), passed straight through `J_BUS_IN` to `J_BUS_OUT` on every Wing. The FPGA is the only master (SO-DIMM 193 / 198, open drain, 100 kHz) with a transfer timeout and a 9-clock bus clear; the mainboard has the only pull-ups (4.7 kΩ `R74` / `R75` to `+3V3_FPGA`). Wings fit **no** pull-ups on bus lines.
2. **Interrupt:** `WING_INT_N` on B32, open drain, active low, wired-OR across all Wings, read on ESP32 GPIO 6 with its internal pull-up. A Wing pulls it low after its own cold boot (it has just been plugged in or powered) and whenever its status changes, and releases it once the FPGA has read its status.
3. **Part on each Wing:** one WCH CH32V003 (RISC-V, I²C slave, ADC, 16 KB flash; SOP-8 or TSSOP-20), powered from the bus `+3V3_FPGA`, programmed at the factory through a 1-wire SWIO pad. A small I²C bootloader in the MCU takes field updates: the Web UI Wing details page offers "Update firmware" when SD `/wings/` holds a newer image for that Wing type, and the FPGA writes it over the Wing bus (block write, CRC check, MCU keeps the old image until the new one verifies). It answers like a 24C02 at its address, so a plain EEPROM Wing would still be readable, but every Rev 2 Wing fits the MCU.
4. **Addresses:** Wings that own a slot (Gold, Neon) answer at **0x50 + slot** (0x51–0x57), read from their `JP_SLOT` jumper at boot. Function Wings, which own no slot, answer at **0x58 and up**. Two slot Wings set to the same slot answer together and corrupt each other's reply; the scan sees a CRC error at that address and reports "slot conflict or faulty Wing".

| Wing | Address | Set by |
|---|:---:|---|
| Carbon Wing (keyboard / game port, no slot) | `0x59` | fixed in firmware |
| Gold Wing (expansion slot) | `0x51`–`0x57` | its `JP_SLOT` jumper (5.2.3 item 3) |
| Neon Wing (Mockingboard) | `0x50` + its slot (default slot 4: `0x54`) | slot jumper |
| Iron Wing (Disk II / SmartPort; driven by the built-in slot 6 controller, owns no slot) | `0x58` | fixed in firmware |
| Argon Wing (future, no slot) | `0x5A` | fixed in firmware |

5. **Header (bytes 0–31, little-endian, fixed in flash):**

| Offset | Size | Field |
|---|:---:|---|
| 0 | 4 | magic `"WING"` |
| 4 | 1 | format version (`1`) |
| 5 | 1 | Wing type: `1` Iron, `2` Gold, `3` Neon, `4` Carbon, `5` Argon |
| 6 | 1 | hardware revision |
| 7 | 1 | flags: bit 0 uses its slot ROM (`$Cn00`), bit 1 uses `$C800`–`$CFFF` (`EXP_IOSTROBE_N`), bit 2 has a 12 V input, bit 3 uses `WING_TX`/`WING_RX` |
| 8 | 4 | serial number |
| 12 | 2 | worst-case `+5V_MAIN` current, mA |
| 14 | 2 | worst-case `+3V3_FPGA` current, mA |
| 16 | 15 | name, ASCII, zero-padded |
| 31 | 1 | `crc8` (polynomial `0x07`) over bytes 0–30 |

6. **Status (bytes 32–39, live):**

| Offset | Size | Field |
|---|:---:|---|
| 32 | 1 | status: bit 0 12 V good (at least 10.8 V), bit 1 −12 V good, bit 2 12 V switch on, bit 3 changed since last read (cleared by reading this block, which also releases `WING_INT_N`) |
| 33 | 1 | firmware version |
| 34 | 2 | +12 V input, mV (0 on Wings without 12 V) |
| 36 | 2 | −12 V rail, mV, as a positive number (0 when off or absent) |
| 38 | 1 | bit 7: slot +5 V source is LOCAL (12 V buck, Gold Wing `JP_5V_SRC`); bits 0–6 Wing-specific (Iron: bit 0 drive cable detected) |
| 39 | 1 | `crc8` over bytes 32–38 |

7. **12 V is the user's switch:** 12 V Wings (Iron, Gold) take 12 V from their own barrel jack and gate it themselves (5.1.3): the MCU turns the switch on only while the input is at least 10.8 V, and the switch gate is pulled down so it is off with the mainboard off. Plugging in 12 V selects real-drive or slot-card power; there is no DIP switch and no system enable. Every real Apple drive (Disk II, Apple 5.25, UniDisk, Apple 3.5) needs 12 V; only solid-state emulators run without it.
8. **Scan and hot-detect (detect live, apply on reset):**
   - At every reset, before the CPU is released (2.2.3.5 step 3), the FPGA probes `0x50`–`0x5F`, reads bytes 0–39 of each Wing that answers and pushes the list to Copper (`OP_WING_LIST`, 12.3). For each slot Wing it also reads the card's identification bytes from its slot ROM (6.3.1 item 5).
   - While running, Copper sends `OP_WING_SCAN` on every falling edge of `WING_INT_N` and also about once a second (a removed Wing cannot raise the interrupt). The FPGA re-reads the Wings and pushes a fresh `OP_WING_LIST`.
   - The Web UI Slot & Hardware page lists each Wing and opens a details view with these fields.
   - Copper compares the list with the slot map in use. Wing added or removed, 12 V lost or restored, slot conflict, bad CRC or a power budget over 2.2.3.3 each give a Web UI and console warning such as "Iron Wing: 12 V removed - reset to apply". The running Apple session is never changed; the new slot map and Wing setup take effect at the next reset.
   - **Wing-side electrical rules for hot insertion:** a soft-start load switch on the Wing's bus `+5V_MAIN` / `+3V3_FPGA` input so insertion cannot brown out the mainboard, every bus buffer high-Z until the system enables it after a reset, and open-drain outputs only on shared lines. The Wing's `J_BUS_IN` signal fingers are recessed so ground and power mate first (5.2.3 item 7).

---

### 5.2.9 `J_EXP_BUS` Signal Reference

The complete expansion bus (mainboard `J8`, Samtec `PCIE-098-02-F-D-EMS2` 98-pin PCIe x8 socket, 1.0 mm pitch, key between pins 11 and 12; the board footprint numbers the pins `A01`..`B49`), taken from the PCB. "Dir" is seen from the Wing: **in** = mainboard drives, Wing receives; **out** = Wing drives. All signals are 3.3 V LVCMOS; **all bus buffers, level shifters, pull-up and pull-down resistors, series damping, address decoding, $\pm 12\text{ V}$ / $-5\text{ V}$ generation, and ESD/fault protection are implemented on the Wings side** (the mainboard provides only the CPU bus pull-ups on `IRQB`, `NMIB`, `RDY`, `RWB`, the Wing I²C pull-ups `R74`/`R75` on `WING_SDA`/`WING_SCL`, and the internal FPGA/ESP32 pull-ups on `EXP_INH_N`, `RDDATA`, `WPROT_N`, `WING_RX`, and `WING_INT_N`). On the Wing's `J_BUS_IN` every signal finger is the short 3.2 mm type and mates after ground and power (5.2.3 item 7). Pin order and the side A / side B view are in 5.2.3 item 6.

| Pin | Signal | Dir (Wing) | Mainboard source | Type | Description |
|:---:|:---|:---:|:---|:---|:---|
| **B2** | `NMIB` | out | FPGA `P15` (SO-DIMM 30), CPU pin 7 | open drain | Non-maskable interrupt to the CPU, active low, wired-OR. Mainboard pull-up (4.7 kΩ). |
| **B3** | `A0` | in | FPGA `F16` (SO-DIMM 97), CPU pin 10 | 3.3 V | CPU address bit 0. Wings take it only through an input buffer. |
| **B4** | `A1` | in | FPGA `P8` (SO-DIMM 41), CPU pin 11 | 3.3 V | CPU address bit 1. Wings take it only through an input buffer. |
| **B5** | `A2` | in | FPGA `T8` (SO-DIMM 39), CPU pin 13 | 3.3 V | CPU address bit 2. Wings take it only through an input buffer. |
| **B6** | `A3` | in | FPGA `R8` (SO-DIMM 35), CPU pin 14 | 3.3 V | CPU address bit 3. Wings take it only through an input buffer. |
| **B7** | `A4` | in | FPGA `T7` (SO-DIMM 33), CPU pin 15 | 3.3 V | CPU address bit 4. Wings take it only through an input buffer. |
| **B8** | `A5` | in | FPGA `P6` (SO-DIMM 29), CPU pin 16 | 3.3 V | CPU address bit 5. Wings take it only through an input buffer. |
| **B9** | `A6` | in | FPGA `T6` (SO-DIMM 27), CPU pin 17 | 3.3 V | CPU address bit 6. Wings take it only through an input buffer. |
| **B10** | `A7` | in | FPGA `A15` (SO-DIMM 107), CPU pin 18 | 3.3 V | CPU address bit 7. Wings take it only through an input buffer. |
| **B11** | `A8` | in | FPGA `B14` (SO-DIMM 109), CPU pin 19 | 3.3 V | CPU address bit 8. Wings take it only through an input buffer. |
| **B12** | `A9` | in | FPGA `A14` (SO-DIMM 113), CPU pin 20 | 3.3 V | CPU address bit 9. Wings take it only through an input buffer. |
| **B13** | `A10` | in | FPGA `B13` (SO-DIMM 115), CPU pin 21 | 3.3 V | CPU address bit 10. Wings take it only through an input buffer. |
| **B14** | `A11` | in | FPGA `L13` (SO-DIMM 74), CPU pin 22 | 3.3 V | CPU address bit 11. Wings take it only through an input buffer. |
| **B15** | `A12` | in | FPGA `K11` (SO-DIMM 76), CPU pin 25 | 3.3 V | CPU address bit 12. Wings take it only through an input buffer. |
| **B16** | `A13` | in | FPGA `K12` (SO-DIMM 78), CPU pin 26 | 3.3 V | CPU address bit 13. Wings take it only through an input buffer. |
| **B17** | `A14` | in | FPGA `K13` (SO-DIMM 80), CPU pin 27 | 3.3 V | CPU address bit 14. Wings take it only through an input buffer. |
| **B18** | `A15` | in | FPGA `H13` (SO-DIMM 84), CPU pin 28 | 3.3 V | CPU address bit 15. Wings take it only through an input buffer. |
| **B19** | `D7` | in/out | FPGA `G14` (SO-DIMM 89), CPU pin 29 | 3.3 V, tri-state | CPU data bit 7. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B20** | `D6` | in/out | FPGA `J14` (SO-DIMM 85), CPU pin 30 | 3.3 V, tri-state | CPU data bit 6. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B21** | `D5` | in/out | FPGA `J16` (SO-DIMM 83), CPU pin 31 | 3.3 V, tri-state | CPU data bit 5. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B22** | `D4` | in/out | FPGA `T15` (SO-DIMM 81), CPU pin 32 | 3.3 V, tri-state | CPU data bit 4. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B23** | `D3` | in/out | FPGA `G12` (SO-DIMM 79), CPU pin 33 | 3.3 V, tri-state | CPU data bit 3. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B24** | `D2` | in/out | FPGA `F13` (SO-DIMM 77), CPU pin 34 | 3.3 V, tri-state | CPU data bit 2. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B25** | `D1` | in/out | FPGA `M14` (SO-DIMM 75), CPU pin 35 | 3.3 V, tri-state | CPU data bit 1. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B26** | `D0` | in/out | FPGA `M15` (SO-DIMM 73), CPU pin 36 | 3.3 V, tri-state | CPU data bit 0. A Wing drives it only during its own read cycles (PHI2 high, RWB high). |
| **B27** | `RWB` | in | FPGA `L14` (SO-DIMM 46), CPU pin 38 | 3.3 V | CPU read/write: high = read, low = write. |
| **B28** | `PHI2` | in | CPU pin 41 | 3.3 V | CPU phase-2 clock (slot cycles always run at 1.023 MHz timing, 2.2.4.3). From the FPGA `PHI2_F` (SO-DIMM 28) through series resistor `R28`. |
| **B29** | `RESB` | in / out | CPU pin 44 | 3.3 V; Wings open drain | System reset, active low. Driven by the FPGA (`RESB_F`, SO-DIMM 34) through `R29`, pull-down `R31`. A Wing may pull it low only with an open-drain output. |
| **B30** | `RDY` | out | FPGA `N14` (SO-DIMM 42), CPU pin 3 | open drain | CPU ready / wait, active low, wired-OR. Mainboard pull-up. |
| **B31** | `IRQB` | out | FPGA `N16` (SO-DIMM 40), CPU pin 5 | open drain | Maskable interrupt to the CPU, active low, wired-OR. Mainboard pull-up. |
| **B32** | `WING_INT_N` | out | ESP32 GPIO 6 (module pin 6) | open drain | Wing interrupt, active low, wired-OR. A Wing pulls it low after its cold boot and on any status change; Copper then re-scans the Wing bus (5.2.8). ESP32 internal pull-up. |
| **B33** | `WING_TX` | in | FPGA `B12` (SO-DIMM 121) | 3.3 V | Serial data to the Carbon Wing, 1 Mbaud 8N1 (12.4). |
| **B34** | `WING_RX` | out | FPGA `A12` (SO-DIMM 123) | 3.3 V | Serial data from the Carbon Wing, 1 Mbaud 8N1 (12.4). |
| **B35** | `EXP_7M` | in | FPGA `C11` (SO-DIMM 125) | 3.3 V | 7.16 MHz reference clock (Apple `7M`). |
| **B36** | `EXP_Q3` | in | FPGA `B11` (SO-DIMM 129) | 3.3 V | 2.0 MHz asymmetric clock (Apple `Q3`). |
| **B37** | `PHASE0` | in | FPGA `A11` (SO-DIMM 131) | 3.3 V | Disk II stepper phase 0. |
| **B38** | `PHASE1` | in | FPGA `E16` (SO-DIMM 130) | 3.3 V | Disk II stepper phase 1. |
| **B39** | `PHASE2` | in | FPGA `F15` (SO-DIMM 132) | 3.3 V | Disk II stepper phase 2. |
| **B40** | `PHASE3` | in | FPGA `D16` (SO-DIMM 140) | 3.3 V | Disk II stepper phase 3. |
| **B41** | `WPROT_N` | out | FPGA `E14` (SO-DIMM 142) | 3.3 V | Disk II write protect, from the drive (active low). |
| **B42** | `WREQ_N` | in | FPGA `C9` (SO-DIMM 146) | 3.3 V | Disk II write request (active low). |
| **B43** | `ENABLE1_N` | in | FPGA `A9` (SO-DIMM 148) | 3.3 V | Disk II drive 1 select / motor on (active low). |
| **B44** | `EXP_IOSTROBE_N` | in | FPGA `L12` (SO-DIMM 152) | 3.3 V | Active-low Wing cycle enable & shared `$C800`–`$CFFF` expansion ROM strobe, asserted during Wing-owned `$Cs00`/`$C0n0`/`$C800` cycles (6.3.1 item 3, 5.2.3 item 3). |
| **B45** | `EXP_INH_N` | out | FPGA `F10` (SO-DIMM 176) | open drain | Memory inhibit (active low, wired-OR, FPGA internal pull-up): the FPGA stops driving ROM data while it is low. |
| **B46** | `ENABLE2_N` | in | FPGA `D11` (SO-DIMM 180) | 3.3 V | Disk II drive 2 select / motor on (active low). |
| **B47** | `WRDATA` | in | FPGA `D10` (SO-DIMM 182) | 3.3 V | Disk II write data. |
| **B48** | `RDDATA` | out | FPGA `E10` (SO-DIMM 186) | 3.3 V | Disk II read data, from the drive. |
| **B49** | `DII_BUFOE_N` | in | FPGA `L8` (SO-DIMM 200) | 3.3 V | Iron Wing buffer enable (active low); also releases the Wing's −12 V shutdown. Pulled up on the Wing; the FPGA drives it low only when a physical drive mode is selected (5.1.3). |
| **A47** | `EXP_PHI0` | in | FPGA `N8` (SO-DIMM 191) | 3.3 V | Constant 1.023 MHz Apple `PHI0` for slot cards, phase-locked to `EXP_7M` / `EXP_Q3`; never runs at turbo speed. Gold and Neon Wings clock their slot `PHI0` / `PHI1` from it (5.2.3). |
| **A48** | `WING_SDA` | in/out | FPGA `L9` (SO-DIMM 193) | open drain | Wing ID I²C data. FPGA master, 100 kHz, mainboard pull-up `R74` 4.7 kΩ (5.2.8). |
| **A49** | `WING_SCL` | in | FPGA `M6` (SO-DIMM 198) | open drain | Wing ID I²C clock. FPGA master, mainboard pull-up `R75` 4.7 kΩ (5.2.8). |
| **A2–A5** | `+5V_MAIN` | power | USB-C 5 V rail | 4 pins | Wing 5 V supply; total Wing draw within the 2.2.3.3 budget. Each Wing soft-starts its input (5.2.8). |
| **A11, A12** | `+3V3_FPGA` | power | Tang module 3.3 V | 2 pins | Wing 3.3 V logic and Wing MCU supply. |
| **A1, A6–A10, A13–A46, B1** | `GND` | power | ground | 41 pins | Ground and shield. |

> [!IMPORTANT]
> **Planned Analog Video Signals on `J_EXP_BUS` (`SERO`, `14M`, `HSYNC`, `VSYNC`, `MODE0`, `MODE1`):**
> Side A currently contains 34 contiguous ground pins (`A13`–`A46`). To enable native analog video generation (Argon Wing / composite / analog RGB) without an external active HDMI converter, a future revision should reallocate 6 of these ground pins (e.g., `A13`–`A18`) for:
> - **`SERO` (A13):** Serialized video stream bitstream
> - **`14M` (A14):** 14.31818 MHz dot clock
> - **`HSYNC` (A15):** Horizontal sync pulse
> - **`VSYNC` (A16):** Vertical sync pulse
> - **`MODE0` (A17):** Video mode state bit 0
> - **`MODE1` (A18):** Video mode state bit 1
>
> Ground pins `A19`–`A46` (28 pins) remain ample ground return and shielding for the PCIe x8 connector.

---

### 5.2.10 Wing Mechanical Rules

1. **Board:** 1.6 mm FR-4 (the Samtec `PCIE-098-02-F-D-EMS2` sockets on the mainboard and on `J_BUS_OUT` accept a 1.60 mm card), hard-gold `J_BUS_IN` fingers with a 45° chamfer and staggered (short signal / long power) fingers (5.2.3 item 7).
2. **Outline:** every Wing lines up with the mainboard's `J8` socket and sits coplanar with the mainboard; `J_BUS_IN` fingers on the left edge, the `J_BUS_OUT` socket on the right edge, so Wings chain to the right.
3. **Support:** each Wing has two M3 mounting holes on the same 3.2 mm-diameter grid as the mainboard's right-hand holes, so every board in the chain screws to a common support rail in the enclosure. No Wing hangs only from its socket.
4. **Chain length:** at most 4 Wings (5.2.3 item 7, bus loading).
5. **Open sockets:** an insulating cover goes over J8 when no Wing is fitted and over the last Wing's `J_BUS_OUT` socket (5.2.3 item 7, handling).
6. **Keying:** the PCIe key slot between pins 11 and 12 stops a Wing being fitted reversed; Wings must keep it.

