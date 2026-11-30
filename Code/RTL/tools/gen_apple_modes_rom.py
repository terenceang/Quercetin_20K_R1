#!/usr/bin/env python3
"""
gen_apple_modes_rom.py - Generate ROM tables for the Quercetin //e Self-Test Splash Screens.
Outputs src/apple_modes_text.hex (8192 bytes, 8 KB = four 2048-byte 80x24 pages).

Pages selected by selftest_video #(parameter [1:0] VARIANT):
  Page 0 (offset 0x0000, VARIANT=0): Full Self-Test (selftest.fs)
  Page 1 (offset 0x0800, VARIANT=1): CPU-Only Signal Generator (selftest_cpu_sig_gen.fs)
  Page 2 (offset 0x1000, VARIANT=2): Full CPU + SRAM Signal Generator (selftest_sig_gen.fs)
  Page 3 (offset 0x1800, VARIANT=3): Reserved (blank)
"""
import os

ROM_SIZE = 8192
PAGE_SIZE = 2048
rom = bytearray([0x20] * ROM_SIZE)  # Fill with ASCII space (0x20)


def put_string(offset, row, col, s, width=80):
    assert 0 <= row < 24, f"row out of range: {row}"
    assert col + len(s) <= width, f"line too wide ({col + len(s)} > {width}): {s!r}"
    addr = offset + row * width + col
    for i, ch in enumerate(s):
        rom[addr + i] = ord(ch)


def put_box(offset, top_row, lines, center=False):
    border = "+" + "=" * 74 + "+"
    put_string(offset, top_row, 2, border)
    for idx, line in enumerate(lines):
        assert len(line) <= 74, f"box line too wide ({len(line)} > 74): {line!r}"
        text = line.center(74) if center else line.ljust(74)
        put_string(offset, top_row + 1 + idx, 2, "|" + text + "|")
    put_string(offset, top_row + 1 + len(lines), 2, border)


def put_centered(offset, row, s, width=80):
    col = (width - len(s)) // 2
    put_string(offset, row, col, s, width=width)


# ==============================================================================
# Page 0: Full Hardware Self-Test (Offset 0, VARIANT = 0, selftest.fs)
# ==============================================================================
O0 = 0 * PAGE_SIZE
put_box(O0, 1, [
    "QUERCETIN //e 20K  -  HARDWARE SELF-TEST",
    "Build: FULL SELF-TEST  (selftest.fs  |  Rev 1.0)",
], center=True)

put_string(O0,  6, 4, "Hardware Platform : Quercetin 20K Rev 1.0 (Tang Primer 20K SOM)")
put_string(O0,  7, 4, "FPGA Device       : Gowin GW2A-LV18PG256C8 (20,736 LUTs, 46 BSRAMs)")
put_string(O0,  8, 4, "Clock Domains     : Y_OSC1 14.318MHz | Bus 114.545MHz | Pixel 27/135MHz")
put_string(O0,  9, 4, "Memory Subsystems : 128 MB DDR3-800 SDRAM | 128 KB SRAM (IS61WV1288)")
put_string(O0, 10, 4, "Video & Audio     : HDMI 720x480p60 + PCM5102A I2S DAC (442/884Hz tones)")
put_string(O0, 11, 4, "Coprocessor Link  : ESP32-S3 WROOM-1 (28.6 MHz Full-Duplex SPI Link)")
put_string(O0, 12, 4, "CPU Socket (U12)  : W65C02S @ 1.023 MHz (automated bus & opcode test)")
put_string(O0, 13, 4, "Hardware State    : Safe with 65C02 CPU fitted OR empty (SRAM tested)")
put_string(O0, 14, 4, "ESP32 Firmware    : Requires selftest_esp32_merged.bin on Copper")

put_box(O0, 16, [
    " Sequence : Colorbars + Audio (3s) -> Splash (10s) -> 90x30 Diag Console",
    " Tests    : FPGA (Clocks,DDR3,SRAM,65C02,SD) + ESP32 (RTC,PSRAM,SD,WiFi)",
])
put_centered(O0, 21, ">> Press SW_RESET on board at any time to skip directly to console <<")
put_string(O0, 22, 2, "=" * 76)


# ==============================================================================
# Page 1: CPU-Only Signal Generator (Offset 2048, VARIANT = 1, selftest_cpu_sig_gen.fs)
# ==============================================================================
O1 = 1 * PAGE_SIZE
put_box(O1, 1, [
    "QUERCETIN //e 20K  -  CPU-ONLY SIGNAL GENERATOR",
    "Build: CPU SIG-GEN  (selftest_cpu_sig_gen.fs  |  SRAM ONLY)",
], center=True)

