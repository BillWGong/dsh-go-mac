"""Tests for ops/mirror/sync.py: verify-before-upload, atomic latest.json,
idempotent re-runs and rollback, against a temporary mirror root served over
loopback HTTP (no production host is touched).

    python3 -m unittest discover -s tooling -p 'test_*.py'
"""

from __future__ import annotations

import functools
import hashlib
import http.server
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
SYNC = ROOT / "ops" / "mirror" / "sync.py"
NGINX = ROOT / "ops" / "mirror" / "nginx.dshgomac.lz-s.cn.conf"
VERSION = "2.4.1-rc.3"


def write_fake_dist(dist: pathlib.Path, version: str = VERSION, *, drop: str | None = None) -> None:
    dist.mkdir(parents=True, exist_ok=True)
    files: dict[str, bytes] = {}
    for arch in ("arm64", "x64"):
        for suffix in ("", "-slim"):
            name = f"dsh-go-mac-{version}-macos-{arch}{suffix}.dmg"
            files[name] = b"dmg-" + name.encode() + b"-payload" + b"\x00" * 400 + b"koly" + b"\x00" * 508
        files[f"runtime-{arch}.tar.xz"] = b"\xfd7zXZ\x00" + f"runtime-{arch}-{version}".encode() * 32
    if drop:
        files.pop(drop)
    sums = []
    for name, body in files.items():
        (dist / name).write_bytes(body)
        sums.append(f"{hashlib.sha256(body).hexdigest()}  {name}")
    (dist / "SHA256SUMS.txt").write_text("\n".join(sums) + "\n", encoding="utf-8")
    assets = {}
    for arch in ("arm64", "x64"):
        name = f"dsh-go-mac-{version}-macos-{arch}.dmg"
        body = files.get(name, b"")
        assets[f"macos-{arch}"] = {
            "name": name,
            "url": f"https://github.com/BillWGong/dsh-go-mac/releases/download/v{version}/{name}",
            "size": len(body),
            "sha256": hashlib.sha256(body).hexdigest(),
        }
    (dist / "update.json").write_text(
        json.dumps({"schema": 1, "version": version, "tag": f"v{version}", "title": f"v{version}", "notes": "", "assets": assets}),
        encoding="utf-8",
    )
    (dist / "BUILD_INFO.json").write_text(json.dumps({"version": version, "commit": "abc"}), encoding="utf-8")


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):  # noqa: D401 - silence test server
        pass


