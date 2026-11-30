#!/usr/bin/env python3
"""slot_profile.py - SSOT & CLI Profile Builder for Quercetin //e slot profiles.

Factory presets (core, cpm, diagnostic, gaming, gui) in Machine/Profiles/ are
read-only.  The Profile Builder creates, validates, and manages custom user
profiles, checks only the ROMs required by a profile, and gates hardware/firmware
changes on toolchain availability (Gowin EDA for .fs, PlatformIO for firmware).

Usage:
  python Tools/slot_profile.py help [command]
  python Tools/slot_profile.py info [name]
  python Tools/slot_profile.py list
  python Tools/slot_profile.py show <name>
  python Tools/slot_profile.py validate <name> [--check-roms]
  python Tools/slot_profile.py validate --all
  python Tools/slot_profile.py check-roms <name>
  python Tools/slot_profile.py toolchains
  python Tools/slot_profile.py create <name> [--from PRESET] [--slot1 CARD] ...
      [--clock nsc|prodos_clk_patch|thunderclock|none] [--rom-set SET]
      [--video MODE] [--scanlines N] [--speed N] [--s7d1-image totalreplay]
      [--desc TEXT] [--debugger|--no-debugger] [-f]
  python Tools/slot_profile.py modify <name> [--as CUSTOM_NAME] [--slot1 CARD] ...
      (modifying a factory preset never overwrites it; saves as a custom profile)
  python Tools/slot_profile.py delete <name>
"""

import sys
import os
import json
import glob
import shutil
import argparse
import re
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
PROFILES_DIR = REPO_ROOT / "Machine" / "Profiles"
RTL_TOOLS_DIR = REPO_ROOT / "Code" / "RTL" / "tools"

# Read-only shipped factory presets. Users create custom profiles instead of editing these.
FACTORY_PRESETS = ("core", "cpm", "diagnostic", "gaming", "gui", "pcpi")

# Telemetry bit order of Q2E_ACTIVE_CARDS_MASK (q2e.v reports bit 0 to Copper;
# mirrored in Code/Web/src/cards.js CARD_BIT and checked by Tools/check_ssot.py).
CARD_MASK_BITS = (
    "ssc", "mockingboard", "softcard", "disk2",
    "prodos_hd", "diag", "mouse", "thunderclock", "grappler", "pcpi",
)
NOT_A_CARD = ("none", "motherboard_aux", "ramworks")

VALID_CARDS = {
    "none": "Empty slot (floating bus)",
    "ssc": "Super Serial Card (6551 ACIA + ROM)",
    "mouse": "AppleMouse // Interface Card (quadrature registers + ROM)",
    "thunderclock": "ThunderClock Plus (uPD1990C clock + 2KB ROM)",
    "mockingboard": "Mockingboard C (dual AY-3-8910 PSG + SSI263 speech)",
    "softcard": "Microsoft Z-80 SoftCard (T80 coprocessor core)",
    "pcpi": "PCPI Appli-Card (6 MHz Z-80 + 64 KB RAM + 2 KB ROM)",
    "disk2": "Apple Disk II Floppy Controller (dual 5.25\" drives)",
    "prodos_hd": "ProDOS SmartPort Hard Disk (32 MB block volumes)",
    "diag": "1983 Apple //e Diagnostic Card (ROM overlay test harness)",
    "grappler": "Orange Micro Grappler+ Parallel Printer Interface (Centronics + 4KB ROM)",
    "motherboard_aux": "Standard 80-Column Text & 64 KB Aux RAM (Non-removable)",
    "ramworks": "RamWorks III 16 MB Extended 80-Column Memory",
}

CARD_TITLES = {
    "ssc": "SUPER SERIAL",
    "thunderclock": "THUNDERCLOCK PLUS",
    "mockingboard": "MOCKINGBOARD C",
    "softcard": "Z-80 SOFTCARD",
    "pcpi": "PCPI APPLI-CARD",
    "disk2": "DISK II",
    "prodos_hd": "PRODOS HD",
    "diag": "DIAGNOSTIC CARD",
    "mouse": "APPLE MOUSE",
    "grappler": "GRAPPLER+",
    "motherboard_aux": "RAMWORKS III 16MB",   # the RTL has no 64 KB-only mode
    "ramworks": "RAMWORKS III 16MB",
    "none": "(EMPTY)",
}

# Permitted card assignments per slot: slots 1-7 are card-agnostic virtual backplanes,
# except prodos_hd (prodos_hd_rom.s is assembled at .org $C700 -> Slot 7 only).
# Slot 3 also accepts the motherboard auxiliary memory identifiers for backwards compatibility.
EXPANSION_CARDS = ({"none"} | set(CARD_MASK_BITS)) - {"prodos_hd"}
AUX_CARDS = {"motherboard_aux", "ramworks"}
SLOT_PERMITTED_CARDS = {
    "1": EXPANSION_CARDS,
    "2": EXPANSION_CARDS,
    "3": EXPANSION_CARDS | AUX_CARDS,
    "4": EXPANSION_CARDS,
    "5": EXPANSION_CARDS,
    "6": EXPANSION_CARDS,
    "7": EXPANSION_CARDS | {"prodos_hd"},
}
SINGLETON_CARDS = CARD_MASK_BITS

# Clock options are mutually exclusive; "thunderclock" means the slot card.
VALID_CLOCKS = ("prodos_clk_patch", "nsc", "thunderclock", "none")
CLOCK_LABELS = {
    "prodos_clk_patch": "PRODOS_CLK_PATCH",
    "nsc": "NSC",
    "thunderclock": "THUNDERCLOCK",
    "none": None,
}

# Runtime settings (first-boot defaults in board_cfg.c; can be changed without rebuilding).
VIDEO_MODES = ("off", "color_tv", "green", "amber", "white")   # q2e_video.h order
SCANLINE_MODES = (0, 25, 50, 75)
SPEED_MODES = (0, 1, 2)   # 0=1.023, 1=3.58, 2=7.16 MHz
RAMWORKS_SIZES = ("64KB", "256KB", "512KB", "1MB", "4MB", "8MB", "16MB")  # q2e_protocol.h Q2E_RAM_* order
SETTINGS_DEFAULT = {"video": "off", "scanlines": 0, "speed": 0, "ramworks": "16MB"}
DRIVE_KEYS = ("s6d1", "s6d2", "s7d1", "s7d2")
DRIVES_DEFAULT = {k: "" for k in DRIVE_KEYS}

