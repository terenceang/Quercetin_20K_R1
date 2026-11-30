"""Boot splash artwork for the 720 x 480 framebuffer -> src/splash_fb.h, and a preview PNG.

  python Code/Firmware/tools/gen_splash_fb.py [preview.png]

The header holds the palette, the pixels run-length coded, and the layout that
a2_disk.c draws the live parts into (bars, drive lines, the address and its QR
code).  Text is font8x8 (public domain, src/font8x8.h) at 2x, as a2_disk.c draws it.  Needs Pillow and a Windows
font; the generated header is committed, so a firmware build needs neither.
"""
import os
import re
import sys
from PIL import Image, ImageDraw, ImageFont

W, H = 720, 480
FONT = 'C:/Windows/Fonts/arialbd.ttf'
WORDMARK = 'Quercetin //e 20K'
HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', 'src', 'splash_fb.h')
FONT8X8 = os.path.join(HERE, '..', '..', 'RTL', 'src', 'font8x8.hex')   # = src/font8x8.h

# Layout, shared with a2_disk.c through the header
# Header: "Project" over the wordmark, the stripes just under it.  Footer: the version.
KICKER, KICKER_FONT, KICKER_SIZE = 'Project', 'C:/Windows/Fonts/arial.ttf', 26
KICKER_Y, TITLE_Y = 22, 54                # tops of the ink
STRIPE_GAP, STRIPE_H = 12, 6              # the stripes start this far under the wordmark's ink
FOOT_Y = 444
LABEL_X, BAR_X, BAR_W, BAR_H = 48, 160, 280, 24
DISK_Y, WIFI_Y, NTP_Y = 186, 236, 286
NOTE_DY = 28                              # a status line under each bar
QR_X, QR_Y, QR_MOD = 500, 180, 6          # QR version 2 with a 2-module quiet zone: 29 x 6 = 174
IP_Y = 368
TXT_X, TXT_Y, TXT_DY = 48, 352, 18       # four drive lines
CLEAR_X = 470                             # x >= this is the QR code and address only; the left column ends at 460
NOTE_CHARS, NAME_CHARS = 29, 29           # what fits left of 460

# New layout for Profiles & Slots & Go/No-go dots (uncluttered: shortform footer R1-REL-261112 <PROFILE>)
STATUS_Y = 175
NOTE_Y = 200
SLOT_Y0 = 236
SLOT_DY = 24

# Palette indices the firmware draws with
BLACK, WHITE, GREEN, ORANGE, VIOLET, BLUE, FRAME, RED, DARK_GREY, YELLOW = range(10)
GREY0 = 16                                # 16..31: black to white, for the wordmark's edges
PALETTE = [(0, 0, 0), (255, 255, 255),
           (20, 245, 60), (255, 106, 60), (255, 68, 253), (20, 207, 253),   # the //e's hi-res colours
           (110, 110, 110),                                                  # FRAME (light grey)
           (240, 36, 36),                                                    # RED (no-go)
           (64, 64, 64),                                                     # DARK_GREY (empty slot)
           (250, 210, 40)] + [(0, 0, 0)] * 6 + [(v * 17,) * 3 for v in range(16)]
# Drive icons, 8 x 8 (bit 0 left), drawn 2x: ready, failed, loading
ICONS = {'ready': ([0x00, 0x40, 0x60, 0x31, 0x1B, 0x0E, 0x04, 0x00], GREEN),
         'failed': ([0x00, 0x42, 0x24, 0x18, 0x18, 0x24, 0x42, 0x00], ORANGE),
         'loading': ([0x00, 0x3C, 0x7E, 0x7E, 0x7E, 0x7E, 0x3C, 0x00], BLUE)}


def font8x8():
    return bytes(int(l, 16) for l in open(FONT8X8) if l.strip() and not l.startswith('//'))


FONT8 = font8x8()


