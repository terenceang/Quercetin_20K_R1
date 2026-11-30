# Post-Mortem: ProDOS HD `$C0F0` Stray-Write SD Corruption Bug (`prodos_hd.v`)

- **Date:** 2026-11-27
- **Component:** Silicon (FPGA RTL) — [`Code/RTL/src/prodos_hd.v`](../../Code/RTL/src/prodos_hd.v)
- **Severity:** **Critical (Silent SD-Card Data Corruption)**
- **Discovered During:** Full 425-entry Total Replay v6.1 Mega-Attract soak test (`#54 TU` — *Tharolian Tunnels*)
- **Status:** **Fixed in `prodos_hd.v` and verified on hardware**

---

## 1. Summary

During Total Replay v6.1 Mega-Attract mode on Quercetin //e 20K Rev 1, `#54 TU` (*Tharolian Tunnels*) played for ~2 minutes, emitted a single Apple //e `BELL1` beep, and froze permanently on the 1/2-planet screen (`$6003: BRK` → Monitor `RDKEY` at `$C27D–$C28E`).

Cross-testing the same `Total Replay v6.1.hdv` in headless **MAME 0.285** (`apple2ee -sl7 cmsscsi -gameio joy`) showed `TU` playing all 3 stages and exiting cleanly back to Total Replay. A full 32 MB block-by-block diff between the SD card and the clean local `.hdv` image revealed **3 corrupted blocks out of 65,535**, all inside `THAROLIAN.*` (`blk 62405`, `blk 62410`, `blk 62439`). Re-uploading a clean `.hdv` and running `TU` **once** immediately re-corrupted the exact same 3 blocks.

A hardware write watchpoint on `$C0F0` (`dbg bp set 0 c0f0 w`) caught the exact root cause: **Total Replay silences `TU`'s attract-mode demo by patching its speaker-toggle loop from `$C030` to `$C0F0` (`STA/INC/DEC $C0F0`), and `prodos_hd.v` accepted writes to `$C0F0` even when `wr_mode == 0`, streaming garbage into DDR3 and firing `wb_pend` to overwrite the last-read block on the SD card.**

---

## 2. Exact Failure Mechanism

### 2.1 What *Tharolian Tunnels* (`TU`) Does
In attract mode, Total Replay silences `TU`'s sound effects by patching `$7BAE`, `$7BB1`, `$7BB4` (and `$72BD`, `$72C0`, `$72C3`) from `$30` (`$C030` speaker) to `$F0` (`$C0F0` Slot 7 I/O):

```asm
$7BA3: A9 FF     LDA #$FF
$7BA5: 85 FF     STA $FF
$7BA7: A9 9B     LDA #$9B
$7BA9: 85 FE     STA $FE
$7BAB: A9 00     LDA #$00
$7BAD: 8D F0 C0  STA $C0F0     ; <-- silenced speaker (was STA $C030)
$7BB0: EE F0 C0  INC $C0F0     ; <-- RMW read + write to $C0F0
$7BB3: CE F0 C0  DEC $C0F0     ; <-- RMW read + write to $C0F0
$7BB6: A6 FF     LDX $FF
$7BB8: CA        DEX
$7BB9: D0 FD     BNE $7BB8
$7BBB: C6 FE     DEC $FE
$7BBD: F0 05     BEQ $7BC4
$7BBF: E6 FF     INC $FF
$7BC1: 4C AB 7B  JMP $7BAB
$7BC4: 60        RTS
```

On real Apple II Slot 7 HD cards (CFFA2, CMS SCSI, Apple High-Speed SCSI, etc.), stray writes to `$C0F0` without an active block-write command are harmless no-ops.

### 2.2 The RTL Bug in `Code/RTL/src/prodos_hd.v`
Prior to the fix, `prodos_hd.v` lines 191–212 were:

```verilog
4'h0: if (!wr_mode || cpu_we) begin
    hd_we    <= cpu_we;
    hd_be    <= ptr[0] ? 2'b10 : 2'b01;
    hd_wdata <= {cpu_di, cpu_di};
    hd_addr  <= {drv, blk, cpu_we ? ptr[8:1] : nptr[8:1]};
    hi       <= nptr[0];
    busy     <= 1'b1;
    go_pend  <= 1'b1;
    ptr      <= nptr;
    if (cpu_we && ptr == 9'd511) begin
        pt      <= 24'd0;
        pt_sat  <= 1'b0;
        pw      <= 1'b1;
        wb_pend <= 1'b1;
        wb_drv  <= drv;
        wb_blk  <= blk;
    end
end
...
4'h3: if (cpu_we) begin ptr <= 9'd0; wr_mode <= (cpu_di != 8'd1); end
```

Three compounding defects:
1. **`if (!wr_mode || cpu_we)`** allowed `cpu_we` (writes to `$C0F0`) even when **`wr_mode == 0`** (i.e., after a `READ` or at power-on!).
2. **`if (cpu_we && ptr == 9'd511)`** raised `wb_pend <= 1'b1` even when `wr_mode == 0`, flushing the 512 garbage bytes from DDR3 straight onto the SD card at whatever `blk` was last read!
3. **`wr_mode` was never cleared** after a legitimate 512-byte `WRITE_BLOCK` completed (`ptr == 511`), leaving `$C0F0` armed for writes until the next `READ`.

