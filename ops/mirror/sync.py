#!/usr/bin/env python3
"""Publishes a DSH Go Mac release to the download mirror, in a safe order.

    python3 ops/mirror/sync.py --dist dist/v2.4.1-rc.3 --root /srv/dshgomac \
        --public-base https://dshgomac.lz-s.cn --dry-run
    python3 ops/mirror/sync.py --dist dist/v2.4.1-rc.3 --root /srv/dshgomac \
        --public-base https://dshgomac.lz-s.cn --apply
    python3 ops/mirror/sync.py --root /srv/dshgomac --list-states
    python3 ops/mirror/sync.py --root /srv/dshgomac --rollback <run-id>

Layout produced under --root (served by ops/mirror/nginx.dshgomac.lz-s.cn.conf):

    download/<version>/<file>    versioned DMGs, runtime archives, checksums
    updates/latest.json          update metadata, replaced atomically LAST
    .mirror/state/<run-id>.json  what one run uploaded, for rollback

The order is fixed: verify the local files, upload the versioned assets,
verify what actually arrived (and, with --verify-url, what the public URL
serves), and only then replace latest.json in one atomic rename. Re-running
the same release skips files whose SHA-256 already matches. A failed run can
be undone with --rollback. --dry-run prints the plan and changes nothing.
This tool never talks to a production server by itself: it works on a local
directory (a mounted volume, or a staging directory synced to the host).
"""

from __future__ import annotations

import argparse
import datetime
import hashlib
import json
import os
import shutil
import sys
import urllib.request
from pathlib import Path

ROOT_DEFAULT = Path("/srv/dshgomac")
DMG_TRAILER = b"koly"
REQUIRED_SUFFIX = ("", "-slim")


class SyncError(Exception):
    pass


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def sha256_url(url: str, timeout: float = 60.0) -> str:
    digest = hashlib.sha256()
    request = urllib.request.Request(url, headers={"Cache-Control": "no-cache", "User-Agent": "dshgo-mirror-sync/1"})
    with urllib.request.urlopen(request, timeout=timeout) as response:
        if response.status != 200:
            raise SyncError(f"{url}: HTTP {response.status}")
        for chunk in iter(lambda: response.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_sums(path: Path) -> dict[str, str]:
    sums: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) != 2 or len(parts[0]) != 64:
            raise SyncError(f"SHA256SUMS.txt: malformed line: {line[:60]}")
        sums[parts[1].lstrip("*")] = parts[0].lower()
    return sums


def asset_names(version: str) -> list[str]:
    names: list[str] = []
    for arch in ("arm64", "x64"):
        for suffix in REQUIRED_SUFFIX:
            names.append(f"dsh-go-mac-{version}-macos-{arch}{suffix}.dmg")
        names.append(f"runtime-{arch}.tar.xz")
    return names


def verify_dist(dist: Path) -> dict:
    """Checks a release directory before anything is uploaded. Returns the plan."""
    if not dist.is_dir():
        raise SyncError(f"missing dist directory: {dist}")
    build_info_path = dist / "BUILD_INFO.json"
    if not build_info_path.is_file():
        raise SyncError("missing BUILD_INFO.json")
    build_info = json.loads(build_info_path.read_text(encoding="utf-8"))
    version = build_info.get("version")
    if not isinstance(version, str) or not version:
        raise SyncError("BUILD_INFO.json has no version")
    sums_path = dist / "SHA256SUMS.txt"
    if not sums_path.is_file():
        raise SyncError("missing SHA256SUMS.txt")
    sums = parse_sums(sums_path)

    files: dict[str, dict] = {}
    for name in asset_names(version):
        path = dist / name
        if not path.is_file():
            raise SyncError(f"missing release asset: {name}")
        expected = sums.get(name)
        if expected is None:
            raise SyncError(f"SHA256SUMS.txt has no entry for {name}")
        actual = sha256_file(path)
        if actual != expected:
            raise SyncError(f"checksum mismatch for {name}: {actual} != {expected}")
        size = path.stat().st_size
        if name.endswith(".dmg"):
            with path.open("rb") as handle:
                handle.seek(-512, os.SEEK_END)
                trailer = handle.read(512)
            if not trailer.startswith(DMG_TRAILER):
                raise SyncError(f"{name} is not a UDIF disk image (no koly trailer)")
        if name.endswith(".tar.xz"):
            with path.open("rb") as handle:
                if handle.read(6) != b"\xfd7zXZ\x00":
                    raise SyncError(f"{name} is not an xz archive")
        files[name] = {"size": size, "sha256": actual}

    for extra in ("SHA256SUMS.txt", "update.json"):
        path = dist / extra
        if not path.is_file():
            raise SyncError(f"missing {extra}")
        files[extra] = {"size": path.stat().st_size, "sha256": sha256_file(path)}

    update = json.loads((dist / "update.json").read_text(encoding="utf-8"))
    if update.get("version") != version:
        raise SyncError(f"update.json version {update.get('version')!r} != {version!r}")
    assets = update.get("assets") or {}
    for arch in ("arm64", "x64"):
        entry = assets.get(f"macos-{arch}")
        name = f"dsh-go-mac-{version}-macos-{arch}.dmg"
        if not isinstance(entry, dict) or entry.get("name") != name:
            raise SyncError(f"update.json has no macos-{arch} entry for {name}")
        if entry.get("sha256") != files[name]["sha256"] or entry.get("size") != files[name]["size"]:
            raise SyncError(f"update.json macos-{arch} does not match {name}")
    return {"version": version, "buildInfo": build_info, "update": update, "files": files, "sums": sums}