ALLOWED_TOP_KEYS = {
    "name", "description", "clock", "motherboard", "slots",
    "drives", "settings", "debugger", "rom_set", "base",
}

RELEASE_BUNDLES_DIR = REPO_ROOT / "Release" / "Bundles"
CUSTOM_BUNDLES_DIR = REPO_ROOT / "build" / "Bundles"


def bundle_path_for(name: str) -> Path:
    """Canonical bundle path: Release/Bundles/ for factory presets, build/Bundles/ for custom."""
    base = RELEASE_BUNDLES_DIR if is_factory_preset(name) else CUSTOM_BUNDLES_DIR
    return base / f"q2e_bundle_{name}.zip"


def resolve_drives(data: dict) -> dict[str, str]:
    """Return normalized starting drives dict {'s6d1': ..., 's6d2': ..., 's7d1': ..., 's7d2': ...}."""
    raw = data.get("drives") if isinstance(data.get("drives"), dict) else {}
    return {k: str(raw.get(k, "") or "").strip() for k in DRIVE_KEYS}


def _import_gen_roms():
    if str(RTL_TOOLS_DIR) not in sys.path:
        sys.path.insert(0, str(RTL_TOOLS_DIR))
    import gen_roms
    return gen_roms


def known_rom_sets() -> list[str]:
    gen_roms = _import_gen_roms()
    return gen_roms.known_sets(gen_roms.load_manifest())


def is_factory_preset(name: str) -> bool:
    return name in FACTORY_PRESETS


def discover_profiles() -> list[str]:
    """Return all profile names in PROFILES_DIR (factory presets first, then custom)."""
    if not PROFILES_DIR.is_dir():
        return []
    stems = {p.stem for p in PROFILES_DIR.glob("*.json")}
    presets = [p for p in FACTORY_PRESETS if p in stems]
    custom = sorted(stems - set(presets))
    return presets + custom


def detect_toolchains() -> dict:
    """Detect whether Gowin EDA (FPGA .fs) and PlatformIO (ESP32 firmware) are installed.

    Returns dict with keys: gowin, pio, can_build_rtl, can_build_fw, mode.
    """
    # 1. Gowin EDA (gw_sh)
    gowin = os.environ.get("GOWIN_SH")
    if gowin and not Path(gowin).is_file():
        gowin = None
    if not gowin:
        gowin = shutil.which("gw_sh")
    if not gowin:
        candidates = sorted(glob.glob(r"C:\Gowin\Gowin_*\IDE\bin\gw_sh.exe"), reverse=True)
        if candidates:
            gowin = candidates[0]

    # 2. PlatformIO (pio)
    pio = os.environ.get("PIO_BIN")
    if pio and not Path(pio).is_file():
        pio = None
    if not pio:
        pio = shutil.which("pio")
    if not pio:
        default_pio = Path.home() / ".platformio" / "penv" / "Scripts" / "pio.exe"
        if default_pio.is_file():
            pio = str(default_pio)

    can_rtl = bool(gowin)
    can_fw = bool(pio)
    if can_rtl and can_fw:
        mode = "full"
    elif can_fw:
        mode = "firmware_only"
    else:
        mode = "runtime_only"

    return {
        "gowin": gowin,
        "pio": pio,
        "can_build_rtl": can_rtl,
        "can_build_fw": can_fw,
        "mode": mode,
    }


def normalize_clock(data: dict):
    """The profile's clock, normalized ('no clock' -> 'none'); None when unset or 'default'."""
    clock = data.get("clock")
    if not clock and isinstance(data.get("motherboard"), dict):
        clock = data["motherboard"].get("clock")
    if not clock:
        return None
    c = clock.lower().replace(" ", "_")
    if c in ("no_clock", "no"):
        return "none"
    return None if c == "default" else c


def resolve_ramworks(data: dict) -> str:
    """Resolve the profile's RamWorks III size (settings.ramworks > motherboard.ramworks > '16MB')."""
    st = data.get("settings")
    if isinstance(st, dict) and st.get("ramworks"):
        return str(st["ramworks"]).upper().replace(" ", "")
    mb = data.get("motherboard")
    if isinstance(mb, dict) and mb.get("ramworks"):
        return str(mb["ramworks"]).upper().replace(" ", "")
    return SETTINGS_DEFAULT["ramworks"]


def resolve_clock_and_slots(data: dict) -> tuple[str, dict[str, str]]:
    """Return (resolved_clock, normalized_slots_dict) without mutating `data`."""
    slots = {str(s): str(data.get("slots", {}).get(str(s), "none")).lower() for s in range(1, 8)}
    clock = normalize_clock(data)
    tc_slots = [str(s) for s in range(1, 8) if slots[str(s)] == "thunderclock"]
    if tc_slots or clock == "thunderclock":
        if not tc_slots:
            slots["2"] = "thunderclock"
        return "thunderclock", slots
    return clock or "prodos_clk_patch", slots


def profile_active_cards(data: dict) -> set[str]:
    """Return the set of active expansion cards for a profile."""
    _, slots = resolve_clock_and_slots(data)
    return set(slots.values()) - set(NOT_A_CARD)


def check_profile_roms(data: dict, dumps_dir: str | None = None) -> list[dict]:
    """Check only the ROMs required by this profile's active cards and rom_set."""
    gen_roms = _import_gen_roms()
    manifest = gen_roms.load_manifest()
    rom_set = data.get("rom_set", "enhanced")
    cards = profile_active_cards(data)
    rows = gen_roms.required_rows(manifest, rom_set, top="q2e", cards=cards)
    kwargs = {"dumps_dir": dumps_dir} if dumps_dir is not None else {}
    return gen_roms.verify_rows(rows, **kwargs)


def load_profile(name: str) -> dict:
    profile_path = PROFILES_DIR / f"{name}.json"
    if not profile_path.exists():
        raise FileNotFoundError(f"Profile '{name}' not found at {profile_path}")
    with open(profile_path, "r", encoding="utf-8-sig") as f:
        return json.load(f)


