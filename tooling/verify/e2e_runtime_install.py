#!/usr/bin/env python3
"""End-to-end fresh-install verification for a built DSH Go Mac app.

Runs the real app binary with an isolated home (DSH_GO_ISOLATED_HOME) and no
runtime installed. With `onboarding_setup_step = "slim"` saved, the app's
RootGate resumes first-run setup and starts the real runtime install:

  full  — installs from the runtime archive bundled in the app (no network)
  slim  — downloads the archive from a local HTTP server (the app copy's
          manifest is pointed at 127.0.0.1 and re-signed ad-hoc). With
          --missing-first the first URL returns 404 so the fallback path is
          exercised by the real app.

It waits for the runtime to be installed and the engine's HTTP port to accept
connections, then quits the app and checks that no process for this isolated
home is left behind. Prints one JSON line with the measurements.

  python3 tooling/verify/e2e_runtime_install.py \
      --app "dist/.../DSH Go Mac.app" --arch arm64 --mode slim \
      --archive dist/.../runtime-arm64.tar.xz --home /tmp/dsh-e2e-slim-arm64
"""
from __future__ import annotations

import argparse
import http.server
import json
import os
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

PREFS = {
    "flutter.onboarding_welcome_seen": True,
    "flutter.onboarding_official_channels_seen": True,
    "flutter.onboarding_key_skipped": True,
    "flutter.onboarding_local_declined": False,
    "flutter.onboarding_setup_step": "slim",
    "flutter.newyear_2027_shown": True,
    "flutter.mac.official_dsh": False,
}


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def http_ok(port: int) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.5):
            pass
        import urllib.request

        try:
            urllib.request.urlopen(f"http://127.0.0.1:{port}/", timeout=1)
            return True
        except urllib.error.HTTPError:
            return True
        except Exception:
            return False
    except OSError:
        return False


def pids_matching(needle: str) -> list[int]:
    out = subprocess.run(["pgrep", "-f", needle], capture_output=True, text=True)
    return [int(x) for x in out.stdout.split() if x.strip().isdigit()]


def listening_port(pid: int) -> int | None:
    out = subprocess.run(
        ["lsof", "-nP", "-a", "-p", str(pid), "-iTCP", "-sTCP:LISTEN"],
        capture_output=True,
        text=True,
    )
    for line in out.stdout.splitlines()[1:]:
        parts = line.split()
        if len(parts) >= 9 and ":" in parts[8]:
            try:
                return int(parts[8].rsplit(":", 1)[1])
            except ValueError:
                continue
    return None


