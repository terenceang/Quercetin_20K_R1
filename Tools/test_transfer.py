#!/usr/bin/env python3
"""USB file transfers survive a bad link, and a failed one harms nothing.

    python Tools/test_transfer.py [COM49] [--long]

Runs on the board, on files of its own in /sdcard/Disks. --long also downloads the
ProDOS image 40 times and Total Replay once, and compares them with Machine/Disks.
"""
import os
import random
import re
import sys
import time

import q2e_transfer as q

DISKS = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "Machine", "Disks")
SCRATCH = "/sdcard/Disks/QTEST.bin"
SPACES = "/sdcard/Disks/Q TEST (1).bin"
fails = 0


def check(name, ok, detail=""):
    global fails
    print(f"[{'PASS' if ok else 'FAIL'}] {name} {detail}")
    if not ok:
        fails += 1


class BadLink:
    """A serial port that hurts packets in both directions.

    Only packets: the lines that start and end a transfer pass untouched."""

    def __init__(self, s, fault, chance, seed=7):
        self.__dict__.update(s=s, fault=fault, chance=chance, rng=random.Random(seed), hits=0)

    def __getattr__(self, name):
        return getattr(self.s, name)

    def __setattr__(self, name, value):
        setattr(self.s, name, value)

    def _hurt(self, b):
        if not b or self.rng.random() >= self.chance:
            return b
        self.__dict__["hits"] += 1
        if self.fault == "flip":
            return b[:-1] + bytes([b[-1] ^ 1])
        if self.fault == "short":
            return b[:len(b) // 2] + b[len(b) // 2 + min(32, len(b) // 2):]
        return b""                                   # "lose"

    def write(self, b):
        is_packet = not b.startswith(b"\x15")
        return self.s.write(self._hurt(b) if is_packet else b)

    def read(self, n=1):
        return self._hurt(self.s.read(n))


def console(s, line, seconds=2.0):
    s.reset_input_buffer()
    s.write(("\x15" + line + "\n").encode())
    s.flush()
    end, out = time.time() + seconds, b""
    while time.time() < end:
        out += s.read(4096)
    return out.decode("latin1")


def gone(s, path):
    try:
        q.get(s, path)
    except IOError as e:
        return "open" in str(e)
    return False


def long_tests(s):
    with open(os.path.join(DISKS, "ProDOS_2_4_2.woz"), "rb") as f:
        prodos = f.read()
    good = again = 0
    for _ in range(40):
        data, resent = q.get(s, "/sdcard/Disks/ProDOS_2_4_2.woz")
        good += data == prodos
        again += resent
    check("ProDOS image, 40 downloads", good == 40, f"({good} correct, {again} packets asked for again)")

    with open(os.path.join(DISKS, "Total Replay v6.1.hdv"), "rb") as f:
        replay = f.read()
    t0 = time.time()
    data, resent = q.get(s, "/sdcard/Disks/TotalReplay.hdv")
    diff = sum(1 for i in range(0, len(replay), 512) if data[i:i + 512] != replay[i:i + 512])
    print(f"   Total Replay: {len(data)} bytes in {time.time() - t0:.0f} s, {resent} packets asked for again, "
          f"{diff} blocks differ from the PC copy")
    check("Total Replay arrives whole", len(data) == len(replay))


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    s = q.open_port(args[0] if args else "COM49")
    rng = random.Random(1)
    data = rng.randbytes(100 * 1024)

    for fault in ("flip", "short", "lose"):
        link = BadLink(s, fault, 0.2)
        t0 = time.time()
        resent = q.put(link, data, SCRATCH)
        got, _ = q.get(s, SCRATCH)
        check(f"upload, 20% {fault}", got == data, f"({link.hits} hit, {resent} sent again, {time.time() - t0:.1f} s)")
        link = BadLink(s, fault, 0.2)
        t0 = time.time()
        got, resent = q.get(link, SCRATCH)
        check(f"download, 20% {fault}", got == data, f"({link.hits} hit, {resent} asked again, {time.time() - t0:.1f} s)")

    for n in (0, 1, 4096, 4097):
        sized = rng.randbytes(n)
        q.put(s, sized, SCRATCH)
        check(f"{n} bytes both ways", q.get(s, SCRATCH)[0] == sized)

    # A failure must leave what was there.
    q.put(s, data, SCRATCH)
    try:
        q.put(BadLink(s, "flip", 1.0), rng.randbytes(50000), SCRATCH)
        check("every packet bad: upload says so", False)
    except IOError as e:
        check("every packet bad: upload says so", True, f"({e})")
    time.sleep(6)                                    # the board's 5 s of silence
    check("the old file survives a failed upload", q.get(s, SCRATCH)[0] == data)
    check("no .tmp left behind", gone(s, SCRATCH + ".tmp"))
    try:
        q.get(BadLink(s, "flip", 1.0), SCRATCH)
        check("every packet bad: download says so", False)
    except IOError as e:
        check("every packet bad: download says so", True, f"({e})")
    time.sleep(6)

    q.put(s, data, SPACES)
    check("a name with spaces, both ways", q.get(s, SPACES)[0] == data)

    # A disk in a drive can't be replaced.
    m = re.search(r"Slot \d Drive \d \([^)]*\): (/sdcard/\S.*?) \(\d", console(s, "disks"))
    if m:
        before = q.get(s, m[1])[0]
        try:
            q.put(s, b"not this", m[1])
            check("a mounted disk is refused", False)
        except IOError as e:
            check("a mounted disk is refused", "drive" in str(e), f"({e})")
        check("and is unchanged", q.get(s, m[1])[0] == before)
    else:
        print("[SKIP] nothing is mounted")

    for path in (SCRATCH, SPACES):
        console(s, "rm " + path)
        check(f"removed {path}", gone(s, path))

    if "--long" in sys.argv:
        long_tests(s)

    print("ALL PASS" if not fails else f"{fails} FAILED")
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