def validate_profile(data: dict, expected_name: str | None = None) -> list[str]:
    errors = []
    if not isinstance(data, dict):
        return ["Profile root must be a JSON object"]

    unknown_top = sorted(set(data.keys()) - ALLOWED_TOP_KEYS)
    for k in unknown_top:
        errors.append(f"Unknown top-level field '{k}'")

    if expected_name and data.get("name") and data["name"] != expected_name:
        errors.append(f"Profile 'name' ({data['name']!r}) does not match filename '{expected_name}'")

    if "debugger" in data and not isinstance(data["debugger"], bool):
        errors.append("'debugger' must be a boolean")

    if "motherboard" in data and not isinstance(data["motherboard"], dict):
        errors.append("'motherboard' must be an object")
    elif isinstance(data.get("motherboard"), dict) and "ramworks" in data["motherboard"]:
        rw_mb = str(data["motherboard"]["ramworks"]).upper().replace(" ", "")
        if rw_mb not in RAMWORKS_SIZES:
            errors.append(f"motherboard.ramworks: invalid value {data['motherboard']['ramworks']!r} (allowed: {list(RAMWORKS_SIZES)})")

    if "rom_set" in data:
        sets = known_rom_sets()
        if data["rom_set"] not in sets:
            errors.append(f"Invalid rom_set '{data['rom_set']}'. Allowed: {sets}")

    slots = data.get("slots", {})
    if not isinstance(slots, dict):
        return errors + ["'slots' field must be an object/dictionary"]

    valid_slot_keys = {str(s) for s in range(1, 8)}
    for k in sorted(set(slots.keys()) - valid_slot_keys):
        errors.append(f"Invalid slot key '{k}' in 'slots' (must be '1'..'7')")

    for slot_num in range(1, 8):
        s_key = str(slot_num)
        card = slots.get(s_key, "none")
        if card not in VALID_CARDS:
            errors.append(f"Slot {s_key}: Unknown card '{card}'. Valid: {list(VALID_CARDS.keys())}")
            continue

        permitted = SLOT_PERMITTED_CARDS.get(s_key, set())
        if card not in permitted:
            errors.append(f"Slot {s_key}: Card '{card}' not supported in Slot {s_key}. Allowed: {sorted(list(permitted))}")

    # Each card type currently has one hardware/sideband instance across slots 1-7.
    for card in SINGLETON_CARDS:
        used_slots = [s for s in range(1, 8) if slots.get(str(s)) == card]
        if len(used_slots) > 1:
            errors.append(f"Only one '{card}' card instance is supported (assigned to slots {used_slots}).")

    # Mutually exclusive clock validation (Thunderclock may reside in any slot 1-7):
    clock = normalize_clock(data)
    tc_slots = [s for s in range(1, 8) if slots.get(str(s)) == "thunderclock"]
    if clock:
        if clock not in VALID_CLOCKS:
            errors.append(f"Invalid clock '{clock}'. Allowed: {list(VALID_CLOCKS)} (or 'no clock', 'default')")
        if clock != "thunderclock" and tc_slots:
            errors.append(f"Mutually exclusive clock conflict: clock is '{clock}' but Slot {tc_slots[0]} is 'thunderclock'.")
        if clock == "thunderclock" and not tc_slots:
            if slots.get("2", "none") != "none":
                errors.append("Clock conflict: clock is 'thunderclock' but no slot is assigned 'thunderclock' (and Slot 2 is occupied).")

    # Starting drives validation: any of s6d1/s6d2/s7d1/s7d2 may name an image or "".
    drives = data.get("drives", {})
    if not isinstance(drives, dict):
        errors.append("'drives' must be an object")
    else:
        for k, v in drives.items():
            if k not in DRIVE_KEYS:
                errors.append(f"drives.{k}: unknown drive key (allowed: {list(DRIVE_KEYS)})")
            elif not isinstance(v, str):
                errors.append(f"drives.{k}: must be a string")
        active_cards = set(slots.values()) - set(NOT_A_CARD)
        if any(str(drives.get(k, "")).strip() for k in ("s6d1", "s6d2")) and "disk2" not in active_cards:
            errors.append("drives.s6d1/s6d2 require a 'disk2' card in some slot")
        if any(str(drives.get(k, "")).strip() for k in ("s7d1", "s7d2")) and slots.get("7", "none") != "prodos_hd":
            errors.append("drives.s7d1/s7d2 require 'prodos_hd' in Slot 7")

    st = data.get("settings", {})
    if not isinstance(st, dict):
        errors.append("'settings' must be an object")
    else:
        for k, allowed in (("video", VIDEO_MODES), ("scanlines", SCANLINE_MODES), ("speed", SPEED_MODES), ("ramworks", RAMWORKS_SIZES)):
            if k in st and st[k] not in allowed:
                errors.append(f"settings.{k}: invalid value {st[k]!r} (allowed: {list(allowed)})")
        errors += [f"settings.{k}: unknown setting" for k in st if k not in SETTINGS_DEFAULT]

    return errors


def _print_rom_check(name: str, results: list[dict]) -> bool:
    """Print required ROM check table; return True if all required ROMs are OK."""
    all_ok = True
    print(f"\nRequired ROMs for profile '{name}' ({len(results)} file(s)):")
    for res in results:
        row = res["row"]
        owner = row.get("card") or "motherboard"
        if res["ok"]:
            print(f"  [OK]      {row['file']:<24} ({owner:<12}) {row['contents']}")
        else:
            all_ok = False
            tag = res["status"].upper()
            print(f"  [{tag:<7}] {row['file']:<24} ({owner:<12}) {res['message']}")
    return all_ok


