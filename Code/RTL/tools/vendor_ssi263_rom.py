"""Vendor the SSI-263 phoneme ROM bits into the repo, one time.

Source: https://raw.githubusercontent.com/tgeczy/ssi263-speech/main/src/data/rom_bits.csv
        (MIT; the bits were read from Visual6502.org's SSI-263P die photographs)
Writes Code/RTL/src/ssi263_rom_bits.csv with a provenance header so the
generator (Code/RTL/tools/gen_ssi263_table.py) is offline afterwards.
"""
import io
import os
import sys
import urllib.request

URL = ("https://raw.githubusercontent.com/tgeczy/ssi263-speech/main/"
       "src/data/rom_bits.csv")
OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "src", "ssi263_rom_bits.csv")

HEADER = """# SSI-263 phoneme ROM, 64 phonemes x 29 bits, read from Visual6502.org's
# SSI-263P die photographs. Vendored verbatim from
#   https://github.com/tgeczy/ssi263-speech  (src/data/rom_bits.csv, MIT)
# which is where the die read, the three independent reviews and the
# field reading are documented (docs/die.md). Column names are that
# project's row labels; see Code/RTL/tools/gen_ssi263_table.py for the decode.
#
"""

text = urllib.request.urlopen(URL, timeout=60).read().decode("utf-8")
lines = [l for l in text.replace("\r\n", "\n").split("\n") if l.strip()]
body = "\n".join(l for l in lines if not l.startswith("#"))
rows = [l for l in body.split("\n") if l.startswith("0x")]
assert len(rows) == 64, len(rows)

with io.open(OUT, "w", encoding="ascii", newline="\n") as f:
    f.write(HEADER + body + "\n")
print(f"wrote {OUT}: 64 rows")
