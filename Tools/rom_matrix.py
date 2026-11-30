"""Smoke-test every ROM set on the board: proof the RTL is ROM-agnostic.

  python Tools/rom_matrix.py [COM49] [--sets enhanced,original,...]
                             [--use-loaded] [--captures DIR]

For each set this runs the whole chain:

  1. Code/RTL/tools/build.ps1 -RomSet <set>   (gen_roms.py validates the dumps
     against tools/roms.csv, then synthesize/place&route)
  2. Code/RTL/tools/check_bitstream_roms.py   (the netlist's BSRAM init really is
     that set's system + character ROM, byte for byte)
  3. Tools/fpga_sram_load.py                  (volatile load into the FPGA)
  4. Tools/board_smoke.py                     (status, screen text, drives)
  5. Tools/test_screencap.py                  (PNG evidence + pixel check)

Step 2 exists because the board can only prove half the story.  The CPU runs
the system ROM, so it can checksum it (steps 4); but nothing running on the //e
can read the character ROM - it only feeds the video generator.  And the ESP32
screenshot is not evidence either: a2_screencap.c re-renders the frame on the
ESP32 from the character ROM in its SPIFFS (decision 58).  So the character ROM is proven
in the netlist, which is what the bitstream is generated from.

Each set has a profile: the sign-on string its ROM prints, and two BASIC
assertions that can only pass if the CPU is really fetching *that* ROM:

  $E006 probe   PRINT ABS(PEEK(57350)-85)*7+1111
                The first byte of the EF ROM differs across the images
                (enhanced $C4, original $00), and the arithmetic makes each
                answer unique on screen (1888 vs 1706).

  whole-ROM sum FOR I=53248 TO 65535: S=S+PEEK(I): NEXT: PRINT S
                Sums $D000-$FFFF as the CPU sees it - the 12 KB motherboard
                ROM ($D000-$DFFF is the CD chip's upper half, $E000-$FFFF the
                EF chip).  This is the strong fidelity check: it catches a ROM
                that is mostly right but shifted, truncated or with a wrong
                page swapped in.  Expected (matches zlib.crc32 of CD[1000:] +
                EF in roms.csv): enhanced 1565496, original 1567271.
                It starts at $D000, not $C000, on purpose: reading $C080-$C08F
                switches language-card RAM over $D000-$FFFF and the running
                BASIC interpreter then executes garbage.  $C000-$C0FF is I/O
                and $C100-$CFFF is slot/expansion ROM from cards, not the
                motherboard ROM, so it is not part of this check.

The Diagnostic Card pair is deliberately absent: it is card hardware (a
`$D000-$FFFF` overlay that pages itself out through the language-card
switches), not a machine ROM.  See Machine/ROMs/Diagnostic/README.md.

Six machine sets are covered: the two system-ROM versions (original 1982,
enhanced 1984) and each with the US, UK and German video ROM.  A localized set
boots with the same system ROM (so the checksums match its base set) and a
different 4 KB character ROM; the netlist check is what pins that difference
down, and step 5 still re-checks the capture engine against the font the ESP32
renders with (which is always the fixed Enhanced US copy).

A set is PASS only when the netlist carries the set's ROMs, the sign-on and the
assertions match, the drive state is empty and the capture engine is
pixel-exact.  Exit status is non-zero if any set fails.

Needs pyserial (the PlatformIO venv has it):
  python Tools/rom_matrix.py COM49
"""
import argparse
import json
import os
import subprocess
import sys

try:
    import serial  # noqa: F401 - imported for the clear error message
except ImportError:
    sys.exit('needs pyserial: run it with the PlatformIO python, or pip install pyserial')

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PY = sys.executable

PROBE = 'PRINT ABS(PEEK(57350)-85)*7+1111'
# Leading space is deliberate: the ESP32 `type` path can swallow the first
# key after a printed line, and a leading space makes that harmless.
WHOLE_ROM = ' FOR I=53248 TO 65535: S=S+PEEK(I): NEXT: PRINT S'
# The glyph step only proves the build still takes typed input and echoes it:
# the screenshot is an ESP32 render, so it cannot show the FPGA's font.  The
# leading space is there for the same swallow reason as WHOLE_ROM.
GLYPH = ' #'

PROFILES = {
    'enhanced': {
        'rom': '1d70b193',
        'char': '2651014d',
        'signon': 'Apple //e',
        'type': [PROBE, WHOLE_ROM, GLYPH],
        'expect_after': ['1888', '1565496', GLYPH],
        'desc': 'Enhanced //e 1984 (342-0304-A + 342-0303-A + 0265-A US)',
    },
    'enhanced-uk': {
        'rom': '1d70b193',
        'char': 'dda11653',
        'signon': 'Apple //e',
        'type': [PROBE, WHOLE_ROM, GLYPH],
        'expect_after': ['1888', '1565496', GLYPH],
        'desc': 'Enhanced //e 1984 + UK video ROM 342-0273-A (# -> £)',
    },
    'enhanced-de': {
        'rom': '1d70b193',
        'char': '1d253ca6',
        'signon': 'Apple //e',
        'type': [PROBE, WHOLE_ROM, GLYPH],
        'expect_after': ['1888', '1565496', GLYPH],
        'desc': 'Enhanced //e 1984 + German video ROM 342-0275-A',
    },
    'original': {
        'rom': '281592e5',
        'char': '816a86f1',
        'signon': 'Apple ][',
        'type': [PROBE, WHOLE_ROM, GLYPH],
        'expect_after': ['1706', '1567271', GLYPH],
        'desc': 'Original //e 1982 (342-0135-A + 342-0134-A + 342-0133-A US)',
    },
    'original-uk': {
        'rom': '281592e5',
        'char': '7a9a91ef',
        'signon': 'Apple ][',
        'type': [PROBE, WHOLE_ROM, GLYPH],
        'expect_after': ['1706', '1567271', GLYPH],
        'desc': 'Original //e 1982 + UK video ROM 341-0160-A (# -> £)',
    },
    'original-de': {
        'rom': '281592e5',
        'char': '0d72f153',
        'signon': 'Apple ][',
        'type': [PROBE, WHOLE_ROM, GLYPH],
        'expect_after': ['1706', '1567271', GLYPH],
        'desc': 'Original //e 1982 + German video ROM 341-0161-A',
    },
}


