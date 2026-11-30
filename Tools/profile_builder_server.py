#!/usr/bin/env python3
"""profile_builder_server.py - Local PC build server for the Quercetin //e Web UI.

Exposes a zero-dependency HTTP + SSE API on http://127.0.0.1:8765 (with CORS and
Chrome/Edge Private Network Access headers) so the ESP32-hosted Web UI can:
  - Detect local Gowin EDA (gw_sh) & PlatformIO (pio) build toolchains
  - Save custom profile JSONs into Machine/Profiles/<name>.json
  - Run full FPGA + ESP32 + Bundle builds with live streaming progress
  - Download the resulting q2e_bundle_<name>.zip directly into the browser to flash

Usage:
  python Tools/profile_builder_server.py [--host 127.0.0.1] [--port 8765]
"""

import argparse
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "Tools"))

import slot_profile as sp  # noqa: E402


class BuildJob:
    def __init__(self, job_id: str, profile: str, skip_rtl: bool = False):
        self.id = job_id
        self.profile = profile
        self.skip_rtl = skip_rtl
        self.started = time.monotonic()
        self.state = "running"  # running | done | error | cancelled
        self.error = ""
        self.bundle_path: Path | None = None
        self.steps = [
            {"id": "validate", "label": "1. Validate Profile & ROMs", "state": "pending", "detail": ""},
            {"id": "apply",    "label": "2. Apply Profile Config",    "state": "pending", "detail": ""},
            {"id": "rtl",      "label": "3. Synthesize FPGA (.fs)",   "state": "pending", "detail": ""},
            {"id": "fw",       "label": "4. Compile ESP32 Firmware",  "state": "pending", "detail": ""},
            {"id": "bundle",   "label": "5. Package Bundle (.zip)",   "state": "pending", "detail": ""},
        ]
        self.progress = 0
        self.logs: list[str] = []
        self.proc: subprocess.Popen | None = None
        self.cancelled = False
        self.lock = threading.Lock()
        self.subscribers: list[queue.Queue] = []

    def snapshot(self) -> dict:
        with self.lock:
            return {
                "id": self.id,
                "profile": self.profile,
                "state": self.state,
                "error": self.error,
                "progress": self.progress,
                "elapsed_s": round(time.monotonic() - self.started, 1),
                "steps": [dict(s) for s in self.steps],
                "bundle_ready": bool(self.bundle_path and self.bundle_path.exists()),
            }

    def _emit(self, event: str, payload: dict):
        msg = f"event: {event}\ndata: {json.dumps(payload)}\n\n"
        with self.lock:
            for q in list(self.subscribers):
                try:
                    q.put_nowait(msg)
                except queue.Full:
                    pass

    def log(self, line: str):
        line = line.rstrip("\r\n")
        if not line:
            return
        with self.lock:
            self.logs.append(line)
            if len(self.logs) > 400:
                self.logs = self.logs[-400:]
        self._emit("log", {"line": line})

    def set_step(self, idx: int, state: str, progress: int, detail: str = ""):
        with self.lock:
            self.steps[idx]["state"] = state
            self.steps[idx]["detail"] = detail
            self.progress = progress
        self._emit("status", self.snapshot())

    def finish(self, state: str, error: str = "", progress: int | None = None):
        with self.lock:
            self.state = state
            self.error = error
            if progress is not None:
                self.progress = progress
        self._emit("status", self.snapshot())

    def cancel(self):
        with self.lock:
            self.cancelled = True
            p = self.proc
        if p and p.poll() is None:
            try:
                p.terminate()
            except Exception:
                pass

    def _run_cmd(self, cmd: list[str], cwd: Path = REPO_ROOT) -> int:
        self.log(f"$ {' '.join(str(c) for c in cmd)}")
        p = subprocess.Popen(
            cmd,
            cwd=str(cwd),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
            bufsize=1,
        )
        with self.lock:
            self.proc = p
        assert p.stdout is not None
        for line in p.stdout:
            self.log(line)
            if self.cancelled:
                p.terminate()
                break
        rc = p.wait()
        with self.lock:
            self.proc = None
        return rc

    def run(self):
        try:
            # Step 1: Validate & ROMs
            self.set_step(0, "active", 5, "Validating profile...")
            data = sp.load_profile(self.profile)
            errs = sp.validate_profile(data, expected_name=self.profile)
            if errs:
                raise RuntimeError("Validation failed: " + "; ".join(errs))
            rom_res = sp.check_profile_roms(data)
            bad_roms = [r for r in rom_res if not r["ok"]]
            if bad_roms:
                raise RuntimeError("Missing/invalid ROM(s): " + ", ".join(r["row"]["file"] for r in bad_roms))
            tc = sp.detect_toolchains()
            if not self.skip_rtl and not tc["can_build_rtl"]:
                raise RuntimeError("Gowin EDA (gw_sh) not found — cannot build FPGA .fs bitstream.")
            if not tc["can_build_fw"]:
                raise RuntimeError("PlatformIO (pio) not found — cannot compile ESP32 firmware.")
            self.set_step(0, "done", 15, f"{len(rom_res)} ROMs OK")
            if self.cancelled:
                self.finish("cancelled", "Cancelled by user")
                return

            cmds = sp.build_commands(self.profile, skip_rtl=self.skip_rtl)

            # Step 2: Apply profile
            self.set_step(1, "active", 20, "Generating RTL & FW headers...")
            rc = self._run_cmd(cmds["apply"])
            if self.cancelled:
                self.finish("cancelled", "Cancelled by user")
                return
            if rc != 0:
                raise RuntimeError(f"apply_profile.py failed (exit {rc})")
            self.set_step(1, "done", 25, "Applied")

            # Step 3: Build FPGA (.fs)
            if not cmds["rtl"]:
                self.set_step(2, "done", 55, "Skipped (reusing existing .fs)")
            else:
                self.set_step(2, "active", 30, "Running Gowin synthesis & PnR...")
                rc = self._run_cmd(cmds["rtl"])
                if self.cancelled:
                    self.finish("cancelled", "Cancelled by user")
                    return
                if rc != 0:
                    raise RuntimeError(f"FPGA build failed (exit {rc})")
                self.set_step(2, "done", 60, "Timing clean")

            # Step 4: Build ESP32 Firmware
            self.set_step(3, "active", 65, "Compiling ESP32-S3 firmware...")
            rc = self._run_cmd(cmds["fw"])
            if self.cancelled:
                self.finish("cancelled", "Cancelled by user")
                return
            if rc != 0:
                raise RuntimeError(f"ESP32 firmware build failed (exit {rc})")
            self.set_step(3, "done", 88, "Merged binary ready")

            # Step 5: Package bundle
            self.set_step(4, "active", 92, "Packaging .zip bundle...")
            rc = self._run_cmd(cmds["pkg"])
            if self.cancelled:
                self.finish("cancelled", "Cancelled by user")
                return
            if rc != 0:
                raise RuntimeError(f"Bundle packaging failed (exit {rc})")
            self.bundle_path = sp.bundle_path_for(self.profile)
            self.set_step(4, "done", 100, self.bundle_path.name)
            self.finish("done", "", progress=100)
        except Exception as e:
            for i, s in enumerate(self.steps):
                if s["state"] == "active":
                    self.set_step(i, "error", self.progress, "Failed")
            self.log(f"ERROR: {e}")
            self.finish("error", str(e))