def mirror_manifest(plan: dict, public_base: str) -> dict:
    """The manifest served at /updates/latest.json, pointing at this mirror."""
    version = plan["version"]
    update = plan["update"]
    base = public_base.rstrip("/")
    assets = {}
    for arch in ("arm64", "x64"):
        name = f"dsh-go-mac-{version}-macos-{arch}.dmg"
        info = plan["files"][name]
        assets[f"macos-{arch}"] = {
            "name": name,
            "url": f"{base}/download/{version}/{name}",
            "size": info["size"],
            "sha256": info["sha256"],
        }
    manifest = {
        "schema": 1,
        "version": version,
        "tag": update.get("tag") or f"v{version}",
        "title": update.get("title") or f"DSH Go Mac v{version} 现已发布",
        "notes": update.get("notes", ""),
        "page": update.get("page") or f"https://github.com/BillWGong/dsh-go-mac/releases/tag/v{version}",
        "assets": assets,
        "mirror": {
            "version": version,
            "runtimes": {
                arch: f"{base}/download/{version}/runtime-{arch}.tar.xz" for arch in ("arm64", "x64")
            },
            "checksums": f"{base}/download/{version}/SHA256SUMS.txt",
        },
    }
    return manifest


def atomic_write(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    with tmp.open("wb") as handle:
        handle.write(data)
        handle.flush()
        os.fsync(handle.fileno())
    os.replace(tmp, path)


def copy_atomic(source: Path, target: Path) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(target.name + ".part")
    shutil.copyfile(source, tmp)
    with tmp.open("rb") as handle:
        os.fsync(handle.fileno())
    os.replace(tmp, target)


def state_dir(root: Path) -> Path:
    return root / ".mirror" / "state"


def save_state(root: Path, run_id: str, state: dict) -> Path:
    path = state_dir(root) / f"{run_id}.json"
    atomic_write(path, json.dumps(state, ensure_ascii=False, indent=2, sort_keys=True).encode("utf-8"))
    return path


def list_states(root: Path) -> list[Path]:
    directory = state_dir(root)
    if not directory.is_dir():
        return []
    return sorted(directory.glob("*.json"))


def publish(dist: Path, root: Path, public_base: str, *, dry_run: bool, verify_url: bool) -> dict:
    plan = verify_dist(dist)
    version = plan["version"]
    print(f"verified {len(plan['files'])} local files for {version}")
    download_dir = root / "download" / version
    latest_path = root / "updates" / "latest.json"
    previous_latest = latest_path.read_bytes() if latest_path.is_file() else None
    uploads: list[str] = []
    skipped: list[str] = []
    for name in asset_names(version) + ["SHA256SUMS.txt", "update.json"]:
        target = download_dir / name
        expected = plan["files"][name]["sha256"]
        if target.is_file() and sha256_file(target) == expected:
            skipped.append(name)
            continue
        uploads.append(name)
    manifest_bytes = (json.dumps(mirror_manifest(plan, public_base), ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
    latest_changes = not (previous_latest is not None and previous_latest == manifest_bytes)

    if dry_run:
        print(f"dry-run: version {version} -> {root}")
        print(f"  would upload ({len(uploads)}): {', '.join(uploads) or '-'}")
        print(f"  already current ({len(skipped)}): {', '.join(skipped) or '-'}")
        print(f"  would update updates/latest.json: {'yes' if latest_changes else 'no (identical)'}")
        return {"dryRun": True, "version": version, "uploads": uploads, "skipped": skipped, "latestChanged": latest_changes}

    if not uploads and not latest_changes:
        print(f"nothing to do: {version} is already published at {root}")
        return {"dryRun": False, "version": version, "uploads": [], "skipped": skipped, "latestChanged": False}

    run_id = datetime.datetime.now(datetime.timezone.utc).strftime("%Y%m%dT%H%M%SZ") + f"-{version}"
    state = {
        "runId": run_id,
        "at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "version": version,
        "root": str(root),
        "uploads": [],
        "created": [],
        "previousLatest": previous_latest.decode("utf-8") if previous_latest is not None else None,
        "latestWritten": False,
    }
    try:
        for name in uploads:
            target = download_dir / name
            existed = target.exists()
            copy_atomic(dist / name, target)
            state["uploads"].append(name)
            if not existed:
                state["created"].append(f"download/{version}/{name}")
            print(f"uploaded download/{version}/{name}")
        # Verify what actually arrived in the mirror directory.
        for name in asset_names(version) + ["SHA256SUMS.txt", "update.json"]:
            target = download_dir / name
            actual = sha256_file(target)
            if actual != plan["files"][name]["sha256"]:
                raise SyncError(f"mirror copy mismatch for {name}: {actual}")
        if verify_url:
            base = public_base.rstrip("/")
            for name in asset_names(version) + ["SHA256SUMS.txt"]:
                url = f"{base}/download/{version}/{name}"
                actual = sha256_url(url)
                if actual != plan["files"][name]["sha256"]:
                    raise SyncError(f"public download mismatch for {url}: {actual}")
                print(f"verified public download {url}")
        # Assets are in place and verified: replace latest.json last, atomically.
        if latest_changes:
            atomic_write(latest_path, manifest_bytes)
            state["latestWritten"] = True
            if verify_url:
                url = f"{public_base.rstrip('/')}/updates/latest.json"
                with urllib.request.urlopen(urllib.request.Request(url, headers={"Cache-Control": "no-cache"}), timeout=30) as response:
                    served = json.loads(response.read().decode("utf-8"))
                if served.get("version") != version:
                    raise SyncError(f"{url} still reports {served.get('version')!r}")
                print(f"verified public manifest {url}: {version}")
        save_state(root, run_id, state)
        print(f"published {version} to {root} (run {run_id})")
        return {"dryRun": False, "runId": run_id, "version": version, "uploads": uploads, "skipped": skipped, "latestChanged": latest_changes}
    except Exception as error:
        # Leave the mirror usable: record what happened so rollback can undo it.
        state["error"] = str(error)
        try:
            save_state(root, run_id, state)
        except OSError:
            pass
        raise SyncError(f"publish failed: {error} (run {run_id}; roll back with --rollback {run_id})") from error


def rollback(root: Path, run_id: str) -> None:
    path = state_dir(root) / f"{run_id}.json"
    if not path.is_file():
        raise SyncError(f"unknown run: {run_id}")
    state = json.loads(path.read_text(encoding="utf-8"))
    latest_path = root / "updates" / "latest.json"
    if state.get("latestWritten"):
        previous = state.get("previousLatest")
        if previous is None:
            if latest_path.exists():
                latest_path.unlink()
        else:
            atomic_write(latest_path, previous.encode("utf-8"))
        print("restored updates/latest.json")
    for relative in state.get("created", []):
        target = root / relative
        if target.is_file():
            target.unlink()
            print(f"removed {relative}")
    version = state.get("version")
    directory = root / "download" / str(version)
    if directory.is_dir() and not any(directory.iterdir()):
        directory.rmdir()
    print(f"rolled back run {run_id} ({version})")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dist", type=Path, help="release directory (dist/v<version>)")
    parser.add_argument("--root", type=Path, default=ROOT_DEFAULT, help="mirror root directory")
    parser.add_argument("--public-base", default="https://dshgomac.lz-s.cn", help="public URL serving --root")
    parser.add_argument("--dry-run", action="store_true", help="verify and print the plan, change nothing")
    parser.add_argument("--apply", action="store_true", help="upload, verify and update latest.json")
    parser.add_argument("--verify-url", action="store_true", help="also download each asset and latest.json over HTTP")
    parser.add_argument("--rollback", metavar="RUN_ID", help="undo a previous --apply run")
    parser.add_argument("--list-states", action="store_true", help="list recorded apply runs")
    args = parser.parse_args(argv)

    try:
        if args.list_states:
            for path in list_states(args.root):
                state = json.loads(path.read_text(encoding="utf-8"))
                print(f"{state.get('runId')}\t{state.get('version')}\tlatestWritten={state.get('latestWritten')}")
            return 0
        if args.rollback:
            rollback(args.root, args.rollback)
            return 0
        if not args.dist:
            parser.error("--dist is required unless --rollback/--list-states is used")
        if args.dry_run == args.apply:
            parser.error("choose exactly one of --dry-run or --apply")
        result = publish(args.dist, args.root, args.public_base, dry_run=args.dry_run, verify_url=args.verify_url)
        print(json.dumps(result, ensure_ascii=False, sort_keys=True))
        return 0
    except SyncError as error:
        print(f"sync: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
