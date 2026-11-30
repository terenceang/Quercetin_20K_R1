# PlatformIO pre-build script: stamp the firmware with the current git commit.
# ESP-IDF's esp_app_desc only refreshes when CMake reconfigures, so it goes stale.
# The header is only rewritten when the version changes, so a build with nothing
# new recompiles nothing.
import os
import re
import subprocess

Import("env")

# Profile builds rewrite these tracked files, and Release/ holds the bundles, so none of them
# may make the version "-dirty".
GENERATED = ["Release", "Code/Firmware/src/q2e_cards_cfg.h", "Code/RTL/src/q2e_cards_cfg.vh",
             "Code/RTL/src/q2e.sdc", "Code/RTL/tools/build_q2e.tcl"]
try:
    cwd = env["PROJECT_DIR"]
    ver = subprocess.check_output(["git", "describe", "--always", "--tags"],
                                  cwd=cwd, text=True).strip()
    if subprocess.check_output(
            ["git", "status", "--porcelain", "-uno", "--", ":/"] +
            [":(top,exclude)" + g for g in GENERATED], cwd=cwd, text=True).strip():
        ver += "-dirty"
except (OSError, subprocess.CalledProcessError):
    ver = "unknown"

# The splash footer's short form: "rev1-release-2026-11-11-..." -> "R1-REL-261111".
m = re.match(r"rev(\d+)-release-\d\d(\d\d)-(\d\d)-(\d\d)", ver)
short = f"R{m[1]}-REL-{m[2]}{m[3]}{m[4]}" if m else ver[:20]

path = os.path.join(env["PROJECT_DIR"], "include", "fw_version.h")
text = f'#define FW_VERSION "{ver}"\n#define FW_VERSION_SHORT "{short}"\n'
old = None
if os.path.exists(path):
    with open(path) as f:
        old = f.read()
if text != old:
    with open(path, "w") as f:
        f.write(text)
