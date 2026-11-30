# 7. Gateware: Speaker & Soft Mockingboard

> Part of the Q2e PRD, see [index](00-index.md).


The Q2e architecture features a complete, broadcast-quality digital audio subsystem implemented in FPGA silicon. It synthesizes both the **cycle-accurate Apple //e motherboard speaker clicks (`$C030`)** and an authentic **Soft Mockingboard "C" stereo sound card** (dual 6522 VIAs + dual AY-3-8910-family PSGs; the real card carries AY-3-8913s), mixing all 7 sound channels in real time into a pristine **48.000 kHz 16-bit stereo L-PCM audio stream** embedded into the HDMI output and sent to the PCM5102A DAC.

```
+-----------------------------------------------------------------------------------------------------------------------+
|                                        FPGA INTEGRATED AUDIO SUBSYSTEM                                                |
|                                                                                                                       |
|  +-------------------------------------------------------------+                                                      |
|  |                 W65C02S PHYSICAL CPU BUS                    |                                                      |
|  |             (A[15:0], D[7:0], R/W, PHI2, IRQB)              |                                                      |
|  +--------------+-------------------------------+--------------+                                                      |
|                 |                               |                                                                     |
|                 | $C030 Pulse                   | $C400-$C4FF Decode (Slot 4)                                         |
|                 v                               v                                                                     |
|  +-----------------------------+ +---------------------------------------------------------------+                    |
|  |   MOTHERBOARD SPEAKER       | |               SOFT MOCKINGBOARD SOUND CARD                    |                    |
|  | - Cycle-Accurate $C030 Latch| |                                                               |                    |
|  | - Analog RC Cone Step Filter| |   +-----------------------------+   +---------------------+   |                    |
|  +--------------+--------------+ |   |      DUAL 6522 VIAs         |   |    DUAL AY-3-8910   |   |                    |
|                 |                |   | VIA 1 ($C400..$C40F): Left  |-->| PSG 1: 3x Tones,    |   |                    |
|                 |                |   | VIA 2 ($C480..$C48F): Right |--| | Noise, Envelope   |   |                    |
|                 |                |   | Timers 1/2 --> CPU IRQB     |   | PSG 2: 3x Tones,    |   |                    |
|                 |                |   +-----------------------------+   | Noise, Envelope     |   |                    |
|                 |                |                                     +----------+----------+   |                    |
|                 |                +------------------------------------------------|--------------+                    |
|                 |                                                                 |                                   |
|                 | Speaker to L+R                       Left(PSG1+Spkr)            | Right(PSG2+Spkr)                  |
|                 +-----------------------+                       |                 |                                   |
|                                         v                       v                 v                                   |
|                               +---------------------------------------------------------+                             |
|                               |            48 kHz STEREO DIGITAL AUDIO MIXER            |                             |
|                               | - Left Channel:  PSG1_Voice + Speaker_Voice             |                             |
|                               | - Right Channel: PSG2_Voice + Speaker_Voice             |                             |
|                               | - DC High-Pass (20 Hz), 21-Sample Average to 48 kHz     |                             |
|                               | - Fixed Gains; Volumes Not Wired Yet (7.3)          |                             |
|                               +----------------------------+----------------------------+                             |
|                                                            |                                                          |
|                                                            | 48 kHz 16-Bit Stereo L-PCM                               |
|                                                            v                                                          |
|                               +---------------------------------------------------------+                             |
|                               |       HDMI AUDIO DATA-ISLAND PACKETIZER (VIC 2)         |                             |
|                               | - 48 kHz Regeneration (N=6144, CTS=27000)               |                             |
|                               | - Audio Sample Packets (Type 0x02) & InfoFrames         |                             |
|                               +----------------------------+----------------------------+                             |
|                                                            |                                                          |
|                                                            v                                                          |
|                                              [ HDMI Type-A Output Port ]                                              |
+-----------------------------------------------------------------------------------------------------------------------+
```

---

## 7.1 Motherboard 1-Bit Speaker Engine (`$C030`)

