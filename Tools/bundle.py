#!/usr/bin/env python3
"""bundle.py - Package and inspect Quercetin //e Machine Firmware Bundles (.zip).

Usage:
  python Tools/bundle.py package --profile <name> [--rom-set <set>] [--out <dir>]
  python Tools/bundle.py inspect <bundle.zip>
"""

import sys
import re
import json
import struct
import zipfile
import zlib
import time
import argparse
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PROFILES_DIR = REPO_ROOT / "Machine" / "Profiles"
RTL_PNR_DIR = REPO_ROOT / "Code" / "RTL" / "impl" / "pnr"
FW_BUILD_DIR = REPO_ROOT / "Code" / "Firmware" / "build"
FW_CARDS_CFG_H = REPO_ROOT / "Code" / "Firmware" / "src" / "q2e_cards_cfg.h"
BUNDLES_OUT_DIR = REPO_ROOT / "Release" / "Bundles"

sys.path.insert(0, str(REPO_ROOT / "Code" / "RTL" / "tools"))
sys.path.insert(0, str(REPO_ROOT / "Tools"))
import gen_roms                      # roms.csv: the ROM SSOT
from slot_profile import bundle_path_for, is_factory_preset, load_profile, validate_profile
from apply_profile import profile_model


def profile_roms(m: dict) -> list:
    """The ROMs this profile needs (from roms.csv `card` column): what the user
    supplies, and how to check it.  Sources are file names only."""
    manifest = gen_roms.load_manifest()
    rows = gen_roms.required_rows(manifest, m["rom_set"], top="q2e", cards=m["cards"])
    return [
        {
            "file": r["file"][:-4] + ".rom",
            "size": int(r["lines"]),
            "crc32": r["crc32"].upper(),
            "what": r["contents"],
            "sources": [Path(part.strip()).name for part in r["source"].split("+")],
        }
        for r in rows
    ]


