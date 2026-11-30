#!/usr/bin/env python3
"""Check the capture engine on the board: decode what it sends and compare every pixel with an
independent render of the same RAM, from video_generator.v's rules and the character ROM.

    python Tools/test_screencap.py [COM49] [--http 192.168.1.208] [--save out.png]
                                   [--font rtl|PATH]

The FPGA never sends pixels: the ESP32 reads VRAM and renders the frame itself,
with the character ROM the board was flashed with (/spiffs/roms/apple2e_char.rom,
the same ROM the FPGA was staged with).  So the reference renders with the
generated `Code/RTL/roms/apple2e_char.hex` (`--font rtl`, the default), which is
that ROM when the board was flashed from the same dumps; PATH picks another.

Needs the //e on a screen that isn't changing, and nothing else holding the port.
"""
import argparse
import json
import os
import re
import struct
import sys
import time
import urllib.request
import zlib

import serial

RTL_ROM = os.path.join(os.path.dirname(__file__), '..', 'Code', 'RTL', 'roms', 'apple2e_char.hex')
ROM = RTL_ROM  # replaced by --font in main()
F_TEXT, F_PAGE2, F_MIXED, F_HIRES, F_DHIRES, F_COL80, F_PARTIAL = 1, 2, 4, 8, 0x20, 0x40, 0x80
TEXT_ON, TEXT_OFF = (0x20, 0xE8, 0x20), (0x02, 0x06, 0x02)


def clamp(v):
    return max(0, min(255, v))


def decode_line(s, phase=0):
    out = []
    for x in range(560):
        y = i = q = 0
        for k in range(x - 2, x + 2):
            if 0 <= k < 560 and s[k]:
                y += 1
                p = (k + phase) & 3
                i += (p == 0) - (p == 2)
                q += (p == 1) - (p == 3)
        out.append((clamp(64 * y + 80 * i), clamp(64 * y - 40 * i - 20 * q), clamp(64 * y + 100 * q)))
    return out


def hires_line(b):
    s, prev = [0] * 560, 0
    for col, m in enumerate(b):
        for d in range(7):
            cur = (m >> d) & 1
            s[col * 14 + d * 2] = ((m >> (d - 1)) & 1 if d else prev) if m & 0x80 else cur
            s[col * 14 + d * 2 + 1] = cur
        prev = (m >> 6) & 1
    return s


def text_offset(row):
    return (row & 7) * 128 + (80 if row >= 16 else 40 if row >= 8 else 0)


def glyph(c, y, altchar, rom):
    a10 = c >> 7
    a9 = 1 if c & 0x40 and (c & 0x80 or altchar) else 0
    return rom[(a10 << 10) | (a9 << 9) | ((c & 0x3F) << 3) | (y & 7)]


