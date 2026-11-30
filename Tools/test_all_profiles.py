#!/usr/bin/env python3
"""test_all_profiles.py - Master verification suite for all Quercetin //e profiles.

Exercises:
  1. Profile validation & code generation (C / Verilog headers)
  2. ESP32 firmware compilation & merging (q2e_esp32_merged_<profile>.bin)
  3. FPGA synthesis & PnR (q2e_<profile>.fs) + Resource utilization audit
  4. Release bundle packaging (q2e_bundle_<profile>.zip)
  5. Live hardware flash & smoke testing on COM49 (/api/profile parity)

Usage:
  python Tools/test_all_profiles.py --stage validate
  python Tools/test_all_profiles.py --stage fw
  python Tools/test_all_profiles.py --stage rtl
  python Tools/test_all_profiles.py --stage bundle
  python Tools/test_all_profiles.py --stage hardware [--port COM49]
  python Tools/test_all_profiles.py --all [--port COM49]
"""

import sys
import os
import re
import json
import time
import argparse
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PROFILES_DIR = REPO_ROOT / "Machine" / "Profiles"
RELEASE_DIR = REPO_ROOT / "Release" / "Bundles"
RTL_PNR_DIR = REPO_ROOT / "Code" / "RTL" / "impl" / "pnr"
FW_BUILD_DIR = REPO_ROOT / "Code" / "Firmware" / "build"

sys.path.insert(0, str(REPO_ROOT / "Tools"))
from slot_profile import bundle_path_for, detect_toolchains, discover_profiles

PYTHON_BIN = sys.executable
GOWIN_SH = detect_toolchains().get("gowin") or ""

TARGET_PROFILES = discover_profiles()


def run_cmd(cmd: list, cwd: Path = REPO_ROOT, check: bool = True) -> subprocess.CompletedProcess:
    print(f"\n>> Executing: {' '.join(str(c) for c in cmd)}")
    res = subprocess.run(cmd, cwd=str(cwd), capture_output=True, text=True)
    if res.stdout:
        print(res.stdout.strip())
    if res.stderr:
        print(f"Stderr:\n{res.stderr.strip()}", file=sys.stderr)
    if check and res.returncode != 0:
        raise RuntimeError(f"Command failed with exit code {res.returncode}")
    return res


# =============================================================================
# STAGE 1: Profile Validation & CodeGen Matrix
# =============================================================================
def stage_validate(profiles: list) -> bool:
    print("\n" + "=" * 70)
    print(" STAGE 1: Profile Schema Validation & Code Generation Matrix")
    print("=" * 70)

    sys.path.insert(0, str(REPO_ROOT / "Tools"))
    from slot_profile import load_profile, validate_profile
    from apply_profile import apply_profile

    all_ok = True
    for p in profiles:
        print(f"\n[*] Validating profile '{p}'...")
        try:
            prof = load_profile(p)
            errs = validate_profile(prof)
            if errs:
                print(f"  [FAIL] Errors in profile '{p}': {errs}")
                all_ok = False
                continue
            print(f"  [PASS] Profile '{p}' schema valid.")

            # Test code generation
            apply_profile(p)
            print(f"  [PASS] Code generation succeeded for '{p}'.")
        except Exception as e:
            print(f"  [FAIL] Exception during '{p}': {e}")
            all_ok = False

    # Check SSOT parity
    print("\n[*] Checking SSOT cross-references...")
    ssot_res = subprocess.run([PYTHON_BIN, str(REPO_ROOT / "Tools" / "check_ssot.py")], capture_output=True, text=True)
    if ssot_res.returncode == 0:
        print("  [PASS] SSOT checks pass cleanly.")
    else:
        print(f"  [FAIL] SSOT check failed:\n{ssot_res.stderr or ssot_res.stdout}")
        all_ok = False

    return all_ok


# =============================================================================
# STAGE 2: Firmware Compilation & Merging
# =============================================================================
def stage_firmware(profiles: list) -> bool:
    print("\n" + "=" * 70)
    print(" STAGE 2: Firmware Compilation & Merging Matrix")
    print("=" * 70)

    build_fw_ps1 = REPO_ROOT / "Code" / "Firmware" / "tools" / "build_fw.ps1"
    all_ok = True

    for p in profiles:
        print(f"\n[*] Building ESP32 firmware for profile '{p}'...")
        cmd = ["powershell", "-ExecutionPolicy", "Bypass", "-File", str(build_fw_ps1), "-Profile", p]
        try:
            res = run_cmd(cmd, cwd=REPO_ROOT / "Code" / "Firmware")
            merged_bin = FW_BUILD_DIR / f"q2e_esp32_merged_{p}.bin"
            if merged_bin.exists():
                size = merged_bin.stat().st_size
                print(f"  [PASS] Created {merged_bin.name} ({size:,} bytes)")
            else:
                print(f"  [FAIL] Merged binary missing: {merged_bin}")
                all_ok = False
        except Exception as e:
            print(f"  [FAIL] Build failed for profile '{p}': {e}")
            all_ok = False

    return all_ok