def cmd_list(args):
    PROFILES_DIR.mkdir(parents=True, exist_ok=True)
    names = discover_profiles()
    if not names:
        print(f"No profiles found in {PROFILES_DIR}")
        return 0

    print(f"\nAvailable Quercetin //e Profiles ({PROFILES_DIR}):\n")
    print(f"{'Profile':<14} {'Type':<9} {'S1':<9} {'S2':<7} {'S3':<8} {'S4':<13} {'S5':<9} {'S6':<6} {'S7':<10} {'Description'}")
    print("-" * 124)

    for p_name in names:
        try:
            d = load_profile(p_name)
            name = d.get("name", p_name)
            kind = "preset" if is_factory_preset(p_name) else "custom"
            slots = d.get("slots", {})
            desc = d.get("description", "")
            s1 = slots.get("1", "-")
            s2 = slots.get("2", "-")
            s3 = "aux" if slots.get("3") == "motherboard_aux" else slots.get("3", "-")
            s4 = slots.get("4", "-")
            s5 = slots.get("5", "-")
            s6 = slots.get("6", "-")
            s7 = slots.get("7", "-")
            print(f"{name:<14} {kind:<9} {s1:<9} {s2:<7} {s3:<8} {s4:<13} {s5:<9} {s6:<6} {s7:<10} {desc}")
        except Exception as e:
            print(f"{p_name:<14} ERROR loading profile: {e}")
    print()
    return 0


def cmd_show(args):
    data = load_profile(args.name)
    clock, slots = resolve_clock_and_slots(data)
    kind = "Factory preset (read-only)" if is_factory_preset(args.name) else "Custom profile"
    print(f"\nProfile:     {data.get('name', args.name)}  [{kind}]")
    if data.get("base"):
        print(f"Base Preset: {data['base']}")
    print(f"Description: {data.get('description', '')}")
    rw = resolve_ramworks(data)
    print(f"Motherboard: RamWorks III {rw}, clock: {clock}, rom_set: {data.get('rom_set', 'enhanced')}")
    if data.get("debugger"):
        print("Hardware Debugger: ENABLED")
    drives = resolve_drives(data)
    if any(drives.values()):
        drv_str = ", ".join(f"{k}={v}" for k, v in drives.items() if v)
        print(f"Drives:      {drv_str}")
    else:
        print("Drives:      (all empty)")
    st = {**SETTINGS_DEFAULT, **data.get("settings", {}), "ramworks": rw}
    print(f"Settings:    video={st['video']}, scanlines={st['scanlines']}%, speed={st['speed']}, ramworks={st['ramworks']}")
    print("\nSlot Assignments:")
    for s in range(1, 8):
        s_str = str(s)
        card = slots[s_str]
        desc = VALID_CARDS.get(card, "Unknown")
        print(f"  Slot {s}: {card:<16} ({desc})")
    print()
    return 0


def cmd_validate(args):
    if args.all:
        names = discover_profiles()
        if not names:
            print(f"No profiles found in {PROFILES_DIR}")
            return 1
        failed = False
        for name in names:
            data = load_profile(name)
            errors = validate_profile(data, expected_name=name)
            if errors:
                failed = True
                print(f"[FAIL] {name}:")
                for err in errors:
                    print(f"  - {err}")
            else:
                print(f"[OK]   {name}")
                if args.check_roms:
                    if not _print_rom_check(name, check_profile_roms(data)):
                        failed = True
        return 1 if failed else 0

    if not args.name:
        print("Error: specify a profile name or --all")
        return 1
    data = load_profile(args.name)
    errors = validate_profile(data, expected_name=args.name)
    if errors:
        print(f"Validation FAILED for profile '{args.name}':")
        for err in errors:
            print(f"  - {err}")
        return 1
    print(f"Profile '{args.name}' is VALID.")
    if args.check_roms:
        if not _print_rom_check(args.name, check_profile_roms(data)):
            return 1
    return 0


def cmd_check_roms(args):
    data = load_profile(args.name)
    errors = validate_profile(data, expected_name=args.name)
    if errors:
        print(f"Validation FAILED for profile '{args.name}':")
        for err in errors:
            print(f"  - {err}")
        return 1
    ok = _print_rom_check(args.name, check_profile_roms(data))
    return 0 if ok else 1


def cmd_toolchains(args):
    tc = detect_toolchains()
    print("\nQuercetin //e Build Toolchain Status:")
    print(f"  FPGA (Gowin EDA gw_sh): {'FOUND -> ' + tc['gowin'] if tc['gowin'] else 'NOT FOUND (cannot rebuild .fs)'}")
    print(f"  Firmware (PlatformIO):  {'FOUND -> ' + tc['pio'] if tc['pio'] else 'NOT FOUND (cannot rebuild firmware)'}")
    print(f"  Profile Builder Mode:   {tc['mode']}")
    if tc["mode"] == "full":
        print("  Allowed changes:        All (slots, clock, debugger, rom_set, drives, runtime settings)")
    elif tc["mode"] == "firmware_only":
        print("  Allowed changes:        Firmware & runtime settings (rom_set, drives, video, scanlines, speed, ramworks);")
        print("                          hardware slots/clock/debugger must match a factory preset with a built .fs.")
    else:
        print("  Allowed changes:        Runtime settings & drives (video, scanlines, speed, ramworks, s6d1-s7d2) on top of a preset.")
        print("                          Install Gowin EDA + PlatformIO to build custom slot/card configurations.")
    print()
    return 0


def _hardware_signature(data: dict) -> tuple:
    clock, slots = resolve_clock_and_slots(data)
    return (tuple(slots[str(s)] for s in range(1, 8)), clock, bool(data.get("debugger", False)))


def _firmware_signature(data: dict) -> tuple:
    return (data.get("rom_set", "enhanced"),)


def _next_custom_name(base_name: str) -> str:
    """Return an unused custom profile name derived from base_name (e.g. gaming_custom)."""
    candidate = f"{base_name}_custom"
    if not is_factory_preset(candidate) and not (PROFILES_DIR / f"{candidate}.json").exists():
        return candidate
    idx = 2
    while True:
        candidate = f"{base_name}_custom_{idx}"
        if not is_factory_preset(candidate) and not (PROFILES_DIR / f"{candidate}.json").exists():
            return candidate
        idx += 1


