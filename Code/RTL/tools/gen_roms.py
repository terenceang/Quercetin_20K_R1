"""Generate the ROM images in Code/RTL/roms/ from user-supplied dumps.

  python Code/RTL/tools/gen_roms.py [--top q2e] [--set enhanced]
                                    [--cards disk2,ssc] [--check-only]
                                    [--dumps-dir DIR] [--roms-dir DIR]

The Apple //e and card ROMs are Apple copyright and are not in the
repository: users drop ALL of their ROM files under `Machine/ROMs/` (its
`System/`, `Cards/` and `Diagnostic/` subfolders) - that is the only place
user ROMs ever go.  This script converts them into the one-byte-per-line
`.hex` files the gateware's `$readmemh` reads.  The hex files in
`Code/RTL/roms/` are build artifacts: never edit or supply them by hand.

`Code/RTL/tools/roms.csv` is the SSOT.  Rows with an empty `set` column
apply to every ROM set; rows with a named `set` override them, so each
set can compose the same artifact from different dumps.  Rows with a
non-empty `card` column are only required when that card is present in
the profile (empty `card` = motherboard ROM, always required).  A `source`
is a path relative to Machine/ROMs/ (subfolders included) and may carry a
`@START-END` hex byte range (inclusive) to use only part of a dump;
'+'-separated sources concatenate in order; .bin/.rom files are read raw
and .hex files are decoded as one byte per line.  For every row of the
requested set, the source parts must total exactly `lines` bytes and
match the SSOT's `crc32` - the known-good binary - so a missing,
wrong-size or wrong-variant dump fails the build before gw_sh runs: a
blank or wrong ROM can no longer cost a place-and-route.

Select a set with --set (build.ps1 -RomSet); the default set is
`enhanced`.  Tools/check_ssot.py cross-checks roms.csv itself (RTL
$readmemh consumers, the Machine/ROMs/README.md dump inventory) at commit
time.
"""
import argparse
import csv
import os
import re
import sys
import zlib

TOOLS_DIR = os.path.dirname(os.path.abspath(__file__))
ROMS_CSV = os.path.join(TOOLS_DIR, 'roms.csv')
RTL_DIR = os.path.dirname(TOOLS_DIR)
DEFAULT_ROMS_DIR = os.path.join(RTL_DIR, 'roms')
DEFAULT_DUMPS_DIR = os.path.join(os.path.dirname(os.path.dirname(RTL_DIR)), 'Machine', 'ROMs')
RANGE_RE = re.compile(r'@([0-9A-Fa-f]+)-([0-9A-Fa-f]+)$')


def load_manifest():
    with open(ROMS_CSV, encoding='utf-8') as f:
        return list(csv.DictReader(f))


def effective_rows(rows, rom_set):
    """Common rows (empty set) plus the named set's rows; set-specific wins per file.

    A row's `set` may name several sets, comma separated (`enhanced,enhanced-uk`),
    so variants that share one artifact (the system ROM) do not duplicate rows.
    Rows belonging to OTHER named sets never apply.  Every file the top needs
    must resolve for the requested set - a set that forgets an artifact is an
    error, not a silently tiny ROM list.
    """
    out = {}
    for r in rows:
        if not r['set'].strip():
            out[r['file']] = r
    for r in rows:
        if rom_set in row_sets(r):
            out[r['file']] = r
    missing = sorted({r['file'] for r in rows} - set(out))
    if missing:
        raise SystemExit(f"FAIL: ROM set '{rom_set}' has no source for "
                         f"{', '.join(missing)}; add a 'set' row to roms.csv")
    return [out[f] for f in sorted(out)]


def required_rows(rows, rom_set, top='q2e', cards=None):
    """Return effective rows needed for `top`, `rom_set`, and (if given) active `cards`.

    When `cards` is None, all rows for `top` are returned.
    When `cards` is an iterable of card IDs (e.g. {'disk2', 'ssc'}), motherboard
    ROMs (empty `card` column) and ROMs whose `card` is in `cards` are returned.
    """
    top_rows = [r for r in rows
                if top in [t.strip() for t in r['tops'].split(',')]]
    if not top_rows:
        return []
    eff = effective_rows(top_rows, rom_set)
    if cards is None:
        return eff
    card_set = {c.strip().lower() for c in cards if c and c.strip()}
    return [r for r in eff if not (r.get('card') or '').strip() or r['card'].strip().lower() in card_set]


def row_sets(row):
    return [s.strip() for s in row['set'].split(',') if s.strip()]


def known_sets(rows):
    return sorted({s for r in rows for s in row_sets(r)})


def crc32(data):
    return zlib.crc32(data) & 0xffffffff


def read_hex(path):
    """Decode a one-byte-per-line hex file; (data, error-or-None)."""
    data = bytearray()
    with open(path, 'rb') as f:
        for i, raw in enumerate(f, 1):
            line = raw.strip()
            if not line:
                continue
            if not re.fullmatch(rb'[0-9A-Fa-f]{2}', line):
                return None, f"line {i} is not two hex digits ({line[:20]!r})"
            data.append(int(line, 16))
    return bytes(data), None


