#!/usr/bin/env python3
"""flash_bundle.py - User-facing tool to flash a Quercetin //e Machine Firmware Bundle (.zip).

Flashes both Copper (ESP32-S3) and Silicon (Tang Primer 20K FPGA SOM flash)
over a single USB-C cable (CH340C serial port).

Usage:
  python Tools/flash_bundle.py                                      # interactive picker
  python Tools/flash_bundle.py --profile core                       # flash by profile name
  python Tools/flash_bundle.py --bundle Release/Bundles/q2e_bundle_gaming.zip [--port COM49] [--dry-run]
"""

import sys
import os
import json
import zipfile
import zlib
import time
import tempfile
import argparse
import subprocess
from pathlib import Path

FROZEN = bool(getattr(sys, "frozen", False))
if FROZEN:
    APP_DIR = Path(sys.executable).resolve().parent
    REPO_ROOT = APP_DIR.parent if (APP_DIR.parent / "Machine").is_dir() else APP_DIR
else:
    APP_DIR = Path(__file__).resolve().parent
    REPO_ROOT = APP_DIR.parent


def compute_crc32(data: bytes) -> str:
    return f"{zlib.crc32(data) & 0xFFFFFFFF:08X}"


def find_esptool() -> list:
    """Finds working esptool invocation: either `python -m esptool` or direct path to esptool.py."""
    candidates = [
        Path(os.path.expanduser("~/.platformio/packages/tool-esptoolpy/esptool.py")),
        Path(os.path.expanduser("~/.platformio/packages/framework-espidf/components/esptool_py/esptool/esptool.py")),
    ]
    for c in candidates:
        if c.exists():
            return [sys.executable, str(c)]
    return [sys.executable, "-m", "esptool"]


def run_esptool(esptool_args: list) -> int:
    """Run esptool in-process when frozen (or importable), else via subprocess."""
    try:
        import esptool  # type: ignore
        try:
            esptool.main(esptool_args)
            return 0
        except SystemExit as e:
            if e.code is None:
                return 0
            return int(e.code) if isinstance(e.code, int) else 1
        except Exception as e:
            print(f"esptool error: {e}", file=sys.stderr)
            return 1
    except ImportError:
        if FROZEN:
            print("Error: bundled esptool module missing from executable.", file=sys.stderr)
            return 1
        r = subprocess.run(find_esptool() + esptool_args)
        return r.returncode


def run_fpga_load(fs_path: Path, port: str, baud: int, flash: bool) -> bool:
    """Program Silicon (Tang Primer 20K FPGA SOM Flash or SRAM) in-process via fpga_sram_load."""
    import serial
    if not FROZEN:
        tools_dir = str(REPO_ROOT / "Tools")
        if tools_dir not in sys.path:
            sys.path.insert(0, tools_dir)
    import fpga_sram_load

    data, csum = fpga_sram_load.parse_fs(fs_path)
    s = serial.Serial()
    s.port, s.baudrate, s.timeout = port, 115200, 0.5
    s.dtr = s.rts = False  # keep EN/IO0 released: no reset, no download mode
    s.open()
    try:
        return bool(fpga_sram_load.load_bitstream(s, data, csum, baud=baud, flash=flash))
    finally:
        s.close()


def rom_folders(bundle_dir: Path) -> list:
    """Where the dumps are looked for, in order: beside the bundle (a downloaded
    flasher), then the repo's Machine/ROMs tree next to this script (a clone)."""
    folders = [bundle_dir]
    repo_roms = REPO_ROOT / "Machine" / "ROMs"
    if repo_roms.is_dir() and repo_roms.resolve() != bundle_dir.resolve():
        folders.append(repo_roms)
    return folders


def find_dump(folders: list, name: str) -> Path:
    """By file name, case-insensitive: the bundle's folder itself, Machine/ROMs
    with its subfolders (System/Enhanced, Cards, ...)."""
    for i, folder in enumerate(folders):
        files = folder.iterdir() if i == 0 else folder.rglob("*")
        hits = sorted(f for f in files if f.is_file() and f.name.lower() == name.lower())
        if hits:
            return hits[0]
    raise FileNotFoundError(name)