def _build_profile_data(target_name: str, args, base_data: dict | None, base_name: str | None) -> dict:
    """Build a profile dict from optional base_data and CLI override args."""
    if base_data is not None:
        base_slots = {str(s): base_data.get("slots", {}).get(str(s), "none") for s in range(1, 8)}
        slots = {
            str(s): (getattr(args, f"slot{s}") if getattr(args, f"slot{s}") is not None else base_slots[str(s)])
            for s in range(1, 8)
        }
        clock = args.clock if args.clock is not None else normalize_clock(base_data)
        debugger = bool(args.debugger) if args.debugger is not None else bool(base_data.get("debugger", False))
        rom_set = getattr(args, "rom_set", None) or base_data.get("rom_set")
        drives = resolve_drives(base_data)
        st = dict(base_data.get("settings", {}))
        mb = dict(base_data["motherboard"]) if isinstance(base_data.get("motherboard"), dict) else {}
    else:
        slots = {
            "1": args.slot1 if args.slot1 is not None else "none",
            "2": args.slot2 if args.slot2 is not None else "none",
            "3": args.slot3 if args.slot3 is not None else "ramworks",
            "4": args.slot4 if args.slot4 is not None else "none",
            "5": args.slot5 if args.slot5 is not None else "none",
            "6": args.slot6 if args.slot6 is not None else "none",
            "7": args.slot7 if args.slot7 is not None else "none",
        }
        clock = args.clock
        debugger = bool(args.debugger)
        rom_set = getattr(args, "rom_set", None)
        drives = dict(DRIVES_DEFAULT)
        st = {}
        mb = {}

    for dk in DRIVE_KEYS:
        dv = getattr(args, dk, None)
        if dv is not None:
            drives[dk] = dv.strip()

    for k, v in (("video", args.video), ("scanlines", args.scanlines), ("speed", args.speed), ("ramworks", getattr(args, "ramworks", None))):
        if v is not None:
            st[k] = v
    if clock and "clock" in mb:
        mb.pop("clock", None)
    if getattr(args, "ramworks", None) is not None and "ramworks" in mb:
        mb.pop("ramworks", None)

    default_desc = (
        f"Custom profile based on {base_name}" if base_name
        else (base_data.get("description", f"Custom profile {target_name}") if base_data else f"Custom profile {target_name}")
    )
    profile_data = {
        "name": target_name,
        "description": args.desc or default_desc,
        "slots": slots,
        "drives": drives,
    }
    if base_name:
        profile_data["base"] = base_name
    elif base_data and base_data.get("base"):
        profile_data["base"] = base_data["base"]
    if debugger:
        profile_data["debugger"] = True
    if clock:
        profile_data["clock"] = clock
    if mb:
        profile_data["motherboard"] = mb
    if rom_set:
        profile_data["rom_set"] = rom_set
    if st:
        profile_data["settings"] = st
    return profile_data


def _check_toolchain_gate(tc: dict, profile_data: dict, base_data: dict | None) -> bool:
    """Return True if toolchain supports the requested changes, else print error and return False."""
    if tc["mode"] == "full":
        return True
    if base_data is None:
        print(f"Error: Build toolchain missing (mode={tc['mode']}; Gowin={'yes' if tc['can_build_rtl'] else 'no'}, "
              f"PlatformIO={'yes' if tc['can_build_fw'] else 'no'}).")
        print("Specify --from <preset> and only change runtime settings or drives (video, scanlines, speed, ramworks, s6d1-s7d2).")
        return False
    hw_changed = _hardware_signature(profile_data) != _hardware_signature(base_data)
    fw_changed = _firmware_signature(profile_data) != _firmware_signature(base_data)
    if hw_changed and not (tc["can_build_rtl"] and tc["can_build_fw"]):
        missing = [n for n, ok in (("Gowin EDA (gw_sh)", tc["can_build_rtl"]), ("PlatformIO (pio)", tc["can_build_fw"])) if not ok]
        print(f"Error: Hardware changes (slots/clock/debugger) require rebuilding FPGA .fs and firmware, "
              f"but {' and '.join(missing)} is not available.")
        print("Without the build toolchain, only runtime settings and drives can be saved.")
        return False
    if fw_changed and not tc["can_build_fw"]:
        print("Error: Firmware settings (--rom-set) require PlatformIO (pio) to rebuild firmware, "
              "which is not available.")
        print("Without PlatformIO, only runtime settings and drives can be saved.")
        return False
    return True


def cmd_create(args):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", args.name):
        print(f"Error: invalid profile name {args.name!r} (letters, digits, '_' and '-' only)")
        return 1

    if is_factory_preset(args.name):
        print(f"Error: '{args.name}' is a read-only factory preset and cannot be overwritten.")
        print(f"Use 'slot_profile.py modify {args.name} ...' to save changes as a custom profile,")
        print(f"or 'slot_profile.py create my_{args.name} --from {args.name} ...'.")
        return 1

    PROFILES_DIR.mkdir(parents=True, exist_ok=True)
    out_file = PROFILES_DIR / f"{args.name}.json"
    if out_file.exists() and not args.force:
        print(f"Error: Profile file already exists: {out_file} (use --force to overwrite)")
        return 1

    tc = detect_toolchains()

    # Load base profile if --from is given (or default to 'core' when no toolchain is available).
    base_name = getattr(args, "from_profile", None)
    base_data = None
    if base_name:
        base_data = load_profile(base_name)
    elif tc["mode"] != "full":
        # Without full toolchains, anchor custom profiles on 'core' if it exists in PROFILES_DIR.
        if (PROFILES_DIR / "core.json").exists():
            base_name = "core"
            base_data = load_profile("core")

    profile_data = _build_profile_data(args.name, args, base_data, base_name)
    if not _check_toolchain_gate(tc, profile_data, base_data):
        return 1

    errors = validate_profile(profile_data, expected_name=args.name)
    if errors:
        print(f"Error: Invalid configuration for '{args.name}':")
        for err in errors:
            print(f"  - {err}")
        return 1

    with open(out_file, "w", encoding="utf-8") as f:
        json.dump(profile_data, f, indent=2)
        f.write("\n")
    print(f"Created custom profile '{args.name}' at {out_file} (toolchain mode: {tc['mode']})")

    if getattr(args, "check_roms", False):
        if not _print_rom_check(args.name, check_profile_roms(profile_data)):
            return 1
    return 0


