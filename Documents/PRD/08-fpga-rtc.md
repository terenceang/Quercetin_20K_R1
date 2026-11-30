# 8. Gateware: No-Slot Clock

> Part of the Q2e PRD, see [index](00-index.md).


To provide authentic real-time clock functionality, from the battery-backed DS3231 (8.5), across ProDOS 8, ProDOS 16, and GS/OS without sacrificing any of the 7 Apple //e peripheral slots, the Q2e implements an authentic **Dallas Semiconductor DS1216 / DS1315 "SmartWatch" No-Slot Clock (NSC)** state machine in FPGA logic.

```
+-----------------------------------------------------------------------------------------------------------------------+
|                                    DALLAS DS1216 / DS1315 NO-SLOT CLOCK (NSC)                                         |
|                                                                                                                       |
|  +-------------------------------------------------------------+                                                      |
|  |                 W65C02S PHYSICAL CPU BUS                    |                                                      |
|  |             (A[15:0], D[7:0], R/W, PHI2)                    |                                                      |
|  +--------------+-------------------------------+--------------+                                                      |
|                 | A[15:0], R/W                  | D[0] Intercept                                                      |
|                 v                               v                                                                     |
|  +-------------------------------------------------------------+                                                      |
|  |             ROM ADDRESS SNOOPER & DETECTOR                  |                                                      |
|  | - Address Window: $C800-$DFFF / $E000-$FFFF (ROM Active)    |                                                      |
|  | - Sequence Matcher: 64-Bit "Phantom Knock" Pattern Detector |                                                      |
|  +------------------------------+------------------------------+                                                      |
|                                 |                                                                                     |
|                   Pattern Match | (64 Address Bits)                                                                   |
|                                 v                                                                                     |
|  +-------------------------------------------------------------+     OP_RTC_SYNC (SPI Opcode 0x25)                    |
|  |             NSC CONTROLLER STATE MACHINE                    |<------------------------------------+                |
|  |                                                             |                                     |                |
|  |  [ IDLE / SLEEP ] --(Pattern Match)--> [ STREAMING ]        |                                     |                |
|  |         ^                                   |               |                                     |                |
|  |         +----------(64 Reads Done)----------+               |                        +------------+------------+   |
|  +------------------------------+------------------------------+                        |     ESP32-S3 COPPER     |   |
|                                 |                                                       | - DS3231 RTC, the clock |   |
|                                 | Shift Bit D[0]                                        | - Sent every second     |   |
|                                 v                                                       +-------------------------+   |
|  +-------------------------------------------------------------+                                                      |
|  |             64-BIT BCD COPY OF THE DS3231                   |                                                      |
|  |  Byte 0: 0.01/0.1s   Byte 1: Seconds   Byte 2: Minutes      |                                                      |
|  |  Byte 3: Hours       Byte 4: Day/Wk    Byte 5: Day/Mo       |                                                      |
|  |  Byte 6: Month       Byte 7: Year                         |                                                      |
|  +------------------------------+------------------------------+                                                      |
|                                 |                                                                                     |
|                                 v                                                                                     |
|  +-------------------------------------------------------------+                                                      |
|  |                  DATA BUS BIT 0 MULTIPLEXER                 |                                                      |
|  | - Streaming Active: D[0] = RTC_Bit[n], D[7:1] = ROM_Data    |                                                      |
|  | - Idle / Locked:    D[7:0] = ROM_Data (Transparent)         |                                                      |
|  +-------------------------------------------------------------+                                                      |
+-----------------------------------------------------------------------------------------------------------------------+
```

---

## 8.1 Operational Concept & Zero-Slot Philosophy

1. **The Slot Dilemma in Classic Apple II Systems:**
   - Conventional clock cards (such as the ThunderClock Plus or Mountain Computer Apple Clock) require a dedicated Apple II peripheral slot (typically Slot 4, 1, or 2).
   - **In Q2e the slots are allocated as in 6.3** (slot 4 Mockingboard, slot 5 SoftCard, slot 6 Disk II, slot 7 ProDOS). Dedicating one to a clock card would take it from those cards, so the clock uses none.