### 2.3 Chain of Corruption in `TU`
1. `TU` loads `THAROLIAN.A` (last block `62405`), `THAROLIAN.B` (last block `62410`), and `THAROLIAN.Z` (block `62439`). Each ProDOS `READ` leaves `prodos_hd.v`'s `blk` pointing at that last-read block with `wr_mode = 0`.
2. `TU`'s silenced speaker loop (`$7BAD–$7BB3`) executes `STA/INC/DEC $C0F0` 155+ times, writing 512+ bytes into DDR3 and triggering `wb_pend` → `save_hd_block()`, overwriting blocks `62405`, `62410`, and `62439` on the SD card:
   - `blk 62405` (`THAROLIAN.A` tail): overwritten with `7F 09 45 B7 7C 7C 7C ...`
   - `blk 62410` (`THAROLIAN.B` tail): overwritten with `70 8C 8C 8C 8C 8C 8C ...`
   - `blk 62439` (`THAROLIAN.Z`): clean `DA 06 A0 A0 A0 A0 B0 B0 B0` (`$06DA` high-score line `"    000"`) overwritten with `FF 00 00 FE 05 04 9F FF ...`
3. With `THAROLIAN.Z`'s 2-byte load header corrupted from `$06DA` to **`$00FF`**, the next load of `THAROLIAN.Z` reads 7 bytes into **`$00FF–$0105`**, clobbering Total Replay's `$0100–$0105` `Reenter` exit stub (`8D 88 C0 4C 73 E2`).
4. When `TU` exits via `$95D7: JMP $0100`, execution falls through `$0100–$0105` into Total Replay's launch stub at `$0106` (`STA $C080 / JSR $DFAE / STA $C082 / JMP ($0064)`), jumping to `($0064) = $6000` (sprite data: `2D 03 0F 00`) and hitting **`$6003: BRK`** → Apple //e Monitor `BELL1` beep + frozen 1/2-planet screen + `$C27D` `RDKEY` loop.

---

## 3. The Fix

In [`Code/RTL/src/prodos_hd.v`](../../Code/RTL/src/prodos_hd.v):
1. **Strict `wr_mode` gating on `$C0F0`:**
   ```verilog
   4'h0: if (wr_mode ? cpu_we : !cpu_we) begin
   ```
   - When `wr_mode == 0`: reads work normally; **writes to `$C0F0` are completely ignored** (no DDR3 write, no `ptr` advance, no `wb_pend`).
   - When `wr_mode == 1`: writes work normally; reads (including NMOS 6502 `STA abs,X` dummy reads) are ignored.
2. **Auto-disarm `wr_mode` on byte 511:**
   ```verilog
   if (cpu_we && ptr == 9'd511) begin
       wr_mode <= 1'b0;
       ...
   ```
   Every legitimate 512-byte `WRITE_BLOCK` immediately locks `$C0F0` against subsequent stray writes.
3. **Explicit `$C0F3 == 0` write arming + read-only guard:**
   ```verilog
   4'h3: if (cpu_we) begin ptr <= 9'd0; wr_mode <= (cpu_di == 8'd0) && !ro[drv]; end
   ```

---

## 4. Companion Finding: Total Replay v6.1 `MOON.PATROL` (`#64/425`)

During the same 425-entry attract soak test, only one other title (`#64 MOON.PATROL`) did not exit attract mode. Hardware breakpoint investigation (`BP0:$021E`) proved it was a **known Total Replay v6.1 software bug** (confirmed on real Apple //c & //c+ hardware in [`a2-4am/4cade#863`](https://github.com/a2-4am/4cade/issues/863) and fixed upstream in commit [`28f8cc31`](https://github.com/a2-4am/4cade/commit/28f8cc31)): `src/demo/moon.patrol.a` patched stale address `$49DD` instead of `$47A9`. No Quercetin //e bug was involved.

---

## 5. Verification

- [x] `Tools/check_ssot.py` passed 16/16 checks (0 mismatches). *(Note: `Code/RTL/tools/hdrom_test.py` requires `py65`, not installed in the build venv; `prodos_hd_rom.s` was not modified.)*
- [x] All 5 factory release profile bundles rebuilt (`core`, `cpm`, `diagnostic`, `gaming`, `gui`).
- [x] `gaming` bundle flashed to Rev 1 hardware (`COM49`); `Tools/board_smoke.py` passed 6/6.
- [x] Clean `Total Replay v6.1.hdv` re-uploaded to SD card; `TU` played through Stages 1–3 on live Quercetin //e, exited cleanly back to Total Replay at `154.4s` (`NEXTATTRACT: SHR3.CONF -> BK`), and blocks `62405`, `62410`, `62439` verified 100% byte-for-byte intact after the run.
