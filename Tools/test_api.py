#!/usr/bin/env python3
"""The same API calls over USB and HTTP must give the same answers.

    python Tools/test_api.py [COM49] [192.168.1.208]

Needs the //e on a screen that isn't changing. It sends one harmless key (up arrow) and releases it.
Every route in a2_api.c belongs in CALLS, so a route that differs between the links fails here.
The live checks need websocket-client.
"""
import json
import os
import re
import sys
import time
import urllib.error
import urllib.request
import zlib

import serial
import websocket


class Usb:
    def __init__(self, port):
        self.s = serial.Serial()
        self.s.port, self.s.baudrate, self.s.timeout = port, 115200, 0.05
        self.s.dtr = self.s.rts = False
        self.s.open()
        self.id = 0

    def call(self, method, path, body=None):
        self.id += 1
        tail = '' if body is None else ' ' + json.dumps(body, separators=(',', ':'))
        self.s.reset_input_buffer()
        self.s.write(f'\x15api {self.id} {method} {path}{tail}\n'.encode())
        end, o, t = f'$APE {self.id}'.encode(), b'', time.time()
        while end not in o:
            assert time.time() - t < 60, f'no answer to {path}: {o[-120:]}'
            o += self.s.read(65536)
        o = o[o.index(f'$API {self.id} '.encode()):o.index(end)].replace(b'\r', b'')
        lines = o.split(b'\n')
        _, _, status, ctype, n, crc = lines[0].decode().split()
        headers = {}
        hexs = ''
        for line in lines[1:]:
            if line.startswith(b'$APH '):
                k, v = line[5:].decode().split(': ', 1)
                headers[k.lower()] = v
            elif re.fullmatch(rb'[0-9A-F]+', line):
                hexs += line.decode()
        data = bytes.fromhex(hexs)
        assert len(data) == int(n), f'{path}: {len(data)} bytes, frame says {n}'
        assert zlib.crc32(data) == int(crc, 16), f'{path}: bad CRC'
        return int(status), ctype, headers, data


class Live:
    """/api/live: the console's bytes over a WebSocket."""
    def __init__(self, host):
        self.ws = websocket.create_connection(f'ws://{host}/api/live', timeout=8)

    def send(self, data):
        self.ws.send_binary(data)

    def until(self, want, seconds=6):
        o, t = b'', time.time()
        while want not in o:
            assert time.time() - t < seconds, f'no {want} in {o[-200:]}'
            o += self.ws.recv()
        return o


class Http:
    def __init__(self, host, token=None):
        self.base = f'http://{host}'
        # The board requires the API token on HTTP (board_cfg.c).  The USB console
        # is exempt, so the parity half of this test needs the token to run.
        self.token = token or os.environ.get('Q2E_TOKEN', '')

    def _req(self, path, data=None, method='GET', extra=None):
        req = urllib.request.Request(self.base + path, data=data, method=method)
        if data:
            req.add_header('Content-Type', 'application/json')
        if self.token:
            req.add_header('X-A2-Token', self.token)
        for k, v in (extra or {}).items():
            req.add_header(k, v)
        return req

    def call(self, method, path, body=None):
        data = None if body is None else json.dumps(body).encode()
        req = self._req(path, data, method)
        try:
            r = urllib.request.urlopen(req, timeout=30)
        except urllib.error.HTTPError as e:
            r = e
        return r.status, r.headers['Content-Type'], {k.lower(): v for k, v in r.headers.items()}, r.read()


    def call_origin(self, path, origin):
        req = self._req(path, extra={'Origin': origin})
        try:
            return urllib.request.urlopen(req, timeout=10).status
        except urllib.error.HTTPError as e:
            return e.code


# Volatile values: phi2 and the rest of the status are sampled live.
VOLATILE = {'phi2', 'free_heap', 'head', 'epoch', 'rssi', 'datetime', 'temp_c'}


def same(path, a, b):
    if a[0] != b[0]:
        return f'status {a[0]} vs {b[0]}'
    if a[1] != b[1]:
        return f'type {a[1]} vs {b[1]}'
    if a[1] == 'application/json':
        ja, jb = json.loads(a[3]), json.loads(b[3])
        for k in VOLATILE:
            isinstance(ja, dict) and ja.pop(k, None)
            isinstance(jb, dict) and jb.pop(k, None)
        if ja != jb:
            return f'{ja} vs {jb}'
    elif a[3] != b[3]:
        return f'{len(a[3])} bytes vs {len(b[3])} bytes, contents differ'
    for k, v in a[2].items():
        if k.startswith('x-capture') and b[2].get(k) != v:
            return f'header {k}: {v} vs {b[2].get(k)}'
    return None