def run(cmd, **kw):
    print('  $ ' + ' '.join(cmd))
    return subprocess.run(cmd, cwd=ROOT, **kw)


def build(rom_set):
    return run(['powershell', '-NoProfile', '-File',
                os.path.join('Code', 'RTL', 'tools', 'build.ps1'),
                '-Top', 'q2e', '-RomSet', rom_set])


def check_netlist():
    """The bitstream's BSRAM init must be the set we just generated."""
    return run([PY, os.path.join('Code', 'RTL', 'tools', 'check_bitstream_roms.py'), '--top', 'q2e'])


def load(port, fs='Code/RTL/impl/pnr/q2e.fs'):
    return run([PY, os.path.join('Tools', 'fpga_sram_load.py'), fs, port])


def smoke(port, prof, timeout=120):
    cmd = [PY, os.path.join('Tools', 'board_smoke.py'), port,
           '--no-drives', '--reset', '--screen-timeout', str(timeout),
           '--expect-screen', prof['signon']]
    for line in prof['type']:
        cmd += ['--type', line]
    for expected in prof['expect_after']:
        cmd += ['--expect-after', expected]
    return run(cmd)


def capture(port, out):
    # --font header: the ESP32 renders the frame from its own fixed font, so
    # that is the only reference this check can honestly use for every set.
    return run([PY, os.path.join('Tools', 'test_screencap.py'),
                port, '--font', 'header', '--save', out])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('port', nargs='?', default='COM49')
    # enhanced last, so a full run leaves the board on the default firmware.
    ap.add_argument('--sets', default='original,original-uk,original-de,'
                                      'enhanced-uk,enhanced-de,enhanced',
                    help='comma list; default runs all six and leaves the board '
                         'on the default (enhanced) image')
    ap.add_argument('--use-loaded', action='store_true',
                    help='skip build+load (the currently loaded bitstream)')
    ap.add_argument('--captures', default=os.path.join('build', 'rom_matrix'))
    args = ap.parse_args()

    sets = [s.strip() for s in args.sets.split(',') if s.strip()]
    unknown = [s for s in sets if s not in PROFILES]
    if unknown:
        sys.exit(f"unknown set(s): {', '.join(unknown)} (known: {', '.join(PROFILES)})")

    os.makedirs(args.captures, exist_ok=True)
    results = []
    for s in sets:
        prof = PROFILES[s]
        print('=' * 72)
        print(f'{s}: {prof["desc"]}')
        print('=' * 72)
        ok = True
        netlist_ok = None
        if not args.use_loaded:
            ok = build(s).returncode == 0 and ok
            if ok:
                netlist_ok = check_netlist().returncode == 0
                ok = netlist_ok and ok
            if ok:
                ok = load(args.port).returncode == 0 and ok
        if ok:
            ok = smoke(args.port, prof).returncode == 0 and ok
        png = os.path.join(args.captures, f'rom_{s}.png')
        cap_ok = capture(args.port, png).returncode == 0
        ok = ok and cap_ok       # the capture engine is pixel-exact
        results.append({'set': s, 'desc': prof['desc'], 'pass': bool(ok),
                        'netlist': netlist_ok,
                        'capture': png if cap_ok else None,
                        'rom_crc': prof['rom'], 'char_crc': prof['char']})
        print(f"  -> {'PASS' if ok else 'FAIL'}  ({s})\n")

    print('=' * 72)
    print(f"{'set':12} {'rom crc':9} {'char crc':9} {'netlist':8} {'result':6} evidence")
    for r in results:
        net = {True: 'PASS', False: 'FAIL', None: '-'}[r['netlist']]
        print(f"{r['set']:12} {r['rom_crc']:9} {r['char_crc']:9} {net:8} "
              f"{'PASS' if r['pass'] else 'FAIL':6} {r['capture'] or '-'}")
    bad = [r['set'] for r in results if not r['pass']]
    # Merge into any earlier results.json so a per-set run does not erase the
    # other set's record (the matrix is usually run one set at a time).
    out_path = os.path.join(args.captures, 'results.json')
    merged = {}
    if os.path.exists(out_path):
        try:
            with open(out_path, encoding='utf-8') as f:
                merged = {r['set']: r for r in json.load(f)}
        except (ValueError, KeyError, TypeError):
            merged = {}
    for r in results:
        merged[r['set']] = r
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump([merged[k] for k in sorted(merged)], f, indent=2)
    if bad:
        print(f"\nFAIL: {', '.join(bad)}")
        return 1
    print('\nPASS: every ROM set booted and identified itself')
    return 0


if __name__ == '__main__':
    sys.exit(main())
