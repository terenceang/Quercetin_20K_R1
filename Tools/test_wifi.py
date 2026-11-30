#!/usr/bin/env python3
"""A network that can't work must not lose the one that does; Disconnect and Reconnect must do what they say.

    python Tools/test_wifi.py [COM49]

Run over USB, as the board leaves the LAN for up to a minute at a time.  It tries a network that doesn't
exist, then the current one with a wrong password, then leaves and rejoins.  Nothing it tries gets saved, until the
last step joins the network in .env, which saves that one on the board.
"""
import json
import os
import re
import sys
import time

from test_api import Usb

PORT = sys.argv[1] if len(sys.argv) > 1 else 'COM49'


def main():
    usb = Usb(PORT)
    fails = 0

    def wifi():
        return json.loads(usb.call('GET', '/api/wifi')[3])

    def until(what, test, seconds=75):
        nonlocal fails
        t = time.time()
        while time.time() - t < seconds:
            w = wifi()
            if test(w):
                print(f'ok   {what} [{time.time() - t:.0f} s] {w["state"]} {w["ip"]} {w["error"]}', flush=True)
                return w
            time.sleep(1)
        fails += 1
        print(f'FAIL {what}: {wifi()}', flush=True)
        return wifi()

    home = until('on a network to start with', lambda w: w['state'] == 'connected')
    ssid, ip = home['ssid'], home['ip']
    back = lambda w: w['state'] == 'connected' and w['ssid'] == ssid

    usb.call('POST', '/api/wifi', {'ssid': 'NoSuchNetwork-test', 'password': 'testtesttest'})
    until('a missing network: says so', lambda w: 'not found' in w['error'])
    until('...and goes back', back)

    usb.call('POST', '/api/wifi', {'ssid': ssid, 'password': 'wrong-password-test'})
    until('a wrong password: says so', lambda w: w['error'].startswith("Couldn't join"))
    w = until('...and goes back', back)
    if w['saved'] != ssid:
        fails += 1
        print('FAIL the bad attempt was saved:', w['saved'])

    usb.call('POST', '/api/wifi/disconnect')
    until('Disconnect leaves', lambda w: w['state'] == 'off' and not w['connected'], 15)
    time.sleep(8)
    until('...and stays off', lambda w: w['state'] == 'off' and not w['connected'], 3)
    got = usb.call('GET', '/api/wifi/scan')
    n = len(json.loads(got[3])) if got[0] == 200 else 0
    print(f'{"ok  " if n else "FAIL"} scan while off: {n} networks', flush=True)
    fails += not n

    usb.call('POST', '/api/wifi/reconnect')
    w = until('Reconnect rejoins', back)
    if w['ip'] != ip:
        print(f'note: the address moved from {ip} to {w["ip"]}')

    # A join that works, with the password in .env (never printed): it has to reach NVS.
    env = open(os.path.join(os.path.dirname(__file__), '..', 'Code', 'Firmware', '.env'), encoding='utf-8').read()
    pw = re.search(r'^WIFI_PASS=(.*?)\s*$', env, re.M).group(1).strip('"\'')
    usb.call('POST', '/api/wifi', {'ssid': ssid, 'password': pw})
    log, t = b'', time.time()
    while b'Wi-Fi network saved' not in log and time.time() - t < 30:
        log += usb.s.read(4096)
    print(f'{"ok  " if b"Wi-Fi network saved" in log else "FAIL"} a join that works is saved [{time.time() - t:.0f} s]', flush=True)
    fails += b'Wi-Fi network saved' not in log
    w = until('...and it is on the network', back)
    if w['error'] or w['saved'] != ssid:
        fails += 1
        print('FAIL', w)
    print('fails', fails)
    sys.exit(1 if fails else 0)


if __name__ == '__main__':
    main()
