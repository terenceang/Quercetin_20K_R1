"""Run all FPGA simulation testbenches using Icarus Verilog.

Usage:
    python sim/run_sim.py                 # run all testbenches
    python sim/run_sim.py tb_selftest     # run a specific testbench
"""
import os
import shutil
import subprocess
import sys
import time


def _tool(env_var, name):
    """Locate a simulator binary: $<ENV_VAR>, else PATH, else a clear error."""
    override = os.environ.get(env_var)
    if override:
        return override
    found = shutil.which(name)
    if not found:
        sys.exit(f"{name} not found: install Icarus Verilog, put it on PATH, "
                 f"or set {env_var}")
    return found


IVERILOG = _tool("IVERILOG", "iverilog")
VVP = _tool("VVP", "vvp")

SIM_DIR = os.path.dirname(os.path.abspath(__file__))
FPGA_DIR = os.path.dirname(SIM_DIR)
BUILD_DIR = os.path.join(FPGA_DIR, "build")

TESTBENCHES = {
    "tb_tmds_encoder": {
        "files": ["sim/tb_tmds_encoder.v", "src/hdmi/hdmi_tmds_encoder.v"],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_video_cfg": {
        "files": ["sim/tb_video_cfg.v", "src/video_generator.v"],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_spi_frame": {
        "files": ["sim/tb_spi_frame.v", "src/spi_frame.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_mouse_card": {
        "requires": ["roms/mouse_rom.hex"],
        "files": ["sim/tb_mouse_card.v", "src/mouse_card.v"],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    # The RAM capture port: a capture must return mem[addr+0..31].  This is the
    # test that would have caught the window defect the bench found.
    "tb_capture": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_capture.v",
                  "src/nsc_clock.v",
                  "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v", "src/mouse_card.v", "src/debug_ctrl.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    # Byte k of an SPI frame must carry tx(k); a shift/repeat here would make
    # every capture byte identical no matter what the buffer held.
    "tb_spi_window": {
        "files": ["sim/tb_spi_window.v", "src/spi_frame.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_debug": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_debug.v",
                  "src/nsc_clock.v",
                  "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v", "src/mouse_card.v", "src/debug_ctrl.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v",
                  "sim/cpu/cpu_65c02.v", "sim/cpu/ALU.v"],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_input_controller": {
        "files": ["sim/tb_input_controller.v", "src/input_controller.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    # The slot 1 Super Serial Card: 6551 registers, IRQ latch, FIFOs, overrun,
    # programmed reset, and the 0x61 readback window Copper reads.
    "tb_disk2_sound": {
        "files": ["sim/tb_disk2_sound.v", "src/disk2/disk2_sound.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_ssc": {
        "requires": ["roms/ssc_rom.hex"],
        "files": ["sim/tb_ssc.v", "src/ssc.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    # Orange Micro Grappler+ parallel printer card:
    "tb_grappler": {
        "files": ["sim/tb_grappler.v", "src/grappler.v"],
        "args": [],
        "flags": ["-g2005"],
        "requires": ["roms/grappler_rom.hex"],
    },
    # PCPI Appli-Card (6 MHz Z-80 + 64 KB DDR3 RAM + 2 KB staged boot ROM):
    "tb_pcpi_applicard": {
        "files": [
            "sim/tb_pcpi_applicard.v", "src/pcpi_applicard.v",
            "src/t80/tv80s.v", "src/t80/tv80_core.v", "src/t80/tv80_alu.v",
            "src/t80/tv80_mcode.v", "src/t80/tv80_reg.v",
        ],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_nsc_clock": {
        "files": ["sim/tb_nsc_clock.v", "src/nsc_clock.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_nsc_bus": {
        "files": ["sim/tb_nsc_bus.v", "src/nsc_clock.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v", "src/mockingboard.v",
                  "src/prodos_hd.v", "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "args": [],
        "flags": ["-g2005", "-DQ2E_CLOCK_NSC=1", "-DQ2E_CLOCK_PRODOS_CLK_PATCH=1"],
        "requires": ["roms/apple2e_rom.hex"],
    },
    "tb_i2s": {
        "files": ["sim/tb_i2s.v", "src/i2s_test.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_audio": {
        "files": ["sim/tb_audio.v", "src/mockingboard.v", "src/audio_mix.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_mockingboard": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_mockingboard.v", "sim/sram_model.v", "src/nsc_clock.v", "src/machine_ram.v", "src/a2_slots.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v", "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v", "src/disk2/disk2_sound.v", "src/input_controller.v",
                  "sim/cpu/cpu_65c02.v", "sim/cpu/ALU.v",
                  "src/z80_softcard.v", "src/t80/tv80s.v", "src/t80/tv80_core.v", "src/t80/tv80_alu.v",
                  "src/t80/tv80_mcode.v", "src/t80/tv80_reg.v"],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_cpu_siggen": {
        "files": ["sim/tb_cpu_siggen.v", "src/cpu_siggen.v"],
    },
    "tb_sram_ctrl": {
        "files": ["sim/tb_sram_ctrl.v", "src/sram_ctrl.v"],
        "flags": ["-g2005"],
    },
    "tb_machine_ram": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_machine_ram.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
                  "src/nsc_clock.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "flags": ["-g2005", "-I", "."],
    },
    # The MMU decode as data reaching the right store: 80STORE/PAGE2 override,
    # the language-card truth table, write-only $C00x and $C07F (DHIRES).
    "tb_mmu": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_mmu.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
                  "src/nsc_clock.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "flags": ["-g2005", "-I", "."],
    },
    # The floating bus must be the Apple scanner's fetch: force (V, H) and read
    # $C0B0 in text/lores/HGR/DHGR, HBlank, VBL and 80 columns.
    "tb_floating_bus": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_floating_bus.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
                  "src/nsc_clock.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "flags": ["-g2005", "-I", "."],
    },
    # The CPU speed ladder (Q2E_CMD_SPEED_CFG, PRD 6 FR1.1): the PHI2 high phase at
    # each rate, the $C0xx stretch that keeps slot cards at Apple timing, and the
    # Disk II auto-slow hold with its ~1 s tail.
    "tb_speed_cfg": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_speed_cfg.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
                  "src/nsc_clock.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "flags": ["-g2005", "-I", "."],
    },
    # PHI2 high-phase measurement: BRAM/U11 = 56 ticks; the DDR3 hold only
    # stretches the cycle when the aux-window access outlives the high phase.
    "tb_phi2": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_phi2.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
                  "src/nsc_clock.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "flags": ["-g2005", "-I", "."],
    },
    # 1 MB RAMWorks: the $C073 latch and the DDR3 bank mapping (banks 1..15).
    "tb_ramworks": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": ["sim/tb_ramworks.v", "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
                  "src/nsc_clock.v",
                  "src/mockingboard.v", "src/prodos_hd.v",
                  "src/disk2/disk2_card.v", "src/disk2/disk2_store.v",
                  "src/input_controller.v"],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_fb_video": {
        "files": ["sim/tb_fb_video.v", "src/fb_video.v"],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_ddr3_port": {
        "files": ["sim/tb_ddr3_port.v", "src/ddr3_port.v",
                  "sim/models/ddr3_model.v", "sim/models/gowin_prims.v"],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_sram_test": {
        "files": ["sim/tb_sram_test.v", "src/sram_test.v", "src/sram_check.v",
                  "src/sram_ctrl.v", "src/spi_frame.v", "src/clk_gen.v"],
        "flags": ["-g2005"],
    },
    "tb_cpu_test": {
        "files": ["sim/tb_cpu_test.v", "src/cpu_test.v", "sim/cpu/cpu_65c02.v", "sim/cpu/ALU.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_som_sd": {
        "files": ["sim/tb_som_sd.v", "src/som_sd_test.v"],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_boot": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": [
            "sim/tb_boot.v",
            "src/nsc_clock.v",
            "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
            "src/mockingboard.v",
            "src/prodos_hd.v",
            "src/disk2/disk2_card.v",
            "src/disk2/disk2_store.v",
            "src/input_controller.v",
            "sim/cpu/cpu_65c02.v",
            "sim/cpu/ALU.v",
        ],
        "args": ["+speed=2", "+ms=200"],
        "flags": ["-g2005"],
    },
    "tb_keyboard": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": [
            "sim/tb_keyboard.v", "sim/sram_model.v",
            "src/nsc_clock.v",
            "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
            "src/mockingboard.v",
            "src/prodos_hd.v",
            "src/disk2/disk2_card.v",
            "src/disk2/disk2_store.v",
            "src/input_controller.v",
            "sim/cpu/cpu_65c02.v",
            "sim/cpu/ALU.v",
        ],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_prodos_hd": {
        "requires": ["roms/apple2e_rom.hex"],
        "files": [
            "sim/tb_prodos_hd.v", "sim/sram_model.v",
            "src/nsc_clock.v",
            "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
            "src/mockingboard.v",
            "src/prodos_hd.v",
            "src/disk2/disk2_card.v",
            "src/disk2/disk2_store.v",
            "src/input_controller.v",
            "sim/cpu/cpu_65c02.v",
            "sim/cpu/ALU.v",
        ],
        "args": [],
        "flags": ["-g2005", "-I", "."],
    },
    "tb_disk2": {
        "requires": ["build/sim_floppy.hex", "build/sim_floppy_dsk.hex"],
        "files": [
            "sim/tb_disk2.v",
            "src/disk2/disk2_card.v",
            "src/disk2/disk2_store.v",
        ],
        "args": [],
        "flags": ["-g2005", "-DDSK2_NO_P5A_ROM"],
    },
    "tb_softcard_boot": {
        # The Z-80 SoftCard is built only into the cpm profile (PRD 18 decision 61),
        # so this bench needs that profile applied; run_tb() refuses to run it
        # against a machine that has no card instead of failing obscurely.
        "profile": "cpm",
        "requires": ["build/softcard_floppy.hex", "roms/apple2e_rom.hex"],
        "files": [
            "sim/tb_softcard_boot.v", "sim/sram_model.v",
            "src/machine_ram.v", "src/a2_slots.v", "src/disk2/disk2_sound.v", "src/a2_bus.v", "src/ssc.v", "src/grappler.v",
            "src/z80_softcard.v",
            "src/t80/tv80s.v",
            "src/t80/tv80_core.v",
            "src/t80/tv80_alu.v",
            "src/t80/tv80_mcode.v",
            "src/t80/tv80_reg.v",
            "src/disk2/disk2_card.v",
            "src/disk2/disk2_store.v",
            "src/mockingboard.v",
            "src/prodos_hd.v",
            "src/nsc_clock.v",
            "src/input_controller.v",
            "sim/cpu/cpu_65c02.v",
            "sim/cpu/ALU.v",
        ],
        "args": ["+speed=2", "+ms=2500"],
        "flags": ["-g2005"],
        # A whole CP/M 2.2 boot: the 6502 loads the system off the disk and the
        # Z80 runs CP/M to its prompt -- ~30 min of Icarus.  Named only.
        "slow": "a whole CP/M 2.2 boot from disk",
    },
    "tb_t80_smoke": {
        "files": [
            "sim/tb_t80_smoke.v",
            "src/t80/tv80s.v",
            "src/t80/tv80_core.v",
            "src/t80/tv80_alu.v",
            "src/t80/tv80_mcode.v",
            "src/t80/tv80_reg.v",
        ],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_softcard_handoff": {
        "files": [
            "sim/tb_softcard_handoff.v",
            "src/z80_softcard.v",
            "src/t80/tv80s.v",
            "src/t80/tv80_core.v",
            "src/t80/tv80_alu.v",
            "src/t80/tv80_mcode.v",
            "src/t80/tv80_reg.v",
        ],
        "args": [],
        "flags": ["-g2005"],
    },
    "tb_full_system": {
        "files": [
            "sim/tb_full_system.v",
            "src/selftest.v",
            "src/sram_check.v",
            "src/sram_ctrl.v",
            "src/som_sd_test.v",
            "src/cpu_test.v",
            "src/clk_gen.v",
            "src/colorbar_gen.v",
            "src/selftest_video.v",
            "src/i2s_test.v",
            "src/ddr3_tester.v",
            "sim/models/ddr3_model.v",
            "src/spi_frame.v",
            "src/selftest_link.v",
            "src/text_screen.v",
            "src/hdmi/hdmi_tx.v",
            "src/hdmi/hdmi_tmds_encoder.v",
            "src/hdmi/hdmi_packet_ecc.v",
            "src/hdmi/hdmi_packets.v",
            "src/hdmi/hdmi_data_island.v",
            "src/hdmi/hdmi_island_scheduler.v",
            "sim/models/gowin_prims.v",
        ],
        "args": [],
        "flags": ["-g2005", "-I", "src/hdmi", "-I", "."],
    },
}


def current_profile():
    """The profile the checked-in config was generated from, or None."""
    path = os.path.join(FPGA_DIR, "src", "q2e_cards_cfg.vh")
    try:
        with open(path, encoding="utf-8") as f:
            first = f.readline()
    except OSError:
        return None
    # "// AUTO-GENERATED by Tools/apply_profile.py for profile: <name>"
    if "profile:" in first:
        return first.split("profile:")[1].strip()
    return None


def run_tb(name, config, explicit=True):
    print(f"\n=== Running {name} ===")

    # A whole-machine bench that takes half an hour only runs when it is named.
    if config.get("slow") and not explicit:
        print(f"SKIPPED: slow ({config['slow']}) -- name it to run: "
              f"python sim/run_sim.py {name}")
        return None, 0.0

    # A bench that needs cards its profile does not build would fail on a missing
    # card and look like a regression (tb_softcard_boot in the default image).
    want_profile = config.get("profile")
    if want_profile and current_profile() != want_profile:
        print(f"SKIPPED: this bench needs profile '{want_profile}' "
              f"(the tree is built as '{current_profile()}').")
        print(f"         Apply it first: python Tools/apply_profile.py --profile {want_profile},")
        print(f"         then restore the one you ship.")
        return None, 0.0

    # A bench that reads an external file used to load X and then report PASS or
    # FAIL on nothing.  Say SKIPPED and why instead.
    missing = [f for f in config.get("requires", [])
               if not os.path.exists(os.path.join(FPGA_DIR, f))]
    if missing:
        print(f"SKIPPED: needs {', '.join(missing)}")
        print("         (Apple ROMs and the pre-nibblised floppy are not in git:")
        print("          see Code/RTL/roms/README.md)")
        return None, 0.0

    os.makedirs(BUILD_DIR, exist_ok=True)
    vvp_file = os.path.join(BUILD_DIR, f"{name}.vvp")

    # 1. Compile
    # Q2E_SIM_ROMS: the RTL preloads the ROM dumps only in simulation (the board stages them at boot)
    cmd_compile = [IVERILOG, "-DQ2E_SIM_ROMS"] + config.get("flags", []) + ["-o", vvp_file]
    for rel_f in config["files"]:
        cmd_compile.append(os.path.join(FPGA_DIR, rel_f))

    t0 = time.time()
    res_compile = subprocess.run(cmd_compile, cwd=FPGA_DIR, capture_output=True, text=True)
    if res_compile.returncode != 0:
        print(f"Compilation FAILED for {name}:\n{res_compile.stderr}")
        return False, time.time() - t0

    # 2. Simulate
    cmd_run = [VVP, vvp_file] + config.get("args", [])
    res_run = subprocess.run(cmd_run, cwd=FPGA_DIR, capture_output=True, text=True)
    t_run = time.time() - t0

    print(res_run.stdout.strip())
    if res_run.stderr.strip():
        print(f"Stderr:\n{res_run.stderr.strip()}")

    passed = (res_run.returncode == 0) and ("PASS" in res_run.stdout) and ("FAIL" not in res_run.stdout) and not any(l.startswith("ERROR") for l in res_run.stdout.splitlines())
    return passed, t_run


def main():
    selected = sys.argv[1:] if len(sys.argv) > 1 else list(TESTBENCHES.keys())
    named = sys.argv[1:]
    results = {}

    for name in selected:
        if name not in TESTBENCHES:
            print(f"Unknown testbench: {name}")
            return 1
        passed, elapsed = run_tb(name, TESTBENCHES[name], name in named)
        results[name] = (passed, elapsed)

    print("\n" + "=" * 45)
    print("           TEST SUITE SUMMARY")
    print("=" * 45)
    all_passed = True
    skipped = 0
    for name, (passed, elapsed) in results.items():
        if passed is None:
            status = "SKIP"
            skipped += 1
        else:
            status = "PASS" if passed else "FAIL"
            if not passed:
                all_passed = False
        print(f"  [{status}] {name:<24} ({elapsed:.1f}s)")

    if skipped:
        print(f"\n  {skipped} skipped: missing inputs, or too slow for the default run.")
    return 0 if all_passed else 1


if __name__ == "__main__":
    sys.exit(main())