def read_part(path, rng):
    """Read one source part, sliced by an optional @START-END range; (data, error-or-None)."""
    ext = os.path.splitext(path)[1].lower()
    try:
        if ext in ('.bin', '.rom'):
            data = open(path, 'rb').read()
        elif ext == '.hex':
            data, err = read_hex(path)
            if err:
                return None, f'bad hex dump: {err}'
        else:
            return None, f'unsupported dump type "{ext}" (use .bin, .rom or .hex)'
    except OSError as e:
        return None, f'unreadable ({e})'
    if rng:
        start, end = int(rng.group(1), 16), int(rng.group(2), 16)
        if end < start or end >= len(data):
            return None, f'range @{rng.group(1)}-{rng.group(2)} outside the dump ({len(data)} bytes)'
        data = data[start:end + 1]
    return data, None


def verify_rows(rows, dumps_dir=DEFAULT_DUMPS_DIR):
    """Verify source dumps for each row against expected size and CRC32.

    Returns list of dicts: {'row', 'ok', 'status', 'message', 'data', 'parts'}.
    """
    results = []
    for row in rows:
        name, want_n, want_crc = row['file'], int(row['lines']), row['crc32'].strip().lower()
        parts = []
        bad = None
        status = 'ok'
        for src in row['source'].split('+'):
            src = src.strip()
            m = RANGE_RE.search(src)
            fname = src[:m.start()] if m else src
            path = os.path.join(dumps_dir, fname)
            if not os.path.exists(path):
                status = 'missing'
                bad = (f"Machine/ROMs/{fname}: missing - drop your ROM dump there "
                       f"(Apple copyright, not in git; see Machine/ROMs/README.md); "
                       f"needed for roms/{name} ({row['contents']})")
                break
            data, err = read_part(path, m)
            if data is None:
                status = 'error'
                bad = f"Machine/ROMs/{fname}: {err}; needed for roms/{name}"
                break
            parts.append(data)
        if bad:
            results.append({'row': row, 'ok': False, 'status': status, 'message': bad, 'data': None, 'parts': 0})
            continue
        data = b''.join(parts)
        if len(data) != want_n:
            msg = (f"Machine/ROMs/{row['source'].split('+')[0].strip().split('@')[0]}: dumps total "
                   f"{len(data)} bytes but the SSOT expects {want_n} for roms/{name} ({row['contents']})")
            results.append({'row': row, 'ok': False, 'status': 'size', 'message': msg, 'data': None, 'parts': len(parts)})
        elif f'{crc32(data):08x}' != want_crc:
            msg = (f"Machine/ROMs/{row['file']}: CRC32 {crc32(data):08x} but the SSOT's known-good "
                   f"dump is {want_crc} - wrong or modified ROM ({row['contents']})")
            results.append({'row': row, 'ok': False, 'status': 'crc', 'message': msg, 'data': None, 'parts': len(parts)})
        else:
            results.append({'row': row, 'ok': True, 'status': 'ok', 'message': '', 'data': data, 'parts': len(parts)})
    return results


def write_hex(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', newline='\n') as f:
        for b in data:
            f.write('%02x\n' % b)


def main():
    ap = argparse.ArgumentParser(description='Generate Code/RTL/roms hex files from Machine/ROMs dumps per roms.csv')
    ap.add_argument('--top', default='q2e', help='build top whose ROMs to generate (default: q2e)')
    ap.add_argument('--set', default='enhanced', help='ROM set to generate (default: enhanced)')
    ap.add_argument('--cards', default=None, help='comma-separated active cards (omit to check all ROMs for top)')
    ap.add_argument('--check-only', action='store_true', help='verify required ROM dumps without writing .hex files')
    ap.add_argument('--dumps-dir', default=DEFAULT_DUMPS_DIR, help='directory holding the user-supplied dumps')
    ap.add_argument('--roms-dir', default=DEFAULT_ROMS_DIR, help='directory to write the .hex artifacts into')
    args = ap.parse_args()

    manifest = load_manifest()
    sets = known_sets(manifest)
    if args.set not in sets:
        print(f"FAIL: unknown ROM set '{args.set}' (known sets: {', '.join(sets)})")
        return 1

    cards = None if args.cards is None else [c.strip() for c in args.cards.split(',') if c.strip()]
    rows = required_rows(manifest, args.set, top=args.top, cards=cards)
    if not rows:
        print(f'ROMs: none required for top {args.top}: OK')
        return 0

    results = verify_rows(rows, dumps_dir=args.dumps_dir)
    errors, lines = [], []
    for res in results:
        row = res['row']
        name = row['file']
        if not res['ok']:
            errors.append(res['message'])
            continue
        if args.check_only:
            lines.append(f"roms/{name:<24} <- dumps verified [{args.set}]")
            continue
        hex_path = os.path.join(args.roms_dir, name)
        if os.path.exists(hex_path):
            old, _ = read_hex(hex_path)
            if old == res['data']:
                lines.append(f"roms/{name:<24} <- dumps verified, up to date")
                continue
        write_hex(hex_path, res['data'])
        lines.append(f"roms/{name:<24} <- generated from {res['parts']} part(s) [{args.set}]")

    for l in lines:
        print('ROMs: ' + l)
    if errors:
        print(f'\nFAIL (top {args.top}, set {args.set}):')
        for e in errors:
            print('  ' + e)
        return 1
    scope = f"cards={','.join(sorted(cards)) or 'none'}" if cards is not None else "all cards"
    print(f'ROMs: {len(rows)} file(s) for top {args.top}, set {args.set} ({scope}): OK')
    return 0


if __name__ == '__main__':
    sys.exit(main())
