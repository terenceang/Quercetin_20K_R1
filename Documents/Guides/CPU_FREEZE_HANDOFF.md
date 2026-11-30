# Rev1 CPU freeze: notes (2026-11-02)

**Closed 2026-11-03: not seen since the reflow.** Kept for if it returns; suspect the other hand-soldered
`J6` joints first. The physical W65C02S intermittently stopped responding on the Rev1
board. On 2026-11-02 the sig-gen build showed no signal on RESB. The owner reflowed RESB at the hand-soldered
SOM socket `J6` (pin 34 per the schematic), and the signal came back. Anything below marked "untested" is as
it was on 2026-11-02; this note hasn't been rechecked.

Likely mechanism: with that joint open, `R31` (10 kΩ to GND) holds RESB low, so the CPU stays in reset
whatever the FPGA drives. The FPGA only reads back its own output, so internal readings look fine. RESB was
not measured during a freeze with a CPU fitted. Rev 2 moves to a board-to-board connector assembled at the
factory.

**Scope: this work is for Rev 1 only.** Rev 2 will change significantly, so do not carry these changes
over as they stand. Take the lessons from Rev 1 into the Rev 2 design instead.

## Symptom

- HDMI showed a screen of `@`, as text RAM stayed `$00`. Since the boot splash (PRD 17.2 decision 30), a CPU
  that does not start leaves the splash on screen instead.
- `status` still says `CPU=RUNNING`. That only means RESB is high, so do not trust it.
- The address bus sits on one value, with no reset vector fetch and no SYNC.
- Clean resets do not wake it, however long or well aligned. FPGA reloads sometimes do.

## Evidence

