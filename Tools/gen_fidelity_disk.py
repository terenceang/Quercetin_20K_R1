#!/usr/bin/env python3
"""Generate Machine/Disks/Fidelity.dsk, the in-repo floating-bus board gate.

    python Tools/gen_fidelity_disk.py
    node Tools/gen_fidelity_woz.mjs        # optional .woz for slot 6

The disk is a one-sector boot: the P5 boot ROM reads sector 0 into $0800, reads
the count byte (1), and jumps to $0801.  The program fills the page-1 text
window with a byte equal to the address low byte (so the scanner's own address
is what the floating bus returns), polls $C0B0 until the byte changes, clears
the screen, and prints PASS or FAIL at the top-left.  It is a smoke test, not
the address check: sim/tb_floating_bus.v owns the exact scanner mapping.

Boot sector byte 0 is the P5 sector count (1 = this sector only).  Bytes 1..255
are the code; the assembler is the py65-backed one from hdrom.py (NMOS 6502,
which the //e's 65C02 executes unchanged).
"""
from __future__ import annotations

import hashlib
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "Code" / "RTL" / "tools"))

from hdrom import assemble  # noqa: E402

OUT = ROOT / "Machine" / "Disks" / "Fidelity.dsk"
SECTOR = 256
TRACKS = 35
SECTORS = 16

SOURCE = """
        .org $0801

        ; page 1 text window = address low byte, so the floating bus byte is
        ; the scanner address's low byte.  Four pages cover $0400-$07FF.
        ldx #$00
fill:
        txa
        sta $0400,x
        sta $0500,x
        sta $0600,x
        sta $0700,x
        inx
        bne fill

        ; A real //e floating bus changes as the beam moves.  Take the first
        ; sample, then poll until a later sample differs.  Two sweeps cover
        ; more than a full line, so a live scanner cannot return the same
        ; byte for all 512 samples unless the bus is stuck.
        lda $c0b0
        sta $0300
        ldx #$00
poll:
        lda $c0b0
        cmp $0300
        bne pass
        inx
        bne poll
        ldx #$00
poll2:
        lda $c0b0
        cmp $0300
        bne pass
        inx
        bne poll2
        jmp fail

pass:
        lda $c0e8                        ; motor off (the slot-6 card)
        jsr clear
        ldx #$00
pass_l:
        lda pass_msg,x
        beq halt
        sta $0400,x
        inx
        bne pass_l
        jmp halt

fail:
        lda $c0e8                        ; motor off
        jsr clear
        ldx #$00
fail_l:
        lda fail_msg,x
        beq halt
        sta $0400,x
        inx
        bne fail_l

halt:
        jmp halt

; clear the page-1 text window to spaces ($A0) so PASS/FAIL is readable
clear:
        lda #$a0
        ldx #$00
clear_l:
        sta $0400,x
        sta $0500,x
        sta $0600,x
        sta $0700,x
        inx
        bne clear_l
        rts

pass_msg:
        .byte $d0,$c1,$d3,$d3,0          ; PASS (screen codes)
fail_msg:
        .byte $c6,$c1,$c9,$cc,0          ; FAIL
"""


def run_test(mem: dict[int, int]) -> None:
    """Run the boot code in py65 with a toggling $C0B0; expect PASS on screen."""
    from py65.devices.mpu6502 import MPU

    mpu = MPU()
    for addr in range(0x0800, 0x0900):
        mpu.memory[addr] = mem.get(addr, 0)
    mpu.memory[0xC0B0] = 0
    mpu.pc = 0x0801
    for steps in range(200_000):
        mpu.step()
        if steps % 100 == 99:
            mpu.memory[0xC0B0] ^= 0xFF       # the beam moved / bus changed
        if mpu.memory[0x0400] == 0xC6:        # FAIL
            sys.exit("fidelity disk self-test: program printed FAIL")
        if mpu.memory[0x0400] == 0xD0 and mpu.memory[0x0401] == 0xC1:
            print(f"fidelity disk self-test: PASS ({steps + 1} instructions)")
            return
    sys.exit("fidelity disk self-test: no PASS/FAIL after 200000 instructions")


def main() -> None:
    mem, listing = assemble(SOURCE)
    start, end = 0x0801, max(a for a in mem) + 1
    code = bytes(mem.get(a, 0) for a in range(start, end))
    if len(code) > SECTOR - 1:
        sys.exit(f"boot code is {len(code)} bytes; the boot sector has {SECTOR - 1}")

    sector = bytearray(SECTOR)
    sector[0] = 1                       # P5 boot: read this sector only
    sector[1 : 1 + len(code)] = code

    dsk = bytearray(TRACKS * SECTORS * SECTOR)
    dsk[0:SECTOR] = sector
    OUT.parent.mkdir(parents=True, exist_ok=True)
    OUT.write_bytes(dsk)

    digest = hashlib.sha256(dsk).hexdigest()
    print(f"{OUT.relative_to(ROOT)}: {len(dsk)} bytes, boot code {len(code)} bytes")
    print(f"sha256 {digest}")
    run_test(mem)
    if "--list" in sys.argv:
        print("\n".join(listing))


if __name__ == "__main__":
    main()
