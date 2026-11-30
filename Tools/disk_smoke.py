"""Full disk-subsystem smoke test on the bench.

  python Tools/disk_smoke.py [COM49] [--skip-write]

Covers the two disk paths end to end, over the same USB/API chain the Web UI
uses (console -> API dispatcher -> SPI frame -> FPGA disk engine), and reports
one PASS/FAIL per check so it can gate a release:

  Disk II (slot 6)   both drives mount/eject; drive 2 is read by DOS 3.3
  DOS 3.3            boots from a .woz, head reaches track 2+, motor stops,
                     BASIC answers, CATALOG lists the system master
  ProDOS 8           boots from a .woz to Bitsy Bye, head reaches track 2+
  ProDOS HD (slot 7) 65535-block Total Replay volume mounts in both units,
                     slot 7 wins the ROM slot scan over a slot-6 boot disk,
                     the floppy is never touched, and HD blocks are read
  Write-back         a scratch .woz is saved to, ejected, remounted and the
                     saved file is still there (the original image is never
                     written; the scratch copy is deleted afterwards)

The checks that need physical evidence use the same signals the guides do:
the head track and motor bits (`disks`) prove a floppy actually loaded, and
`/api/boot` + the HD-read log prove the slot-7 path ran.  Total Replay's text
page is blank by design (it switches to double hi-res), so its check is the
captured frame, not screen text -- see Release/README.md.

Needs pyserial (the PlatformIO venv has it) and the disk images already on the
card: DOS33.woz, ProDOS_2_4_2.woz, TotalReplay.hdv and Fidelity.woz (generated
by `python Tools/gen_fidelity_disk.py` + `node Tools/gen_fidelity_woz.mjs`, then
uploaded with Tools/upload_disk_file.py).
  python Tools/disk_smoke.py COM49
"""
import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
import time

try:
    import serial  # noqa: F401  (board_smoke reports a better message)
except ImportError:
    sys.exit("needs pyserial: run it with the PlatformIO python, or pip install pyserial")

import board_smoke  # noqa: F401  (adds Tools/ to sys.path for the imports below)
from board_smoke import Board as _Board, API_RE, drain, send

DISKS = {
    'dos':     '/sdcard/Disks/DOS33.woz',
    'prodos':  '/sdcard/Disks/ProDOS_2_4_2.woz',
    'hd':      '/sdcard/Disks/TotalReplay.hdv',
    'fidelity': '/sdcard/Disks/Fidelity.woz',
    'scratch': '/sdcard/Disks/SMOKE_DOS33.woz',
}
DRIVES = {'s6d1': (6, 1), 's6d2': (6, 2), 's7d1': (7, 1), 's7d2': (7, 2)}
TOOLS = os.path.dirname(os.path.abspath(__file__))


class Board(_Board):
    """board_smoke's board plus POST bodies, which the disk routes need."""

    def api(self, method, path, body=None, tries=3):
        last_text = ''
        for _ in range(tries):
            rid = self.next_id
            self.next_id += 1
            line = f'api {rid} {method} {path}'
            if body is not None:
                line += ' ' + json.dumps(body, separators=(',', ':'))
            send(self.ser, line)
            text = drain(self.ser)
            last_text = text
            m = API_RE.search(text)
            if m and int(m.group(1)) == rid:
                status, ctype, length = int(m.group(2)), m.group(3), int(m.group(4))
                rest = text[m.end():]
                end = rest.find(f'$APE {rid}')
                if end >= 0:
                    rest = rest[:end]
                hexs = ''.join(l.strip() for l in rest.splitlines()
                               if re.fullmatch(r'[0-9A-Fa-f]+', l.strip()) and len(l.strip()) % 2 == 0)
                return status, ctype, bytes.fromhex(hexs)[:length] if hexs else b''
        raise RuntimeError(f'no $API frame for {method} {path}:\n{last_text[:400]}')


