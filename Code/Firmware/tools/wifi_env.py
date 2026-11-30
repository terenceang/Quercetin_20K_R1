# Generates include/wifi_creds.h from Code/Firmware/.env, which git ignores.
# The header is only rewritten when it changes, so a build stays incremental.
import os
import sys

Import("env")

KEYS = ("WIFI_SSID", "WIFI_PASS", "NTP_SERVER")
PUBLIC_DEFAULTS = {"WIFI_SSID": "", "WIFI_PASS": "", "NTP_SERVER": "pool.ntp.org"}
project = env["PROJECT_DIR"]
path = os.path.join(project, ".env")
public_release = os.environ.get("Q2E_PUBLIC_RELEASE", "").strip().lower() in ("1", "true", "yes")

if public_release or not os.path.exists(path):
    if public_release:
        print("wifi_env: Q2E_PUBLIC_RELEASE=1 -> stripping local .env Wi-Fi credentials")
    else:
        print("wifi_env: no Code/Firmware/.env found -> using blank Wi-Fi credentials (configure via Web UI / serial)")
    values = dict(PUBLIC_DEFAULTS)
else:
    values = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith("#") and "=" in line:
                key, value = line.split("=", 1)
                value = value.strip()
                if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                    value = value[1:-1]
                values[key.strip()] = value

    missing = [k for k in KEYS if k not in values]
    if missing:
        sys.exit(f"Code/Firmware/.env is missing: {', '.join(missing)}")

quote = lambda s: '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'
text = "/* Generated from .env by tools/wifi_env.py. Do not commit. */\n#pragma once\n\n"
text += "".join(f"#define {k} {quote(values[k])}\n" for k in KEYS)

header = os.path.join(project, "include", "wifi_creds.h")
old = open(header, encoding="utf-8").read() if os.path.exists(header) else None
if old != text:
    with open(header, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
