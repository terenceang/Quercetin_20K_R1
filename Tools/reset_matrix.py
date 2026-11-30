"""Cold/warm reset matrix on the bench: BASIC, DOS 3.3, ProDOS, MECC.

  python Tools/reset_matrix.py [COM49] [IP]

For each environment it checks both halves of the reset contract:

  cold  -- a cold reset lands in that environment (no disk boots BASIC);
  warm  -- Ctrl-Reset returns to the running program: the typed probe survives
           (BASIC/DOS), or the program's own screen is still there (ProDOS/MECC).

A program that does not hook the //e's warm-start vector ($03F2-$03F4) cannot
resume; Ctrl-Reset then re-boots it.  That still reaches the same environment
and is reported as "re-booted", not silently passed as a resume.

Needs pyserial and the board on the network (the screens come from
GET /api/screen/text so the serial port is not re-opened mid-run).
Documents/Guides/BOOT_SEQUENCE.md.
"""
from http.client import HTTPConnection
import json
import sys
import time

import serial
import urllib.request

PORT = sys.argv[1] if len(sys.argv) > 1 else 'COM49'
IP = sys.argv[2] if len(sys.argv) > 2 else '192.168.1.208'

CASES = [
    # label, image (None = no disk), cold-boot needle, settle s, probe, answer
    ('BASIC',  None,                               'Apple //e',          3,  'PRINT 1111', '1111'),
    ('DOS3.3', 'DOS33.woz',                        'DOS VERSION',        8,  'PRINT 2222', '2222'),
    ('ProDOS', 'ProDOS_2_4_2.woz',                 'PRODOS.2.4.2',       5,  None,         None),
    ('MECC',   'ComputerInspector (MECC 1.0).woz', 'Computer Inspector', 5,  None,         None),
]

s = serial.Serial()
s.port, s.baudrate, s.timeout = PORT, 115200, 0.2
s.dtr = s.rts = False
s.open()


_conn = None


def http(path):
    """GET over a kept-alive connection: a fresh TCP handshake per request costs
    ~140 ms, which is longer than the 100 ms RESB pulse the reset check samples."""
    global _conn
    for attempt in (0, 1):
        try:
            if _conn is None:
                _conn = HTTPConnection(IP, 80, timeout=4)
            _conn.request('GET', path)
            return _conn.getresponse().read().decode()
        except Exception:
            try:
                _conn.close()
            except Exception:
                pass
            _conn = None
            if attempt:
                raise


def screen():
    try:
        return http('/api/screen/text')
    except Exception as e:
        return f'<no api: {e}>'


def disks():
    try:
        return json.loads(http('/api/disks'))
    except Exception:
        return {}


def send(line, settle=0.8):
    s.write((line + '\r\n').encode())
    s.flush()
    time.sleep(settle)
    s.reset_input_buffer()


def wait_for(pred, timeout, poll=1.0):
    end = time.time() + timeout
    val = None
    while time.time() < end:
        val = pred()
        if val:
            return True, val
        time.sleep(poll)
    return False, val


def wait_screen(needle, timeout=35):
    return wait_for(lambda: needle in screen(), timeout)


def wait_mount(expect_path, timeout=20):
    def ok():
        d = disks()
        return bool(d) and d['s6d1']['mounted'] == bool(expect_path) and \
            (not expect_path or d['s6d1']['path'].endswith(expect_path))
    return wait_for(ok, timeout)[0]


def ctrl_reset_seen():
    """Send Ctrl-Reset and prove it asserted RESB (a lost packet would otherwise
    look exactly like a program that resumed)."""
    for _ in range(3):
        send('ctrlreset', settle=0.0)
        end = time.time() + 0.6
        while time.time() < end:
            try:
                if not json.loads(http('/api/status'))['resb']:
                    return True
            except Exception:
                pass
        time.sleep(0.2)
    return False


results = []
try:
    if not wait_for(lambda: not screen().startswith('<no api'), 80)[0]:
        sys.exit('ESP32 API never came up')
    time.sleep(20)                       # finish the boot (splash + Wi-Fi)

    for label, image, needle, settle_s, typed, answer in CASES:
        send('unmount s6d1', settle=4.0)
        if image:
            send(f'mount s6d1 {image}', settle=3.5)
            ok_mount = wait_mount(image)
        else:
            ok_mount = wait_mount('')

        send('coldreset')
        ok_cold, _ = wait_screen(needle, 35)
        if label == 'BASIC':             # BASIC must not have booted a disk
            scr = screen()
            ok_cold = ('Apple //e' in scr) and (']' in scr) and ('DOS VERSION' not in scr)
        cold_head = disks().get('head', -1)
        time.sleep(settle_s)

        if typed:
            ok_probe = False
            for _ in (1, 2):
                send(f'type {typed}', settle=1.0)
                ok_probe, _ = wait_screen(answer, 12)
                if ok_probe:
                    break
                time.sleep(1.5)
            reset_seen = ctrl_reset_seen()
            time.sleep(4)
            after = screen()
            warm_ok = ok_probe and reset_seen and (answer in after)
            detail = (f'probe {typed!r} {"shown" if ok_probe else "NEVER SHOWED"}; '
                      f'reset {"asserted RESB" if reset_seen else "NOT SEEN"}; '
                      f'after Ctrl-Reset the answer is {"kept" if answer in after else "GONE"}')
        else:
            before = screen()
            reset_seen = ctrl_reset_seen()
            # A resume leaves the menu alone; a re-boot clears the screen and
            # prints the //e banner first.  Sample across the first 2.5 s so the
            # classification does not depend on when we happen to look.
            rebooted = False
            t_end = time.time() + 2.5
            while time.time() < t_end:
                if 'Apple //e' in screen():
                    rebooted = True
                time.sleep(0.1)
            ok_back, _ = wait_screen(needle, 20)
            time.sleep(1.5)
            after = screen()
            warm_ok = ok_back and reset_seen
            detail = (('re-booted into the same environment (the program does not hook reset)'
                       if rebooted else
                       'resumed: the program hooks the reset vector, screen unchanged')
                      + ('; reset asserted RESB' if reset_seen else '; Ctrl-Reset never asserted RESB'))
        warm_head = disks().get('head', -1)

        results.append((label, ok_mount, ok_cold, warm_ok, cold_head, warm_head, detail))
        print(f'=== {label} ===')
        print(f'  mount {"PASS" if ok_mount else "FAIL"}   cold boot {"PASS" if ok_cold else "FAIL"}'
              f'   head={cold_head}')
        print(f'  warm {"PASS" if warm_ok else "FAIL"}   {detail}   head={warm_head}')
        print('  --- screen after Ctrl-Reset ---')
        print('\n'.join('  |' + ln for ln in after.rstrip('\n').split('\n')))
        print()

    # leave the board on DOS 3.3, as the release recipe expects
    send('unmount s6d1', settle=4.0)
    send('mount s6d1 DOS33.woz', settle=3.5)
    wait_mount('DOS33.woz')
    send('coldreset')
    wait_screen('DOS VERSION', 35)
finally:
    s.close()

print('=== reset matrix ===')
bad = 0
for label, m, c, w, ch, wh, d in results:
    if not (m and c and w):
        bad += 1
    print(f'  {label:8} mount={"PASS" if m else "FAIL"} cold={"PASS" if c else "FAIL"} '
          f'warm={"PASS" if w else "FAIL"}  head {ch}->{wh}  {d}')
print('RESULT:', 'PASS' if bad == 0 else f'{bad} case(s) FAILED')
sys.exit(0 if bad == 0 else 1)