def cmd_modify(args):
    """Modify an existing profile. Factory presets are never overwritten; changes save as a custom profile."""
    src_name = args.name
    src_data = load_profile(src_name)
    as_name = getattr(args, "as_name", None)
    src_is_preset = is_factory_preset(src_name)

    if as_name is not None:
        if not re.fullmatch(r"[A-Za-z0-9_-]+", as_name):
            print(f"Error: invalid profile name {as_name!r} (letters, digits, '_' and '-' only)")
            return 1
        if is_factory_preset(as_name):
            print(f"Error: '{as_name}' is a read-only factory preset and cannot be overwritten.")
            return 1
        target_name = as_name
    elif src_is_preset:
        target_name = _next_custom_name(src_name)
    else:
        target_name = src_name

    PROFILES_DIR.mkdir(parents=True, exist_ok=True)
    out_file = PROFILES_DIR / f"{target_name}.json"
    if target_name != src_name and out_file.exists() and not args.force:
        print(f"Error: Profile file already exists: {out_file} (use --force to overwrite)")
        return 1

    tc = detect_toolchains()
    base_name = src_name if src_is_preset else None
    profile_data = _build_profile_data(target_name, args, src_data, base_name)
    if not _check_toolchain_gate(tc, profile_data, src_data):
        return 1

    errors = validate_profile(profile_data, expected_name=target_name)
    if errors:
        print(f"Error: Invalid configuration for '{target_name}':")
        for err in errors:
            print(f"  - {err}")
        return 1

    with open(out_file, "w", encoding="utf-8") as f:
        json.dump(profile_data, f, indent=2)
        f.write("\n")

    if src_is_preset:
        print(f"Factory preset '{src_name}' is read-only; saved modified copy as custom profile '{target_name}' at {out_file}")
    elif target_name != src_name:
        print(f"Saved modified copy of '{src_name}' as custom profile '{target_name}' at {out_file}")
    else:
        print(f"Updated custom profile '{target_name}' at {out_file}")

    if getattr(args, "check_roms", False):
        if not _print_rom_check(target_name, check_profile_roms(profile_data)):
            return 1
    return 0


def powershell_exe() -> str:
    ps = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"
    return ps if Path(ps).exists() else "powershell"


def build_commands(name: str, rom_set: str | None = None, skip_rtl: bool = False) -> dict[str, list[str]]:
    """Canonical build commands for a profile (shared by CLI cmd_build and profile_builder_server.py)."""
    ps = powershell_exe()
    apply_cmd = [sys.executable, str(REPO_ROOT / "Tools/apply_profile.py"), "--profile", name]
    rtl_cmd = [ps, "-ExecutionPolicy", "Bypass", "-File", str(REPO_ROOT / "Code/RTL/tools/build.ps1"), "-Profile", name]
    fw_cmd = [ps, "-ExecutionPolicy", "Bypass", "-File", str(REPO_ROOT / "Code/Firmware/tools/build_fw.ps1"), "-Profile", name]
    pkg_cmd = [sys.executable, str(REPO_ROOT / "Tools/bundle.py"), "package", "--profile", name]
    if rom_set:
        apply_cmd += ["--rom-set", rom_set]
        rtl_cmd += ["-RomSet", rom_set]
        fw_cmd += ["-RomSet", rom_set]
        pkg_cmd += ["--rom-set", rom_set]
    return {"apply": apply_cmd, "rtl": [] if skip_rtl else rtl_cmd, "fw": fw_cmd, "pkg": pkg_cmd}


def _build_one(name: str, rom_set: str | None, skip_rtl: bool) -> int:
    import subprocess
    data = load_profile(name)
    errors = validate_profile(data, expected_name=name)
    if errors:
        print(f"Error: Profile '{name}' failed validation:")
        for e in errors:
            print(f"  - {e}")
        return 1

    tc = detect_toolchains()
    if not skip_rtl and not tc["can_build_rtl"]:
        print("Error: Gowin EDA (gw_sh) not found — cannot synthesize FPGA .fs bitstream (pass --skip-rtl to reuse existing .fs).")
        return 1
    if not tc["can_build_fw"]:
        print("Error: PlatformIO (pio) not found — cannot compile ESP32 firmware.")
        return 1

    cmds = build_commands(name, rom_set=rom_set, skip_rtl=skip_rtl)
    if cmds["rtl"]:
        print(f"\n[1/3] Building Silicon FPGA bitstream for '{name}'...")
        if subprocess.run(cmds["rtl"], cwd=str(REPO_ROOT)).returncode != 0:
            return 1
    else:
        print(f"\n[1/3] Skipping RTL build (--skip-rtl); reusing existing bitstream for '{name}'.")

    print(f"\n[2/3] Building Copper ESP32 firmware for '{name}'...")
    if subprocess.run(cmds["fw"], cwd=str(REPO_ROOT)).returncode != 0:
        return 1

    print(f"\n[3/3] Packaging bundle for '{name}'...")
    if subprocess.run(cmds["pkg"], cwd=str(REPO_ROOT)).returncode != 0:
        return 1

    print(f"\nBundle ready: {bundle_path_for(name)}")
    return 0


def cmd_build(args):
    """Validate, build FPGA + ESP32 firmware, and package a bundle .zip for one or --all profiles."""
    if getattr(args, "all", False):
        targets = discover_profiles()
        for name in targets:
            print("\n" + "=" * 60)
            print(f" Building Profile: {name}")
            print("=" * 60)
            rc = _build_one(name, args.rom_set, args.skip_rtl)
            if rc != 0:
                return rc
        print(f"\nAll {len(targets)} profile(s) built and packaged cleanly.")
        return 0
    if not args.name:
        print("Error: specify a profile name or --all")
        return 1
    return _build_one(args.name, args.rom_set, args.skip_rtl)


def cmd_flash(args):
    """Build (if --build or bundle missing) and flash a profile bundle via flash_bundle.py."""
    import subprocess
    bundle = bundle_path_for(args.name)
    if args.build or not bundle.exists():
        rc = cmd_build(argparse.Namespace(name=args.name, rom_set=args.rom_set, skip_rtl=args.skip_rtl))
        if rc != 0:
            return rc
    flash_cmd = [sys.executable, str(REPO_ROOT / "Tools/flash_bundle.py"), "--bundle", str(bundle)]
    if args.port:
        flash_cmd += ["--port", args.port]
    if args.host:
        flash_cmd += ["--host", args.host]
    if args.token:
        flash_cmd += ["--token", args.token]
    if args.sram:
        flash_cmd.append("--sram")
    if args.yes:
        flash_cmd.append("--yes")
    return subprocess.run(flash_cmd, cwd=str(REPO_ROOT)).returncode