CALLS = [
    ('GET', '/api/profile', None),
    ('GET', '/api/printer', None),
    ('GET', '/api/status', None),
    ('GET', '/api/screen', None),
    ('GET', '/api/screen/capture', None),
    ('GET', '/api/screen/text', None),
    ('GET', '/api/screen/capture?dest=nope', None),
    ('GET', '/api/nothing', None),
    ('POST', '/api/status', None),
    ('GET', '/api/disks', None),
    ('GET', '/api/disks/library', None),
    ('GET', '/api/wifi', None),
    ('GET', '/api/config', None),
    ('GET', '/api/auth', None),
    ('GET', '/api/splash', None),
    ('GET', '/api/splash/data', None),
    ('GET', '/api/ssc', None),
    ('GET', '/api/rtc', None),
    ('GET', '/api/ntp', None),
    ('GET', '/api/host', None),
    ('GET', '/api/boot', None),
    ('GET', '/api/system/debug', None),
    ('GET', '/api/disks/file?name=DOS33.woz&offset=4096&len=8192', None),
    ('GET', '/api/disks/file?name=..%2FA2CONFIG.TXT', None),
    ('GET', '/api/disks/file?name=nope.woz', None),
    ('DELETE', '/api/disks/file?name=nope.woz', None),
    ('DELETE', '/api/disks/file?name=..%2FA2CONFIG.TXT', None),
    ('POST', '/api/disks/mount', {'slot': 6, 'drive': 2, 'path': '/sdcard/Disks/nope.woz'}),
    ('POST', '/api/disks/boot', {'preset': 'nope'}),
    ('POST', '/api/boot', {}),
]


