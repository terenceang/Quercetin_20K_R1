#!/usr/bin/env python3
"""Tests for slot_profile.py: custom creation, read-only presets, required ROMs, and toolchain gating."""
import argparse
import json
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import slot_profile as sp


def ns(name, **kw):
    d = dict(
        name=name,
        from_profile=None,
        as_name=None,
        slot1=None, slot2=None, slot3=None, slot4=None, slot5=None, slot6=None, slot7=None,
        desc="", debugger=None, force=False, clock=None, rom_set=None,
        video=None, scanlines=None, speed=None, ramworks=None,
        s6d1=None, s6d2=None, s7d1=None, s7d2=None, check_roms=False,
    )
    d.update(kw)
    return argparse.Namespace(**d)


TC_FULL = {"gowin": "/fake/gw_sh", "pio": "/fake/pio", "can_build_rtl": True, "can_build_fw": True, "mode": "full"}
TC_FW_ONLY = {"gowin": None, "pio": "/fake/pio", "can_build_rtl": False, "can_build_fw": True, "mode": "firmware_only"}
TC_RUNTIME_ONLY = {"gowin": None, "pio": None, "can_build_rtl": False, "can_build_fw": False, "mode": "runtime_only"}

orig_dir = sp.PROFILES_DIR
orig_detect = sp.detect_toolchains