1. **Cycle-Accurate Address Decoding:**
   - Any CPU read or write access to `$C030` (Apple //e `SPKR` soft-switch) pulses an internal edge trigger.
   - Each access toggles an internal 1-bit flip-flop (`spkr_state <= ~spkr_state`).
2. **Acoustic Cone RC Decay Modeling:**
   - Raw digital square steps sound unpleasantly harsh and introduce unwanted DC offsets if left high.
   - An onboard single-pole digital IIR filter ($f_c \approx 5.1\text{ kHz}$) simulates the physical velocity, mechanical cone inertia, and magnetic coil settling time of the vintage $2.25"$ magnetic speaker:
     $$y[n] = y[n-1] + \lambda \cdot (x[n] - y[n-1])$$
     Where $\lambda = 2^{-5} = 0.03125$, smoothly shaping square steps into authentic analog clicks, chirps, and PWM engine sounds.
3. **Spatial Center Panning:**
   - Rendered equally at $50\%$ amplitude into both Left and Right mixer channels to place system clicks, beeps, and motor sounds dead-center in the stereo soundstage.

---

## 7.2 Soft Mockingboard Architecture (Dual 6522 VIA + Dual AY-3-8910)

The Soft Mockingboard gateware emulates the Sweet Micro Systems Mockingboard "C" (2× 6522, 2× AY-3-8913 — the RTL models the 8910-family register behaviour — 2× SSI-263) plus the 1982 Sound/Speech I **Votrax SC-01** on VIA 1 (`$C400`) Port B + `CB2`/`CB1`: 6 square-wave voices, 2 noise generators, 2 envelope shapers, two SSI-263 speech chip sockets, and one Votrax SC-01 speech synthesizer. A 2026-11 fidelity review against the real card is summarised in 7.7.

### 0. The Card: Two AY-3-8913, Two 6522, Two SSI-263, and Votrax SC-01

There is one card model, the Mockingboard "C" slot card (Apple II, II+ and //e). There is no model selector; the machine profile (`Machine/Profiles/*.json`) decides whether the card is fitted and in which slot, 4 by default. Other cards are not emulated: the "4c" plugs into an Apple IIc serial port and is not software compatible with the slot cards; Phasor is an open question (18.3). That //c model is the **Mockingboard D**, an external box, and it is the only member of the family with firmware — a 2 KB ROM inside the box, which is not a slot option ROM and is not a build input (`Machine/ROMs/README.md`). The slot cards carry no ROM at all: software finds them by timing the 6522's `T1` counter, so there is nothing to dump and nothing for the Q2e ROM set to carry.

- **Speech chips:** memory mapped, not behind a VIA port: a write with A6 set reaches chip 0, with A5 set chip 1 (A2:0 pick one of the five registers: duration/phoneme, inflection, rate, control/articulation/amplitude, filter frequency; regs 4-7 alias the filter). Reads never see them. Each A/!R line drives a 6522 `CA1`: chip 0 VIA 2, chip 1 VIA 1. Handshake and timing follow the SSI-263A data sheet, which AppleWin also matches: DR1:DR0 = reg 0 bits 7:6 (MAME's bits 6:5 are wrong), RATE = reg 2 bits 7:4, frame = 4096 × (16−RATE) / XCK (4.005 ms per rate unit at 1.0227 MHz; the RTL counts 4095 clocks, 0.02 % short), phoneme = frame × (4−DUR). The phoneme repeats until replaced, A/!R asserts at each completion while enabled, is released by a write to regs 0-2 or CTL=1, and the interrupt enable only changes on a CTL 1→0 (DR = 00 there disables A/!R only). Audio is the formant model below; what it leaves out is listed there and tracked in O14.
- **Speech output (2026-11-11):** the chip's own phoneme ROM drives the voice. `src/mockingboard.v`'s `ssi263` reads all 64 phonemes x 29 bits (formant codes F1/F2/F3, separate voice and fricative amplitudes, voiced/fricative flags), which were read off the SSI-263P die at Visual6502.org and are vendored in `src/ssi263_rom_bits.csv` from tgeczy/ssi263-speech (MIT); `Code/RTL/tools/gen_ssi263_table.py` decodes them into the generated `src/ssi263_phonemes.vh`, using Casso's SC-01A capacitor fit for the code-to-hertz scale. Pitch is the datasheet law, `XCK / (8 * (4096 - I))`, with the 12-bit inflection value scattered over regs 1 and 2, as the chip has it. The engine is three one-pole sections at a 48.7 kHz sample tick with a pulse/noise excitation, the fricative branch entering after F1, and one multiplier per chip sequenced over the 21 clocks a sample has; CTL and the amplitude register gate the output, which mixes equally into both channels. It is not the chip's five-pole switched-capacitor ladder, so real resonators with measured bandwidths and (failing that) AppleWin's recorded phonemes remain the exact-timbre upgrades; the phoneme timing, amplitudes and codes are the chip's own. On the real card the speech chip's reset pin is not connected, so speech survives CTRL+RESET.
- **Speech: data-sheet behaviour not modelled (O14).**
  - **Filter frequency (reg 4, aliased at 4-7):** sets the vocal-tract filter clock, XCK / (2 × (256−FF)), typically about 20 kHz, and with it every formant (the data sheet's bass/baritone voices). The formant tables are fixed, so the register does not move the voice. Only FF = `$FF`, the power-on value, is modelled: it puts the filter clock at XCK / 2 and the formants out of the audio band, so the chip is silent until software writes another value (as AppleWin).
  - **Articulation T2:T0 (reg 3 bits 6:4) and the amplitude glide:** the chip moves linearly from one phoneme's formants and amplitude to the next at these rates. The RTL switches at once.
  - **Inflection:** pitch uses only I11:I7, so 32 steps up to 400 Hz; the chip uses all 12 bits. Transitioned inflection (DR = 11 at CTL 1→0, the data sheet's "most commonly used mode": I10:I6 a target pitch, I5:I3 its rate) is not modelled.
  - **Frame-timing mode** (DR = 01 at CTL 1→0) should request data at the end of every frame. The RTL still multiplies by (4−DUR), so A/!R comes 3× late in that mode.
  - **Output routing:** the RTL mixes both chips into both channels. The Arnold clone schematic sends each chip's AOUT to one channel; check against an original card before changing it (O19).
  - **Level:** `tb_audio` measures phoneme A at amplitude 15 peaking at 3600 of 32767. The speech-to-AY balance of a real card is unmeasured.
- **Votrax SC-01 (Sound/Speech I, 2026-11-14):** wired to VIA 1 (`$C400`) Port B (`di[5:0]` phoneme, `di[7:6]` inflection) with `CB2` write strobe (`pcr[7:5]` = `100`/`101` on `ORB` write) and `CB1` `A/!R` handshake (rising edge sets `IFR` bit 4). Implemented in `src/mockingboard.v` (`votrax_sc01`) as a MAME-exact (`votrax.cpp`) cascaded vocal-tract model clocked at `~745 kHz` (`CLK_DIV = 2768`, `114.545 MHz / 2768 = 41.382 kHz` sample rate = `744.877 kHz / 18`): authentic 64-entry `sc01_rom`, 9-step glottal pulse LUT (`pitch >= 72` silence), `0xE0 ^ (inf << 5) ^ (filt_f1 << 1)` pitch counter, 208 Hz / 625 Hz parameter interpolation, and `F1 → F2v + (FN → F2n) → F3 → F4 → closure → FX` filter chain using a single time-multiplexed `25×18` signed DSP MAC (`s(5.18)` state, `s(2.15)` coefficients) and two `512 × 36` BSRAMs (`f2v_ram`, `f2n_ram`). Mixed equally into both channels. Port B is shared with PSG 1's `BC1`/`BDIR`/`/RESET`, so while `CB2` is in a strobe mode the PSG keeps the control lines it last saw (as AppleWin's `WriteToORB`): a phoneme write does not reset or strobe the left PSG. The SC-01 reads the port pins, so `DDRB` applies and an input bit reads high. `tb_audio` runs one phoneme through the strobe, the audio and the `CB1` interrupt.
- **Channels:** PSG 1 is left and PSG 2 is right.
- **Cost:** see the build report; the sample bank will need a small BRAM cache.

### 1. Slot Address Mapping & Compatibility Mirrors:
- **Slot:** **Slot 4** by default (matching $>95\%$ of vintage Apple II game titles); a machine profile can fit the card in any slot at build time. The addresses below are for slot 4.
- **Names:** this chapter numbers the chips from 1, as the card's manual does; the RTL instances count from 0 (`u_via0`/`u_ay0` are VIA 1 / PSG 1).
- **Address decode, as on the card:** A7 selects the VIA, A3:0 its register, and A6:4 are ignored, so each VIA mirrors through its half page:
  - **VIA 1 (Left Channel / Voices A, B, C):** `$C400`-`$C47F`, normally used at `$C400`-`$C40F`.
  - **VIA 2 (Right Channel / Voices D, E, F):** `$C480`-`$C4FF`, normally used at `$C480`-`$C48F`.
  - A write in the speech ranges reaches the VIA as well as the speech chip. The speech write strobes carry no A7 qualifier, so a write at `$CnC0`-style addresses in the VIA 2 half page hits VIA 2 *and* speech chip 0 (as AppleWin models), and a write with A6 and A5 both set reaches both speech chips at once — the card's "sing harmony with itself" configuration.

### 2. Dual 6522 Versatile Interface Adapters (VIAs):
Each soft 6522 VIA implements full cycle-accurate internal logic:

| Register Offset | Register Name | Description & Functional Role |
| :---: | :--- | :--- |
| **`$0`** | `ORB` / `IRB` | Port B Output / Input Register (`BC1` bit 0, `BDIR` bit 1, PSG `/RESET` bit 2) |
| **`$1`** | `ORA` / `IRA` | Port A Output / Input Register (Bidirectional 8-bit data/address bus to AY-3-8910) |
| **`$2`** | `DDRB` | Data Direction Register B |
| **`$3`** | `DDRA` | Data Direction Register A |
| **`$4` / `$5`** | `T1C-L` / `T1C-H` | Timer 1 Low/High Counter (16-bit countdown register) |
| **`$6` / `$7`** | `T1L-L` / `T1L-H` | Timer 1 Low/High Latches (reloads Timer 1 in free-running continuous interrupt mode) |
| **`$8` / `$9`** | `T2C-L` / `T2C-H` | Timer 2 Low/High Counter |
| **`$A`** | `SR` | Shift Register |
| **`$B`** | `ACR` | Auxiliary Control Register (Timer 1 free-running mode bit 6, Timer 2 control bit 5) |
| **`$C`** | `PCR` | Peripheral Control Register (Handshake and strobe control) |
| **`$D`** | `IFR` | Interrupt Flag Register (Bit 7: Active IRQ flag, Bit 6: Timer 1 timeout flag) |
| **`$E`** | `IER` | Interrupt Enable Register (Enables Timer 1/2 to assert the `/IRQ` pin) |
| **`$F`** | `ORA_NO_HS` | Port A Register without handshake strobe |

Not implemented on the soft VIA: the shift register (`$A`), PB7/T1 output (ACR bit 7), CA2 strobe, VIA 2 `CB1`/`CB2`, and T2 counting PB6 (ACR bit 5). VIA 1 (`$C400`) `CB1` and `CB2` *are* wired to the Votrax SC-01 (`A/!R` and strobe). No Mockingboard software failure has ever been traced to the remaining unwired pins (O19).

A read or a write of reg 1 (ORA) clears the CA1 flag, as the Rockwell R6522 data sheet says (MAME agrees; AppleWin clears on neither); reg `$F` clears nothing. Where the soft VIA still differs from the data sheet (O19):
- **One-shot T1 after time-out.** The data sheet says the counter "will continue to decrement" from `$FFFF`. The RTL reloads from the latch, as AppleWin does.
- **RESET and SR.** The data sheet keeps the T1/T2 latches and counters and the shift register through RES. The RTL keeps the timers and clears SR (no card function uses SR).

### 3. Hardware Interrupt Synchronization (`IRQB`):
- Games like *Ultima IV*, *Ultima V*, *Skyfox*, *The Bard's Tale*, and *Music Construction Set* configure 6522 Timer 1 into **free-running mode** ($ACR = \$40$), generating periodic 60 Hz or 120 Hz interrupts.
- When Timer 1 reaches zero, bit 6 of `IFR` is set. If bit 6 of `IER` is enabled, the VIA pulls down the active-low `IRQB` net to the physical W65C02S CPU.
- The CPU jumps to the music sequencer interrupt service routine, updates the PSG frequency registers, and reads `T1C-L` (which automatically clears the interrupt flag) before returning (`RTI`), executing polyphonic music with zero CPU lag!
4. **Timing the software measures:** the timers count PHI2, one tick per CPU cycle at 1 MHz machine speed, so detection works exactly as on the card: software times the delta between two `T1C-L` reads across a known code sequence (6 cycles on the //e; benched `delta == 6`) and free-runs T1 at 50-60 Hz (benched IRQ period 1001 ±1 cycle over 20 ms). In turbo the `$C4xx` accesses keep the 1 MHz cycle shape and the timers stay on the 1.0227 MHz PSG clock so music keeps its tempo — a deliberate deviation from a real accelerated //e (`a2_bus.v`).

### 4. Dual AY-3-8910 / YM2149 Sound Synthesizers:
- **PSG Bus Handshake Interface:** Driven by VIA Port A (`PA[7:0]`) and Port B (`PB[1:0]`):
  - `BDIR=0, BC1=0`: **Inactive** (Bus High-Z).
  - `BDIR=0, BC1=1`: **Read PSG Register** (`PA[7:0]` driven by active PSG register).
  - `BDIR=1, BC1=0`: **Write PSG Register** (Selected register loaded from `PA[7:0]`).
  - `BDIR=1, BC1=1`: **Latch Address** (`PA[3:0]` selects active PSG internal register R0–R15).
- **Voice Capabilities per PSG (Total 6 Channels across both chips):**
  - **Tone Generators (3 Channels: A, B, C):** $f = CLOCK/(16 \times TP)$, TP = 0 ≡ 1: the 12-bit period is a compare value on an up-counter, so the half-period is 16·TP sound clocks (benched: TP 100/1/0 → 800/8/8). CLOCK is exactly PHI0's rate, 14.31818 MHz / 14 = 1.022727 MHz, in every machine speed — the card ties the AY clock pin to the CPU clock (the Arnold clone schematic puts the AY `CLOCK`, the SSI-263 `XCK` and the 6522 `PHI2` all on the buffered Apple phase clock). Frequency range about 15.6 Hz to 63.8 kHz.
  - **Noise Generator:** 5-bit period divider at clock / 16 driving a 17-bit LFSR (feedback from bits 0 and 3). NP = 0 ≡ 1; the "NP+1" reading is unverified on real silicon (O19).
  - **Hardware Envelope Generator:** 16-bit period counter at clock / 16, 16 steps, all 16 shape codes; any write to R13 retriggers. Shapes 9/15 hold at minimum (the common "hold at peak" claim is wrong). The RTL clamps envelope period E = 0 to E = 1; MAME models E = 0 as half of E = 1 — unmeasured on real silicon (O19).
  - **DAC Transfer Curve:**
    The measured AY-3-8910 resistor ladder (Westcott's comp.sys.sinclair table, in MAME `ay8910.cpp`): the output pin idles at 1.147 V and each level adds V(level) − V(0) into RL = 2 kΩ, normalized here so level 15 peaks at 8192:
    ```
    Level:     0     1     2     3     4     5     6     7     8     9    10    11    12    13    14    15
    Amp:       0    86   126   177   257   377   520   869  1080  1772  2435  3201  4202  5219  6706  8192
    ```
    The steps are the real non-uniform ones — tiny at the bottom (~15 codes, where the ladder moves only millivolts) and ~1000 at the top — which is what fixed-volume sample-playback players (the register-volume trick) depend on for their timbre.
  - **Stereo Spatial Separation:**
    - **Left Channel (PSG 1):** $\text{Voice}_A + \text{Voice}_B + \text{Voice}_C$
    - **Right Channel (PSG 2):** $\text{Voice}_D + \text{Voice}_E + \text{Voice}_F$

---

## 7.3 Digital Mixer

1. **Mix, at the sound clock (exactly 1.0227 MHz, 7.2.4):** Left = PSG 1 + speaker; Right = PSG 2 + speaker. Three voices peak at 24576 and the speaker at 8191, so music plus speaker fits 16 bits. The speech chips and the Disk II drive sound add to both channels on top of that: the Mockingboard output saturates at 16 bits and the mixer saturates again at the 48 kHz output. The mixer's internal sum is 17 bits and its 21-sample accumulator 21, which a full-scale speech peak over full-scale music and disk sound could wrap; no program material gets there, and widening it cost the `clk_bus` timing margin when tried (2026-11-15).
2. **DC:** a 20 Hz high-pass on each channel, as the real outputs are AC coupled. A speaker left high, or a voice at a fixed level, settles to silence.
3. **To 48 kHz:** each output sample is the average of 21 sound clocks, so tones above 24 kHz do not alias.
4. **Volume (not wired yet):** master, music and speaker volumes need settings registers of their own (chapter 12, `0x10`-`0x13`); the OSD that was to expose them is a non-goal (19.2 item 10). The gains are fixed; `SPKR_AMP` in `src/audio_mix.v` sets the speaker balance.

---

## 7.4 HDMI TMDS Audio Data Island Packetization

1. **Exact 48 kHz Strobe Division:**
   - Derived directly from the module's 27.000 MHz fundamental HDMI oscillator.
   - Division ratio: $27.000\text{ MHz} / 48\text{ kHz} = 562.5$ clock cycles.
   - Implemented via a dual-modulus counter alternating between 562 and 563 clock cycles.
2. **Audio Clock Regeneration:**
   - HDMI audio clock regeneration packets carry exact integer parameters:
     $$N = 6144, \quad CTS = 27000$$
     $$f_{\text{audio}} = 27.000\text{ MHz} \times \frac{6144}{128 \times 27000} = 48.000\text{ kHz}$$
   - This exact integer ratio guarantees zero phase slip, zero clock jitter, and rock-solid audio synchronization across all HDMI televisions and AV receivers.
3. **Data Island Transmission:**
   - 16-bit stereo PCM audio samples are transmitted in 32-bit data island packets during horizontal and vertical video blanking intervals:
     - **Audio Sample Packet (Packet Type `0x02`):** Carries up to 4 audio subpackets with sample validity and parity bits.
     - **Audio InfoFrame (Packet Type `0x84`):** CEA-861-D packet declaring 2-channel L-PCM, 48 kHz sampling frequency, 16-bit word length.

---

## 7.5 User Controls & Soft Mockingboard Configuration

1. **Web Management Controls (not wired yet):** the following were specified for the OSD, which is a non-goal (19.2 item 10), so they are Web UI settings only and are not implemented in Rev 1:
   - **Master Volume:** 16-step linear slider ($0\%$ to $100\%$, with Mute).
   - **Mockingboard Music Volume:** Independent attenuation slider ($0\%$ to $100\%$).
   - **Motherboard Speaker Volume:** Independent attenuation slider ($0\%$ to $100\%$).
   - **Soft Mockingboard Enable / Slot Selector:** not a run-time control. The machine profile fits the card and picks its slot when the bitstream is built.
2. **Conflict-Free Peripheral Architecture:**
   - Classic Apple II titles hardcode Slot 4 for Mockingboard sound.
   - By adopting the **Dallas DS1216/DS1315 No-Slot Clock (§8)** residing transparently in motherboard ROM space (the NSC ROM window, 8.2), the RTC consumes **zero expansion slots**.
   - Slot 4 is dedicated 100% to the Soft Mockingboard, while Slot 1 remains completely unencumbered for physical Gold Wings and external expansions.

---

## 7.6 Dual Output: HDMI + PCM5102A I²S Line-Out

The 48 kHz / 16-bit stereo mixer output feeds **two sinks simultaneously**:

1. **HDMI audio data islands** (§7.4), unchanged. HDMI video and audio remain active exactly as before.
2. **A 3-wire I²S transmitter** → PCM5102APWR (`U19`, §3.5) → twin 2-pin SH1.0 speaker line-out (`J12`/`J13`).

- Both outputs carry the same stereo samples and the same volume settings. There is no output switching or muting: both are always active. The PAM8403 module provides the speaker drive; `J12` is a line-level output only.
- **I²S format:** standard I²S, 16-bit, MSB-first, one-BCLK data delay. `LRCK` = 48.000 kHz, `BCLK` = 64 × 48 kHz = 3.072 MHz.
- **No MCLK:** the PCM5102A `SCK` pin is tied low; its internal PLL derives the system clock from `BCLK`.
- **Pins:** `I2S_BCK` = SO-DIMM 51 (`P11`), `I2S_LRCK` = 57 (`R11`), `I2S_DIN` = 53 (`T11`), each with a 22 Ω series resistor at J6 (PRD 4.1.5).
- **Gateware:** `i2s_tx` in `src/audio_mix.v`.
- **Clock generation:** the 6.144 MHz BCLK half-period comes from the 27.000 MHz HDMI clock with a fractional divider (x256 / 1125), which also makes the 48 kHz strobe, so HDMI and I2S share it. Edge jitter is 37 ns; verify on the bench. If it is unacceptable, fit a 12.288 MHz oscillator (/4 = BCLK, /256 = LRCK).
- **Verification:** both outputs must work at the same time; HDMI must remain clean while the I²S bus is active (PRD 15).

---

## 7.7 Fidelity Against the Real Card (2026-11 review)

A research pass over the real Mockingboard C, the chip behaviour (AppleWin and MAME sources, datasheets) and this gateware.

1. **Exact where software measures (bench-verified).** Slot decode with the card's aliasing; speech writes pass through to the VIA; each speech A/!R on the opposite VIA's `CA1`; both VIAs wired-OR into the CPU IRQ; T1 period N+2 (benched 1001 ±1 cycles); detection delta == 6; the AY INACTIVE-state rule (AppleWin GH#320); the register-latch nibble; all 16 envelope shapes; the SSI A/!R handshake and phoneme timing ((16−RATE)·4095·(4−DUR) clocks). Mockingboard software detects the card by timing rather than an ID register, so these carry compatibility on their own.
2. **Fixed 2026-11-07** (benched in `tb_audio`, decision 34): the AY DAC is the measured Westcott ladder, the PSG clock is exactly PHI0's 1.0227 MHz in every machine speed, and SSI-263 phonemes run at the real RATE/DUR length. The same change stopped ORA writes clearing the VIA CA1 flag; the R6522 data sheet says a write does clear it, so decision 44 restored it. **Fixed 2026-11-11:** the SSI-263 makes sound, driven by the chip's own phoneme ROM (three one-pole formant sections, pulse/noise source, amplitude/CTL gating), mixed equally into both channels. It is not the chip's five-pole filter and leaves out the filter-frequency register, the articulation and amplitude glides, transitioned inflection and frame-timing mode (7.2.0, O14). Still simplified: the mixer is digital where the card mixes in analog; the envelope uses the fixed-level table (MAME keeps a separate envelope table whose full scale differs slightly).
3. **Open on real silicon (O19).** The RTL deviates from the R6522 data sheet on one-shot T1 reload (7.2.2); 6522 timers through RESET (the RTL's choice is detection-critical); the shift-register/PB7/strobe "unwired" claim; whether each SSI-263 feeds one channel (clone schematic) or both (RTL); NP = 0 ≡ 1 vs NP+1; envelope period E = 0. The AY/SSI clock is settled: the clone schematic wires both to the Apple phase clock.
4. **Acceptance suite.** Run Tom Charlesworth's **mb-audit** diagnostic disk and AppleWin's `mbtest.po` / `mbtest-poll.po` regression disks on the FPGA and a real card in parallel; French Touch's **Pure Noise** as the six-channel music workload; settle the audio items (ladder curve, clock, noise spectrum) by diffing captured audio, the method AppleWin itself used.