put_string(O1,  6, 4, "Purpose           : Oscilloscope check of all 32 U12 CPU socket pins")
put_string(O1,  7, 4, "SRAM Safety       : SAFE with SRAM fitted (CE#=OE#=WE#=HIGH, Hi-Z)")
put_string(O1,  8, 4, "Mode 1 (Square)   : Unique square wave per pin (starts OFF / Hi-Z)")
put_string(O1,  9, 4, "  A0 - A7         : 375k, 188k, 94k, 47k, 23k, 12k, 5.9k, 2.9k Hz")
put_string(O1, 10, 4, "  A8 - A15        : 338k, 169k, 84k, 42k, 21k, 11k, 5.3k, 2.6k Hz")
put_string(O1, 11, 4, "  D0 - D7         : 300k, 150k, 75k, 37.5k, 18.8k, 9.4k, 4.7k, 2.3k Hz")
put_string(O1, 12, 4, "  Control Lines   : PHI2 1M | RWB 500k | BE 250k | RESB 125k | RDY 62.5k")
put_string(O1, 13, 4, "                    IRQB 31.3k | NMIB 15.6k | SYNC 7.8k Hz")
put_string(O1, 14, 4, "Mode: [0] OFF (Hi-Z)  [1] Square  [2] Walk-1  [3] HIGH  [4] LOW")

put_box(O1, 16, [
    " WARNING: REMOVE 65C02 CPU (U12) BEFORE USE! (SRAM fitted is OK)",
    " Drives CPU outputs (A, D, RWB, SYNC). Load to SRAM ONLY - NEVER FLASH!",
])
put_centered(O1, 21, ">> Press SW_RESET: OFF (Hi-Z) -> Square -> Walk-1 -> HIGH -> LOW <<")
put_string(O1, 22, 2, "=" * 76)


# ==============================================================================
# Page 2: Full CPU + SRAM Signal Generator (Offset 4096, VARIANT = 2, selftest_sig_gen.fs)
# ==============================================================================
O2 = 2 * PAGE_SIZE
put_box(O2, 1, [
    "QUERCETIN //e 20K  -  FULL CPU + SRAM SIGNAL GENERATOR",
    "Build: FULL SIG-GEN  (selftest_sig_gen.fs  |  SRAM ONLY)",
], center=True)

put_string(O2,  6, 4, "Purpose           : Scope ALL 32 CPU socket pins + 5 SRAM control pads")
put_string(O2,  7, 4, "Mode 1 (Square)   : Unique square wave per pin (starts OFF / Hi-Z)")
put_string(O2,  8, 4, "  A0 - A7         : 375k, 188k, 94k, 47k, 23k, 12k, 5.9k, 2.9k Hz")
put_string(O2,  9, 4, "  A8 - A15        : 338k, 169k, 84k, 42k, 21k, 11k, 5.3k, 2.6k Hz")
put_string(O2, 10, 4, "  D0 - D7         : 300k, 150k, 75k, 37.5k, 18.8k, 9.4k, 4.7k, 2.3k Hz")
put_string(O2, 11, 4, "  CPU Control     : PHI2 1M | RWB 500k | BE 250k | RESB 125k | RDY 62.5k")
put_string(O2, 12, 4, "                    IRQB 31.3k | NMIB 15.6k | SYNC 7.8k Hz")
put_string(O2, 13, 4, "  SRAM Pads       : A16 1.32k | A12 659 | CE# 330 | OE# 165 | WE# 82 Hz")
put_string(O2, 14, 4, "Mode: [0] OFF (Hi-Z)  [1] Square  [2] Walk-1  [3] HIGH  [4] LOW")

put_box(O2, 16, [
    " DANGER: BOTH 65C02 CPU (U12) AND SRAM MUST BE EMPTY / UNPOPULATED!",
    " Toggles SRAM CE#/OE# -> bus contention if fitted! SRAM ONLY - NO FLASH!",
])
put_centered(O2, 21, ">> Press SW_RESET: OFF (Hi-Z) -> Square -> Walk-1 -> HIGH -> LOW <<")
put_string(O2, 22, 2, "=" * 76)


out_path = os.path.join(os.path.dirname(__file__), "..", "src", "apple_modes_text.hex")
with open(out_path, "w", encoding="utf-8") as f:
    for b in rom:
        f.write(f"{b:02X}\n")

print(f"Generated {out_path} ({len(rom)} bytes, 3 splash pages)")