| Observation | What it shows |
|---|---|
| After the reflow: every `J6` CPU and SRAM line present on the sig-gen build (owner's check) | RESB was the only dead line found |
| After the reflow: `cpu_min` running in 6 of 6 reads, 12 of 12 reloads (6 over `cpu_min`, 6 over q2e) and 70 of 70 reads in a 15-minute soak | Reloads over q2e froze 4 of 6 before the reflow. Small samples |
| After the reflow: q2e reached `]` on 10 of 10 cold boots (owner's count); S6D1 `DOS33.woz` autobooted to the DOS 3.3 title screen after `reset`, head moved to track 6 | The //e boots on real power-ons and from disk |
| After the reflow: a later cold boot reached Total Replay from S7D1, CPU running at 38 s | The //e runs on a real power-on with heavy language card and aux use |
| Before the reflow: a full power cycle still gave `no reset vector fetch`, every other self-test row passing | Not a CPU state that power removal clears |
| Before the reflow: machine clock from 27 MHz (114.75 MHz) did not wake a frozen CPU | Not the 14 MHz clock source |
| Released self-test passed (12 PASS, 0 FAIL), later failed `no reset vector fetch`, same image | The CPU's state changed; the image did not |
| The owner saw the self-test pass with no power cycle | Not a latch-up that only power removal clears |
| `cpu_min` ran the CPU, then froze with the same bitstream | Not a fault in one image's logic |
| q2e, with Mockingboard, reached `Apple //e` and `]` several times with no power cycle | The image can boot |
| The previous commit (15619b5) also failed when loaded to SRAM | Possibly not new with Mockingboard; the CPU may already have been frozen |
| RDY, BE, IRQB, NMIB read as real inputs under `cpu_min`: high, never seen low | Not those pins, at the FPGA side |
| Frozen CPU ignored 3 s RESB low with no clock, then 3 s with clock, then release on a PHI2 falling edge | A delayed boot or aligned release does not wake it |
| Radio off (`-DQ2E_RADIO_OFF`) and radio on: both frozen | Inconclusive, as the CPU was frozen before the test. ESP32 is on its own rail (`+3V3_ESP`, AMS1117); the CPU is on `+3V3_FPGA` (SOM buck) |

Freeze counts by load order are small samples, and were read before the reader was fixed:
`cpu_min` over `cpu_min` 0 of 6, then `cpu_min` over q2e 4 of 6. A later stretch with no q2e loaded
also froze (`$004E` to `$7E97`), so q2e is probably not the only trigger.

Readings under `cpu_min` come from inside the FPGA and cannot show a signal failing to arrive. Use the
sig-gen build and a scope for that.

## If it freezes again

Other `J6` joints were hand-soldered the same way, and the RESB joint itself passed on 2026-10-31 before
failing. Check RESB at `TP17` first, then the `J6` side of `R29` (RESB path: ball P16, `J6` pin 34, `R29` 1 kΩ,
then `TP17`, `R31`, CPU socket pin 44). Then consider:

1. A glitch while the FPGA reloads: PHI2 has only a 22 Ω series resistor and no pull resistor listed
   in the PRD, and `+3V3_FPGA` is shared with the FPGA.
2. Something q2e does at start-up or at the pins. No bus contention was found by reading the code.

## Next steps

1. Run `cpu_min`, press or flex around the SOM socket, then the CPU socket, and watch the counters. No flex
   result has been recorded yet.

Once the CPU is reliable, test:

- No drives falling to `]`, and a missing `A2CONFIG.TXT`, as the file has always existed so far. S7 first is confirmed.
- Mockingboard and beeper on HDMI and the PCM5102, by ear. HDMI audio with the new mix is not simulated.

## Tools

Which image and firmware for which job: `PROGRAMMING.md` section 1.1.

```powershell
# Build (bitstream in Code/RTL/impl/pnr/)
powershell -File Code/RTL/tools/build.ps1 -Top cpu_min
# Load to SRAM over the ESP32 (JP1 on 1-2); add --flash to write flash
python Tools/fpga_sram_load.py Code/RTL/impl/pnr/cpu_min.fs COM49
# Running or frozen, from two reads. Needs the normal firmware. Close other COM49 users first
python Code/RTL/tools/cpu_min_read.py
```

- Serial console at 115200 on COM49: `status`, `capture`, `disks`, `reset`, `ctrlreset`,
  `mount s6d1 DOS33.woz`, `unmount s6d1`. **Open the port with DTR and RTS off**, or it resets the ESP32.
- **Check the disk lines in the boot log on every boot test** (`a2_disk: Mounting A2 drives`), then `disks`.
- Self-test: flash `Release/selftest_fpga_2026-11-01.fs` and `Release/selftest_esp32_merged_2026-11-01.bin`
  (Release/README.md). The CPU test runs once per FPGA configure, so repeat readings may be one result.
  The normal firmware cannot read self-test results.
- Restore firmware: `pio run -e esp32-s3-wroom-1-n16r8 -t upload --upload-port COM49` in `Code/Firmware`.
- An ESP32 reset seemed to reload the FPGA from flash in some runs and not in another. Not settled.
- Do not use the board's `192.168.20.208` HTTP result as a check from the dev PC: it returned nothing
  even with Wi-Fi joined.

## Known gaps in the q2e image (true whatever the freeze turns out to be)

- No simulation starts a real CPU: `tb_boot` uses a soft 65C02 with a simple reset.
- `q2e.sdc` has no input or output delays for the CPU pins, so "timing met" says nothing about the real bus.
- `q2e.sdc` false-paths `cnt_*`, `half_*`, `phi2_*`, `a_q_*`, and `cnt` changes every tick. With those removed,
  `clk_bus` reaches 110 MHz against the 114.55 MHz required (62 endpoints fail), and `ddr_x1` 97 MHz against
  99.6 MHz. Not sorted into real and harmless paths; the previous commit was not measured the same way.
- RESB releases on a timer, not on Copper's command as PRD FR1.2 requires.
- `CPU=RUNNING` should report CPU activity, not RESB.
- Empty slots and unclaimed `$C0xx` read the HDMI scanner's last byte, not the Apple raster's, so software that syncs to the beam by reading the bus won't work (`apple2e_TP20K` reads at the raster address).
- `via6522`: check for the IFR race fixed in `apple2e_TP20K` commit 52ae034.
- Nothing re-uploads disks after the FPGA reconfigures.
- `Code/RTL/README.md` programmer commands are wrong: `--run 1` is Reprogram and does not write flash, and
  `--fs-file`, `--cable 0` and `FPGA.fs` are wrong too. Use run 36/37 (exFlash through GAO-Bridge) with
  `--fsFile --spiaddr --cable-index 1 --channel 0`.

## State at handoff

- SOM flash: q2e. ESP32: normal firmware, radio on. CPU fitted.
- `A2CONFIG.TXT`: S6D1 `DOS33.woz` only. It first held `S6D1=/sdcard/Disks/DOS33.woz`, `S7D1=/sdcard/Disks/TotalReplay.hdv`.
- Simulations that passed before the Mockingboard commit: `tb_audio`, `tb_mockingboard`, `tb_keyboard`,
  `tb_boot`, `tb_prodos_hd`, `tb_disk2`. `tb_full_system` and the self-test benches were not rerun.
- q2e build: 8217 LUT (40%), `clk_bus` 114.9 MHz with the false paths in place. Baseline was 6705 LUT, 131.7 MHz.