def read_source(folders: list, spec: str) -> bytes:
    """One dump as found on the web, by file name, optionally sliced:
    'Some ROM.bin@0000-0FFF' takes bytes 0x0000..0x0FFF inclusive."""
    name, rng = spec, None
    if "@" in spec:
        name, r = spec.rsplit("@", 1)
        a, b = r.split("-")
        rng = (int(a, 16), int(b, 16))
    data = find_dump(folders, name).read_bytes()
    return data[rng[0]:rng[1] + 1] if rng else data


def prepare_roms(manifest: dict, folders: list):
    """Converts the dumps (rom_folders) into the files the board stages.
    Returns ([(board_file, bytes)], [error lines]); nothing is sent on any error."""
    ready, errors = [], []
    for rom in manifest.get("roms", []):
        try:
            data = b"".join(read_source(folders, part) for part in rom["sources"])
        except FileNotFoundError as e:
            errors.append(f"{rom['what']}: missing '{e.args[0]}'")
            continue
        crc = compute_crc32(data)
        if len(data) != rom["size"] or crc != rom["crc32"]:
            errors.append(f"{rom['what']}: {len(data)} bytes, CRC {crc} "
                          f"(want {rom['size']} bytes, CRC {rom['crc32']}): wrong or damaged dump "
                          f"({' + '.join(rom['sources'])})")
            continue
        ready.append((rom["file"], data))
    return ready, errors


def upload_roms(port: str, roms: list):
    """Into SPIFFS (/spiffs/roms/), each read back and CRC-checked by the board."""
    sys.path.insert(0, str(REPO_ROOT / "Tools"))
    import q2e_transfer
    s = q2e_transfer.open_port(port)
    try:
        for name, data in roms:
            q2e_transfer.put(s, data, f"/spiffs/roms/{name}")
            print(f"  {name:<22} {len(data):>6} bytes  OK")
    finally:
        s.close()


def find_bundle_dirs() -> list:
    """Directories where factory, selftest, and custom bundles may live."""
    dirs = []
    candidates = [
        REPO_ROOT / "Release" / "Bundles",
        REPO_ROOT / "Release" / "SelfTest",
        REPO_ROOT / "build" / "Bundles",
        APP_DIR / "Bundles",
        APP_DIR / "SelfTest",
        APP_DIR,
        APP_DIR.parent / "Bundles",
        APP_DIR.parent / "SelfTest",
        Path.cwd(),
    ]
    for d in candidates:
        if d.is_dir():
            resolved = d.resolve()
            if all(existing.resolve() != resolved for existing in dirs):
                dirs.append(d)
    return dirs


def _bundle_tag(path: Path) -> str:
    sys.path.insert(0, str(REPO_ROOT / "Tools"))
    try:
        from slot_profile import is_factory_preset
        label = path.stem.removeprefix("q2e_bundle_")
        return "factory" if is_factory_preset(label) else "custom"
    except Exception:
        return "bundle"


def discover_bundles() -> list[Path]:
    """Finds all q2e_bundle_*.zip files, with 'core' sorted first."""
    found = {}
    for d in find_bundle_dirs():
        for p in sorted(d.glob("q2e_bundle_*.zip")):
            found.setdefault(p.name, p)
    return sorted(
        found.values(),
        key=lambda p: (0 if p.stem == "q2e_bundle_core" else 1, p.name.lower()),
    )


def resolve_bundle_arg(bundle_arg: str, profile_arg: str) -> Path | None:
    """Resolves --bundle or --profile to an existing bundle .zip path."""
    if bundle_arg:
        p = Path(bundle_arg)
        if p.exists():
            return p
        # Allow passing just a profile name or filename to --bundle
        for candidate_name in (bundle_arg, f"q2e_bundle_{bundle_arg}.zip"):
            for d in find_bundle_dirs():
                c = d / candidate_name
                if c.exists():
                    return c
        sys.exit(f"Error: Bundle file not found: {bundle_arg}")

    if profile_arg:
        for d in find_bundle_dirs():
            c = d / f"q2e_bundle_{profile_arg}.zip"
            if c.exists():
                return c
        avail = ", ".join(p.stem.removeprefix("q2e_bundle_") for p in discover_bundles()) or "none"
        sys.exit(f"Error: No bundle found for profile '{profile_arg}'. Available: {avail}")

    return None