def cmd_delete(args):
    if not re.fullmatch(r"[A-Za-z0-9_-]+", args.name):
        print(f"Error: invalid profile name {args.name!r} (letters, digits, '_' and '-' only)")
        return 1
    if is_factory_preset(args.name):
        print(f"Error: '{args.name}' is a read-only factory preset and cannot be deleted.")
        return 1
    out_file = PROFILES_DIR / f"{args.name}.json"
    if not out_file.exists():
        print(f"Error: Custom profile '{args.name}' not found at {out_file}")
        return 1
    out_file.unlink()
    print(f"Deleted custom profile '{args.name}' ({out_file})")
    return 0


def cmd_info(args):
    """Show Profile Builder capabilities/options (no arg) or full profile info + ROM status (with name)."""
    name = getattr(args, "name", None)
    if name:
        cmd_show(args)
        data = load_profile(name)
        _print_rom_check(name, check_profile_roms(data))
        tc = detect_toolchains()
        print(f"\nToolchain mode: {tc['mode']} "
              f"(Gowin={'yes' if tc['can_build_rtl'] else 'no'}, PlatformIO={'yes' if tc['can_build_fw'] else 'no'})\n")
        return 0

    tc = detect_toolchains()
    gen_roms = _import_gen_roms()
    manifest = gen_roms.load_manifest()
    rom_cards = {(r.get("card") or "").strip() for r in manifest if (r.get("card") or "").strip()}
    profiles = discover_profiles()
    custom = [p for p in profiles if not is_factory_preset(p)]

    print("\nQuercetin //e Profile Builder Info")
    print("=" * 64)
    print(f"Profiles Dir:     {PROFILES_DIR}")
    print(f"Factory Presets:  {', '.join(FACTORY_PRESETS)}  (read-only)")
    print(f"Custom Profiles:  {', '.join(custom) if custom else '(none)'}")
    print(f"Toolchain Mode:   {tc['mode']}  "
          f"[Gowin: {'OK' if tc['can_build_rtl'] else 'missing'}, "
          f"PlatformIO: {'OK' if tc['can_build_fw'] else 'missing'}]")
    print("\nSettings Tiers:")
    print("  Runtime (no rebuild):  video, scanlines, speed, ramworks, drives (s6d1-s7d2)")
    print("  Firmware (needs PIO):  rom_set")
    print("  Hardware (Gowin+PIO):  slots 1-7, clock, debugger")
    print("\nExpansion Cards (Slots 1-7, single instance each):")
    for c in CARD_MASK_BITS:
        rom_tag = "[ROM]" if c in rom_cards else "     "
        print(f"  {c:<14} {rom_tag} {VALID_CARDS[c]}")
    print("\nSlot 3 Aux Identifiers:")
    for c in sorted(AUX_CARDS):
        print(f"  {c:<14}       {VALID_CARDS[c]}")
    print(f"\nClocks:           {', '.join(VALID_CLOCKS)}")
    print(f"ROM Sets:         {', '.join(known_rom_sets())}")
    print(f"Video Modes:      {', '.join(VIDEO_MODES)}")
    print(f"Scanlines (%):    {', '.join(str(x) for x in SCANLINE_MODES)}")
    print(f"Speed Modes:      0=1.023 MHz, 1=3.58 MHz, 2=7.16 MHz")
    print(f"RamWorks Sizes:   {', '.join(RAMWORKS_SIZES)}")
    print()
    return 0