try:
    with tempfile.TemporaryDirectory() as t:
        tdir = Path(t)
        # Copy factory presets into temp dir so --from works without touching real Machine/Profiles
        for preset in sp.FACTORY_PRESETS:
            shutil.copy(orig_dir / f"{preset}.json", tdir / f"{preset}.json")
        sp.PROFILES_DIR = tdir

        # 1. Full toolchain mode
        sp.detect_toolchains = lambda: TC_FULL
        assert sp.cmd_create(ns(
            "t1", slot1="none", slot2="none", slot3="ramworks", slot4="mockingboard",
            slot5="none", slot6="disk2", slot7="prodos_hd", clock="nsc",
            video="green", scanlines=25, speed=1, s6d1="DOS33.woz", s7d1="totalreplay", rom_set="enhanced",
        )) == 0
        d = json.loads((tdir / "t1.json").read_text())
        assert d["slots"]["3"] == "ramworks" and d["clock"] == "nsc" and d["settings"]["video"] == "green"
        assert d["drives"]["s6d1"] == "DOS33.woz" and d["drives"]["s7d1"] == "totalreplay"
        assert sp.validate_profile(d, expected_name="t1") == []

        # No overwrite without --force; custom delete works
        assert sp.cmd_create(ns("t1")) == 1
        assert sp.cmd_create(ns("../evil")) == 1

        # prodos_hd is fixed to Slot 7 (prodos_hd_rom.s is assembled at .org $C700)
        assert sp.cmd_create(ns("t2", slot7="none", s7d1="totalreplay")) == 1
        assert sp.cmd_create(ns("t2_bad", slot5="prodos_hd", slot7="none", s7d1="totalreplay")) == 1
        assert sp.cmd_create(ns("t2_ok", slot7="prodos_hd", s7d1="totalreplay")) == 0
        assert sp.cmd_create(ns("t3", clock="none", slot2="thunderclock")) == 1

        # Unknown top-level key rejected
        assert sp.validate_profile({**d, "bogus_key": 123}) != []

        # 2. Factory presets are read-only (cannot overwrite even with --force, cannot delete)
        for preset in sp.FACTORY_PRESETS:
            assert sp.cmd_create(ns(preset, force=True, video="amber")) == 1, f"preset {preset} must be read-only"
            assert sp.cmd_delete(argparse.Namespace(name=preset)) == 1, f"preset {preset} must not be deletable"
        assert sp.cmd_delete(argparse.Namespace(name="t2_ok")) == 0

        # 3. Required-ROM check checks ONLY ROMs needed for the profile's cards
        core_roms = {r["row"]["file"] for r in sp.check_profile_roms(sp.load_profile("core"))}
        assert core_roms == {"apple2e_rom.hex", "apple2e_char.hex", "disk2_p5a.hex"}, core_roms
        gui_roms = {r["row"]["file"] for r in sp.check_profile_roms(sp.load_profile("gui"))}
        assert gui_roms == {
            "apple2e_rom.hex", "apple2e_char.hex", "disk2_p5a.hex",
            "grappler_rom.hex", "ssc_rom.hex", "mouse_rom.hex",
        }, gui_roms
        diag_roms = {r["row"]["file"] for r in sp.check_profile_roms(sp.load_profile("diagnostic"))}
        assert diag_roms == {
            "apple2e_rom.hex", "apple2e_char.hex", "disk2_p5a.hex",
            "diag_u11.hex", "diag_u9.hex",
        }, diag_roms

        # 4. Runtime-only mode (no Gowin, no PIO): only video/scanlines/speed can be saved
        sp.detect_toolchains = lambda: TC_RUNTIME_ONLY
        assert sp.cmd_create(ns("rt_ok", from_profile="core", video="amber", scanlines=50, speed=1)) == 0
        rt_d = json.loads((tdir / "rt_ok.json").read_text())
        assert rt_d["base"] == "core" and rt_d["settings"] == {"video": "amber", "scanlines": 50, "speed": 1, "ramworks": "16MB"}
        # Hardware change blocked without Gowin+PIO
        assert sp.cmd_create(ns("rt_bad_hw", from_profile="core", slot4="mockingboard")) == 1
        assert sp.cmd_create(ns("rt_bad_clk", from_profile="core", clock="none")) == 1
        assert sp.cmd_create(ns("rt_bad_dbg", from_profile="core", debugger=True)) == 1
        # Firmware-only change blocked without PIO
        assert sp.cmd_create(ns("rt_bad_rom", from_profile="core", rom_set="original")) == 1

        # 5. Firmware-only mode (PIO present, no Gowin): rom_set + runtime OK, hardware blocked
        sp.detect_toolchains = lambda: TC_FW_ONLY
        assert sp.cmd_create(ns("fw_ok", from_profile="core", rom_set="original", video="green")) == 0
        assert sp.cmd_create(ns("fw_bad_hw", from_profile="core", slot4="mockingboard")) == 1

        # 6. Modifying a factory preset NEVER overwrites it: auto-saves as custom profile
        sp.detect_toolchains = lambda: TC_FULL
        gaming_orig = (tdir / "gaming.json").read_text(encoding="utf-8")
        assert sp.cmd_modify(ns("gaming", video="green", scanlines=25)) == 0
        assert (tdir / "gaming.json").read_text(encoding="utf-8") == gaming_orig, "factory preset must not be modified"
        g1 = json.loads((tdir / "gaming_custom.json").read_text(encoding="utf-8"))
        assert g1["name"] == "gaming_custom" and g1["base"] == "gaming"
        assert g1["settings"]["video"] == "green" and g1["settings"]["scanlines"] == 25
        assert "debugger" not in g1

        # Second modify on same preset without --as picks next free name (gaming_custom_2)
        assert sp.cmd_modify(ns("gaming", debugger=True)) == 0
        assert (tdir / "gaming.json").read_text(encoding="utf-8") == gaming_orig
        g2 = json.loads((tdir / "gaming_custom_2.json").read_text(encoding="utf-8"))
        assert g2["name"] == "gaming_custom_2" and g2["base"] == "gaming"
        assert g2["debugger"] is True

        # Modify preset with explicit --as custom name works; --as <preset> is rejected
        assert sp.cmd_modify(ns("gaming", as_name="my_gaming", slot1="ssc")) == 0
        gm = json.loads((tdir / "my_gaming.json").read_text(encoding="utf-8"))
        assert gm["name"] == "my_gaming" and gm["base"] == "gaming" and gm["slots"]["1"] == "ssc"
        assert sp.cmd_modify(ns("gaming", as_name="core", video="amber")) == 1
        assert sp.cmd_modify(ns("gaming", as_name="gaming", force=True, video="amber")) == 1

        # Modifying a custom profile updates in place; --as saves a new copy
        assert sp.cmd_modify(ns("my_gaming", speed=2)) == 0
        gm2 = json.loads((tdir / "my_gaming.json").read_text(encoding="utf-8"))
        assert gm2["settings"]["speed"] == 2 and gm2["base"] == "gaming"
        assert sp.cmd_modify(ns("my_gaming", as_name="my_gaming_v2", video="amber")) == 0
        assert json.loads((tdir / "my_gaming_v2.json").read_text(encoding="utf-8"))["settings"]["video"] == "amber"
        assert json.loads((tdir / "my_gaming.json").read_text(encoding="utf-8"))["settings"]["video"] == "color_tv"

        # Runtime-only toolchain gate on modify: runtime changes save as custom, hardware changes blocked
        sp.detect_toolchains = lambda: TC_RUNTIME_ONLY
        core_orig = (tdir / "core.json").read_text(encoding="utf-8")
        assert sp.cmd_modify(ns("core", video="amber", speed=1)) == 0
        assert (tdir / "core.json").read_text(encoding="utf-8") == core_orig
        assert json.loads((tdir / "core_custom.json").read_text(encoding="utf-8"))["settings"]["video"] == "amber"
        assert sp.cmd_modify(ns("core", slot4="mockingboard")) == 1
        assert sp.cmd_modify(ns("core", rom_set="original")) == 1

finally:
    sp.PROFILES_DIR = orig_dir
    sp.detect_toolchains = orig_detect

print("OK")
