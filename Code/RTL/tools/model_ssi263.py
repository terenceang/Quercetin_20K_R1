"""Fixed-point model of the RTL synth, to size the output gain and sanity-check
phoneme levels before touching the Verilog.  Mirrors ssi263's sample sequencer
exactly (18-bit signed states, 8-bit alphas, 26-bit product register).
"""
import io
import math
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import gen_ssi263_table as g

FS = g.FS
rows = {r["code"]: r for r in g.load()}


class Ssi:
    def __init__(self, code, amp=15, pitch_i=3072):
        r = rows[code]
        self.va = 0 if r["bits"]["b04"] else r["VA"] << 4
        self.fa = 0 if r["bits"]["b03"] else r["FA"] << 4
        self.a = [g.alpha(g.HZ[i][r[f]]) for i, f in enumerate(("F1", "F2", "F3"))]
        self.fric = 0 if r["bits"]["b03"] else 1
        self.voiced = 0 if r["bits"]["b04"] else 1
        self.amp = amp
        f = g.XCK / (8.0 * (4096 - pitch_i))
        self.pinc = int(round(g.PHASE * f / FS))
        self.phase = 0
        self.lfsr = 0xACE1
        self.s = [0, 0, 0]
        self.out = 0

    def sample(self):
        ph16 = self.phase
        self.phase = (self.phase + self.pinc) & 0xFFFF
        self.lfsr = ((self.lfsr << 1) | (((self.lfsr >> 15) ^ (self.lfsr >> 13) ^
                                          (self.lfsr >> 12) ^ (self.lfsr >> 10)) & 1)) & 0xFFFF
        x = 0
        if self.voiced:
            x += self.va if (ph16 & 0x8000) else -self.va
        if self.fric:
            x += self.fa if (self.lfsr & 1) else -self.fa
        d1 = x - self.s[0]
        self.s[0] += (d1 * self.a[0]) >> 8
        d2 = (x if self.fric else self.s[0]) - self.s[1]
        self.s[1] += (d2 * self.a[1]) >> 8
        d3 = self.s[1] - self.s[2]
        self.s[2] += (d3 * self.a[2]) >> 8
        self.out = self.s[0] - self.s[2]
        return self.out


def run(code, shift_guess=None):
    m = Ssi(code)
    n = int(FS * 0.2)
    peak = 0
    for _ in range(n):
        v = m.sample()
        peak = max(peak, abs(v))
    return peak


def main():
    print("phoneme peaks (pre gain) at amp=15, pitch I=3072 (~125 Hz):")
    for code, name in [(8, "A"), (0x0E, "AH"), (1, "E"), (0x11, "O"),
                       (0x20, "L"), (0x37, "M"), (0x30, "S"), (0x2F, "Z"),
                       (0x27, "P"), (0x0, "PA")]:
        print("  %-3s peak %6d" % (name, run(code)))
    pk = max(run(c) for c in range(64))
    print("max over all 64: %d -> amp=15 needs a shift of %d for ~12000"
          % (pk, round(math.log2(pk * 15 / 12000.0)) if pk else 0))


if __name__ == "__main__":
    main()