def _build_parser():
    parser = argparse.ArgumentParser(description="Quercetin //e Slot Profile Builder & Manager")
    parser.add_argument("--info", action="store_true", help="Show profile builder info (same as `info` subcommand)")
    subparsers = parser.add_subparsers(dest="command")
    sub_map = {}

    p_help = subparsers.add_parser("help", help="Show usage guide or help for a specific command")
    p_help.add_argument("topic", nargs="?", help="Subcommand name to inspect")
    sub_map["help"] = p_help

    p_info = subparsers.add_parser("info", help="Show builder options/toolchains or detailed info for a profile")
    p_info.add_argument("name", nargs="?", help="Optional profile name to inspect (includes required ROMs)")
    p_info.set_defaults(func=cmd_info)
    sub_map["info"] = p_info

    p_list = subparsers.add_parser("list", help="List all available profiles (presets & custom)")
    p_list.set_defaults(func=cmd_list)
    sub_map["list"] = p_list

    p_show = subparsers.add_parser("show", help="Show details of a profile")
    p_show.add_argument("name", help="Profile name")
    p_show.set_defaults(func=cmd_show)
    sub_map["show"] = p_show

    p_val = subparsers.add_parser("validate", help="Validate a profile (or --all)")
    p_val.add_argument("name", nargs="?", help="Profile name")
    p_val.add_argument("--all", action="store_true", help="Validate all profiles in Machine/Profiles")
    p_val.add_argument("--check-roms", action="store_true", help="Also verify required ROM dumps for the profile")
    p_val.set_defaults(func=cmd_validate)
    sub_map["validate"] = p_val

    p_roms = subparsers.add_parser("check-roms", help="Verify only the ROM dumps required by a profile")
    p_roms.add_argument("name", help="Profile name")
    p_roms.set_defaults(func=cmd_check_roms)
    sub_map["check-roms"] = p_roms

    p_tc = subparsers.add_parser("toolchains", help="Check available FPGA (Gowin) and Firmware (PlatformIO) toolchains")
    p_tc.set_defaults(func=cmd_toolchains)
    sub_map["toolchains"] = p_tc

    def _add_edit_args(p):
        p.add_argument("--slot1", default=None, choices=sorted(SLOT_PERMITTED_CARDS["1"]))
        p.add_argument("--slot2", default=None, choices=sorted(SLOT_PERMITTED_CARDS["2"]))
        p.add_argument("--slot3", default=None, choices=sorted(SLOT_PERMITTED_CARDS["3"]))
        p.add_argument("--slot4", default=None, choices=sorted(SLOT_PERMITTED_CARDS["4"]))
        p.add_argument("--slot5", default=None, choices=sorted(SLOT_PERMITTED_CARDS["5"]))
        p.add_argument("--slot6", default=None, choices=sorted(SLOT_PERMITTED_CARDS["6"]))
        p.add_argument("--slot7", default=None, choices=sorted(SLOT_PERMITTED_CARDS["7"]))
        p.add_argument("--clock", default=None, choices=list(VALID_CLOCKS), help="Real-time clock")
        p.add_argument("--rom-set", dest="rom_set", default=None, choices=known_rom_sets(), help="ROM set (default: enhanced)")
        p.add_argument("--video", default=None, choices=list(VIDEO_MODES))
        p.add_argument("--scanlines", default=None, type=int, choices=list(SCANLINE_MODES))
        p.add_argument("--speed", default=None, type=int, choices=list(SPEED_MODES), help="0=1.023, 1=3.58, 2=7.16 MHz")
        p.add_argument("--ramworks", default=None, choices=list(RAMWORKS_SIZES), help="RamWorks III memory size (64KB..16MB)")
        p.add_argument("--s6d1", default=None, help="Starting Slot 6 Drive 1 floppy image (filename in /sdcard/Disks/ or '')")
        p.add_argument("--s6d2", default=None, help="Starting Slot 6 Drive 2 floppy image")
        p.add_argument("--s7d1", default=None, help="Starting Slot 7 Drive 1 HD image (filename, 'totalreplay', or '')")
        p.add_argument("--s7d2", default=None, help="Starting Slot 7 Drive 2 HD image")
        p.add_argument("--desc", default="", help="Description")
        p.add_argument("--debugger", default=None, action=argparse.BooleanOptionalAction, help="Enable/disable hardware in-circuit debugger")
        p.add_argument("--check-roms", action="store_true", help="Check required ROM dumps after saving")
        p.add_argument("-f", "--force", action="store_true", help="Overwrite existing custom profile (never factory presets)")

    p_create = subparsers.add_parser("create", help="Create a new custom profile (factory presets are read-only)")
    p_create.add_argument("name", help="Custom profile name (cannot overwrite factory presets)")
    p_create.add_argument("--from", dest="from_profile", default=None, help="Clone starting configuration from an existing preset/profile")
    _add_edit_args(p_create)
    p_create.set_defaults(func=cmd_create)
    sub_map["create"] = p_create

    p_mod = subparsers.add_parser("modify", help="Modify a profile (modifying a factory preset auto-saves as a custom profile)")
    p_mod.add_argument("name", help="Existing profile or factory preset to modify")
    p_mod.add_argument("--as", dest="as_name", default=None, help="Custom profile name to save as (auto-named <preset>_custom if omitted for a preset)")
    _add_edit_args(p_mod)
    p_mod.set_defaults(func=cmd_modify)
    sub_map["modify"] = p_mod

    p_del = subparsers.add_parser("delete", help="Delete a custom profile (factory presets are read-only)")
    p_del.add_argument("name", help="Custom profile name")
    p_del.set_defaults(func=cmd_delete)
    sub_map["delete"] = p_del

    p_bld = subparsers.add_parser("build", help="Build FPGA + ESP32 firmware and package bundle .zip for a profile (or --all)")
    p_bld.add_argument("name", nargs="?", help="Profile name")
    p_bld.add_argument("--all", action="store_true", help="Build and package all profiles in Machine/Profiles/")
    p_bld.add_argument("--rom-set", dest="rom_set", default=None, choices=known_rom_sets(), help="Optional ROM set override")
    p_bld.add_argument("--skip-rtl", action="store_true", help="Reuse existing FPGA .fs and rebuild firmware + bundle only")
    p_bld.set_defaults(func=cmd_build)
    sub_map["build"] = p_bld

    p_fl = subparsers.add_parser("flash", help="Flash a profile bundle to the board (USB-C or Wi-Fi HTTP OTA)")
    p_fl.add_argument("name", help="Profile name")
    p_fl.add_argument("--build", action="store_true", help="Rebuild the bundle before flashing")
    p_fl.add_argument("--skip-rtl", action="store_true", help="When building, skip FPGA synthesis")
    p_fl.add_argument("--rom-set", dest="rom_set", default=None, choices=known_rom_sets(), help="Optional ROM set override when building")
    p_fl.add_argument("--port", default="", help="USB serial port (e.g. COM49)")
    p_fl.add_argument("--host", default="", help="Board IP/host for Wi-Fi HTTP OTA flashing")
    p_fl.add_argument("--token", default="", help="Optional 4-char Web API token for HTTP OTA")
    p_fl.add_argument("--sram", action="store_true", help="Volatile FPGA SRAM load (USB only)")
    p_fl.add_argument("-y", "--yes", action="store_true", help="Skip confirmation prompt")
    p_fl.set_defaults(func=cmd_flash)
    sub_map["flash"] = p_fl

    return parser, sub_map


def _print_help_guide(parser):
    parser.print_help()
    print("""
Examples:
  python Tools/slot_profile.py info
  python Tools/slot_profile.py info core
  python Tools/slot_profile.py toolchains
  python Tools/slot_profile.py check-roms gaming
  python Tools/slot_profile.py create my_retro --from core --video amber --scanlines 50
  python Tools/slot_profile.py create my_midi --from gaming --slot1 ssc --check-roms
  python Tools/slot_profile.py modify gaming --video green --scanlines 25
  python Tools/slot_profile.py modify gaming --as gaming_nodebug --no-debugger
  python Tools/slot_profile.py help modify

Notes:
  - Factory presets (core, cpm, diagnostic, gaming, gui) are read-only and never overwritten.
  - Modifying a factory preset automatically saves a new custom profile (<preset>_custom or --as NAME).
  - Without Gowin EDA / PlatformIO, only runtime settings (video, scanlines, speed) can be saved.
""")


def main():
    parser, sub_map = _build_parser()
    args = parser.parse_args()

    if args.info:
        return cmd_info(argparse.Namespace(name=None))
    if not args.command:
        _print_help_guide(parser)
        return 0
    if args.command == "help":
        if args.topic:
            if args.topic in sub_map:
                sub_map[args.topic].print_help()
                return 0
            print(f"Unknown command '{args.topic}'. Available: {', '.join(sub_map.keys())}")
            return 1
        _print_help_guide(parser)
        return 0
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