2. **The "Under-the-ROM" No-Slot Solution:**
   - In vintage hardware, the Dallas DS1216 / DS1315 SmartWatch was a thin 28-pin socket containing an embedded coin-cell battery and RTC silicon, sandwiched directly underneath the motherboard ROM chip (e.g., the Apple //e CD or EF ROM at `$D000`–`$FFFF`).
   - The FPGA recreates this exact bus snooping mechanism in gateware: it monitors reads to ROM space, requires **zero slot allocations**, occupies **zero I/O peripheral address space**, and needs no slot. ProDOS 8 has no driver for it built in, so a boot disk carries `NS.CLOCK.SYSTEM` (8.6).

---

## 8.2 The 64-Bit "Phantom Knock" Recognition Sequence

The No-Slot Clock remains completely dormant and transparent until the CPU executes a specific 64-bit recognition sequence ("the secret knock"), as the DS1216 datasheet's ROM mode:

1. **Address Line Snooping:**
   - The CPU only reads the ROM, so the address lines carry the direction: a cycle with $A_2$ high is a read of the clock and $A_2$ low a write, of the bit on $A_0$.
2. **ROM window (confirm with open item O7):** the matcher counts only reads that the FPGA answers from the internal ROM, inside `$C100–$DFFF` (the region a real //e's CD ROM covers, where a SmartWatch under that chip answers). Reads that hit slot-owned ROM (the slot 7 expansion ROM at `$C800`, or a Wing's `/IO_STROBE`) are not clock reads while that ROM is mapped.
3. **The 64-Bit Pattern:**
   The exact Dallas DS1216 64-bit recognition bit stream consists of the sequence `0xC5, 0x3A, 0xA3, 0x5C, 0xC5, 0x3A, 0xA3, 0x5C`. **Each byte is sent least significant bit first** (bit 0 on the first read), as in the Dallas datasheet; the lines below show the bits in transmission order:
   ```
   Byte 0:  1 0 1 0 0 0 1 1  (0xC5)
   Byte 1:  0 1 0 1 1 1 0 0  (0x3A)
   Byte 2:  1 1 0 0 0 1 0 1  (0xA3)
   Byte 3:  0 0 1 1 1 0 1 0  (0x5C)
   Byte 4:  1 0 1 0 0 0 1 1  (0xC5)
   Byte 5:  0 1 0 1 1 1 0 0  (0x3A)
   Byte 6:  1 1 0 0 0 1 0 1  (0xA3)
   Byte 7:  0 0 1 1 1 0 1 0  (0x5C)
   ```
4. **State Machine Operation:**
   - **Tracking Counter ($0..63$):** Increments on each write cycle where $A_0$ matches the expected pattern bit.
   - **Pattern Abort & Reset:** A read cycle resets the pointer to 0, which is why drivers read first. A wrong bit stops the pointer, and later write cycles are ignored until a read.
   - **Unlock Transition:** Upon receiving the 64th matching bit without error, the state machine asserts an internal `NSC_ACTIVE` flag and transitions to the **STREAMING** state.

---

## 8.3 Serial Streaming & Data Bus Interception

Once unlocked into the STREAMING state:

1. **Data Bus Bit 0 Interception:**
   - For exactly the next 64 cycles in the ROM window:
     - On a read ($A_2$ high), the FPGA intercepts data bus bit 0: $\text{D}[0] = \text{NSC\_DATA\_BIT}[n]$ ($0 \le n \le 63$). On a write ($A_2$ low), all 8 bits stay the ROM's.
     - Data bus bits $\text{D}[7:1]$ remain transparently driven by the motherboard ROM contents.
   - The CPU reads one bit of RTC time per ROM read cycle (typically an `LDA` from an address inside the ROM window, then `ROR A` and storing the extracted carry bit).
2. **Shift Pointer & Automatic Relock:**
   - With each valid read cycle, the internal bit index increments ($0 \rightarrow 63$).
   - On the completion of the 64th read cycle (bit 63), `NSC_ACTIVE` automatically deasserts, returning the state machine to the **IDLE** state.
   - The device immediately relocks: subsequent reads see normal ROM data on all 8 bits until the next complete 64-bit secret knock is received.
   - No reset closes a stream. A SmartWatch's RST pin is ignored while its RST bit is 1, the factory setting, and it is the ROM socket's pin 1, which we have no sign a //e drives (unconfirmed against the //e schematic). Our window stops at `$DFFF`, as the chip's does, so an open stream cannot touch the reset vector.
3. **Write Operations:** a write cycle replaces that bit of the time latched at recognition. If any were written, the whole 64 bits become the time at the end of the transfer, and go to Copper and the DS3231 (8.5). Not kept: the OSC and RST bits of the day register read 0 and do nothing, since the DS3231 cannot be stopped from here and the pin goes nowhere.

---

## 8.4 64-Bit BCD Register Organization

The 64 bits shifted out of the No-Slot Clock represent 8 consecutive bytes in Binary Coded Decimal (BCD) format, transmitted Least Significant Bit (LSB) first within each byte:

| Byte Index | Bit Range | Register Function | BCD Range / Bit Definitions |
| :---: | :---: | :--- | :--- |
| **Byte 0** | Bits 0..7 | Hundredths & Tenths of Seconds | `00`–`99` BCD (Bit 0 = 0.01s, Bit 4 = 0.1s) |
| **Byte 1** | Bits 8..15 | Seconds | `00`–`59` BCD |
| **Byte 2** | Bits 16..23 | Minutes | `00`–`59` BCD |
| **Byte 3** | Bits 24..31 | Hours & Mode | Bit 7: $1 = 12\text{-hour mode}$ (Bit 5: AM/PM), $0 = 24\text{-hour mode}$; Bits 0..5: `00`–`23` or `01`–`12` BCD |
| **Byte 4** | Bits 32..39 | Day of Week | `01`–`07` BCD ($1 = \text{Sunday}$, $7 = \text{Saturday}$) |
| **Byte 5** | Bits 40..47 | Date (Day of Month) | `01`–`31` BCD |
| **Byte 6** | Bits 48..55 | Month | `01`–`12` BCD |
| **Byte 7** | Bits 56..63 | Year | `00`–`99` BCD (ProDOS 2000-compatible century windowing) |

---

## 8.5 One Clock, Held by Copper

Both clocks on the bus are views of one virtual clock in Copper (`rtc_test.c`), which the DS3231 leads.

- **Reading:** the CPU reads the first bit about 1 µs after the knock, far too soon to ask Copper over SPI, so the FPGA holds a copy (`OP_RTC_SYNC`, `0x25`), sent before the CPU leaves reset and then each second. The copy has no calendar and no default date, and no reset clears it.
- **Setting from the //e:** either clock can set it. The copy takes the new time at once and counts it in `rtc_wr_seq`, which telemetry carries with the time (bytes 54 to 63). Copper translates it, range-checks it, and at the next whole second writes the DS3231, because writing the seconds register restarts the chip's countdown and so lines its edges up with the hundredths the //e set. Each send carries the last sequence Copper saw, and the FPGA drops a send older than the //e's write.
- **Setting from elsewhere:** NTP, the web UI and the serial console write the DS3231, and the clock follows on its next seconds edge. They keep the 12-hour mode the //e chose.
- **Hundredths:** the DS3231 has none. Copper polls its seconds register every 10 ms and sends on the change, and the FPGA counts hundredths from there, so they are true to about 10 ms, and hold at `99` for the milliseconds before the next send.
- **12-hour mode:** kept in the DS3231's own mode bit, so it survives power-off as on the real chip. The slot-2 card always reads 24-hour, and a time set through it selects 24-hour.
- **No valid time:** with no DS3231, or its oscillator-stop flag set (first power-up, flat battery), both clocks read zeros rather than a made-up date. The chip still answers, as a real one with a flat battery does. The first time set from anywhere corrects both with no restart. With no DS3231 fitted, a time the //e sets runs in Copper until power-off.
- **If Copper stops,** the time stops.

---

## 8.6 Mutually Exclusive Clock Architecture & Profile Options

> **Hardware Architecture (Verified on Board, 2026-11-12):**
> To maintain strict hardware emulation fidelity and avoid conflicting clock drivers,
> Q2e supports **four strictly mutually exclusive clock modes** configured per profile:
> 1. `nsc` (the clock every shipped profile selects since 2026-11-18, decision 64)
> 2. `prodos_clk_patch` (the default when a profile omits `"clock"`)
> 3. `thunderclock`
> 4. `none` (or `no clock`)

### 1. `prodos_clk_patch` (default when `"clock"` is omitted)
- **Synthetic Driverless ProDOS RTC Bus Intercept (`a2_bus.v`):**
  - **Detection:** When the ProDOS kernel finishes its slot scan at boot and finds no slot clock card, it writes an `RTS` opcode (`$60`) to `$BF06`. The FPGA bus decode detects this access (`a_q == 16'hBF06 && !rd_q && d_in == 8'h60`) or a read of `$BF06`, asserting `prodos_detected`.
  - **Transparent Injection:** While `prodos_detected` is active and the battery/NTP RTC has synced, the FPGA intercepts reads of the ProDOS Global Page date/time registers (`$BF90`–`$BF93`) and drives the real-time converted ProDOS bitfields directly on `d_out`:
    - `$BF90`: `DATE_LO = {year_bin[6:0], mon_bin[3]}` (Year 0..99, Month bit 3)
    - `$BF91`: `DATE_HI = {mon_bin[2:0], day_bin[4:0]}` (Month bits 2..0, Day 1..31)
    - `$BF92`: `TIME_LO = {2'b00, min_bin[5:0]}` (Minute 0..59)
    - `$BF93`: `TIME_HI = {3'b000, hr_bin[4:0]}` (Hour 0..23)
  - **100% Out-of-the-Box Compatibility:** Every standard ProDOS disk (including stock `ProDOS_2_4_2.woz`) receives real-time timestamps in catalogs, file creations, and `-DATE` with zero driver installation on disk.
  - **Zero Slots Used:** Leaves all 7 peripheral slots available for other cards.
  - **Custom Driver Priority & Safety:** If a disk carries a custom clock driver that writes a `JMP` opcode (`$4C`) to `$BF06`, the auto-patch immediately disarms and allows the custom driver to govern the vector. Non-ProDOS OSes (DOS 3.3, CP/M, bare-metal games) never write `$60` to `$BF06`, keeping their RAM in `$BF00`–`$BFFF` completely untouched.

### 2. `nsc` (No-Slot Clock)
- **Authentic Dallas Semiconductor DS1216 / DS1315 SmartWatch Emulation (`nsc_clock.v`):**
  - Emulates the physical Dallas phantom socket under motherboard ROM ($C800–$DFFF / $E000–$FFFF).
  - Requires the authentic 64-bit address knock pattern to unlock the serial bitstream on D[0].
  - ProDOS does not detect NSC natively; it requires `NS.CLOCK.SYSTEM` driver on disk.
  - Software with built-in SmartWatch drivers (e.g. AppleWorks) communicates directly with the phantom socket.
  - **GEOS (Apple II v2.1)** does not use the ProDOS clock; it loads a GEOS clock driver chosen in `CONFIGURE`. Its `SMT NoSlot Clock` driver reads this clock and sets the GEOS time with no prompt (verified on the board, 2026-11-18, decision 64). Unlike the ThunderClock, the NSC has a year register, so GEOS shows the real year.

### 3. `thunderclock` (ThunderClock Plus)
- **Authentic Slot 2 Peripheral Card (`thunderclock.v`):**
  - Emulates the classic Thunderware ThunderClock Plus card in Slot 2.
  - Includes the NEC uPD1990C clock calendar chip and authentic 2 KB firmware ROM at `$C200`–`$C2FF` and `$C800`–`$CFFF`.
  - ProDOS slot scan natively detects the ThunderClock ID bytes (`$08`, `$28`, `$58`, `$70`) at `$C200`/`$C202`/`$C204`/`$C206` and auto-installs the built-in card driver at boot without disk drivers.
  - Occupies Slot 2.

### 4. `none` / `no clock`
- **Completely Unclocked System:**
  - Neither the ProDOS patch, Dallas NSC, nor ThunderClock is enabled in RTL.
  - ProDOS installs `$60` (`RTS`) at `$BF06` and leaves `$BF90`–`$BF93` unclocked (zeros).

---

## 8.7 Profile Configuration & Telemetry
In machine profile JSON files (`Machine/Profiles/*.json`), the clock is specified using the `"clock"` field:
```json
{
  "name": "core",
  "clock": "nsc",
  ...
}
```
Available values:
- `"nsc"` (all shipped profiles)
- `"prodos_clk_patch"` (default if omitted)
- `"thunderclock"`
- `"none"` (or `"no clock"`)

Mutual exclusivity is validated by `Tools/slot_profile.py` and enforced during synthesis by `Tools/apply_profile.py`. Active clock type is reported via `/api/profile` as `"motherboard": { "clock": "<type>" }`.
