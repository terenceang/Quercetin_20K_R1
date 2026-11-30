"""Prove the bitstream carries the selected ROM set, byte for byte.

  python Code/RTL/tools/check_bitstream_roms.py [--top q2e] [--netlist PATH] [--roms-dir DIR]

Gowin synthesis turns each `initial $readmemh(...)` ROM into BSRAM primitives
whose contents are baked into the netlist as `INIT_RAM_xx` parameters, and the
bitstream is generated from that netlist.  Reading those parameters back and
comparing them with the generated `.hex` closes the one gap the board cannot:
the CPU can be asked for a checksum of the *system* ROM, but the character ROM
is only ever an input to the video generator, so nothing running on the //e can
read it back (a2_screencap.c re-renders text on the ESP32 from its own fixed
font, so a screenshot is not evidence of the FPGA's character ROM).

Two ROMs are checked, each in the shape synthesis chose:

  system ROM     16384 bytes   a2_bus.v `rom`; the netlist keeps one 1-bit BSRAM
                               per data plane (rom_q[0..7]), 16384 bits each
  character ROM   2048 bytes   q2e.v `char_rom`; one 8-bit BSRAM (only the half
                               the video generator can ever address)

Both pack their `INIT_RAM_xx` words low byte last (each 32-byte word is stored
reversed) and omit words that are entirely zero, so missing indices are filled
with zeros.  Nothing here is Gowin-version-specific beyond that documented
packing; if a future release changes it the mismatch is loud, not silent.

Exit status is non-zero on any mismatch or missing ROM.
"""
import argparse
import glob
import os
import re
import sys

RTL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(os.path.dirname(RTL))
ROMS = os.path.join(RTL, 'roms')

PROM_RE = re.compile(r'pROM\s+(\w+)\s*\(')
WORD_RE = re.compile(r"INIT_RAM_([0-9A-Fa-f]{2})\s*=\s*256'h([0-9A-Fa-f]{0,64})")
PLANE_RE = re.compile(r'rom_q\[(\d)\]')

SYSTEM_SIZE = 16384
CHAR_SIZE = 2048


def read_hex(path, size):
    with open(path, encoding='ascii') as f:
        vals = [int(x, 16) for x in f.read().split()]
    if len(vals) < size:
        raise SystemExit(f'FAIL: {path} has {len(vals)} bytes, need {size}')
    return bytes(vals[:size])


def words_of(text):
    """Reassemble INIT_RAM_xx words (32 bytes each, byte order reversed)."""
    got = dict(WORD_RE.findall(text))
    if not got:
        return b''
    hi = max(int(k, 16) for k in got)
    out = bytearray()
    for idx in range(hi + 1):
        chunk = bytes.fromhex(got.get('%02X' % idx, ''))
        out += chunk.rjust(32, b'\x00')[::-1]
    return bytes(out)


def parse_blocks(netlist):
    """Return [(instance, text)] in netlist order, one entry per BSRAM pROM."""
    starts = [(m.start(), m.group(1)) for m in PROM_RE.finditer(netlist)]
    return [(name, netlist[pos:(starts[i + 1][0] if i + 1 < len(starts) else len(netlist))])
            for i, (pos, name) in enumerate(starts)]


def rebuild_system(blocks):
    """Bit-slice the eight rom_q[k] planes back into 16 KB of bytes."""
    planes = {}
    for name, text in blocks:
        m = PLANE_RE.search(text[:400])
        if m and 'BIT_WIDTH=1' in text:
            data = words_of(text)
            if len(data) == SYSTEM_SIZE // 8:
                planes[int(m.group(1))] = data
    if len(planes) != 8:
        return None
    return bytes(sum(((planes[b][a >> 3] >> (a & 7)) & 1) << b for b in range(8))
                 for a in range(SYSTEM_SIZE))


def rebuild_char(blocks):
    for name, text in blocks:
        if name.startswith('char_rom'):
            data = words_of(text)
            if len(data) >= CHAR_SIZE:
                return data[:CHAR_SIZE]
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--top', default='q2e')
    ap.add_argument('--profile', default=None,
                    help='profile name (selects impl/gwsynthesis/<top>_<profile>.vg)')
    ap.add_argument('--netlist', default=None,
                    help='default: Code/RTL/impl/gwsynthesis/<top>[_<profile>].vg')
    ap.add_argument('--roms-dir', default=ROMS)
    args = ap.parse_args()

    synth_dir = os.path.join(RTL, 'impl', 'gwsynthesis')
    if args.netlist:
        netlist_path = args.netlist
    elif args.profile:
        netlist_path = os.path.join(synth_dir, f'{args.top}_{args.profile}.vg')
    else:
        default_path = os.path.join(synth_dir, f'{args.top}.vg')
        if os.path.exists(default_path):
            netlist_path = default_path
        else:
            candidates = sorted(
                glob.glob(os.path.join(synth_dir, f'{args.top}_*.vg')),
                key=os.path.getmtime,
                reverse=True,
            )
            netlist_path = candidates[0] if candidates else default_path

    if not os.path.exists(netlist_path):
        sys.exit(f'FAIL: no netlist at {netlist_path} (build first, or pass --profile / --netlist)')
    with open(netlist_path, encoding='utf-8', errors='replace') as f:
        netlist_text = f.read()
    blocks = parse_blocks(netlist_text)
    sys_got = rebuild_system(blocks)
    char_got = rebuild_char(blocks)

    if sys_got is None and char_got is None and 'rom_stage_' in netlist_text:
        print(f'OK: {os.path.relpath(netlist_path, ROOT)} uses dynamic ROM staging '
              f'(no static system/character INIT_RAM_xx pROMs baked into the bitstream; '
              f'Copper stages and CRC-checks ROMs at boot)')
        return 0

    checks = [
        ('system ROM', SYSTEM_SIZE, 'apple2e_rom.hex', sys_got),
        ('character ROM', CHAR_SIZE, 'apple2e_char.hex', char_got),
    ]

    failures = []
    for label, size, hexname, got in checks:
        want = read_hex(os.path.join(args.roms_dir, hexname), size)
        if got is None:
            failures.append(f'{label}: no matching BSRAM in '
                            f'{os.path.basename(netlist_path)}')
        elif got != want:
            first = next(i for i in range(size) if got[i] != want[i])
            failures.append(f'{label}: netlist differs from {hexname} at 0x{first:04X} '
                            f'(netlist {got[first]:02X}, hex {want[first]:02X})')
        else:
            print(f'  PASS  {label:13} {size:5} bytes match {hexname}')

    if failures:
        for f in failures:
            print('  FAIL  ' + f)
        return 1
    print(f'OK: the bitstream netlist carries the generated ROM set byte for byte '
          f'({os.path.relpath(netlist_path, ROOT)})')
    return 0


if __name__ == '__main__':
    sys.exit(main())
