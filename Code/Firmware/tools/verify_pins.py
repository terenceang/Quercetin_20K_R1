"""Verify SSOT: Code/Firmware/src/boards_pins.h against Code/Firmware/tools/pins.csv.

  python Code/Firmware/tools/verify_pins.py

This was a second, separate implementation of the pin-header check that
Tools/check_ssot.py already runs (and which also cross-checks the PRD and the
FPGA pin list). Two copies of a checker drift apart, so this one now delegates:
one place to fix, one answer to trust.
"""
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve()
ROOT = HERE.parents[3]                      # Code/Firmware/tools -> repo root
CHECKER = ROOT / 'Tools' / 'check_ssot.py'

if not CHECKER.exists():
    sys.exit(f"Error: {CHECKER} is missing; it owns the pin-header check.")

sys.exit(subprocess.run([sys.executable, str(CHECKER)], cwd=ROOT).returncode)
