"""Did the SRAM functional test (src/sram_test.v) pass?  Reads the console
`frame` dump (four RX_FRAME: lines).  Needs the normal firmware with the
`frame` command.  Importable: sram_test_run.py reuses read_frame/verdict.

  python Code/RTL/tools/sram_test_read.py [COM49] [poll seconds, default 1.0]
"""
import serial, sys, time

STAGES = {0: 'idle', 1: 'data walk', 2: 'write sweep', 3: 'read sweep',
          4: 'retention wait', 5: 'retention read', 6: 'done'}


def read_frame(s):
    """One `frame` dump -> 64 ints, or None (no frame / old firmware / the
    magic at byte 48 missing)."""
    s.reset_input_buffer()
    s.write(b'frame\r\n')
    end = time.time() + 3
    lines = []
    while time.time() < end:
        l = s.readline().decode('utf-8', 'replace')
        if 'RX_FRAME:' in l:
            lines.append([int(x, 16) for x in l.split('RX_FRAME:')[1].split()])
            if len(lines) == 4:      # the whole 64-byte frame
                f = [b for ln in lines for b in ln]
                return f if f[48] == 0x5A else None
    return None


def verdict(a, b):
    """Print the state two polls (a, b) agree on; returns the process exit code."""
    key = lambda f: tuple(f[46:58])
    fail, done, stage, errors = b[49], b[50], b[51], b[52]
    bad = b[53] | b[54] << 8 | b[55] << 16
    locked, captured = b[56], b[57]
    tally = b[16:24]

    if key(a) != key(b):
        print(f'RUNNING  stage {STAGES.get(stage, stage)} fail={fail} done={done} errors={errors} '
              f'at physical ${bad:05X}  exp ${b[46]:02X} act ${b[47]:02X}')
        return 2
    print(f'bit-error tally D7..D0: {" ".join(f"{t:3d}" for t in reversed(tally))}')
    print(f'fail={fail} done={done} locked={locked} captured={captured}')
    if not done:
        print(f'STALLED  stage {STAGES.get(stage, stage)} fail={fail} errors={errors} '
              f'at physical ${bad:05X}  exp ${b[46]:02X} act ${b[47]:02X}')
        return 3
    if fail:
        print(f'FAIL     {errors} mismatch(es), first at physical ${bad:05X} '
              f'(bank A16={bad >> 16}, SRAM_A12={(bad >> 12) & 1})  '
              f'exp ${b[46]:02X} act ${b[47]:02X} xor ${b[46] ^ b[47]:02X}')
        print(f'         the tally names the marginal data line(s)')
        return 1
    print(f'PASS     all 131072 x 8 bits: data walk, full address sweep and '
          f'retention after ~146 ms, 0 errors')
    return 0


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else 'COM49'
    gap = float(sys.argv[2]) if len(sys.argv) > 2 else 1.0
    s = serial.Serial()
    s.port = port
    s.baudrate = 115200
    s.dtr = False       # DTR or RTS on would reset the ESP32
    s.rts = False
    s.timeout = 0.2
    s.open()
    try:
        a = read_frame(s)
        time.sleep(gap)
        b = read_frame(s)
    finally:
        s.close()
    if not a or not b:
        sys.exit('NO-FRAME: sram_test not loaded, or a firmware without the `frame` command')
    sys.exit(verdict(a, b))


if __name__ == '__main__':
    main()