JOBS: dict[str, BuildJob] = {}
JOBS_LOCK = threading.Lock()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        pass  # keep terminal clean

    def _cors_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, DELETE, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")

    def _send_json(self, code: int, obj: dict):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self._cors_headers()
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self):
        self.send_response(204)
        self._cors_headers()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        path = urlparse(self.path).path

        if path == "/api/builder/toolchains":
            self._send_json(200, sp.detect_toolchains())
            return

        if path == "/api/builder/profiles":
            items = []
            for name in sp.discover_profiles():
                try:
                    data = sp.load_profile(name)
                    bpath = sp.bundle_path_for(name)
                    items.append({
                        "name": name,
                        "factory": sp.is_factory_preset(name),
                        "bundle_exists": bpath.exists(),
                        "bundle_name": bpath.name,
                        "profile": data,
                    })
                except Exception:
                    pass
            self._send_json(200, {"profiles": items})
            return

        m = re.fullmatch(r"/api/builder/build/([a-f0-9]+)/events", path)
        if m:
            job_id = m.group(1)
            with JOBS_LOCK:
                job = JOBS.get(job_id)
            if not job:
                self._send_json(404, {"error": "Job not found"})
                return
            self.send_response(200)
            self._cors_headers()
            self.send_header("Content-Type", "text/event-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Connection", "keep-alive")
            self.end_headers()

            q: queue.Queue = queue.Queue(maxsize=256)
            with job.lock:
                job.subscribers.append(q)
                init_snap = job.snapshot()
                init_logs = list(job.logs)
            try:
                self.wfile.write(f"event: status\ndata: {json.dumps(init_snap)}\n\n".encode("utf-8"))
                for line in init_logs:
                    self.wfile.write(f"event: log\ndata: {json.dumps({'line': line})}\n\n".encode("utf-8"))
                self.wfile.flush()
                while True:
                    if job.state != "running" and q.empty():
                        break
                    try:
                        msg = q.get(timeout=0.5)
                        self.wfile.write(msg.encode("utf-8"))
                        self.wfile.flush()
                    except queue.Empty:
                        self.wfile.write(b": keepalive\n\n")
                        self.wfile.flush()
            except (BrokenPipeError, ConnectionResetError):
                pass
            finally:
                with job.lock:
                    if q in job.subscribers:
                        job.subscribers.remove(q)
            return

        m = re.fullmatch(r"/api/builder/bundle/([A-Za-z0-9_-]+)", path)
        if m:
            name = m.group(1)
            bpath = sp.bundle_path_for(name)
            if not bpath.exists():
                self._send_json(404, {"error": f"Bundle not built for '{name}'"})
                return
            data = bpath.read_bytes()
            self.send_response(200)
            self._cors_headers()
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Disposition", f'attachment; filename="{bpath.name}"')
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        self._send_json(404, {"error": "Not found"})

    def do_POST(self):
        path = urlparse(self.path).path
        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        try:
            body = json.loads(raw.decode("utf-8"))
        except Exception:
            self._send_json(400, {"error": "Invalid JSON"})
            return

        if path == "/api/builder/profiles":
            name = str(body.get("name", "")).strip()
            if not re.fullmatch(r"[A-Za-z0-9_-]+", name):
                self._send_json(400, {"error": "Invalid profile name (letters, digits, '_' and '-' only)"})
                return
            if sp.is_factory_preset(name):
                self._send_json(403, {"error": f"'{name}' is a read-only factory preset and cannot be overwritten"})
                return
            errs = sp.validate_profile(body, expected_name=name)
            if errs:
                self._send_json(400, {"error": "; ".join(errs), "errors": errs})
                return
            out = sp.PROFILES_DIR / f"{name}.json"
            out.write_text(json.dumps(body, indent=2) + "\n", encoding="utf-8")
            self._send_json(200, {"ok": True, "path": str(out)})
            return

        if path == "/api/builder/build":
            name = str(body.get("profile", "")).strip()
            skip_rtl = bool(body.get("skip_rtl", False))
            if not re.fullmatch(r"[A-Za-z0-9_-]+", name):
                self._send_json(400, {"error": "Invalid profile name"})
                return
            with JOBS_LOCK:
                if any(j.state == "running" for j in JOBS.values()):
                    self._send_json(409, {"error": "Another build is already running"})
                    return
                job_id = uuid.uuid4().hex[:12]
                job = BuildJob(job_id, name, skip_rtl=skip_rtl)
                JOBS[job_id] = job
            threading.Thread(target=job.run, daemon=True).start()
            self._send_json(202, {"job_id": job_id, "status": job.snapshot()})
            return

        m = re.fullmatch(r"/api/builder/build/([a-f0-9]+)/cancel", path)
        if m:
            with JOBS_LOCK:
                job = JOBS.get(m.group(1))
            if not job:
                self._send_json(404, {"error": "Job not found"})
                return
            job.cancel()
            self._send_json(200, {"ok": True})
            return

        self._send_json(404, {"error": "Not found"})


def main():
    parser = argparse.ArgumentParser(description="Quercetin //e Local Profile Builder Server")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()

    tc = sp.detect_toolchains()
    print(f"Quercetin //e Local Profile Builder listening on http://{args.host}:{args.port}")
    print(f"  Toolchain mode: {tc['mode']} (Gowin={'OK' if tc['can_build_rtl'] else 'missing'}, PlatformIO={'OK' if tc['can_build_fw'] else 'missing'})")
    print("  Keep this window open while creating/building custom profiles in the Web UI (Ctrl+C to stop).")

    srv = ThreadingHTTPServer((args.host, args.port), Handler)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print("\nStopped.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
