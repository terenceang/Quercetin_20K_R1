"""Ask the board whether it is actually working, and fail loudly if not.

  python Tools/board_smoke.py [COM49] [--expect-screen TEXT] [--expect-drives s6d1,...]
                              [--no-drives] [--expect-track N] [--reset]
                              [--type "PRINT PEEK(57350)"] [--expect-after 196]
                              [--expect-after "..."]   (repeatable)

Runs after a firmware or FPGA flash.  It takes the same two routes the Web UI
does, over USB, so it checks the whole chain: the console, the API dispatcher,
the 64-byte SPI frame, the telemetry decode and (for the screen) the VRAM
capture engine.

Checks
  /api/status        resb high (CPU running), DDR3 calibrated
  /api/screen/text   24 rows; optionally a substring that must appear
  disks              the drives A2CONFIG.TXT asks for are mounted
                     (--no-drives instead requires every drive empty)
  --expect-track N   the floppy head reached track N and the motor stopped: the
                     only check that proves the boot disk actually loaded (a
                     timing-clean bitstream can still fail to sync; see
                     Documents/Guides/BOOT_SEQUENCE.md)

ROM smoke: --reset releases the CPU after a bare SRAM load, and --type /
--expect-after type a BASIC line into the //e keyboard and require the answer
on screen.  Reading PEEK(<address>) is how a specific ROM image is proven to
be the one the CPU is actually fetching.  Give one --expect-after per --type
and they are paired: each line is typed, then its answer is waited for before
the next line, because the //e keyboard latch holds a single key and a line
typed during a running BASIC loop is lost.

Exit status is non-zero on any failed check, so it can gate a release.

Needs pyserial (the PlatformIO venv has it):
  python Tools/board_smoke.py COM49
"""
import argparse
import re
import sys
import time
import zlib

try:
    import serial
except ImportError:
    sys.exit("needs pyserial: run it with the PlatformIO python, or pip install pyserial")

API_RE = re.compile(r'\$API (\d+) (\d+) (\S+) (\d+) ([0-9A-Fa-f]{8})')


def drain(ser, idle=1.2, cap=25.0):
    """Read until the line goes quiet, so a slow reply is not truncated."""
    end = time.time() + cap
    last = time.time()
    buf = bytearray()
    while time.time() < end:
        chunk = ser.read(4096)
        if chunk:
            buf += chunk
            last = time.time()
        elif time.time() - last > idle:
            break
    return buf.decode('utf-8', 'replace')


def send(ser, line):
    ser.write((line + '\r\n').encode())
    ser.flush()