def pick_bundle_interactive() -> Path:
    """Prompts the user to pick a bundle when neither --bundle nor --profile is given."""
    bundles = discover_bundles()
    if not bundles:
        sys.exit(
            "Error: No bundle .zip files found in Release/Bundles/ or current directory.\n"
            "Pass --bundle <path-to-bundle.zip> or build one with Tools/bundle.ps1."
        )
    if len(bundles) == 1:
        print(f"Found 1 bundle: {bundles[0].name}")
        return bundles[0]

    print("\nAvailable Quercetin //e Firmware Bundles:")
    for idx, b in enumerate(bundles, 1):
        label = b.stem.removeprefix("q2e_bundle_")
        kind = _bundle_tag(b)
        tag = " (recommended)" if label == "core" else ""
        size_mb = b.stat().st_size / (1024 * 1024)
        print(f"  [{idx}] {label:<14} [{kind:<7}] {b.name} ({size_mb:.1f} MB){tag}")

    while True:
        try:
            choice = input(f"\nSelect a bundle [1-{len(bundles)}, default=1, q=quit]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print("\nCancelled.")
            sys.exit(0)
        if choice.lower() in {"q", "quit"}:
            sys.exit(0)
        if choice == "":
            return bundles[0]
        if choice.isdigit() and 1 <= int(choice) <= len(bundles):
            return bundles[int(choice) - 1]
        print(f"Please enter a number between 1 and {len(bundles)}.")


def list_serial_ports() -> list:
    """Returns serial port info objects, prioritizing CH340 (1A86:7523) adapters."""
    try:
        import serial.tools.list_ports
        ports = list(serial.tools.list_ports.comports())
        ports.sort(key=lambda p: (
            0 if (p.vid == 0x1A86 and p.pid == 0x7523) or "CH340" in (p.description or "") else 1,
            p.device,
        ))
        return ports
    except Exception:
        return []


def detect_com_port(interactive: bool = True) -> str:
    """Detects the Quercetin //e USB serial port or prompts if ambiguous."""
    ports = list_serial_ports()
    ch340 = [
        p for p in ports
        if (p.vid == 0x1A86 and p.pid == 0x7523) or "CH340" in (p.description or "")
    ]
    if len(ch340) == 1:
        return ch340[0].device

    candidates = ch340 if len(ch340) > 1 else ports
    if not candidates:
        sys.exit(
            "\nError: No USB serial ports detected.\n"
            "  - Make sure the USB-C cable is plugged into the Quercetin //e (data cable, not charge-only).\n"
            "  - Or specify a port manually with --port COM49."
        )

    if len(candidates) == 1:
        return candidates[0].device

    if not interactive:
        return candidates[0].device

    print("\nMultiple serial ports found:")
    for idx, p in enumerate(candidates, 1):
        desc = p.description or "Serial Port"
        print(f"  [{idx}] {p.device:<10} {desc}")
    while True:
        try:
            choice = input(f"\nSelect serial port [1-{len(candidates)}, default=1, q=quit]: ").strip()
        except (EOFError, KeyboardInterrupt):
            print("\nCancelled.")
            sys.exit(0)
        if choice.lower() in {"q", "quit"}:
            sys.exit(0)
        if choice == "":
            return candidates[0].device
        if choice.isdigit() and 1 <= int(choice) <= len(candidates):
            return candidates[int(choice) - 1].device
        print(f"Please enter a number between 1 and {len(candidates)}.")


def check_port_available(port: str):
    """Fail fast with a helpful message if the serial port is missing or busy."""
    try:
        import serial
    except ImportError:
        return
    try:
        s = serial.Serial()
        s.port = port
        s.baudrate = 115200
        s.timeout = 0.5
        s.dtr = False
        s.rts = False
        s.open()
        s.close()
    except Exception as e:
        msg = str(e)
        if "PermissionError" in type(e).__name__ or "Access is denied" in msg or "busy" in msg.lower():
            sys.exit(
                f"\nError: Serial port {port} is currently in use by another program.\n"
                "  Close any Serial Monitor (pio device monitor, PuTTY, TeraTerm, or browser Web Serial)\n"
                "  and run this flasher again."
            )
        sys.exit(
            f"\nError: Cannot open serial port {port}: {msg}\n"
            "  Check that the board is connected and pass --port <PORT> if it moved."
        )


def wait_for_esp32_ready(port: str, timeout_s: float = 10.0) -> bool:
    """Waits for the ESP32-S3 USB-UART console and SPIFFS to become ready after reset.
    If the 7.875 MB SPIFFS partition is formatting for the first time (~60 s),
    extends the wait automatically so ROM uploads don't time out.
    Returns True if a ROM staging error or fresh SPIFFS format was observed during boot."""
    try:
        import serial
    except ImportError:
        time.sleep(4.0)
        return False

    time.sleep(0.5)  # allow esptool to release port
    deadline = time.monotonic() + timeout_s
    s = None
    while time.monotonic() < deadline:
        try:
            s = serial.Serial()
            s.port = port
            s.baudrate = 115200
            s.timeout = 0.5
            s.dtr = False
            s.rts = False
            s.open()
            break
        except Exception:
            time.sleep(0.3)
    if s is None:
        print(f"  (Note: {port} took longer than {timeout_s:.0f}s to settle; continuing anyway...)")
        return False

    rom_error = False
    formatting = False
    try:
        quiet_since = None
        while time.monotonic() < deadline:
            raw = s.readline()
            if raw:
                quiet_since = None
                line = raw.decode("utf-8", errors="replace")
                low = line.lower()
                if "formatting" in low and not formatting:
                    formatting = True
                    deadline = max(deadline, time.monotonic() + 90.0)
                    print("  First boot with new partition table: formatting SPIFFS (~60 s)...")
                if (
                    "missing (/spiffs/roms/" in low
                    or "damaged or the wrong rom" in low
                    or "no roms to stage" in low
                    or "rom staging complete: 0/" in low
                ):
                    rom_error = True
                if "SPIFFS at /spiffs:" in line or "Web server started" in line:
                    time.sleep(0.2)
                    return rom_error or formatting
            else:
                if not formatting:
                    if quiet_since is None:
                        quiet_since = time.monotonic()
                    elif time.monotonic() - quiet_since >= 2.5:
                        return rom_error or formatting
    finally:
        try:
            s.close()
        except Exception:
            pass
    print(f"  (Note: {port} took longer than expected to settle; continuing anyway...)")
    return rom_error or formatting


def mark_flash_done_serial(port: str):
    """Ask Copper to set the one-shot flash-reset flag so the next boot resets
    machine settings & drives to the newly flashed profile's defaults and shows
    the 5-second HDMI FLASHING COMPLETE notice."""
    try:
        import serial
    except ImportError:
        return
    try:
        s = serial.Serial()
        s.port = port
        s.baudrate = 115200
        s.timeout = 0.5
        s.dtr = False
        s.rts = False
        s.open()
        try:
            s.reset_input_buffer()
            s.write(b"\x15api 1 POST /api/system/flash_done\r\n")
            s.flush()
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline:
                raw = s.readline()
                if not raw:
                    continue
                line = raw.decode("utf-8", errors="replace")
                if "$APE 1" in line:
                    break
        finally:
            s.close()
    except Exception:
        pass


def verify_running_profile_serial(port: str) -> dict | None:
    """Query GET /api/profile over serial after reboot to confirm the new profile is live."""
    try:
        import serial
    except ImportError:
        return None
    try:
        s = serial.Serial()
        s.port = port
        s.baudrate = 115200
        s.timeout = 0.5
        s.dtr = False
        s.rts = False
        s.open()
        try:
            s.reset_input_buffer()
            s.write(b"\x15api 2 GET /api/profile\r\n")
            s.flush()
            buf = ""
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                chunk = s.read(4096)
                if chunk:
                    buf += chunk.decode("utf-8", errors="replace")
                    if "$APE 2" in buf:
                        break
            hex_str = ""
            in_body = False
            for line in buf.splitlines():
                if line.startswith("$API 2 "):
                    in_body = True
                    continue
                if line.startswith("$APE 2"):
                    break
                if in_body:
                    hex_str += line.strip()
            if hex_str:
                return json.loads(bytes.fromhex(hex_str).decode("utf-8", errors="replace"))
        finally:
            s.close()
    except Exception:
        return None
    return None


def _http_request(host: str, path: str, method: str = "GET", body: bytes | None = None,
                  token: str = "", timeout: float = 120.0) -> tuple[int, str]:
    import urllib.request
    import urllib.error
    base = host if host.startswith(("http://", "https://")) else f"http://{host}"
    url = base.rstrip("/") + path
    headers = {}
    if body is not None:
        headers["Content-Type"] = "application/octet-stream"
    if token:
        headers["X-A2-Token"] = token
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as e:
        return e.code, e.read().decode("utf-8", errors="replace")


def _parse_gowin_fs(fs_bytes: bytes) -> tuple[bytes, str]:
    """Delegate Gowin .fs parsing to the SSOT helper in Tools/fpga_sram_load.py."""
    sys.path.insert(0, str(REPO_ROOT / "Tools"))
    import fpga_sram_load
    try:
        data, csum = fpga_sram_load.parse_fs(fs_bytes)
    except ValueError as e:
        sys.exit(f"Error: {e}")
    return data, f"{csum:04X}"


def flash_over_http(host: str, token: str, z: zipfile.ZipFile, manifest: dict, roms: list, sram: bool) -> dict | None:
    """Flash the exact same q2e_bundle_<profile>.zip over Wi-Fi HTTP OTA."""
    import urllib.parse
    if "firmware_app.bin" not in z.namelist():
        sys.exit("Error: Bundle is missing firmware_app.bin (required for Wi-Fi HTTP OTA). Rebuild bundle or flash via --port.")

    prof_name = manifest.get("profile", "")
    is_selftest = (prof_name == "selftest")
    prof_q = urllib.parse.quote(prof_name, safe="")

    # 1. Stage ROMs (skipped for selftest / 0-ROM bundles)
    if roms:
        print(f"\n[1/4] Uploading {len(roms)} ROM(s) over HTTP to {host}...")
        for name, data in roms:
            code, txt = _http_request(host, f"/api/update/rom?name={urllib.parse.quote(name)}&profile={prof_q}",
                                      method="POST", body=data, token=token, timeout=30.0)
            if code != 200:
                sys.exit(f"Error: ROM upload failed for {name} (HTTP {code}): {txt}")
            print(f"  {name:<22} {len(data):>6} bytes  OK")
    else:
        print("\n[1/4] No ROMs required for this bundle (skipped).")

    # 2. Program FPGA (packed binary bitstream, matching Web UI UpdateSection)
    bs_data, bs_sum = _parse_gowin_fs(z.read("fpga.fs"))
    bs_crc = compute_crc32(bs_data)
    target_desc = "SRAM" if sram else "SOM Flash"
    print(f"\n[2/4] Programming Silicon (FPGA {target_desc}, {len(bs_data):,} bytes) over HTTP...")
    code, txt = _http_request(
        host,
        f"/api/update/fpga?sram={'1' if sram else '0'}&sum={bs_sum}&crc={bs_crc}&profile={prof_q}",
        method="POST", body=bs_data, token=token, timeout=360.0,
    )
    if code != 200:
        sys.exit(f"Error: FPGA update failed (HTTP {code}): {txt}")
    print("  FPGA programmed and verified.")

    # 3. Mark flash-reset (Apple //e profiles only; selftest firmware does not use flshrst)
    old_fw_fallback = False
    if not sram and not is_selftest:
        c_fd, _ = _http_request(host, "/api/system/flash_done", method="POST", body=b"", token=token, timeout=5.0)
        if c_fd == 404:
            old_fw_fallback = True

    # 4. Upload ESP32 OTA app & reboot
    fw_app = z.read("firmware_app.bin")
    print(f"\n[3/4] Uploading Copper (ESP32-S3 OTA, {len(fw_app):,} bytes) over HTTP...")
    code, txt = _http_request(host, f"/api/update/ota?profile={prof_q}", method="POST", body=fw_app, token=token, timeout=180.0)
    if code != 200:
        sys.exit(f"Error: ESP32 OTA failed (HTTP {code}): {txt}")
    print("  ESP32 OTA written. Rebooting board...")

    if is_selftest:
        print("\n[4/4] Board is rebooting into the Unattended Hardware Self-Test.")
        print("      Note: Self-test firmware does not host the Web UI; return to Apple //e via USB-C.")
        return None

    print("\n[4/4] Waiting for board to reboot and come back online...")
    time.sleep(3.0)
    deadline = time.monotonic() + 60.0
    prof_info = None
    while time.monotonic() < deadline:
        try:
            code, txt = _http_request(host, "/api/profile", method="GET", token=token, timeout=3.0)
            if code == 200:
                prof_info = json.loads(txt)
                break
        except Exception:
            pass
        time.sleep(1.5)
    if not prof_info:
        sys.exit("Error: Board did not respond after OTA reboot (check Wi-Fi).")

    if old_fw_fallback:
        # Old firmware's /api/update/ota didn't set flshrst; reset settings+drives via new firmware now.
        _http_request(host, "/api/config/reset", method="POST", body=b'{"drives":true}', token=token, timeout=10.0)
    return prof_info


def restart_copper(port: str):
    """Trigger a clean Copper (ESP32-S3) restart so it clears any s_rom_fatal from Step 2
    and stages the ROMs uploaded in Step 3 into the newly programmed FPGA."""
    try:
        import serial
    except ImportError:
        print("  (pyserial unavailable; please press RESET on the board if ROMs did not stage)")
        return

    restarted = False
    try:
        s = serial.Serial()
        s.port = port
        s.baudrate = 115200
        s.timeout = 0.5
        s.dtr = False
        s.rts = False
        s.open()
        try:
            s.reset_input_buffer()
            s.write(b'\x15api 1 POST /api/system/reset {"action":"esp_restart"}\r\n')
            s.flush()
            api_200 = False
            deadline = time.monotonic() + 2.5
            while time.monotonic() < deadline:
                raw = s.readline()
                if not raw:
                    continue
                line = raw.decode("utf-8", errors="replace")
                if line.startswith("$API 1 200 "):
                    api_200 = True
                elif "restarting" in line or (api_200 and "$APE 1" in line):
                    restarted = True
                    break
            if not restarted:
                # Fall back to a clean hardware EN pulse (DTR=False keeps IO0 high -> normal boot)
                s.dtr = False
                s.rts = True
                time.sleep(0.1)
                s.rts = False
                restarted = True
        finally:
            s.close()
    except Exception as e:
        print(f"  Warning: could not restart Copper automatically ({e}). Press RESET on the board.")
        return

    if restarted:
        wait_for_esp32_ready(port, timeout_s=15.0)


def main():
    parser = argparse.ArgumentParser(description="Quercetin //e Machine Firmware Bundle Flasher")
    parser.add_argument("--bundle", default="", help="Path to bundle zip file (or profile name)")
    parser.add_argument("--profile", default="", help="Profile name shortcut (e.g. core, gaming, cpm)")
    parser.add_argument("--port", default="", help="Serial port for USB flashing (e.g. COM49; auto-detected if omitted)")
    parser.add_argument("--host", default="", help="Board IP/hostname for Wi-Fi HTTP OTA flashing (e.g. 192.168.1.6)")
    parser.add_argument("--token", default="", help="Optional 4-char Web API token (for --host when auth is enabled)")
    parser.add_argument("--baud", type=int, default=921600, help="ESP32 upload baud rate (default: 921600)")
    parser.add_argument("--list", "-l", action="store_true", help="List available bundles and serial ports, then exit")
    parser.add_argument("--dry-run", action="store_true", help="Inspect and verify bundle without flashing")
    parser.add_argument("--sram", action="store_true", help="Load FPGA to volatile SRAM instead of writing SOM flash")
    parser.add_argument("-y", "--yes", action="store_true", help="Skip confirmation prompt")
    args = parser.parse_args()

    if args.list:
        print("\nAvailable Bundles:")
        for b in discover_bundles():
            print(f"  - {b.stem.removeprefix('q2e_bundle_'):<14} [{_bundle_tag(b):<7}] {b}")
        print("\nDetected Serial Ports:")
        for p in list_serial_ports():
            print(f"  - {p.device:<10} {p.description}")
        return 0

    bundle_path = resolve_bundle_arg(args.bundle, args.profile) or pick_bundle_interactive()

    print(f"\nOpening bundle: {bundle_path.name}")
    with zipfile.ZipFile(bundle_path, "r") as z:
        if "manifest.json" not in z.namelist():
            sys.exit("Error: Corrupt bundle (missing manifest.json)")

        manifest = json.loads(z.read("manifest.json").decode("utf-8"))

        # Verify checksums
        for fname, finfo in manifest.get("files", {}).items():
            if fname not in z.namelist():
                sys.exit(f"Error: Missing file '{fname}' in bundle archive")
            content = z.read(fname)
            actual_crc = compute_crc32(content)
            expected_crc = finfo.get("crc32")
            if actual_crc != expected_crc:
                sys.exit(f"Error: Integrity check failed for '{fname}' (CRC {actual_crc} != {expected_crc})")

        print("  Integrity check: PASS (all checksums verified)")

        # The ROMs are the user's own dumps (never inside the bundle): beside it, or
        # in the repo's Machine/ROMs when the flasher runs from a clone.
        rom_dirs = rom_folders(bundle_path.resolve().parent)
        roms, rom_errors = prepare_roms(manifest, rom_dirs)
        print("\n ROMs this profile needs (from " + ", then ".join(str(d) for d in rom_dirs) + "):")
        for name, data in roms:
            print(f"   OK    {name:<22} CRC {compute_crc32(data)}")
        for e in rom_errors:
            print(f"   ERROR {e}")
        if rom_errors:
            target_dir = rom_dirs[0]
            sys.exit(
                "\nError: Missing or invalid Apple //e ROM dump(s) above. Nothing was flashed.\n"
                f"  Place the required ROM dump files in: {target_dir}\n"
                "  (or beside the bundle .zip file) and run this flasher again."
            )

        use_http = bool(args.host)
        port = "" if use_http else (args.port or detect_com_port(interactive=not args.yes and not args.dry_run))
        target_label = f"http://{args.host} (Wi-Fi OTA)" if use_http else f"{port} (USB-C)"

        print("\n" + "=" * 65)
        print(" Quercetin //e Machine Firmware Bundle")
        print("=" * 65)
        prof_label = manifest.get("profile", "unknown")
        if manifest.get("custom"):
            prof_label += f" [custom, base={manifest.get('base')}]" if manifest.get("base") else " [custom]"
        else:
            prof_label += " [factory]"
        print(f" Profile:     {prof_label}")
        print(f" Description: {manifest.get('description', '')}")
        print(f" Debugger:    {'ON' if manifest.get('debugger') else 'OFF'} | ROM Set: {manifest.get('rom_set', 'enhanced')}")
        print(f" Version:     commit {manifest.get('git_commit', 'unknown')} ({manifest.get('build_date', '')})")
        print(f" Target:      {target_label}")
        print("\n Slot Configuration:")
        for s, c in manifest.get("slots", {}).items():
            print(f"   Slot {s}: {c}")
        if not args.sram:
            print("\n Note: Machine settings & drives will reset to this profile's defaults.")
        print("=" * 65)

        if args.dry_run:
            print("\nDry-run mode: Bundle verified successfully. Exiting without flashing.\n")
            return 0

        if not args.yes:
            try:
                prompt = input("\nReady to flash Quercetin //e? Both ESP32 and FPGA will be updated. [Y/n]: ")
            except (EOFError, KeyboardInterrupt):
                print("\nFlashing cancelled.")
                return 0
            if prompt.strip().lower() not in {"", "y", "yes"}:
                print("Flashing cancelled.")
                return 0

        t_start = time.monotonic()
        live_profile = None

        if use_http:
            live_profile = flash_over_http(args.host, args.token, z, manifest, roms, args.sram)
        else:
            check_port_available(port)
            with tempfile.TemporaryDirectory() as tmpdir:
                tmp = Path(tmpdir)
                fs_path = tmp / "fpga.fs"
                fw_merged_path = tmp / "firmware_merged.bin"

                fs_path.write_bytes(z.read("fpga.fs"))
                fw_merged_path.write_bytes(z.read("firmware_merged.bin"))

                # Step 1: Flash Copper (ESP32-S3)
                print(f"\n[1/4] Flashing Copper (ESP32-S3) over {port} at {args.baud} baud...")
                esptool_args = [
                    "--chip", "esp32s3",
                    "--port", port,
                    "--baud", str(args.baud),
                    "--before", "default_reset",
                    "--after", "hard_reset",
                    "write_flash", "-z",
                    "0x0", str(fw_merged_path),
                ]
                rc = run_esptool(esptool_args)
                if rc != 0:
                    sys.exit(
                        f"\nError: ESP32 flashing failed (exit code {rc}).\n"
                        f"  If transfer failed partway, retry with a lower baud rate: --baud 460800"
                    )

                print("  ESP32 firmware updated successfully.")

                # Step 2: Wait for ESP32 boot
                print("\n[2/4] Waiting for ESP32 boot & serial console readiness...")
                step2_rom_error = wait_for_esp32_ready(port)

                # Step 3: Upload ROMs into SPIFFS (skipped for selftest / 0-ROM bundles)
                is_selftest = (manifest.get("profile") == "selftest")
                if roms:
                    print(f"\n[3/4] Uploading {len(roms)} ROM(s) to the board (SPIFFS)...")
                    try:
                        upload_roms(port, roms)
                    except Exception as e:
                        sys.exit(f"\nError: ROM upload failed ({e}). Run the flash again.")
                else:
                    print("\n[3/4] No ROMs required for this bundle (skipped).")

                # Step 4: Flash Silicon (Tang Primer 20K FPGA SOM Flash or SRAM)
                target_desc = "SRAM" if args.sram else "SOM Flash"
                print(f"\n[4/4] Programming Silicon (Tang Primer 20K {target_desc}) over {port}...")
                try:
                    fpga_ok = run_fpga_load(fs_path, port, 1000000, flash=not args.sram)
                except Exception as e:
                    print(f"  FPGA load error: {e}", file=sys.stderr)
                    fpga_ok = False
                if not fpga_ok:
                    sys.exit(
                        "\nError: FPGA flash failed.\n"
                        "  Troubleshooting:\n"
                        "  - Verify jumper JP1 shunt is on pins 1-2 (ESP32 JTAG path).\n"
                        "  - Ensure the board is powered and no other tool is holding the COM port."
                    )

                if not args.sram:
                    if is_selftest:
                        print("\nRestarting Copper (ESP32-S3) to start the Unattended Self-Test...")
                        restart_copper(port)
                    else:
                        mark_flash_done_serial(port)
                        print("\nRestarting Copper (ESP32-S3) to stage ROMs & apply profile defaults...")
                        restart_copper(port)
                        live_profile = verify_running_profile_serial(port)
                elif step2_rom_error:
                    print(
                        "\nWarning: Copper reported missing/invalid ROMs during Step 2 before Step 3 uploaded them.\n"
                        "  Because --sram was used, Copper was not restarted automatically (a restart would reload\n"
                        "  the FPGA from SOM flash and lose the volatile SRAM bitstream). Flash without --sram\n"
                        "  (or re-run --sram now that ROMs are in SPIFFS) so Copper stages the uploaded ROMs."
                    )

    elapsed = time.monotonic() - t_start
    print("\a" + "=" * 65)
    print(f" FLASHING COMPLETE! ({elapsed:.1f}s)")
    print(f" Active Profile: {live_profile.get('profile') if live_profile else manifest.get('profile')}")
    if not args.sram and manifest.get("profile") != "selftest":
        print(" Settings & drives reset to profile defaults (HDMI notice shown 5s).")
    print(f" Next: connect via Web UI or serial console on {target_label}.")
    print("=" * 65 + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
