"""Speak on the Mockingboard SSI-263 and let the operator listen.

Two modes, both at the Applesoft prompt (slot 7 unmounted, cold boot):

  --phoneme N   one phoneme, repeated by the chip forever at RATE=0 (64 ms
                per repetition).  This is what a single POKE does on a real
                card too: it buzzes.  Use it to confirm sound comes out.
  --phrase      type and RUN a BASIC sequencer that writes the next phoneme
                each time the chip's A/!R fires (VIA 1 IFR CA1, $C48D bit 1),
                so a list of phonemes plays in order.  This is the only way
                the chip makes anything that resembles speech: it plays one
                phoneme at a time and software has to feed it.

Nothing here can hear the result; the operator judges.
"""
import argparse
import sys
import time

sys.path.insert(0, "Tools")
from disk_smoke import Board  # noqa: E402  (board_smoke's Board, plus POST bodies)

HD = "/sdcard/Disks/TotalReplay.hdv"

PHRASE = [0x2B, 0x0A, 0x20, 0x11, 0, 0x2B, 0x0A, 0x20, 0x11, 0, -1]

# $C440 = chip 0 reg 0 (DUR + phoneme), $C441 = reg 1 (inflection I10..I3),
# $C442 = reg 2 (RATE + I11/I2..I0), $C443 = reg 3 (CTL + amplitude),
# $C48D = VIA 1 IFR (bit 1 = CA1 = chip 0 A/!R).
#
# Pitch is the datasheet law XCK / (8 * (4096 - I)) with I a 12-bit value split
# over regs 1 and 2: reg 1 = 123 plus reg 2 bit 3 (0x08) gives I = 3032, ~117 Hz.
#
# The phonemes are the chip's own ROM codes: 0x2B HVC (the H closure), 0x0A EH,
# 0x20 L, 0x11 O -- so the data below says "hello", twice, with a pause after.
PROGRAM = """90 POKE 50244,233
100 POKE 50241,123
110 POKE 50242,8
120 POKE 50317,2
130 POKE 50243,15
140 READ P
150 IF P < 0 THEN 240
160 POKE 50317,2
170 POKE 50240,192+P
180 FOR J = 1 TO 3000
190 IF (PEEK(50317) AND 2) <> 0 THEN 220
200 NEXT J
210 PRINT "NO A/R ON ";P: GOTO 240
220 GOTO 140
230 DATA 43,10,32,17,0,43,10,32,17,0,-1
240 POKE 50243,240
250 END"""


def screen(board, rows=24):
    _, _, body = board.api("GET", "/api/screen/text")
    return body.decode("ascii", "replace").splitlines()[-rows:]


def wait_text(board, needle, timeout=20.0):
    end = time.time() + timeout
    while time.time() < end:
        if any(needle in ln for ln in screen(board)):
            return True
        time.sleep(0.5)
    return False


def to_applesoft(board):
    """Unmount the HD, cold boot, wait for the Applesoft prompt."""
    print("  unmounting slot 7 drive 1")
    board.api("POST", "/api/disks/unmount", {"slot": 7, "drive": 1})
    time.sleep(1.0)
    board.console("coldreset")
    if not wait_text(board, "]", 25.0):
        print("  (no Applesoft prompt seen)")
        for ln in screen(board, 6):
            print("  | " + ln.rstrip())
        return False
    return True


def to_dos(board):
    print("  restoring slot 7 drive 1 and cold-booting")
    board.api("POST", "/api/disks/mount", {"slot": 7, "drive": 1, "path": HD})
    time.sleep(1.0)
    board.console("coldreset")
    time.sleep(8.0)


def single(board, args):
    for line in ("POKE 50244,233",   # filter frequency: $FF (power-on) is silent
                 "POKE 50241,123",
                 "POKE 50242,8",
                 f"POKE 50240,{192 + (args.phoneme & 63)}",
                 f"POKE 50243,{args.amp & 15}"):
        print("  > " + line)
        board.console("type " + line)
        time.sleep(0.7)
    print(f"  one phoneme, repeated by the chip, {args.listen:g} s")
    time.sleep(args.listen)
    print("  > POKE 50243,240  (CTL=1: power-down)")
    board.console("type POKE 50243,240")
    time.sleep(1.0)


def phrase(board, args):
    # Enter the listing, then RUN it.  Applesoft tokenises each line on Return.
    for line in PROGRAM.splitlines():
        board.console("type " + line)
        time.sleep(0.25)
    if not wait_text(board, "250 END", 10.0):
        print("  (the listing did not land; dumping the screen)")
        for ln in screen(board, 10):
            print("  | " + ln.rstrip())
        return
    n = len([p for p in PHRASE if p >= 0])
    print(f"  > RUN   ({n} phonemes, one per A/!R, 64 ms each)")
    board.console("type RUN")
    time.sleep(1.0 + 0.08 * n)
    time.sleep(args.listen)
    for ln in screen(board, 6):
        if ln.strip():
            print("  | " + ln.rstrip())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("port", nargs="?", default="COM49")
    ap.add_argument("--listen", type=float, default=0.0,
                    help="extra seconds to wait with the single phoneme still playing")
    ap.add_argument("--phoneme", type=int, default=8)
    ap.add_argument("--amp", type=int, default=15)
    ap.add_argument("--phrase", action="store_true",
                    help="run the BASIC phoneme sequencer instead of one phoneme")
    args = ap.parse_args()

    board = Board(args.port)
    if not board.wait_ready():
        return 1
    try:
        if not to_applesoft(board):
            return 1
        if args.phrase:
            phrase(board, args)
        else:
            single(board, args)
        to_dos(board)
    finally:
        board.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
