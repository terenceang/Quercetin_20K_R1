"""Load the SRAM functional test into the FPGA and read the verdict over ONE
serial session.  Reopening the port can reset the ESP32, and its boot sequence
reloads the flash image over the SRAM-loaded test - which silently swapped the
board back to q2e mid-check on the bench.  So: load, wait, read, one handle.

  python Code/RTL/tools/sram_test_run.py [COM49] [path/to/sram_test.fs] [baud]

Same SRAM-only rules as fpga_sram_load.py: volatile, a power cycle brings the
flash image back.  Needs pyserial (the PlatformIO venv has it).
"""
import os
import sys
import time
from pathlib import Path

RTL_TOOLS_DIR = Path(__file__).resolve().parent
REPO_ROOT = RTL_TOOLS_DIR.parents[2]
sys.path.insert(0, str(RTL_TOOLS_DIR))
sys.path.insert(0, str(REPO_ROOT / "Tools"))

import serial
import fpga_sram_load as loader
import sram_test_read as R


def default_sram_fs() -> Path:
    for candidate in (
        REPO_ROOT / "Release" / "SelfTest" / "sram_test.fs",
        REPO_ROOT / "Code" / "RTL" / "impl" / "pnr" / "sram_test.fs",
    ):
        if candidate.exists():
            return candidate
    return REPO_ROOT / "Release" / "SelfTest" / "sram_test.fs"


def main():
    port = sys.argv[1] if len(sys.argv) > 1 else "COM49"
    fs = Path(sys.argv[2]) if len(sys.argv) > 2 else default_sram_fs()
    baud = int(sys.argv[3]) if len(sys.argv) > 3 else 1000000

    try:
        data, csum = loader.parse_fs(fs)
    except (OSError, ValueError) as e:
        sys.exit(f"Error: {e}")

    s = serial.Serial()
    s.port = port
    s.baudrate = 115200
    s.timeout = 0.5
    s.dtr = s.rts = False  # keep EN/IO0 released: no reset, no download mode
    s.open()

    try:
        ok = loader.load_bitstream(s, data, csum, baud=baud, flash=False)
        if not ok:
            sys.exit("Error: FPGA_SRAM load failed")

        # The run takes ~180 ms once the PLL locks; poll until two frames agree and done or fail is set.
        time.sleep(0.8)
        a = R.read_frame(s)
        b = None
        deadline = time.time() + 15
        while time.time() < deadline:
            time.sleep(0.4)
            b = R.read_frame(s)
            if (
                a is not None
                and b is not None
                and tuple(a[46:58]) == tuple(b[46:58])
                and (b[50] or b[49])
            ):
                break
            a = b
    finally:
        s.close()

    if not a or not b:
        sys.exit("NO-FRAME: no test frame arrived - link or firmware problem")
    sys.exit(R.verdict(a, b))


if __name__ == "__main__":
    main()