class MirrorSyncTest(unittest.TestCase):
    def setUp(self):
        self.tmp = pathlib.Path(tempfile.mkdtemp(prefix="dsh-mirror-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.dist = self.tmp / "dist"
        self.root = self.tmp / "mirror"
        self.root.mkdir()
        write_fake_dist(self.dist)
        handler = functools.partial(QuietHandler, directory=str(self.root))
        self.server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.server.shutdown)
        self.addCleanup(self.server.server_close)
        self.base = f"http://127.0.0.1:{self.server.server_address[1]}"

    def run_sync(self, *args: str) -> subprocess.CompletedProcess:
        return subprocess.run([sys.executable, str(SYNC), *args], capture_output=True, text=True)

    def apply(self, *extra: str) -> subprocess.CompletedProcess:
        return self.run_sync(
            "--dist", str(self.dist), "--root", str(self.root), "--public-base", self.base, "--apply", "--verify-url", *extra
        )

    def get(self, path: str) -> bytes:
        with urllib.request.urlopen(self.base + path, timeout=10) as response:
            return response.read()

    def test_dry_run_verifies_and_changes_nothing(self):
        result = self.run_sync("--dist", str(self.dist), "--root", str(self.root), "--public-base", self.base, "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("would upload", result.stdout)
        self.assertIn(f"dsh-go-mac-{VERSION}-macos-x64-slim.dmg", result.stdout)
        self.assertEqual(sorted(p.name for p in self.root.iterdir()), [])

    def test_apply_uploads_verifies_over_http_and_updates_latest_json_last(self):
        result = self.apply()
        self.assertEqual(result.returncode, 0, result.stderr)
        # Every asset is downloadable and matches the local checksum.
        for name in (
            f"dsh-go-mac-{VERSION}-macos-arm64.dmg",
            f"dsh-go-mac-{VERSION}-macos-arm64-slim.dmg",
            f"dsh-go-mac-{VERSION}-macos-x64.dmg",
            f"dsh-go-mac-{VERSION}-macos-x64-slim.dmg",
            "runtime-arm64.tar.xz",
            "runtime-x64.tar.xz",
            "SHA256SUMS.txt",
        ):
            served = self.get(f"/download/{VERSION}/{name}")
            self.assertEqual(hashlib.sha256(served).hexdigest(), hashlib.sha256((self.dist / name).read_bytes()).hexdigest(), name)
        manifest = json.loads(self.get("/updates/latest.json"))
        self.assertEqual(manifest["version"], VERSION)
        self.assertEqual(set(manifest["assets"]), {"macos-arm64", "macos-x64"})
        for arch in ("arm64", "x64"):
            entry = manifest["assets"][f"macos-{arch}"]
            self.assertEqual(entry["url"], f"{self.base}/download/{VERSION}/dsh-go-mac-{VERSION}-macos-{arch}.dmg")
            self.assertEqual(entry["sha256"], hashlib.sha256(self.get(f"/download/{VERSION}/{entry['name']}")).hexdigest())
        # A state record exists for rollback.
        states = list((self.root / ".mirror" / "state").glob("*.json"))
        self.assertEqual(len(states), 1)
        self.assertTrue(json.loads(states[0].read_text())["latestWritten"])

    def test_rerun_is_idempotent(self):
        self.assertEqual(self.apply().returncode, 0)
        latest_before = (self.root / "updates" / "latest.json").read_bytes()
        again = self.apply()
        self.assertEqual(again.returncode, 0, again.stderr)
        self.assertIn("nothing to do", again.stdout)
        self.assertEqual((self.root / "updates" / "latest.json").read_bytes(), latest_before)
        self.assertEqual(len(list((self.root / ".mirror" / "state").glob("*.json"))), 1)

    def test_bad_local_input_is_rejected_before_anything_is_uploaded(self):
        bad = self.tmp / "bad-dist"
        write_fake_dist(bad)
        # Flip one byte after the checksums were written: the asset no longer matches.
        damaged = bad / f"dsh-go-mac-{VERSION}-macos-x64.dmg"
        damaged.write_bytes(damaged.read_bytes()[:-1] + b"X")
        result = self.run_sync("--dist", str(bad), "--root", str(self.root), "--public-base", self.base, "--apply")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checksum mismatch", result.stderr)
        self.assertFalse((self.root / "download").exists())
        self.assertFalse((self.root / "updates").exists())

        missing = self.tmp / "missing-dist"
        write_fake_dist(missing, drop=f"dsh-go-mac-{VERSION}-macos-arm64-slim.dmg")
        result = self.run_sync("--dist", str(missing), "--root", str(self.root), "--public-base", self.base, "--apply")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing release asset", result.stderr)
        self.assertFalse((self.root / "updates").exists())

    def test_failed_public_verification_never_replaces_latest_json(self):
        # A previous release is live; the new upload fails public verification.
        write_fake_dist(self.dist, version="2.4.1-rc.2")
        self.assertEqual(self.apply().returncode, 0)
        before = (self.root / "updates" / "latest.json").read_bytes()
        write_fake_dist(self.dist, version=VERSION)
        result = self.run_sync(
            "--dist", str(self.dist), "--root", str(self.root), "--public-base", self.base + "/wrong", "--apply", "--verify-url"
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.root / "updates" / "latest.json").read_bytes(), before)
        # The failed run is recorded and can be rolled back (removes its files).
        failed_run = [p for p in (self.root / ".mirror" / "state").glob("*.json") if VERSION in p.name]
        self.assertEqual(len(failed_run), 1)
        rollback = self.run_sync("--root", str(self.root), "--rollback", failed_run[0].stem)
        self.assertEqual(rollback.returncode, 0, rollback.stderr)
        self.assertFalse((self.root / "download" / VERSION).exists())
        self.assertEqual((self.root / "updates" / "latest.json").read_bytes(), before)

    def test_rollback_restores_previous_manifest_and_removes_new_files(self):
        write_fake_dist(self.dist, version="2.4.1-rc.2")
        self.assertEqual(self.apply().returncode, 0)
        previous = json.loads((self.root / "updates" / "latest.json").read_text())
        write_fake_dist(self.dist, version=VERSION)
        self.assertEqual(self.apply().returncode, 0)
        self.assertEqual(json.loads((self.root / "updates" / "latest.json").read_text())["version"], VERSION)
        states = sorted((self.root / ".mirror" / "state").glob("*.json"))
        new_run = next(p for p in states if VERSION in p.name)
        rollback = self.run_sync("--root", str(self.root), "--rollback", new_run.stem)
        self.assertEqual(rollback.returncode, 0, rollback.stderr)
        self.assertEqual(json.loads((self.root / "updates" / "latest.json").read_text()), previous)
        self.assertFalse((self.root / "download" / VERSION).exists())
        # The earlier release is untouched.
        self.assertTrue((self.root / "download" / "2.4.1-rc.2" / "SHA256SUMS.txt").is_file())

    def test_nginx_config_whitelists_versions_and_files_without_open_redirect(self):
        text = NGINX.read_text(encoding="utf-8")
        self.assertIn("location = /updates/latest.json", text)
        self.assertIn('add_header Cache-Control "no-store, max-age=0"', text)
        self.assertIn("try_files /download/$ver/$file @github_release", text)
        self.assertIn("return 302 https://github.com/BillWGong/dsh-go-mac/releases/download/v$ver/$file", text)
        self.assertIn("location / {\n        return 404;\n    }", text)
        # The redirect target is a fixed literal; no request parameter reaches it.
        redirect = [line for line in text.splitlines() if "return 302" in line]
        self.assertEqual(len(redirect), 1)
        self.assertNotIn("$arg_", redirect[0])
        self.assertNotIn("$request_uri", redirect[0])
        # Only the whitelisted names are matched.
        self.assertIn("macos-(?:arm64|x64)(?:-slim)?\\.dmg", text)
        self.assertIn("runtime-(?:arm64|x64)\\.tar\\.xz", text)


if __name__ == "__main__":
    unittest.main()
