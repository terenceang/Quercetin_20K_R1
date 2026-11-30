# Disk Images & Mass Storage

This directory holds software disk images used with the emulated Disk II and ProDOS storage subsystems on Project Quercetin 20K (Q2e):

- **`.woz` / `.dsk`**: 5.25" floppy disk images for Apple II DOS 3.3 and ProDOS (Slot 6 Drive 1 & 2).
- **`.hdv` / `.2mg` / `.po`**: 32 MB ProDOS block volume images for hard drive emulation (Slot 7 Drive 1 & 2).

> Note: Commercial / copyrighted disk images should be kept locally and not committed to public repositories.

---

## Storage & Upload Specifications

### 1. Baud Rates & Interfaces

| Interface | Baud Rate / Clock | Effective Throughput | Purpose |
| :--- | :--- | :--- | :--- |
| **Interactive Console** | **115,200 baud** | ~11.5 KB/s | Text commands (`disks`, `boot`, `mount`, `unmount`, `status`, `type`). |
| **Floppy Image Uploads** | **1,000,000 baud** (1 Mbps) | **~88 KB/s** | High-speed upload of 140 KB (`.dsk`) and 234 KB (`.woz`) images to MicroSD. |
| **Hard Disk Uploads** | **2,000,000 baud** (2 Mbps) | **~150 KB/s** | High-speed upload of 32 MB (`.hdv`) volumes to MicroSD via CP2102N USB bridge. |
| **Copper SPI Bus** | **28,636,363 Hz** (28.6 MHz) | **~3.5 MB/s** | Hardware SPI link between ESP32 and FPGA DDR3 RAM (64-byte packets). |

---

## 2. Transfer & Boot Benchmarks (Measured on Hardware)

| Operation | Image Size | Measured Time | Notes |
| :--- | :--- | :--- | :--- |
| **PC $\to$ SDCard: DOS 3.3 (`DOS33.woz`)** | 234 KB | **2.59 s** | Over USB Serial at 1,000,000 baud with CRC32 verification. |
| **PC $\to$ SDCard: ProDOS 2.4.2 (`ProDOS_2_4_2.woz`)** | 234 KB | **2.59 s** | Over USB Serial at 1,000,000 baud with CRC32 verification. |
| **PC $\to$ SDCard: Total Replay (`TotalReplay.hdv`)** | 32 MB | **219.58 s** (3m 39s) | Over USB Serial at 2,000,000 baud with CRC32 verification. |
| **SDCard $\to$ DDR3: Floppy WOZ Stream** | 234 KB | **440 ms** | Streamed over 28.6 MHz SPI to DDR3 Region 1 (`0x0040_0000`). |
| **SDCard $\to$ DDR3: Hard Disk Block Fetch** | 512 bytes | **0.14 ms** | On-demand 512-byte sector DMA into DDR3 Region 4 (`0x0200_0000`). |

---

## 3. How to Upload Disk Images to the MicroSD Card

Use the provided Python script [`Tools/upload_disk_file.py`](../../Tools/upload_disk_file.py):

```bash
# Upload a floppy disk image (1,000,000 baud recommended):
python Tools/upload_disk_file.py "Machine/Disks/DOS 3.3 System Master - 680-0210-A.woz" "/sdcard/Disks/DOS33.woz" COM49 1000000

# Upload a 32 MB hard disk volume (2,000,000 baud recommended):
python Tools/upload_disk_file.py "Machine/Disks/Total Replay v6.1.hdv" "/sdcard/Disks/TotalReplay.hdv" COM49 2000000
```

---

## 4. Boot Presets & Drive Commands

Send via serial console (`COM49` @ 115200 baud) or the Python helper [`Tools/send_cmd.py`](../../Tools/send_cmd.py):

- **Boot DOS 3.3**:
  ```text
  boot dos33
  ```
  *(Unmounts Slot 7 HD, streams `/sdcard/Disks/DOS33.woz` to Drive 1 in 440 ms, and triggers Ctrl-Reset).*

- **Boot ProDOS 2.4.2**:
  ```text
  boot prodos
  ```
  *(Unmounts Slot 7 HD, streams `/sdcard/Disks/ProDOS_2_4_2.woz` to Drive 1 in 440 ms, and triggers Ctrl-Reset).*

- **Boot Total Replay**:
  ```text
  boot totalreplay
  ```
  *(Mounts `/sdcard/Disks/TotalReplay.hdv` into Slot 7 HD 1, asserts Ctrl-Reset; Autostart ROM runs `$C700`).*

- **List Drives & Disks**:
  ```text
  disks
  ```

- **Mount / Unmount**:
  ```text
  mount s6d1 DOS33.woz
  unmount s7d1
  ```

---

## 5. Fidelity Test Disk (floating bus)

`Fidelity.dsk` / `Fidelity.woz` are **generated**, not commercial, so they are
not committed (the directory ignores images; the generator is the source):

```bash
python Tools/gen_fidelity_disk.py    # Machine/Disks/Fidelity.dsk
node Tools/gen_fidelity_woz.mjs      # Machine/Disks/Fidelity.woz
```

The one-sector boot (P5 boot ROM, count byte 1) fills the page-1 text window
with a byte equal to the address low byte, polls `$C0B0` until the floating
bus byte changes, clears the screen, and prints **PASS** at the top-left
(**FAIL** if it never changes). Mount and boot it with `mount s6d1 Fidelity.woz`
and `boot`; the exact scanner address mapping is checked by
`Code/RTL/sim/tb_floating_bus.v`. The `.dsk` SHA-256 is printed by the
generator.