class Board:
    def __init__(self, port, baud=115200):
        self.ser = serial.Serial()
        self.ser.port, self.ser.baudrate, self.ser.timeout = port, baud, 0.2
        self.ser.dtr = self.ser.rts = False      # do not reset the board into the bootloader
        self.ser.open()
        self.ser.reset_input_buffer()
        self.next_id = 1

    def close(self):
        self.ser.close()

    def api(self, method, path):
        """One API call over the console's `api` framing; returns (status, type, body)."""
        rid = self.next_id
        self.next_id += 1
        send(self.ser, f'api {rid} {method} {path}')
        text = drain(self.ser)
        m = API_RE.search(text)
        if not m or int(m.group(1)) != rid:
            raise RuntimeError(f'no $API frame for {method} {path}:\n{text[:400]}')
        status, ctype, length, expected_crc = int(m.group(2)), m.group(3), int(m.group(4)), int(m.group(5), 16)
        rest = text[m.end():]
        # The body is hex from the header to $APE <id>, 64 bytes a row, so the
        # last row is short: take every even-length pure-hex line, not just the
        # full 128-character ones.
        end = rest.find(f'$APE {rid}')
        if end < 0:
            raise RuntimeError(f'missing $APE {rid} terminator for {method} {path}')
        rest = rest[:end]
        hexs = ''.join(l.strip() for l in rest.splitlines()
                       if re.fullmatch(r'[0-9A-Fa-f]+', l.strip()) and len(l.strip()) % 2 == 0)
        body = bytes.fromhex(hexs) if hexs else b''
        if len(body) != length:
            raise RuntimeError(f'$API length mismatch for {method} {path}: got {len(body)}, expected {length}')
        actual_crc = zlib.crc32(body) & 0xFFFFFFFF
        if actual_crc != expected_crc:
            raise RuntimeError(
                f'$API CRC32 mismatch for {method} {path}: got {actual_crc:08X}, expected {expected_crc:08X}'
            )
        return status, ctype, body

    def console(self, line):
        send(self.ser, line)
        return drain(self.ser)

    def wait_ready(self, timeout=45):
        """Block until the console answers, because this usually runs right after
        a flash and the board spends ~10 s in the bootloader and the join."""
        end = time.time() + timeout
        while time.time() < end:
            self.ser.reset_input_buffer()
            reply = self.console('status')
            if 'Apple //e status' in reply:
                return True
            time.sleep(1.0)
        return False


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('port', nargs='?', default='COM49')
    ap.add_argument('--expect-screen', default=None,
                    help='a string the //e text screen must reach')
    ap.add_argument('--screen-timeout', type=float, default=20.0,
                    help='seconds to wait for the //e to boot to --expect-screen')
    ap.add_argument('--expect-drives', default=None,
                    help='comma list of drives that must be mounted, e.g. s6d1')
    ap.add_argument('--no-drives', action='store_true',
                    help='require every drive empty (clean-machine ROM boot)')
    ap.add_argument('--expect-track', type=float, default=None, metavar='N',
                    help='require the floppy head to have reached track N (>=2 '
                         'proves the boot disk actually loaded) and the motor to be off')
    ap.add_argument('--reset', action='store_true',
                    help='cold-reset the //e first (releases a bare SRAM load)')
    ap.add_argument('--type', action='append', default=[], metavar='TEXT',
                    help='type a line into the //e keyboard, Return included (repeatable)')
    ap.add_argument('--expect-after', action='append', default=[], metavar='TEXT',
                    help='a string the screen must reach after the --type lines (repeatable)')
    args = ap.parse_args()

    checks = []

    def check(name, ok, detail=''):
        checks.append((name, ok, detail))
        print(f"  {'PASS' if ok else 'FAIL'}  {name}" + (f'  ({detail})' if detail and not ok else ''))

    board = Board(args.port)
    try:
        if not board.wait_ready():
            print(f"FAIL: the console on {args.port} never answered `status`")
            return 1

        if args.reset:
            board.console('reset')
            time.sleep(6.0)         # ROM sign-on + prompt
        else:
            # Copper owns the CPU release (Q2E_CMD_SYS_RUN): after a firmware
            # flash or a gateware reload the CPU stays held until the mounts are
            # done (up to ~10 s with the splash + Wi-Fi).  Wait for it instead of
            # sampling RESB in the middle of the boot.
            # Documents/Guides/BOOT_SEQUENCE.md.
            deadline = time.time() + 40.0
            while time.time() < deadline:
                try:
                    _, _, b = board.api('GET', '/api/status')
                    if __import__('json').loads(b).get('resb'):
                        break
                except Exception:
                    pass
                time.sleep(1.0)

        status, _, body = board.api('GET', '/api/status')
        check('/api/status answers 200', status == 200, f'HTTP {status}')
        try:
            st = __import__('json').loads(body)
            check('/api/status is JSON', True)
        except Exception as exc:                    # noqa: BLE001 - report, do not hide
            check('/api/status is JSON', False, f'{exc}: {body[:80]!r}')
            st = {}
        check('CPU is running (RESB high)', bool(st.get('resb')), f"resb={st.get('resb')}")
        check('DDR3 is calibrated', bool(st.get('pll')), f"pll={st.get('pll')}")
        if st:
            print(f"        fw={st.get('fw')} video_mode=0x{int(st.get('video_mode', 0)):02X}")

        status, ctype, body = board.api('GET', '/api/screen/text')
        rows = body.decode('ascii', 'replace').rstrip('\n').split('\n') if body else []
        check('/api/screen/text returns 24 rows', len(rows) == 24, f'{len(rows)} rows')
        if args.expect_screen:
            # The //e takes a few seconds to boot after the ESP32 console is up,
            # so this waits for the screen rather than sampling it once.
            deadline = time.time() + args.screen_timeout
            text = body.decode('ascii', 'replace')
            while args.expect_screen not in text and time.time() < deadline:
                time.sleep(1.0)
                _, _, body = board.api('GET', '/api/screen/text')
                text = body.decode('ascii', 'replace')
            check(f'screen shows {args.expect_screen!r}', args.expect_screen in text)

        if args.type:
            def wait_for(expected):
                deadline = time.time() + args.screen_timeout
                _, _, body = board.api('GET', '/api/screen/text')
                text = body.decode('ascii', 'replace')
                while expected not in text and time.time() < deadline:
                    time.sleep(1.0)
                    _, _, body = board.api('GET', '/api/screen/text')
                    text = body.decode('ascii', 'replace')
                check(f'after typing, screen shows {expected!r}', expected in text)

            if len(args.expect_after) == len(args.type):
                # One line at a time.  The //e keyboard latch holds one key, so
                # a line typed while an earlier BASIC loop is still running is
                # lost; waiting for each answer first keeps the assertions
                # honest (and makes the pairing obvious in the profile).
                for line, expected in zip(args.type, args.expect_after):
                    board.console('type ' + line)
                    wait_for(expected)
            else:
                for line in args.type:
                    board.console('type ' + line)
                for expected in args.expect_after:
                    wait_for(expected)

        disks = board.console('disks')
        failed = re.findall(r'Slot \d Drive \d \([^)]*\): \(empty\)', disks)
        mounted = len(re.findall(r'Slot \d Drive \d \([^)]*\): /sdcard/', disks))
        if args.no_drives:
            check('all drives are empty', mounted == 0, f'{mounted} mounted')
        else:
            check('at least one drive is mounted', mounted > 0, f'{mounted} mounted, {len(failed)} empty')
        if args.expect_drives:
            for drv in [d.strip().lower() for d in args.expect_drives.split(',') if d.strip()]:
                slot, unit = int(drv[1]), int(drv[3])
                label = f'Slot {slot} Drive {unit}'
                ok = bool(re.search(re.escape(label) + r' \([^)]*\): /sdcard/', disks))
                check(f'{drv} is mounted', ok)
        if args.expect_track is not None:
            # The one check that proves the disk actually booted: the head only
            # reaches track 2+ by reading sectors, and the motor stops when the
            # load ends (it has a ~1 s spin-down).  A bitstream can be
            # timing-clean and still never sync a nibble
            # (Documents/Guides/BOOT_SEQUENCE.md 3, item 7), so gate on this.
            m = re.search(r'QTR=(\d+) \(Trk ([\d.]+)\)', disks)
            track = float(m.group(2)) if m else -1.0
            check(f'head reached track {args.expect_track}', track >= args.expect_track,
                  f'head at {track}')
            deadline = time.time() + 6.0
            while 'mot=0' not in disks and time.time() < deadline:
                time.sleep(0.5)
                disks = board.console('disks')
            check('floppy motor stopped (load finished)', 'mot=0' in disks, 'motor still on')
    finally:
        board.close()

    bad = [c for c in checks if not c[1]]
    print()
    if bad:
        print(f"FAIL: {len(bad)} of {len(checks)} checks failed")
        return 1
    print(f"PASS: {len(checks)} checks")
    return 0


if __name__ == '__main__':
    sys.exit(main())
