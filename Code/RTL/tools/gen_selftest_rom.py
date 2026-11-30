"""Boot-screen and font ROMs for the self-test bitstream (src/selftest.v).

  python Code/RTL/tools/gen_selftest_rom.py [font8x8_basic.h]

Writes src/selftest_chr.hex and src/selftest_attr.hex (90 x 30 cells at 128 per row;
attr 0 white, 1 green, 2 red, 3 yellow)
and, given the header, src/font8x8.hex. The font is font8x8_basic.h by Daniel
Hepper (public domain, from the IBM VGA fonts):
https://github.com/dhepper/font8x8. Bit 0 of each row is the leftmost pixel.
"""
import pathlib
import re
import sys

SRC = pathlib.Path(__file__).resolve().parent.parent / 'src'
COLS, ROWS, TOTAL_ROWS, PITCH = 90, 30, 32, 128
WHITE, GREEN, RED, YELLOW = 0, 1, 2, 3

if len(sys.argv) > 1:
    rows = re.findall(r'\{\s*(0x[^}]*)\}', open(sys.argv[1], encoding='utf-8').read())
    glyphs = [[int(v, 16) for v in r.split(',')] for r in rows[:128]]
    assert len(glyphs) == 128 and all(len(g) == 8 for g in glyphs)
    (SRC / 'font8x8.hex').write_text(
        '// font8x8_basic (public domain, D. Hepper / IBM VGA), 128 glyphs x 8 rows, bit 0 = left\n'
        + '\n'.join(f'{b:02x}' for g in glyphs for b in g) + '\n')

screen = [[(ord(' '), WHITE)] * PITCH for _ in range(TOTAL_ROWS)]


def put(row, col, text, attr=WHITE):
    for i, ch in enumerate(text):
        screen[row][col + i] = (ord(ch), attr)


put(0, 1, 'Q2e Rev1 self-test', YELLOW)
put(1, 1, '-' * 88)
put(3, 1, 'FPGA up: HDMI OK. Waiting for Copper (ESP32) over the SPI link ...')
put(5, 1, 'If this stays, see the ESP32 USB console (115200) for the results.')
put(27, 1, '-' * 88)
for name, part in (('chr', 0), ('attr', 1)):
    (SRC / f'selftest_{name}.hex').write_text(
        f'// selftest boot screen {name}: 30 rows x 128 (tools/gen_selftest_rom.py)\n'
        + '\n'.join(f'{cell[part]:02x}' for r in screen for cell in r) + '\n')
print('wrote', SRC / 'selftest_chr.hex', SRC / 'selftest_attr.hex')