# =============================================================================
# STAGE 3: RTL Synthesis, PnR & Resource Utilization Audit
# =============================================================================
def stage_rtl(profiles: list) -> dict:
    print("\n" + "=" * 70)
    print(" STAGE 3: FPGA Synthesis & Place-and-Route (Gowin EDA)")
    print("=" * 70)

    build_rtl_ps1 = REPO_ROOT / "Code" / "RTL" / "tools" / "build.ps1"
    resource_results = {}

    for p in profiles:
        print(f"\n[*] Synthesizing & PnR for profile '{p}'...")
        cmd = ["powershell", "-ExecutionPolicy", "Bypass", "-File", str(build_rtl_ps1), "-Profile", p]
        t0 = time.time()
        try:
            res = run_cmd(cmd, cwd=REPO_ROOT / "Code" / "RTL")
            elapsed = time.time() - t0
            fs_path = RTL_PNR_DIR / f"q2e_{p}.fs"
            rpt_path = RTL_PNR_DIR / f"q2e_{p}.rpt.txt"

            if not fs_path.exists():
                print(f"  [FAIL] Bitstream not generated: {fs_path}")
                resource_results[p] = {"status": "FAIL", "elapsed": elapsed}
                continue

            # Parse resource utilization from report
            luts, bsram, tns = "unknown", "unknown", "unknown"
            if rpt_path.exists():
                txt = rpt_path.read_text(encoding="utf-8", errors="replace")
                # LUT match
                m_lut = re.search(r'Logic\s*\|\s*(\d+)\s*/\s*(\d+)', txt)
                if m_lut:
                    luts = f"{m_lut.group(1)} / {m_lut.group(2)}"
                # BSRAM match
                m_bsram = re.search(r'BSRAM\s*\|\s*(\d+)\s*/\s*(\d+)', txt)
                if m_bsram:
                    bsram = f"{m_bsram.group(1)} / {m_bsram.group(2)}"

            timing_path = RTL_PNR_DIR / f"q2e_{p}.tr.html"
            print(f"  [PASS] Bitstream {fs_path.name} ({fs_path.stat().st_size:,} bytes) in {elapsed:.1f}s")
            print(f"         Resources: LUTs={luts}, BSRAM={bsram}")
            resource_results[p] = {
                "status": "PASS",
                "elapsed": elapsed,
                "luts": luts,
                "bsram": bsram,
                "size": fs_path.stat().st_size,
            }
        except Exception as e:
            print(f"  [FAIL] RTL build failed for '{p}': {e}")
            resource_results[p] = {"status": "FAIL", "error": str(e)}

    return resource_results


# =============================================================================
# STAGE 4: Package Machine Firmware Bundles
# =============================================================================
def stage_bundle(profiles: list) -> bool:
    print("\n" + "=" * 70)
    print(" STAGE 4: Packaging Release Bundles")
    print("=" * 70)

    bundle_py = REPO_ROOT / "Tools" / "bundle.py"
    all_ok = True

    for p in profiles:
        print(f"\n[*] Packaging bundle for profile '{p}'...")
        cmd = [PYTHON_BIN, str(bundle_py), "package", "--profile", p]
        try:
            res = run_cmd(cmd)
            bundle_zip = RELEASE_DIR / f"q2e_bundle_{p}.zip"
            if bundle_zip.exists():
                print(f"  [PASS] Created {bundle_zip.name} ({bundle_zip.stat().st_size:,} bytes)")
                # Run inspection
                inspect_cmd = [PYTHON_BIN, str(bundle_py), "inspect", str(bundle_zip)]
                subprocess.run(inspect_cmd, check=True)
            else:
                print(f"  [FAIL] Bundle file missing: {bundle_zip}")
                all_ok = False
        except Exception as e:
            print(f"  [FAIL] Packaging failed for '{p}': {e}")
            all_ok = False

    return all_ok


