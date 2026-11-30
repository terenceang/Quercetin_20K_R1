#!/usr/bin/env python3
"""gen_release_manifest.py - Generate and verify Release/manifest.json with CRC32 & SHA-256 for all bundles.

Usage:
  python Tools/gen_release_manifest.py           # regenerate Release/manifest.json
  python Tools/gen_release_manifest.py --verify  # verify all bundles in Release/ against Release/manifest.json
"""

import argparse
import hashlib
import json
import sys
import zipfile
import zlib
from datetime import datetime, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
RELEASE_DIR = REPO_ROOT / "Release"
MANIFEST_PATH = RELEASE_DIR / "manifest.json"


def file_hashes(path: Path) -> tuple[int, str, str]:
    data = path.read_bytes()
    crc32_hex = f"{zlib.crc32(data) & 0xFFFFFFFF:08X}"
    sha256_hex = hashlib.sha256(data).hexdigest()
    return len(data), crc32_hex, sha256_hex


def read_bundle_meta(zip_path: Path) -> dict:
    with zipfile.ZipFile(zip_path, "r") as z:
        if "manifest.json" not in z.namelist():
            raise ValueError(f"{zip_path.name} is missing manifest.json")
        return json.loads(z.read("manifest.json").decode("utf-8"))


def generate(release_dir: Path = RELEASE_DIR, out_path: Path = MANIFEST_PATH) -> dict:
    bundles = []
    scan_dirs = [
        (release_dir / "Bundles", "factory"),
        (release_dir / "SelfTest", "selftest"),
    ]
    for folder, default_tag in scan_dirs:
        if not folder.is_dir():
            continue
        for zp in sorted(folder.glob("q2e_bundle_*.zip")):
            size, crc32_hex, sha256_hex = file_hashes(zp)
            meta = read_bundle_meta(zp)
            rel = zp.relative_to(release_dir).as_posix()
            bundles.append({
                "profile": meta.get("profile", zp.stem.removeprefix("q2e_bundle_")),
                "tag": "custom" if meta.get("custom") else default_tag,
                "file": rel,
                "size": size,
                "crc32": crc32_hex,
                "sha256": sha256_hex,
                "description": meta.get("description", ""),
                "rom_set": meta.get("rom_set", ""),
                "rom_count": len(meta.get("roms", [])),
                "debugger": bool(meta.get("debugger", False)),
                "git_commit": meta.get("git_commit", ""),
                "build_date": meta.get("build_date", ""),
                "files": meta.get("files", {}),
            })

    tools = []
    exe_path = release_dir / "flash_bundle.exe"
    if exe_path.is_file():
        size, crc32_hex, sha256_hex = file_hashes(exe_path)
        tools.append({
            "name": "flash_bundle.exe",
            "file": exe_path.relative_to(release_dir).as_posix(),
            "size": size,
            "crc32": crc32_hex,
            "sha256": sha256_hex,
        })

    manifest = {
        "schema_version": 1,
        "generated_utc": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC"),
        "bundle_count": len(bundles),
        "bundles": bundles,
        "tools": tools,
    }
    out_path.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    return manifest


def verify(release_dir: Path = RELEASE_DIR, manifest_path: Path = MANIFEST_PATH) -> int:
    if not manifest_path.is_file():
        print(f"ERROR: {manifest_path} not found. Run Tools/gen_release_manifest.py first.", file=sys.stderr)
        return 1
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    errors = 0

    for entry in manifest.get("bundles", []):
        p = release_dir / entry["file"]
        if not p.is_file():
            print(f"  FAIL  {entry['file']}: file missing")
            errors += 1
            continue
        size, crc32_hex, sha256_hex = file_hashes(p)
        if size != entry["size"] or crc32_hex != entry["crc32"] or sha256_hex != entry["sha256"]:
            print(f"  FAIL  {entry['file']}: CRC/size mismatch (got {crc32_hex}, want {entry['crc32']})")
            errors += 1
            continue
        # Also verify inner zip checksums
        inner_ok = True
        with zipfile.ZipFile(p, "r") as z:
            for fname, finfo in entry.get("files", {}).items():
                if fname not in z.namelist():
                    print(f"  FAIL  {entry['file']} -> missing {fname}")
                    inner_ok = False
                    errors += 1
                    continue
                actual_crc = f"{zlib.crc32(z.read(fname)) & 0xFFFFFFFF:08X}"
                if actual_crc != finfo.get("crc32"):
                    print(f"  FAIL  {entry['file']} -> {fname} CRC {actual_crc} != {finfo.get('crc32')}")
                    inner_ok = False
                    errors += 1
        if inner_ok:
            print(f"  OK    {entry['profile']:<12} CRC32 {crc32_hex}  ({size:>10,} bytes)  {entry['file']}")

    for tool in manifest.get("tools", []):
        p = release_dir / tool["file"]
        if not p.is_file():
            print(f"  FAIL  {tool['file']}: file missing")
            errors += 1
            continue
        size, crc32_hex, sha256_hex = file_hashes(p)
        if size != tool["size"] or crc32_hex != tool["crc32"] or sha256_hex != tool["sha256"]:
            print(f"  FAIL  {tool['file']}: CRC/size mismatch (got {crc32_hex}, want {tool['crc32']})")
            errors += 1
        else:
            print(f"  OK    {tool['name']:<12} CRC32 {crc32_hex}  ({size:>10,} bytes)  {tool['file']}")

    if errors:
        print(f"\nVERIFY FAILED: {errors} error(s).", file=sys.stderr)
        return 1
    print(f"\nVERIFY PASSED: {len(manifest.get('bundles', []))} bundle(s) and {len(manifest.get('tools', []))} tool(s) OK.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate or verify Release/manifest.json")
    parser.add_argument("--verify", action="store_true", help="Verify all files against Release/manifest.json")
    args = parser.parse_args()
    if args.verify:
        return verify()
    m = generate()
    print(f"Generated {MANIFEST_PATH} ({m['bundle_count']} bundles, {len(m['tools'])} tools):")
    for b in m["bundles"]:
        print(f"  {b['profile']:<12} CRC32 {b['crc32']}  ({b['size']:>10,} bytes)  {b['file']}")
    for t in m["tools"]:
        print(f"  {t['name']:<12} CRC32 {t['crc32']}  ({t['size']:>10,} bytes)  {t['file']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