class ArchiveHandler(http.server.BaseHTTPRequestHandler):
    archive_name = ""
    archive_path: Path
    missing_first = False
    requests: list[tuple[str, int]] = []

    def do_GET(self):  # noqa: N802
        # The archive URL is always healthy; --missing-first only adds a second
        # (404) URL in front of it in the app's manifest, so the app has to
        # fall back to this one.
        if self.path == f"/{self.archive_name}":
            size = self.archive_path.stat().st_size
            self.send_response(200)
            self.send_header("Content-Length", str(size))
            self.end_headers()
            try:
                with self.archive_path.open("rb") as f:
                    while True:
                        chunk = f.read(1 << 20)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            self.requests.append((self.path, 200))
        else:
            self.send_response(404)
            self.send_header("Content-Length", "0")
            self.end_headers()
            self.requests.append((self.path, 404))

    def log_message(self, *args):  # keep stdout clean
        pass


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", required=True, help="path to the .app bundle")
    ap.add_argument("--arch", choices=["arm64", "x64"], required=True)
    ap.add_argument("--mode", choices=["full", "slim"], required=True)
    ap.add_argument("--archive", required=True, help="runtime archive served in slim mode")
    ap.add_argument("--home", required=True, help="isolated home directory (must not exist or be empty)")
    ap.add_argument("--missing-first", action="store_true", help="slim: first URL 404s, second works")
    ap.add_argument("--timeout", type=int, default=420)
    ap.add_argument("--keep", action="store_true", help="keep the isolated home after the run")
    args = ap.parse_args()

    app = Path(args.app).resolve()
    archive = Path(args.archive).resolve()
    home = Path(args.home).resolve()
    if not (app / "Contents/MacOS/dsh_go").exists():
        print(f"error: not an app bundle: {app}", file=sys.stderr)
        return 2
    if not archive.exists():
        print(f"error: missing archive: {archive}", file=sys.stderr)
        return 2
    if home.exists():
        shutil.rmtree(home)
    home.mkdir(parents=True)

    work = Path(tempfile.mkdtemp(prefix="dsh-e2e-install-"))
    server = None
    server_thread = None
    run_app = app
    requests: list[tuple[str, int]] = []
    try:
        if args.mode == "slim":
            run_app = work / "DSH Go Mac.app"
            subprocess.run(["ditto", str(app), str(run_app)], check=True)
            manifest_path = (
                run_app
                / "Contents/Frameworks/App.framework/Resources/flutter_assets/assets/runtime-macos/manifest.json"
            )
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            port = free_port()
            base = f"http://127.0.0.1:{port}"
            urls = []
            if args.missing_first:
                urls.append(f"{base}/missing.tar.xz")
            urls.append(f"{base}/{archive.name}")
            manifest["urls"] = urls
            manifest_path.write_text(json.dumps(manifest, indent=2), encoding="utf-8")
            # The patched copy needs a fresh ad-hoc signature to launch.
            subprocess.run(
                ["codesign", "--force", "--deep", "--sign", "-", str(run_app)],
                check=True,
                capture_output=True,
            )
            handler = type(
                "Handler",
                (ArchiveHandler,),
                {
                    "archive_name": archive.name,
                    "archive_path": archive,
                    "missing_first": args.missing_first,
                    "requests": requests,
                },
            )
            server = http.server.ThreadingHTTPServer(("127.0.0.1", port), handler)
            server_thread = threading.Thread(target=server.serve_forever, daemon=True)
            server_thread.start()
            print(f"serving {archive.name} at {base} (missing_first={args.missing_first})", flush=True)

        (home / "shared_preferences.json").write_text(json.dumps(PREFS, indent=2), encoding="utf-8")
        binary = run_app / "Contents/MacOS/dsh_go"
        cmd = [str(binary)]
        if args.arch == "x64":
            cmd = ["arch", "-x86_64", str(binary)]
        env = dict(os.environ, DSH_GO_ISOLATED_HOME=str(home))
        log = open(home / "run.log", "wb")
        started = time.time()
        proc = subprocess.Popen(cmd, env=env, stdout=log, stderr=subprocess.STDOUT)

        node_needle = str(home / "runtime/node/bin/node")
        installed_at = None
        ready_at = None
        engine_port = None
        node_pid = None
        deadline = started + args.timeout
        while time.time() < deadline:
            if proc.poll() is not None and ready_at is None:
                # The app exited early: report what happened.
                break
            if installed_at is None:
                state = home / "runtime-state.json"
                node_bin = home / "runtime/node/bin/node"
                if state.exists() and node_bin.exists():
                    try:
                        installed = json.loads(state.read_text(encoding="utf-8")).get("installedVersion")
                    except Exception:
                        installed = None
                    if installed:
                        installed_at = time.time()
            if installed_at is not None and ready_at is None:
                pids = pids_matching(node_needle)
                for pid in pids:
                    port = listening_port(pid)
                    if port and http_ok(port):
                        ready_at = time.time()
                        engine_port = port
                        node_pid = pid
                        break
            if ready_at is not None:
                break
            time.sleep(0.2)

        state = {}
        state_file = home / "runtime-state.json"
        if state_file.exists():
            try:
                state = json.loads(state_file.read_text(encoding="utf-8"))
            except Exception:
                state = {}
        staging_left = (home / "runtime.staging").exists()
        old_left = (home / "runtime.old").exists()
        runtime_pid_left_before_quit = pids_matching(node_needle)

        # Quit the app the way a person would (Cmd+Q helper when available).
        quit_helper = Path("/tmp/dsh-perf/quitapp")
        if quit_helper.exists():
            subprocess.run([str(quit_helper), str(proc.pid)], capture_output=True)
        else:
            proc.send_signal(signal.SIGTERM)
        try:
            proc.wait(timeout=30)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=10)
        log.close()
        quit_at = time.time()
        # Give the engine a moment to exit after the app asked it to stop.
        leftover = []
        for _ in range(60):
            leftover = pids_matching(node_needle)
            if not leftover:
                break
            time.sleep(0.25)
        shutdown_at = time.time()

        result = {
            "arch": args.arch,
            "mode": args.mode,
            "app": str(run_app),
            "home": str(home),
            "installed": installed_at is not None,
            "installedVersion": state.get("installedVersion"),
            "dshVersion": state.get("dshVersion"),
            "nodeVersion": state.get("nodeVersion"),
            "installSeconds": round(installed_at - started, 2) if installed_at else None,
            "engineReady": ready_at is not None,
            "enginePort": engine_port,
            "readySeconds": round(ready_at - started, 2) if ready_at else None,
            "enginePidBeforeQuit": node_pid,
            "runtimePidLeftBeforeQuit": runtime_pid_left_before_quit,
            "stagingLeft": staging_left,
            "backupLeft": old_left,
            "quitSeconds": round(quit_at - (ready_at or started), 2) if ready_at else None,
            "shutdownSeconds": round(shutdown_at - quit_at, 2),
            "leftoverRuntimeProcesses": leftover,
            "downloadRequests": requests,
            "homeRuntimeBytes": sum(f.stat().st_size for f in (home / "runtime").rglob("*") if f.is_file())
            if (home / "runtime").exists()
            else 0,
        }
        print(json.dumps(result, ensure_ascii=False))
        ok = (
            result["installed"]
            and result["engineReady"]
            and not staging_left
            and not old_left
            and not leftover
        )
        if args.mode == "slim":
            ok = ok and any(code == 200 for _, code in requests)
            if args.missing_first:
                ok = ok and any(code == 404 for _, code in requests)
        return 0 if ok else 1
    finally:
        if server is not None:
            server.shutdown()
            server.server_close()
        shutil.rmtree(work, ignore_errors=True)
        if not args.keep and home.exists():
            # Only remove a home this run created.
            shutil.rmtree(home, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