# =============================================================================
# STAGE 5: Live Hardware Smoke Test on COM49
# =============================================================================
def stage_hardware(profiles: list, port: str = "COM49") -> dict:
    print("\n" + "=" * 70)
    print(f" STAGE 5: Hardware Flash & Smoke Testing on {port}")
    print("=" * 70)

    import serial

    flash_py = REPO_ROOT / "Tools" / "flash_bundle.py"
    smoke_py = REPO_ROOT / "Tools" / "board_smoke.py"
    hw_results = {}

    for p in profiles:
        bundle_zip = bundle_path_for(p)
        if not bundle_zip.exists():
            print(f"\n[SKIP] Bundle {bundle_zip.name} not found, skipping hardware test.")
            continue

        print(f"\n" + "-" * 60)
        print(f" Testing Profile '{p}' on Hardware ({port})")
        print("-" * 60)

        # 1. Flash
        print(f"[1/3] Flashing bundle {bundle_zip.name}...")
        flash_cmd = [PYTHON_BIN, str(flash_py), "--bundle", str(bundle_zip), "--port", port, "--yes"]
        try:
            run_cmd(flash_cmd)
            print("  [PASS] Hardware flash completed.")
        except Exception as e:
            print(f"  [FAIL] Hardware flash failed for '{p}': {e}")
            hw_results[p] = {"status": "FAIL", "stage": "flash", "error": str(e)}
            continue

        # 2. Wait for ESP32 boot & FPGA init
        print("[2/3] Waiting 6 seconds for ESP32 & FPGA initialization...")
        time.sleep(6.0)

        # 3. Smoke Test
        print("[3/3] Running board_smoke.py...")
        smoke_cmd = [PYTHON_BIN, str(smoke_py), port]
        smoke_ok = False
        try:
            res = run_cmd(smoke_cmd, check=False)
            if res.returncode == 0:
                print("  [PASS] Board smoke test PASSED.")
                smoke_ok = True
            else:
                print(f"  [FAIL] Board smoke test returned {res.returncode}")
        except Exception as e:
            print(f"  [FAIL] Smoke test error: {e}")

        # 4. Query /api/profile
        profile_reported = None
        slots_reported = {}
        try:
            print("[4/4] Querying GET /api/profile over USB framing...")
            import binascii
            ser = serial.Serial()
            ser.port = port
            ser.baudrate = 115200
            ser.timeout = 2.0
            ser.dtr = False
            ser.rts = False
            ser.open()
            ser.write(b"api 1 GET /api/profile\r\n")
            time.sleep(0.8)
            resp = ser.read_all().decode("utf-8", "replace")
            ser.close()

            # Parse response: either raw JSON or hex-encoded line from $API frame
            in_api = False
            hex_parts = []
            for line in resp.splitlines():
                line_str = line.strip()
                if line_str.startswith("$API"):
                    in_api = True
                    continue
                if line_str.startswith("$APE"):
                    in_api = False
                    break
                if in_api:
                    hex_parts.append(line_str)
                elif line_str.startswith("{") and "profile" in line_str:
                    try:
                        data = json.loads(line_str)
                        profile_reported = data.get("profile")
                        break
                    except Exception:
                        pass

            if hex_parts:
                try:
                    raw = binascii.unhexlify("".join(hex_parts)).decode("utf-8", "replace")
                    data = json.loads(raw)
                    profile_reported = data.get("profile")
                except Exception as e:
                    print(f"  [WARN] Failed decoding $API hex body: {e}")

            print(f"  Reported Profile: {profile_reported}")
            print(f"  Reported Slots:   {slots_reported}")

            if profile_reported == p:
                print(f"  [PASS] Profile match confirmed ({p} == {profile_reported})")
            else:
                print(f"  [WARN] Profile mismatch (expected {p}, got {profile_reported})")
        except Exception as e:
            print(f"  [FAIL] Failed querying /api/profile: {e}")

        hw_results[p] = {
            "status": "PASS" if smoke_ok and profile_reported == p else "FAIL",
            "smoke": smoke_ok,
            "profile_reported": profile_reported,
            "slots_reported": slots_reported,
        }

    return hw_results


# =============================================================================
# MAIN CLI DISPATCHER
# =============================================================================
def main():
    parser = argparse.ArgumentParser(description="Quercetin //e Multi-Profile Test Suite")
    parser.add_argument("--stage", choices=["validate", "fw", "rtl", "bundle", "hardware", "all"], default="all")
    parser.add_argument("--profiles", nargs="+", default=TARGET_PROFILES, help="Subset of profiles to test")
    parser.add_argument("--port", default="COM49", help="Serial port for hardware tests")
    args = parser.parse_args()

    profiles = args.profiles
    print("\n" + "=" * 70)
    print(" Quercetin //e Multi-Profile Test Suite")
    print(f" Target Profiles: {', '.join(profiles)}")
    print(f" Stage:           {args.stage}")
    print("=" * 70)

    success = True
    if args.stage in ("validate", "all"):
        if not stage_validate(profiles):
            success = False
            if args.stage != "all":
                return 1

    if args.stage in ("fw", "all"):
        if not stage_firmware(profiles):
            success = False
            if args.stage != "all":
                return 1

    if args.stage in ("rtl", "all"):
        res_rtl = stage_rtl(profiles)
        print("\n" + "=" * 70)
        print(" RTL SYNTHESIS & RESOURCE SUMMARY")
        print("=" * 70)
        for p, r in res_rtl.items():
            print(f"  {p:<12} | Status: {r.get('status')} | LUTs: {r.get('luts', 'N/A')} | BSRAM: {r.get('bsram', 'N/A')}")
            if r.get("status") != "PASS":
                success = False

    if args.stage in ("bundle", "all"):
        if not stage_bundle(profiles):
            success = False

    if args.stage in ("hardware", "all"):
        res_hw = stage_hardware(profiles, port=args.port)
        print("\n" + "=" * 70)
        print(" HARDWARE SMOKE TEST SUMMARY")
        print("=" * 70)
        for p, r in res_hw.items():
            print(f"  {p:<12} | Status: {r.get('status')} | Profile: {r.get('profile_reported')} | Smoke: {r.get('smoke')}")
            if r.get("status") != "PASS":
                success = False

    print("\nTest Suite Completed.")
    return 0 if success else 1


if __name__ == "__main__":
    sys.exit(main())