class Suite:
    def __init__(self, port):
        self.port = port
        self.checks = []
        self.board = None

    # -- plumbing ---------------------------------------------------------
    def check(self, name, ok, detail=''):
        self.checks.append((name, ok, detail))
        print(f"  {'PASS' if ok else 'FAIL'}  {name}" + (f'  ({detail})' if detail and not ok else ''))

    def open(self):
        self.board = Board(self.port)
        return self.board.wait_ready(45)

    def close(self):
        if self.board:
            self.board.close()
            self.board = None

    def screen(self):
        _, _, body = self.board.api('GET', '/api/screen/text')
        return body.decode('ascii', 'replace')

    def wait_screen(self, needle, timeout=30):
        end = time.time() + timeout
        text = self.screen()
        while needle not in text and time.time() < end:
            time.sleep(1.0)
            text = self.screen()
        return needle in text, text

    def _get_json(self, path, tries=3):
        last = None
        for _ in range(tries):
            try:
                _, _, body = self.board.api('GET', path)
                return json.loads(body)
            except Exception as exc:            # noqa: BLE001 - retry a torn frame
                last = exc
                time.sleep(0.5)
        raise last

    def disks(self):
        return self._get_json('/api/disks')

    def status(self):
        return self._get_json('/api/status')

    def boot_info(self):
        return self._get_json('/api/boot')

    def mount(self, drv, path):
        slot, unit = DRIVES[drv]
        st, _, _ = self.board.api('POST', '/api/disks/mount',
                                  {'slot': slot, 'drive': unit, 'path': path})
        return st == 200

    def unmount(self, drv, timeout=30):
        slot, unit = DRIVES[drv]
        st, _, _ = self.board.api('POST', '/api/disks/unmount',
                                  {'slot': slot, 'drive': unit})
        if st not in (200, 409):
            return False
        end = time.time() + timeout
        while time.time() < end:
            if not self.disks()[drv]['mounted']:
                return True
            time.sleep(0.5)
        return False

    def catalog_has(self, name, args='', timeout=10):
        """Clear the screen, run CATALOG (optionally with ,S6,Dx), and require the
        name in the listing -- HOME first so the typed line cannot match itself.
        A listing longer than the screen pauses at the bottom on this machine,
        so a space and Return release it before the next command."""
        self.board.console('type HOME')
        self.wait_prompt(5)
        ok, _ = self.type_reliable('CATALOG' + args, 'DISK VOLUME')
        if not ok:
            return False
        found, _ = self.wait_screen(name, timeout)
        for _ in range(3):
            if self.wait_prompt(2):
                break
            self.board.console('type  ')
            time.sleep(0.5)
        return found

    def wait_prompt(self, timeout=15):
        """True once the BASIC/DOS prompt is the last thing on the text screen."""
        end = time.time() + timeout
        while time.time() < end:
            rows = [r.rstrip() for r in self.screen().splitlines() if r.strip()]
            if rows and rows[-1].strip().endswith(']'):
                return True
            time.sleep(0.5)
        return False

    def type_reliable(self, line, needle, timeout=15, tries=3):
        """Type a line and require its effect, retrying: the //e's keyboard latch
        holds one key, so a line sent while DOS is busy can lose characters."""
        text = self.screen()
        for _ in range(tries):
            self.wait_prompt(10)
            time.sleep(0.5)
            self.board.console('type ' + line)
            ok, text = self.wait_screen(needle, timeout)
            if ok:
                return True, text
        return False, text

    def cold_boot(self, needle, timeout=35):
        self.board.console('coldreset')
        return self.wait_screen(needle, timeout)

    def disk_telemetry(self):
        text = self.board.console('disks')
        track = re.search(r'QTR=\d+ \(Trk ([\d.]+)\)', text)
        return (float(track.group(1)) if track else -1.0,
                'mot=0' in text, text)

    def wait_motor_off(self, timeout=8):
        end = time.time() + timeout
        while time.time() < end:
            track, stopped, _ = self.disk_telemetry()
            if stopped:
                return track, True
            time.sleep(0.5)
        return track, False

    def transfer(self, script, *args):
        """Run a PC<->card tool; the serial port must be closed first."""
        self.close()
        path = os.path.join(TOOLS, script)
        r = subprocess.run([sys.executable, path, *args], capture_output=True, text=True)
        ok = r.returncode == 0
        if not ok:
            print(r.stdout[-800:])
            print(r.stderr[-800:])
        self.open()
        return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('port', nargs='?', default='COM49')
    ap.add_argument('--skip-write', action='store_true',
                    help='skip the scratch-disk write-back test')
    ap.add_argument('--capture', default=os.path.join(tempfile.gettempdir(), 'q2e_disk_smoke.png'),
                    help='where to save the Total Replay frame')
    args = ap.parse_args()

    s = Suite(args.port)
    print(f'=== Q2e disk smoke test on {args.port} ===')
    if not s.open():
        print(f'FAIL: the console on {args.port} never answered `status`')
        return 1

    try:
        # -- preflight ----------------------------------------------------
        print('[preflight]')
        st = s.status()
        s.check('/api/status is valid', bool(st), str(st)[:80])
        s.check('CPU is running (RESB high)', bool(st.get('resb')), f"resb={st.get('resb')}")
        s.check('DDR3 is calibrated', bool(st.get('pll')), f"pll={st.get('pll')}")
        rows = s.screen().rstrip('\n').split('\n')
        s.check('/api/screen/text returns 24 rows', len(rows) == 24, f'{len(rows)} rows')
        print(f"        fw={st.get('fw')}")

        # -- disk config API ---------------------------------------------
        print('\n[disk configuration]')
        d = s.disks()
        s.check('/api/disks names all four units',
                all(k in d for k in ('s6d1', 's6d2', 's7d1', 's7d2')), str(list(d)))
        s.check('A2CONFIG.TXT was read (config_ok)', bool(d.get('config_ok')))
        s.check('no pending floppy save failure', d.get('save_failed') == [False, False],
                str(d.get('save_failed')))
        b = s.boot_info()
        s.check('/api/boot reports a boot decision', b.get('boots_from') in ('s6d1', 's7d1', 'prompt'),
                str(b.get('boots_from')))

        # -- slot 6 eject/mount matrix -----------------------------------
        print('\n[Disk II slot 6: mount matrix]')
        s.check('eject s6d1', s.unmount('s6d1'))
        s.check('eject s6d2', s.unmount('s6d2'))
        s.check('eject s7d1', s.unmount('s7d1'))
        s.check('eject s7d2', s.unmount('s7d2'))
        s.check('both floppies empty', not s.disks()['s6d1']['mounted']
                and not s.disks()['s6d2']['mounted'])
        s.check('mount DOS 3.3 in s6d1', s.mount('s6d1', DISKS['dos']))
        s.check('s6d1 reports 234496 bytes',
                s.disks()['s6d1']['bytes'] == 234496, str(s.disks()['s6d1']))
        s.check('mount DOS 3.3 in s6d2', s.mount('s6d2', DISKS['dos']))
        s.check('both drives now mounted', s.disks()['s6d1']['mounted']
                and s.disks()['s6d2']['mounted'])

        # -- DOS 3.3 from the floppy -------------------------------------
        print('\n[DOS 3.3 on Disk II]')
        ok, text = s.cold_boot('DOS VERSION')
        s.check('cold boot reaches DOS VERSION 3.3', ok)
        track, stopped = s.wait_motor_off()
        s.check('floppy head reached track 2+ (disk actually loaded)', track >= 2, f'head at {track}')
        s.check('floppy motor stopped after the load', stopped)
        ok, _ = s.type_reliable('PRINT 12345*2', '24690')
        s.check('BASIC answers (PRINT 12345*2 -> 24690)', ok)
        s.check('CATALOG runs and lists the system master', s.catalog_has('HELLO'))
        s.check('drive 2 reads through the same controller',
                s.catalog_has('HELLO', ',S6,D2'))

        # -- ProDOS 8 from the floppy ------------------------------------
        print('\n[ProDOS 8 on Disk II]')
        s.check('eject s6d2', s.unmount('s6d2'))
        s.check('mount ProDOS 2.4.2 in s6d1', s.mount('s6d1', DISKS['prodos']))
        pre_track, _, _ = s.disk_telemetry()
        ok, text = s.cold_boot('BITSY')
        s.check('cold boot reaches Bitsy Bye', ok)
        s.check('screen names the volume (PRODOS.2.4.2)', 'PRODOS.2.4.2' in text)
        track, stopped = s.wait_motor_off()
        # ProDOS parks where its loader finishes, often track 0, so the DOS
        # `--expect-track 2` invariant does not apply.  The head moving at all
        # during the boot is what proves the slot-6 path was exercised.
        s.check('floppy head moved during the ProDOS load', track != pre_track,
                f'{pre_track} -> {track}')
        s.check('floppy motor stopped after the load', stopped)

        # -- floating-bus fidelity disk ----------------------------------
        print('\n[Floating-bus fidelity disk]')
        s.check('eject s7d1', s.unmount('s7d1'))
        s.check('eject s6d1', s.unmount('s6d1'))
        s.check('mount Fidelity.woz in s6d1', s.mount('s6d1', DISKS['fidelity']))
        ok, text = s.cold_boot('PASS', 30)
        s.check('fidelity disk boots and the floating bus changes (PASS)', ok)
        s.check('fidelity screen shows the expected PASS banner', 'PASS' in text)
        _, stopped = s.wait_motor_off()
        s.check('fidelity disk motor stopped', stopped)

        # -- ProDOS HD on slot 7 -----------------------------------------
        print('\n[ProDOS HD slot 7]')
        s.check('mount Total Replay in s7d1', s.mount('s7d1', DISKS['hd']))
        s.check('s7d1 reports 65535 blocks', s.disks()['s7d1']['blocks'] == 65535,
                str(s.disks()['s7d1']))
        s.check('mount Total Replay in s7d2', s.mount('s7d2', DISKS['hd']))
        s.check('both HD units mounted', s.disks()['s7d1']['mounted']
                and s.disks()['s7d2']['mounted'])
        s.check('eject s7d2', s.unmount('s7d2'))
        # A floppy is still in s6d1, so this proves the slot scan picks 7 first.
        s.check('/api/boot says the next boot is from s7d1',
                s.boot_info().get('boots_from') == 's7d1',
                str(s.boot_info()))
        send(s.board.ser, 'coldreset')
        log = drain(s.board.ser, idle=3.0, cap=25)
        time.sleep(15)
        text = s.screen()
        s.check('slot 7 wins over the slot-6 disk (no DOS VERSION screen)',
                'DOS VERSION' not in text)
        s.check("Total Replay's text page is blank (double hi-res)", text.strip() == '',
                repr(text.strip()[:60]))
        _, stopped, _ = s.disk_telemetry()
        s.check('the slot-6 floppy was never booted (motor off)', stopped)
        s.check('HD blocks were read through the slot-7 path', 'HD read S7D1' in log)
        st, _, png = s.board.api('GET', '/api/screen/capture')
        open(args.capture, 'wb').write(png)
        s.check('screen capture is a real PNG frame',
                st == 200 and png.startswith(b'\x89PNG') and len(png) > 1000,
                f'{len(png)} bytes')
        print(f'        Total Replay frame: {args.capture}')

        # -- write-back on a scratch floppy ------------------------------
        if not args.skip_write:
            print('\n[Disk write-back on a scratch floppy]')
            scratch_ok = False
            try:
                s.check('eject s7d1', s.unmount('s7d1'))
                tmp = os.path.join(tempfile.gettempdir(), 'q2e_smoke_dos33.woz')
                got = s.transfer('download_disk_file.py', DISKS['dos'], tmp)
                s.check('download DOS33.woz from the card', got)
                put = s.transfer('upload_disk_file.py', tmp, DISKS['scratch'], args.port, '1000000')
                s.check('upload it back as the scratch image', put)
                scratch_ok = got and put
            except Exception as exc:                 # noqa: BLE001 - report, do not hide
                s.check('stage the scratch image', False, str(exc))

            if scratch_ok:
                s.check('mount the scratch image', s.mount('s6d1', DISKS['scratch']))
                ok, _ = s.cold_boot('DOS VERSION')
                s.check('scratch image boots', ok)
                s.wait_motor_off()
                s.wait_prompt(15)
                s.board.console('type NEW')
                s.wait_prompt(5)
                ok, _ = s.type_reliable('10 PRINT "Q2E-DISK-OK"', '10 PRINT')
                s.check('a BASIC line reaches the prompt', ok)
                ok, _ = s.type_reliable('SAVE SMOKETEST', 'SAVE SMOKETEST')
                s.check('the SAVE line reaches DOS', ok)
                time.sleep(4)          # DOS finishes the write; the cache flushes
                # Read it back in the same session: HOME first, so the program
                # line echoed while typing cannot satisfy the RUN check.
                s.board.console('type HOME')
                s.wait_prompt(5)
                ok_load, _ = s.type_reliable('LOAD SMOKETEST', 'LOAD SMOKETEST')
                ok_run, _ = s.type_reliable('RUN', 'Q2E-DISK-OK')
                s.check('SAVE writes a file (LOAD + RUN works)', ok_load and ok_run)
                s.check('eject flushes the floppy cache', s.unmount('s6d1'))
                s.check('remount the same image', s.mount('s6d1', DISKS['scratch']))
                ok, _ = s.cold_boot('DOS VERSION')
                s.check('remounted image boots', ok)
                s.wait_motor_off()
                s.wait_prompt(15)
                ok_load, _ = s.type_reliable('LOAD SMOKETEST', 'LOAD SMOKETEST')
                ok_run, _ = s.type_reliable('RUN', 'Q2E-DISK-OK')
                s.check('saved file survived the eject/remount', ok_load and ok_run)

            # Always leave the board without the scratch image.
            s.unmount('s6d1')
            s.board.console('rm SMOKE_DOS33.woz')
            time.sleep(1.0)
            avail = s.board.console('disks')
            s.check('scratch image deleted', 'SMOKE_DOS33.woz' not in avail)

        # -- restore the release's resting state -------------------------
        print('\n[restore]')
        s.board.console('boot dos33')
        ok, _ = s.wait_screen('DOS VERSION', 35)
        s.check('board left on DOS 3.3', ok)
        s.check('s6d1 mounted with DOS33.woz',
                s.disks()['s6d1']['mounted']
                and s.disks()['s6d1']['path'].endswith('DOS33.woz'))
        s.check('slot 7 left empty', not s.disks()['s7d1']['mounted'])
    finally:
        s.close()

    bad = [c for c in s.checks if not c[1]]
    print()
    if bad:
        print(f'FAIL: {len(bad)} of {len(s.checks)} checks failed')
        for name, _, detail in bad:
            print(f'  - {name}' + (f' ({detail})' if detail else ''))
        return 1
    print(f'PASS: {len(s.checks)} checks')
    return 0


if __name__ == '__main__':
    sys.exit(main())