def get_git_commit() -> str:
    try:
        r = subprocess.run(
            ["git", "rev-parse", "--short", "HEAD"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
            check=True,
        )
        return r.stdout.strip()
    except Exception:
        return "unknown"


def compute_crc32(data: bytes) -> str:
    return f"{zlib.crc32(data) & 0xFFFFFFFF:08X}"


def cmd_package_selftest(args):
    """Package the unattended Rev 1 Self-Test suite as a standard q2e_bundle_v1 .zip."""
    selftest_dir = REPO_ROOT / "Release" / "SelfTest"
    fs_path = selftest_dir / "selftest.fs"
    if not fs_path.exists():
        fs_path = RTL_PNR_DIR / "selftest.fs"
    if not fs_path.exists():
        sys.exit(f"Error: Self-test bitstream not found at {selftest_dir / 'selftest.fs'}")

    fw_merged_path = selftest_dir / "selftest_esp32_merged.bin"
    if not fw_merged_path.exists():
        sys.exit(f"Error: Self-test merged firmware not found at {fw_merged_path}")
    fw_app_path = selftest_dir / "selftest_esp32_app.bin"

    out_dir = Path(args.out) if args.out else selftest_dir
    out_dir.mkdir(parents=True, exist_ok=True)
    bundle_path = out_dir / "q2e_bundle_selftest.zip"

    fs_bytes = fs_path.read_bytes()
    fw_merged_bytes = fw_merged_path.read_bytes()
    fw_app_bytes = fw_app_path.read_bytes() if fw_app_path.exists() else b""

    git_hash = get_git_commit()
    timestamp = time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime())

    manifest = {
        "format": "q2e_bundle_v1",
        "profile": "selftest",
        "description": "Unattended Rev 1 Hardware Self-Test Suite (Y_OSC1 14M, PLLs, DDR3, SRAM U11, 65C02, HDMI, SPI, SD, RTC, PSRAM, Wi-Fi, USB 5V)",
        "base": "selftest",
        "custom": False,
        "debugger": False,
        "rom_set": "none",
        "clock": "none",
        "roms": [],
        "git_commit": git_hash,
        "build_date": timestamp,
        "slots": {},
        "drives": {},
        "settings": {},
        "files": {
            "fpga.fs": {
                "size": len(fs_bytes),
                "crc32": compute_crc32(fs_bytes),
            },
            "firmware_merged.bin": {
                "size": len(fw_merged_bytes),
                "crc32": compute_crc32(fw_merged_bytes),
            },
        },
    }
    if fw_app_bytes:
        manifest["files"]["firmware_app.bin"] = {
            "size": len(fw_app_bytes),
            "crc32": compute_crc32(fw_app_bytes),
        }

    readme_text = f"""Quercetin //e Unattended Hardware Self-Test Bundle
==================================================
Profile:     selftest
Version:     git commit {git_hash} ({timestamp})
ROMs:        none required

Flashing Instructions (same method as Apple //e profile bundles):
  USB-C:
    python Tools/flash_bundle.py --bundle Release/SelfTest/q2e_bundle_selftest.zip --port COM49
  Wi-Fi OTA (from running Apple //e):
    python Tools/flash_bundle.py --bundle Release/SelfTest/q2e_bundle_selftest.zip --host <board-ip>
  Note: Self-test firmware does not host the Web UI; return to an Apple //e profile over USB-C.
"""

    print(f"Creating Self-Test Firmware Bundle: {bundle_path}")
    with zipfile.ZipFile(bundle_path, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("manifest.json", json.dumps(manifest, indent=2))
        z.writestr("README.txt", readme_text)
        z.writestr("fpga.fs", fs_bytes)
        z.writestr("firmware_merged.bin", fw_merged_bytes)
        if fw_app_bytes:
            z.writestr("firmware_app.bin", fw_app_bytes)

    print(f"Bundle successfully created: {bundle_path} ({bundle_path.stat().st_size:,} bytes)")
    try:
        if (REPO_ROOT / "Release") in bundle_path.resolve().parents:
            import gen_release_manifest
            gen_release_manifest.generate()
            print(f"Updated Release/manifest.json")
    except Exception as e:
        print(f"Note: could not update Release/manifest.json ({e})")
    return 0


def cmd_package(args):
    profile_name = args.profile
    if profile_name == "selftest":
        return cmd_package_selftest(args)
    try:
        profile_data = load_profile(profile_name)
    except FileNotFoundError as e:
        sys.exit(f"Error: {e}")

    errs = validate_profile(profile_data, expected_name=profile_name)
    if errs:
        sys.exit(f"Error: Profile '{profile_name}' failed validation: " + "; ".join(errs))

    m = profile_model(profile_data, rom_set_override=args.rom_set)

    # Input file locations (strictly matched to profile; no silent fallback to another profile's artifacts)
    fs_path = RTL_PNR_DIR / f"q2e_{profile_name}.fs"
    if not fs_path.exists():
        if profile_name == "diagnostic" and (RTL_PNR_DIR / "q2e_diag.fs").exists():
            fs_path = RTL_PNR_DIR / "q2e_diag.fs"
        else:
            sys.exit(f"Error: Bitstream not found at {fs_path}. Build the FPGA for profile '{profile_name}' first.")

    fw_merged_path = FW_BUILD_DIR / f"q2e_esp32_merged_{profile_name}.bin"
    if not fw_merged_path.exists():
        sys.exit(f"Error: Merged firmware not found at {fw_merged_path}. Build firmware for profile '{profile_name}' first.")

    fw_app_path = FW_BUILD_DIR / f"q2e_esp32_app_{profile_name}.bin"

    if args.out:
        out_dir = Path(args.out)
        out_dir.mkdir(parents=True, exist_ok=True)
        bundle_path = out_dir / f"q2e_bundle_{profile_name}.zip"
    else:
        bundle_path = bundle_path_for(profile_name)
        bundle_path.parent.mkdir(parents=True, exist_ok=True)

    # Read binary contents
    fs_bytes = fs_path.read_bytes()
    fw_merged_bytes = fw_merged_path.read_bytes()
    fw_app_bytes = fw_app_path.read_bytes() if fw_app_path.exists() else b""

    roms_list = profile_roms(m)

    # Verify that the requested ROM set matches the ROM CRCs compiled into the firmware.
    if FW_CARDS_CFG_H.exists():
        cfg_text = FW_CARDS_CFG_H.read_text(encoding="utf-8", errors="replace")
        m_prof = re.search(r'#define\s+Q2E_PROFILE_NAME\s+"([^"]+)"', cfg_text)
        m_rset = re.search(r"ROM set '([^']+)'", cfg_text)
        if m_prof and m_prof.group(1) == profile_name and m_rset and m_rset.group(1) != m["rom_set"]:
            print(
                f"Warning: --rom-set '{m['rom_set']}' does not match ROM set '{m_rset.group(1)}' "
                f"in {FW_CARDS_CFG_H.relative_to(REPO_ROOT)} for profile '{profile_name}'. "
                f"Rebuild firmware with -RomSet {m['rom_set']} or ROM CRC checks on the board will fail.",
                file=sys.stderr,
            )
    missing_crcs = [
        r["file"]
        for r in roms_list
        if r["file"] in ("apple2e_rom.rom", "apple2e_char.rom")
        and struct.pack("<I", int(r["crc32"], 16)) not in fw_merged_bytes
    ]
    if missing_crcs:
        print(
            f"Warning: {fw_merged_path.name} does not contain expected CRC32(s) for "
            f"{', '.join(missing_crcs)} (rom_set='{m['rom_set']}'). "
            f"Rebuild firmware with -RomSet {m['rom_set']} so Copper matches the bundle manifest.",
            file=sys.stderr,
        )

    # No ROMs, ever: they are Apple copyright. The board takes them from the SD card or its own roms partition.
    git_hash = get_git_commit()
    timestamp = time.strftime("%Y-%m-%d %H:%M:%S UTC", time.gmtime())

    manifest = {
        "format": "q2e_bundle_v1",
        "profile": profile_name,
        "description": m["desc"],
        "base": m["base"],
        "custom": m["custom"],
        "debugger": m["debugger"],
        "rom_set": m["rom_set"],
        "clock": m["clock"],
        "roms": roms_list,
        "git_commit": git_hash,
        "build_date": timestamp,
        "slots": m["slots_map"],
        "drives": m["drives"],
        "settings": m["settings"],
        "files": {
            "fpga.fs": {
                "size": len(fs_bytes),
                "crc32": compute_crc32(fs_bytes),
            },
            "firmware_merged.bin": {
                "size": len(fw_merged_bytes),
                "crc32": compute_crc32(fw_merged_bytes),
            },
        },
    }
    if fw_app_bytes:
        manifest["files"]["firmware_app.bin"] = {
            "size": len(fw_app_bytes),
            "crc32": compute_crc32(fw_app_bytes),
        }

    slots_map = m["slots_map"]
    readme_text = f"""Quercetin //e Machine Firmware Bundle
====================================
Profile:     {profile_name}
Description: {m['desc']}
ROM Set:     {m['rom_set']}
Clock:       {m['clock']}
Version:     git commit {git_hash} ({timestamp})

Slot Configuration:
  Slot 1: {slots_map['1']}
  Slot 2: {slots_map['2']}
  Slot 3: {slots_map['3']}
  Slot 4: {slots_map['4']}
  Slot 5: {slots_map['5']}
  Slot 6: {slots_map['6']}
  Slot 7: {slots_map['7']}

ROMs: not included (Apple copyright). Put your own dumps (.bin/.rom as found on the web)
in the same folder as this zip (or, run from a clone of the repo, anywhere under
Machine/ROMs; beside the zip wins).  The flash script checks each one's CRC (list in
manifest.json "roms") and uploads it to the board's SPIFFS.  Nothing is flashed if one is missing or bad.

Flashing Instructions:
  CLI:
    powershell -File Tools/flash_bundle.ps1 -Bundle q2e_bundle_{profile_name}.zip
"""

    print(f"Creating Machine Firmware Bundle: {bundle_path}")
    with zipfile.ZipFile(bundle_path, "w", compression=zipfile.ZIP_DEFLATED) as z:
        z.writestr("manifest.json", json.dumps(manifest, indent=2))
        z.writestr("README.txt", readme_text)
        z.writestr("fpga.fs", fs_bytes)
        z.writestr("firmware_merged.bin", fw_merged_bytes)
        if fw_app_bytes:
            z.writestr("firmware_app.bin", fw_app_bytes)

    print(f"Bundle successfully created: {bundle_path} ({bundle_path.stat().st_size:,} bytes)")
    try:
        if (REPO_ROOT / "Release") in bundle_path.resolve().parents:
            import gen_release_manifest
            gen_release_manifest.generate()
            print(f"Updated Release/manifest.json")
    except Exception as e:
        print(f"Note: could not update Release/manifest.json ({e})")
    return 0


def cmd_inspect(args):
    bundle_path = Path(args.bundle)
    if not bundle_path.exists():
        sys.exit(f"Error: Bundle file '{bundle_path}' not found")

    with zipfile.ZipFile(bundle_path, "r") as z:
        if "manifest.json" not in z.namelist():
            sys.exit("Error: Invalid bundle (missing manifest.json)")
        manifest = json.loads(z.read("manifest.json").decode("utf-8"))

    print("\n" + "=" * 60)
    print("Quercetin //e Machine Firmware Bundle Inspection")
    print("=" * 60)
    print(f"Profile:     {manifest.get('profile', 'unknown')}"
          + (f"  [custom, base={manifest.get('base')}]" if manifest.get("custom") and manifest.get("base")
             else "  [custom]" if manifest.get("custom") else "  [factory]"))
    print(f"Description: {manifest.get('description', '')}")
    print(f"Debugger:    {'ON' if manifest.get('debugger') else 'OFF'}")
    if manifest.get("rom_set"):
        print(f"ROM Set:     {manifest.get('rom_set')}")
    print(f"Git Commit:  {manifest.get('git_commit', 'unknown')}")
    print(f"Build Date:  {manifest.get('build_date', 'unknown')}")
    print("\nSlot Configuration:")
    for s, c in manifest.get("slots", {}).items():
        print(f"  Slot {s}: {c}")

    if manifest.get("drives"):
        print("\nStarting Drives:")
        for k, v in manifest.get("drives", {}).items():
            print(f"  {k}: {v or '(empty)'}")

    print("\nSettings (profile starting defaults):")
    for k, v in manifest.get("settings", {}).items():
        print(f"  {k}: {v}")

    print("\nArchive Files:")
    for fn, finfo in manifest.get("files", {}).items():
        sz = finfo.get("size", 0)
        crc = finfo.get("crc32", "")
        print(f"  {fn:<24} {sz:>10,} bytes  [CRC32: {crc}]")
    print("=" * 60 + "\n")
    return 0


def main():
    parser = argparse.ArgumentParser(description="Quercetin //e Bundle Packager & Inspector")
    subparsers = parser.add_subparsers(dest="command", required=True)

    p_pkg = subparsers.add_parser("package", help="Package a bundle from current build artifacts")
    p_pkg.add_argument("--profile", default="core", help="Profile name")
    p_pkg.add_argument("--rom-set", dest="rom_set", default=None, help="Optional ROM set override")
    p_pkg.add_argument("--out", default="", help="Output directory")
    p_pkg.set_defaults(func=cmd_package)

    p_insp = subparsers.add_parser("inspect", help="Inspect a bundle zip archive")
    p_insp.add_argument("bundle", help="Path to bundle zip file")
    p_insp.set_defaults(func=cmd_inspect)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