def main():
    usb = Usb(sys.argv[1] if len(sys.argv) > 1 else 'COM49')
    http = Http(sys.argv[2] if len(sys.argv) > 2 else '192.168.1.208')
    fails = 0

    # The board requires its API token on HTTP; USB is exempt.  Without one the
    # parity half would report a wall of 401s, so say so instead.
    if not http.token:
        st = http.call('GET', '/api/status')[0]
        if st == 401:
            print('The board requires its API token on HTTP: re-run with Q2E_TOKEN=<token> '
                  '(the console\'s `auth` command prints it) to compare USB and HTTP.', flush=True)
            return 2

    def report(name, why):
        nonlocal fails
        fails += bool(why)
        print(f'{"FAIL" if why else "ok  "} {name}{": " + why if why else ""}', flush=True)

    usb.call('POST', '/api/input', {'keys_up': True})
    for method, path, body in CALLS:
        a, b = usb.call(method, path, body), http.call(method, path, body)
        report(f'{method} {path} [{a[0]} {len(a[3])}B]', same(path, a, b))

    # Wi-Fi: refused before anything changes.  tools/test_wifi.py does the joining.
    for bad in ({}, {'ssid': 'x' * 33}, {'ssid': 'x', 'password': 'short'}, {'ssid': 'x', 'password': 'p' * 70}):
        a, b = usb.call('POST', '/api/wifi', bad), http.call('POST', '/api/wifi', bad)
        report(f'POST /api/wifi {str(bad)[:30]} [{a[0]}]', same('', a, b) or (None if a[0] == 400 else 'not refused'))
    for name, link in (('USB', usb), ('HTTP', http)):
        got = link.call('GET', '/api/wifi/scan')
        report(f'scan over {name}', None if got[0] == 200 and json.loads(got[3]) else f'{got[0]} {got[3][:60]}')
    report('no password in /api/wifi', None if not any('pass' in k for k in json.loads(http.call('GET', '/api/wifi')[3])) else 'there is')

    # A key held and released, sent one way and seen the other, both ways round.
    for name, send, look in (('USB->HTTP', usb, http), ('HTTP->USB', http, usb)):
        akd = lambda: json.loads(look.call('GET', '/api/status')[3])['akd']
        send.call('POST', '/api/input', {'key': 11})
        time.sleep(.2)
        down = akd()
        send.call('POST', '/api/input', {'keys_up': True})
        time.sleep(.2)
        up = akd()
        report(f'key press and release {name}', None if down and not up else f'akd {down} then {up}')

    live = Live(sys.argv[2] if len(sys.argv) > 2 else '192.168.1.208')
    akd = lambda: json.loads(http.call('GET', '/api/status')[3])['akd']

    def check(name, fn):
        try:
            report(name, fn())
        except (AssertionError, OSError, websocket.WebSocketException) as e:
            report(name, str(e))

    check('live: status line within 2 s', lambda: live.until(b'VID:', 2) and None)

    def key():
        live.send(bytes([0xFE, 11, 0]))
        time.sleep(.2)
        down = akd()
        live.send(bytes([0xFF, 0x04]))
        time.sleep(.2)
        up = akd()
        return None if down and not up else f'akd {down} then {up}'
    check('live: the USB key packets work', key)

    def debugger():
        usb.s.reset_input_buffer()
        live.send(b'\x02')
        live.until(b'Debugger')
        live.send(b'v')
        o = live.until(b'FW:')
        live.send(b'c')
        live.until(b'Resuming')
        return 'reply reached USB too' if b'FW:' in usb.s.read(4096) else None
    check('live: debugger answers only its own link', debugger)

    def logs():
        usb.s.write(b'\x15wifi\n')
        o = live.until(b'Wi-Fi SoftAP')
        return None if re.search(rb'Wi-Fi STA[^\n]*\r\n', o) else 'line does not end in CRLF, as USB does'
    check('live: a log line reaches both', logs)

    def screen_whole():
        live.send(b'\x02')
        live.until(b'Debugger')
        live.send(b'w')
        o = live.until(b'$SEND', 30).replace(b'\r', b'')
        live.send(b'c')
        live.until(b'Resuming')
        o = o[o.index(b'$IM '):]
        got = bytes.fromhex(''.join(x.decode() for x in o.split(b'\n')[1:] if re.fullmatch(rb'[0-9A-F]+', x)))
        want = http.call('GET', '/api/screen/capture')[3]
        return None if got == want else f'{len(got)} bytes, HTTP has {len(want)}'
    check('live: the debugger image arrives whole', screen_whole)

    def guarded():
        live.send(b'\x15FILE_READ /sdcard/x 115200\n')
        live.until(b'USB only')
    check('live: raw transfers stay on USB', guarded)

    # A file there and back, with a name that needs encoding, over each link in turn.
    def round_trip():
        blob = bytes(range(256)) * 200
        name, q = 'api test (1).woz', 'api%20test%20(1).woz'
        req = urllib.request.Request(f'{http.base}/api/disks/upload?name={q}', data=blob, method='POST')
        urllib.request.urlopen(req, timeout=30).read()
        for who, link in (('USB', usb), ('HTTP', http)):
            got = b''
            while True:
                part = link.call('GET', f'/api/disks/file?name={q}&offset={len(got)}&len=16384')[3]
                got += part
                if len(part) < 16384:
                    break
            if got != blob:
                return f'{who} read back {len(got)} bytes, not the {len(blob)} sent'
        if name not in http.call('GET', '/api/disks/library')[3].decode():
            return 'not in the library'
        mount = {'slot': 6, 'drive': 2, 'path': f'/sdcard/Disks/{name}'}
        if usb.call('POST', '/api/disks/mount', mount)[0] != 200:
            return 'mount over USB failed'
        if json.loads(http.call('GET', '/api/disks')[3])['s6d2']['path'] != mount['path']:
            return 'HTTP did not see the mount'
        if http.call('DELETE', f'/api/disks/file?name={q}')[0] != 409:
            return 'deleted a mounted disk'
        if http.call('POST', '/api/disks/unmount', {'slot': 6, 'drive': 2})[0] != 200:
            return 'unmount over HTTP failed'
        d = json.loads(usb.call('GET', '/api/disks')[3])['s6d2']
        if d['mounted'] or d['bytes']:
            return f'still in the drive: {d}'
        if usb.call('DELETE', f'/api/disks/file?name={q}')[0] != 200:
            return 'delete over USB failed'
        return 'still in the library' if name in http.call('GET', '/api/disks/library')[3].decode() else None
    check('a file: upload, read on both links, mount, delete', round_trip)

    def drives_announced():
        http.call('POST', '/api/disks/unmount', {'slot': 6, 'drive': 2})
        live.until(b'A2 drives changed')
    check('live: a drive change is announced', drives_announced)

    def origins():
        code = lambda origin: http.call_origin('/api/status', origin)
        for origin, want in (('http://evil.example', 403), ('http://localhost.evil.example', 403),
                             ('http://localhost:5173', 200), ('http://127.0.0.1:5173', 200)):
            if code(origin) != want:
                return f'{origin}: {code(origin)}, wanted {want}'
        host = sys.argv[2] if len(sys.argv) > 2 else '192.168.1.208'
        if code(f'http://{host}') != 200:
            return 'the board refused its own page'
        try:
            websocket.create_connection(f'ws://{host}/api/live', timeout=4, origin='http://evil.example').close()
        except (OSError, websocket.WebSocketException):
            return None
        return 'a socket from another site was accepted'
    check('other sites are refused, the board and localhost are not', origins)

    live.ws.close()
    time.sleep(.3)
    report('HTTP still answers after the socket closes', None if http.call('GET', '/api/status')[0] == 200 else 'no')

    print('fails', fails)
    sys.exit(1 if fails else 0)


if __name__ == '__main__':
    main()