def expected(flags, altchar, text, hgr, rom, aux=None, aux_hgr=None):
    lines = []
    for y in range(192):
        row = text[text_offset(y // 8):][:40]
        arow = aux[text_offset(y // 8):][:40] if aux else None
        if arow and (flags & F_TEXT or (flags & F_MIXED and y >= 160)):
            line = []
            for a, c in zip(arow, row):
                for b in (a, c):
                    g = glyph(b, y, altchar, rom)
                    line += [TEXT_OFF if (g >> d) & 1 else TEXT_ON for d in range(7)]
            lines.append(line)
            continue
        if aux_hgr and not flags & F_TEXT and not (flags & F_MIXED and y >= 160):
            at = (y & 7) * 0x400 + ((y >> 3) & 7) * 0x80 + (y >> 6) * 40
            s = []
            for a, c in zip(aux_hgr[at:at + 40], hgr[at:at + 40]):
                s += [(a >> d) & 1 for d in range(7)] + [(c >> d) & 1 for d in range(7)]
            lines.append(decode_line(s, 1))
            continue
        if arow and flags & F_DHIRES and not hgr and not flags & F_TEXT and not (flags & F_MIXED and y >= 160):
            s = []
            for x in range(560):
                left = x % 14 < 7
                n = ((arow if left else row)[x // 14] >> (4 if y & 4 else 0)) & 15
                if left:
                    n = ((n << 1) | (n >> 3)) & 15
                s.append((n >> (x & 3)) & 1)
            lines.append(decode_line(s))
            continue
        if flags & F_TEXT or (flags & F_MIXED and y >= 160):
            line = []
            for c in row:
                g = glyph(c, y, altchar, rom)
                for d in range(7):
                    line += [TEXT_OFF if (g >> d) & 1 else TEXT_ON] * 2
            lines.append(line)
        elif hgr:
            at = (y & 7) * 0x400 + ((y >> 3) & 7) * 0x80 + (y >> 6) * 40
            lines.append(decode_line(hires_line(hgr[at:at + 40])))
        else:
            n = [(row[x // 14] >> 4 if y & 4 else row[x // 14]) & 15 for x in range(560)]
            lines.append(decode_line([(n[x] >> (x & 3)) & 1 for x in range(560)]))
    return lines


def decode_png(d):
    """Lines of RGB, strictly: signature, every CRC, zlib's Adler, filters 0 and 2 only."""
    assert d[:8] == b'\x89PNG\r\n\x1a\n', 'not a PNG'
    at, idat, plte, w, h = 8, b'', None, 0, 0
    while True:
        n, t = struct.unpack('>I4s', d[at:at + 8])
        body = d[at + 8:at + 8 + n]
        assert struct.unpack('>I', d[at + 8 + n:at + 12 + n])[0] == zlib.crc32(t + body), f'{t} CRC'
        if t == b'IHDR':
            w, h, depth, ctype = struct.unpack('>IIBB', body[:10])
            assert (depth, ctype) == (8, 3), 'not 8-bit palette'
        elif t == b'PLTE':
            plte = [tuple(body[i:i + 3]) for i in range(0, n, 3)]
        elif t == b'IDAT':
            idat += body
        elif t == b'IEND':
            break
        at += 12 + n
    raw = zlib.decompress(idat)
    assert len(raw) == (w + 1) * h
    rows, prev = [], bytes(w)
    for y in range(h):
        f, r = raw[y * (w + 1)], raw[y * (w + 1) + 1:(y + 1) * (w + 1)]
        assert f in (0, 2), f'filter {f}'
        if f == 2:
            r = bytes((a + b) & 255 for a, b in zip(r, prev))
        rows.append(r)
        prev = r
    return w, h, [[plte[i] for i in r] for r in rows]


def decode_bmp(d):
    assert d[:2] == b'BM', 'not a BMP'
    off, _, w, h, _, bpp = struct.unpack('<IIiiHH', d[10:30])
    assert bpp == 8
    pal = [(d[54 + i * 4 + 2], d[54 + i * 4 + 1], d[54 + i * 4]) for i in range((off - 54) // 4)]
    return w, h, [[pal[i] for i in d[off + (h - 1 - y) * w:off + (h - y) * w]] for y in range(h)]


def decode_image(d):
    return decode_png(d) if d[:4] == b'\x89PNG' else decode_bmp(d)


class Board:
    def __init__(self, port):
        self.s = serial.Serial()
        self.s.port, self.s.baudrate, self.s.timeout = port, 115200, 0.1
        self.s.dtr = self.s.rts = False
        self.s.open()

    def until(self, marker, seconds):
        t, o = time.time(), b''
        while time.time() - t < seconds and marker not in o:
            o += self.s.read(65536)
        assert marker in o, f'no {marker} in {seconds}s: {o[-200:]}'
        return o, time.time() - t

    def cmd(self, line):
        self.s.write(b'\x15' + line.encode() + b'\n')

    def frame(self):
        self.s.reset_input_buffer()
        self.cmd('capture usb')
        o, took = self.until(b'$SEND', 120)
        o = o.replace(b'\r', b'')
        o = o[o.index(b'$SS '):]
        flags = int(o[4:6], 16)
        hexes = lambda b: bytes.fromhex(''.join(x.decode() for x in b.split(b'\n') if re.fullmatch(rb'[0-9A-F]+', x)))
        tag = o.index(b'$IM ')
        return flags, hexes(o[o.index(b'\n'):tag]), hexes(o[tag + 7:o.index(b'$SEND')]), took

    def mem(self, addr, n, aux=False):
        self.s.reset_input_buffer()
        self.cmd(f'mem {addr:x} {n:x} {int(aux)}')
        last = (addr + n - 64)
        o, t = self.until(b'@%04X' % last, 30)[0], time.time()
        while time.time() - t < 3 and not re.search(b'@%04X [0-9A-F]+\r?\n' % last, o):
            o += self.s.read(4096)
        out = bytearray(n)
        for a, h in re.findall(rb'@([0-9A-F]{4}) ([0-9A-F]+)', o):
            out[int(a, 16) - addr:int(a, 16) - addr + len(h) // 2] = bytes.fromhex(h.decode())
        return bytes(out)

    def altchar(self):
        """ALTCHARSET from GET /api/screen over the console's api framing: every image
        answers it (the debugger's status line exists only in developer builds)."""
        self.s.reset_input_buffer()
        self.cmd('api 1 GET /api/screen')
        o = self.until(b'$APE 1', 20)[0].replace(b'\r', b'')
        o = o[o.index(b'$API 1 '):]
        body = bytes.fromhex(''.join(l.decode() for l in o.split(b'\n')[1:]
                                     if re.fullmatch(rb'[0-9A-F]+', l)))
        return json.loads(body)['alt_char']


def load_font(spec):
    """Return (bytes, label) for --font rtl|<path>."""
    path = RTL_ROM if spec == 'rtl' else spec
    with open(path, encoding='ascii') as f:
        data = bytes(int(x, 16) for x in f.read().split())
    return data, path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('port', nargs='?', default='COM49')
    ap.add_argument('--http')
    ap.add_argument('--save')
    ap.add_argument('--font', default='rtl',
                    help="'rtl' (default: the generated ROM set, the one the board was flashed with) "
                         "or a .hex path")
    a = ap.parse_args()

    rom, rom_label = load_font(a.font)
    print(f'reference font: {rom_label}')
    b = Board(a.port)
    alt = b.altchar()
    flags, text, img, took = b.frame()
    page2 = flags & F_PAGE2
    hgr = b.mem(0x4000 if page2 else 0x2000, 8192) if not flags & F_TEXT and flags & F_HIRES else None
    fmt = 'PNG' if img[:4] == b'\x89PNG' else 'BMP'
    print(f'flags {flags:02X} altchar {alt} partial {bool(flags & F_PARTIAL)} | {fmt} {len(img)} bytes, '
          f'frame over USB {took:.1f}s')

    w, h, got = decode_image(img)
    assert (w, h) == (560, 384), (w, h)
    col80 = flags & F_COL80 and not flags & F_PARTIAL
    base = 0x800 if page2 else 0x400
    gfx = not flags & F_TEXT
    aux = b.mem(base, 1024, True) if col80 and (not gfx or flags & F_MIXED or (flags & F_DHIRES and not flags & F_HIRES)) else None
    aux_hgr = b.mem(0x4000 if page2 else 0x2000, 8192, True) if col80 and hgr and flags & F_DHIRES else None
    want = expected(flags, alt, text, hgr, rom, aux, aux_hgr)
    bad = sum(got[y * 2][x] != want[y][x] or got[y * 2 + 1][x] != want[y][x] for y in range(192) for x in range(560))
    print(f'pixels differing from the independent render: {bad}')

    if a.http:
        t = time.time()
        with urllib.request.urlopen(f'http://{a.http}/api/screen/capture', timeout=60) as r:
            d, ctype, partial = r.read(), r.headers['Content-Type'], r.headers['X-Capture-Partial']
        print(f'HTTP {ctype} {len(d)} bytes in {time.time() - t:.2f}s, partial={partial}, '
              f'same bytes as USB: {d == img}')
        assert decode_image(d)[:2] == (560, 384)
    if a.save:
        open(a.save, 'wb').write(img)
    b.s.close()
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
