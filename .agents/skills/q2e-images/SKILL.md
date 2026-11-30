---
name: q2e-images
description: >-
  Use before building, loading or flashing anything on the Quercetin 20K Rev 1 board, or when a test result
  looks wrong. Says which FPGA image (q2e, selftest, selftest_sig_gen, cpu_min) and which ESP32 firmware
  (normal or self-test) go with which job, and whether the CPU must be fitted.
---

# Choosing a Rev 1 image

**Read `Documents/Guides/PROGRAMMING.md` section 1.1 first.** It holds the job table, the commands and the failure
modes. Don't copy them here.

| Job | FPGA image | ESP32 firmware | CPU |
|---|---|---|---|
| Run the //e (by profile bundle) | `Release/Bundles/q2e_bundle_<profile>.zip` (flashed via `Tools/flash_bundle.py`) | bundled | Fitted |
| Run the //e (release, `rev1`) | `Release/q2e_2026-11-11.fs` | Normal | Fitted |
| Run the //e with the debugger (`rev1-developer`) | `q2e_developer` | `...-developer` | Fitted |
| Check hardware with Diagnostic Card | `q2e_diag.fs` (`diagnostic` profile) | Normal | Fitted |
| Check the whole board | `Release/SelfTest/selftest.fs` | `Release/SelfTest/selftest_esp32_merged.bin` | Fitted (or empty for clock/RAM bring-up) |
| Is the CPU running or frozen? | `Release/SelfTest/cpu_min.fs` | Normal | Fitted |
| Scope the CPU socket (`U11` fitted) | `Release/SelfTest/selftest_cpu_sig_gen.fs` | Either | **Removed (`U11` fitted OK)** |
| Scope the CPU socket + SRAM pads | `Release/SelfTest/selftest_sig_gen.fs` | Either | **Removed, `U11` empty** |

Before acting:

1. **Check the hardware state.** Never load `selftest_cpu_sig_gen` until the user confirms `U12` (CPU) is out, and never load `selftest_sig_gen` until the user confirms BOTH `U12` and `U11` (SRAM) are empty. Both drive CPU output pins and go to SRAM only, never flash.
2. **Change firmware with the image when the job needs it,** and tell the user what is on the board afterwards.
   The only valid pairs are `q2e` + Normal and `q2e_developer` + `...-developer`.
   A mismatch looks like a hardware fault, such as `selftest` stuck on `Waiting for Copper (ESP32)`.
3. **Judge hardware with the release `selftest` files,** not a fresh rebuild. An ESP32 restart reloads the FPGA
   from flash, so to test a q2e change through a real boot, use `--flash` (`PROGRAMMING.md` 1.1).
   Opening the serial port with RTS or DTR asserted restarts the ESP32, and an SRAM image is lost. For an
   SRAM-only test, every tool sets `dtr = rts = False` before `open()`, and no monitor or upload runs in between
   (the note in `PROGRAMMING.md` 1.1).
4. **On every //e boot test, read the disk lines in the ESP32 log,** not just the screen.

`CPU=RUNNING` in `status` only means RESB is high. If the CPU freeze ever returns (closed 2026-11-03), read
`Documents/Guides/CPU_FREEZE_HANDOFF.md`. This is Rev 1 only: don't apply it to the `rev2` branch.