def text(px, x, y, s, fg, scale=2):
    """font8x8, bit 0 = left, 1 = ink, 7 columns a cell: as a2_disk.c's fb_text draws it."""
    for ch in s.upper():
        c = ord(ch) & 0x7F
        for r in range(8):
            g = FONT8[c * 8 + r]
            for d in range(7):
                if (g >> d) & 1:
                    for k in range(scale * scale):
                        px[x + d * scale + k % scale, y + r * scale + k // scale] = fg
        x += 7 * scale


def build():
    img = Image.new('L', (W, H), 0)
    d = ImageDraw.Draw(img)
    size = 120
    while d.textlength(WORDMARK, font=ImageFont.truetype(FONT, size)) > W - 80:
        size -= 1
    f = ImageFont.truetype(FONT, size)
    l, t, r, b = d.textbbox((0, 0), WORDMARK, font=f)
    x0 = (W - (r - l)) // 2
    d.text((x0 - l, TITLE_Y - t), WORDMARK, font=f, fill=255)
    stripe_y = TITLE_Y + (b - t) + STRIPE_GAP
    k = ImageFont.truetype(KICKER_FONT, KICKER_SIZE)
    kl, kt, _, _ = d.textbbox((0, 0), KICKER, font=k)
    d.text((x0 + 4 - kl, KICKER_Y - kt), KICKER, font=k, fill=255)   # over the Q's stem
    g = img.load()
    out = Image.new('P', (W, H), 0)
    px = out.load()
    for y in range(H):
        for x in range(W):
            if g[x, y]:
                px[x, y] = GREY0 + g[x, y] * 15 // 255
    for i, c in enumerate((GREEN, ORANGE, VIOLET, BLUE)):
        for y in range(stripe_y + i * STRIPE_H, stripe_y + (i + 1) * STRIPE_H):
            for x in range(40, W - 40):
                px[x, y] = c
    return out


def rle(data):
    out = bytearray()
    i = 0
    while i < len(data):
        n = 1
        while i + n < len(data) and n < 255 and data[i + n] == data[i]:
            n += 1
        out += bytes((n, data[i]))
        i += n
    return out


def dot(px, cx, cy, r, col):
    for dy in range(-r, r + 1):
        for dx in range(-r, r + 1):
            if dx * dx + dy * dy <= r * r:
                px[cx + dx, cy + dy] = col


def preview(img, path):
    px = img.load()
    # 1. Go/No-go status row
    text(px, LABEL_X, STATUS_Y, 'DISK', WHITE)
    dot(px, LABEL_X + 4 * 14 + 10, STATUS_Y + 8, 5, GREEN)

    text(px, 146, STATUS_Y, 'WI-FI', WHITE)
    dot(px, 146 + 5 * 14 + 10, STATUS_Y + 8, 5, GREEN)

    text(px, 260, STATUS_Y, 'NTP', WHITE)
    dot(px, 260 + 3 * 14 + 10, STATUS_Y + 8, 5, GREEN)

    # 2. Status notes: direct SSID and time closed up (no 'NET:' prefix)
    text(px, LABEL_X, NOTE_Y, 'HOMENET  2026-11-12 06:47 UTC', FRAME)

    # 3. Slots (direct listing, no extensions on disk names)
    slots = [
        ('S1: SUPER SERIAL', GREEN),
        ('S2: (EMPTY)', DARK_GREY),
        ('S3: RAMWORKS III 16MB', GREEN),
        ('S4: MOCKINGBOARD C', GREEN),
        ('S5: (EMPTY)', DARK_GREY),
        ('S6: DISK II (DOS33)', GREEN),
        ('S7: PRODOS HD (TOTALREPLAY)', GREEN),
        ('CLK: PRODOS_CLK_PATCH', GREEN),
    ]
    y_slot = SLOT_Y0
    for s_text, col in slots:
        dot(px, LABEL_X + 6, y_slot + 8, 3, col)
        text(px, LABEL_X + 20, y_slot, s_text, WHITE if col != DARK_GREY else FRAME)
        y_slot += SLOT_DY

    # 4. Footer: shortform release tag + profile name
    text(px, LABEL_X, FOOT_Y, 'R1-REL-261112 DEFAULT', FRAME)

    # 6. QR Code
    ip = '192.168.1.208'
    code = 'CODE K7X9MN2P'
    try:
        import qrcode
        qr = qrcode.QRCode(version=2, error_correction=qrcode.constants.ERROR_CORRECT_M, box_size=QR_MOD, border=2)
        qr.add_data(f'http://{ip}/#t=K7X9MN2P')
        qr.make(fit=True)
        qimg = qr.make_image(fill_color='black', back_color='white').convert('P')
        qpx = qimg.load()
        qw, qh = qimg.size
        for qy in range(qh):
            for qx in range(qw):
                px[QR_X + qx, QR_Y + qy] = BLACK if qpx[qx, qy] == 0 else WHITE
        text(px, QR_X + (qw - 14 * len(ip)) // 2, QR_Y + qh + 8, ip, WHITE)
        text(px, QR_X + (qw - 14 * len(code)) // 2, QR_Y + qh + 30, code, WHITE)
    except Exception:
        text(px, QR_X, IP_Y, ip, WHITE)

    img.convert('RGB').save(path)


img = build()
img.putpalette([v for c in PALETTE for v in c])
packed = rle(img.tobytes())
with open(OUT, 'w', newline='\n') as f:
    f.write('/* Generated by tools/gen_splash_fb.py: the 720 x 480 boot splash, 8 bits a pixel. */\n#pragma once\n#include <stdint.h>\n')
    f.write('enum {\n')
    for k in ('W H FOOT_Y LABEL_X BAR_X BAR_W BAR_H DISK_Y WIFI_Y NTP_Y NOTE_DY QR_X QR_Y QR_MOD IP_Y TXT_X TXT_Y TXT_DY CLEAR_X NOTE_CHARS NAME_CHARS '
              'STATUS_Y NOTE_Y SLOT_Y0 SLOT_DY '
              'BLACK WHITE GREEN ORANGE VIOLET BLUE FRAME RED DARK_GREY YELLOW').split():
        f.write(f'    FB_{k} = {globals()[k]},\n')
    f.write('};\n')
    f.write('/* drive icons, 8 x 8, bit 0 left: ready, failed, loading */\n')
    f.write('static const uint8_t splash_fb_icon[3][8] = {\n')
    for k in ('ready', 'failed', 'loading'):
        f.write(' {' + ','.join(str(b) for b in ICONS[k][0]) + '},\n')
    f.write('};\n')
    f.write(f'static const uint8_t splash_fb_pal[{len(PALETTE)}][3] = {{\n')
    for c in PALETTE:
        f.write(' {%d,%d,%d},\n' % c)
    f.write('};\n')
    f.write(f'/* {len(packed)} bytes: (count, index) pairs, rows in order */\n')
    f.write(f'static const uint8_t splash_fb_rle[{len(packed)}] = {{\n')
    for i in range(0, len(packed), 32):
        f.write(' ' + ','.join(str(b) for b in packed[i:i + 32]) + ',\n')
    f.write('};\n')
if len(sys.argv) > 1:
    preview(img, sys.argv[1])
print('wrote', OUT, len(packed), 'bytes packed')
