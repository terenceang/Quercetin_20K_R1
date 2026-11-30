#!/usr/bin/env python3
"""
Code/RTL/tools/gowin_cable_scan.py

Scans for Gowin FPGA devices using programmer_cli across available channels
and JTAG clock frequencies.
"""

import argparse
import subprocess
import sys
import time

PROGRAMMER_CLI = r"C:\Gowin\Gowin_V1.9.11.03_Education_x64\Programmer\bin\programmer_cli.exe"

FREQUENCIES = ["2.5MHz", "1.1MHz", "0.5MHz", "0.1MHz"]
CHANNELS = [0, 1]

def run_scan(channel, freq):
    cmd = [
        PROGRAMMER_CLI,
        "--cable-index", "1",
        "--channel", str(channel),
        "--freq", freq,
        "--scan"
    ]
    res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return res.returncode, res.stdout

def main():
    parser = argparse.ArgumentParser(description="Scan Gowin FPGA JTAG chain")
    parser.add_argument("--loop", action="store_true", help="Continuously scan channel 0 at 2.5 MHz for scope probing")
    parser.add_argument("--probe", action="store_true", help="Slow 100 kHz continuous scan alternating Channel 0 and 1 for easy scope capture")
    parser.add_argument("--channel", type=int, default=0, help="Cable channel (default: 0)")
    parser.add_argument("--freq", default="2.5MHz", help="JTAG frequency (default: 2.5MHz)")
    args = parser.parse_args()

    if args.probe:
        print("[*] Probing mode: Alternating Channel 0 & 1 @ 0.1MHz (100 kHz, 1ms burst).")
        print("    Scope setup on Pin 1 (TCK): Mode=Normal/Single, Trigger=Rising edge @ 1.5V, Timebase=50us/div or 100us/div.")
        count = 0
        while True:
            for ch in [0, 1]:
                count += 1
                print(f"[{count:04d}] Firing scan on Channel {ch} @ 0.1MHz...", end=" ", flush=True)
                rc, out = run_scan(ch, "0.1MHz")
                if rc == 0 and "GW2A" in out:
                    print("SUCCESS! FPGA found!")
                    print(out)
                    return
                print("No target")
                time.sleep(1.0)

    if args.loop:
        print(f"[*] Continuously scanning Channel {args.channel} @ {args.freq} (press Ctrl+C to stop)...")
        count = 0
        while True:
            count += 1
            rc, out = run_scan(args.channel, args.freq)
            status = "FOUND FPGA!" if rc == 0 and "GW2A" in out else "No target"
            print(f"[{count:04d}] Scan: {status}", flush=True)
            if "FOUND" in status:
                print(out)
                break
            time.sleep(0.5)

    print(f"Checking cables using {PROGRAMMER_CLI}...")
    cables_res = subprocess.run([PROGRAMMER_CLI, "--scan-cables", "F"],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(cables_res.stdout)

    print("=" * 60)
    print("Sweeping channels and frequencies for Gowin FPGA...")
    print("=" * 60)

    found = False
    for ch in CHANNELS:
        for freq in FREQUENCIES:
            print(f"[*] Testing Channel {ch} @ {freq}...", end=" ", flush=True)
            rc, out = run_scan(ch, freq)
            if "No Gowin devices found" in out:
                print("FAIL (No devices found)")
            elif rc == 0 and ("GW2A" in out or "device" in out.lower()):
                print("SUCCESS!")
                print(out)
                found = True
                break
            else:
                print(f"Result (rc={rc}):")
                print(out.strip())
        if found:
            break

    if not found:
        print("\n[!] Scan completed: No Gowin target detected on any channel/frequency.")
        print("    Check J5 cable pinout/adapter, +3V3_FPGA on pin 6, ESD diodes (U8/U10), and U9 B2 solder joints.")
        sys.exit(1)

if __name__ == "__main__":
    main()
