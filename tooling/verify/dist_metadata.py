#!/usr/bin/env python3
"""Writes SHA256SUMS.txt, BUILD_INFO.json and update.json for a release dist.

  python3 tooling/verify/dist_metadata.py <dist-dir> [--repo <repo-root>]

Expects in <dist-dir>: the four DMGs, runtime-arm64.tar.xz, runtime-x64.tar.xz
and (optionally) insights/dsh-insights-<version>.tar.gz. Everything is derived
from the files on disk and the repository state; nothing is invented.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import platform
import re
import subprocess
import sys
from pathlib import Path


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def run(*args: str, cwd: Path | None = None) -> str:
    return subprocess.run(args, cwd=cwd, capture_output=True, text=True).stdout.strip()


def notes_from_changelog(changelog: str, version: str) -> tuple[str, str]:
    pattern = re.compile(rf"^## {re.escape(version)}\b[^\n]*\n(.*?)(?=^## |\Z)", re.M | re.S)
    match = pattern.search(changelog)
    if not match:
        return "", ""
    body = match.group(1).strip()
    zh_match = re.search(r"### 中文\s*\n(.*?)(?=### English|\Z)", body, re.S)
    en_match = re.search(r"### English\s*\n(.*)", body, re.S)
    zh = zh_match.group(1).strip() if zh_match else body
    en = en_match.group(1).strip() if en_match else body
    return zh, en


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("dist", help="dist directory")
    ap.add_argument("--repo", default=str(Path(__file__).resolve().parents[2]))
    args = ap.parse_args()
    dist = Path(args.dist).resolve()
    repo = Path(args.repo).resolve()

    pubspec = (repo / "app/pubspec.yaml").read_text(encoding="utf-8")
    full_version = re.search(r"^version:\s*(\S+)", pubspec, re.M).group(1)
    version, build_number = full_version.split("+")
    prerelease = "-" in version
    runtime_manifest = json.loads((repo / "app/assets/runtime-macos/manifest.json").read_text(encoding="utf-8"))
    changelog = (repo / "docs/changelog.md").read_text(encoding="utf-8")
    notes_zh, notes_en = notes_from_changelog(changelog, version)

    dmgs = {}
    for arch in ("arm64", "x64"):
        for kind, suffix in (("full", ""), ("slim", "-slim")):
            name = f"dsh-go-mac-{version}-macos-{arch}{suffix}.dmg"
            path = dist / name
            if not path.exists():
                print(f"dist_metadata: missing {name}", file=sys.stderr)
                return 1
            dmgs[(arch, kind)] = {
                "name": name,
                "arch": arch,
                "kind": kind,
                "bytes": path.stat().st_size,
                "sha256": sha256(path),
            }
    runtime_archives = {}
    for arch in ("arm64", "x64"):
        path = dist / f"runtime-{arch}.tar.xz"
        if not path.exists():
            print(f"dist_metadata: missing runtime-{arch}.tar.xz", file=sys.stderr)
            return 1
        runtime_archives[arch] = {"name": path.name, "bytes": path.stat().st_size, "sha256": sha256(path)}

    checksum_targets = [dmgs[k]["name"] for k in dmgs] + [runtime_archives[a]["name"] for a in runtime_archives]
    insights_tar = sorted(dist.glob("insights/dsh-insights-*.tar.gz")) + sorted(dist.glob("dsh-insights-*.tar.gz"))
    if insights_tar:
        checksum_targets.append(str(insights_tar[0].relative_to(dist)))
    lines = []
    for rel in sorted(checksum_targets):
        lines.append(f"{sha256(dist / rel)}  {rel}")
    (dist / "SHA256SUMS.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")

    commit = run("git", "-C", str(repo), "rev-parse", "HEAD")
    # Only sources that end up in the app bundle or the runtime archive count;
    # verification scripts (e.g. runtime/verify-runtime-native.sh) do not.
    binary_commit = run(
        "git", "-C", str(repo), "log", "-1", "--format=%H", "--",
        "app/lib", "app/macos", "app/pubspec.yaml", "app/pubspec.lock",
        "runtime/build-runtime-macos.sh", "runtime/locks", "runtime/patches", "runtime/bridge",
        "tooling/build-macos.sh",
    )
    binary_subject = run("git", "-C", str(repo), "log", "-1", "--format=%s", binary_commit) if binary_commit else ""
    branch = run("git", "-C", str(repo), "rev-parse", "--abbrev-ref", "HEAD")
    base = run("git", "-C", str(repo), "rev-parse", "main") or run("git", "-C", str(repo), "rev-parse", "origin/main")
    commits = run("git", "-C", str(repo), "log", "--oneline", f"{base}..HEAD").splitlines()
    xcode = run("xcodebuild", "-version").splitlines()
    flutter = run("flutter", "--version").splitlines()
    sw_vers = run("sw_vers")
    os_version = run("sw_vers", "-productVersion")
    os_build = run("sw_vers", "-buildVersion")
    try:
        hardware = run("sysctl", "-n", "machdep.cpu.brand_string")
        mem_bytes = int(run("sysctl", "-n", "hw.memsize") or 0)
        memory = f"{round(mem_bytes / (1024**3))} GB"
    except Exception:
        hardware, memory = "unknown", "unknown"

    info = {
        "version": version,
        "buildNumber": int(build_number),
        "prerelease": prerelease,
        "builtAt": dt.datetime.now().astimezone().isoformat(timespec="seconds"),
        "host": {
            "os": f"macOS {os_version} ({os_build})",
            "arch": platform.machine(),
            "hardware": f"{hardware}, {memory}",
            "xcode": xcode[0].replace("Xcode ", "") if xcode else "unknown",
            "flutter": flutter[0] if flutter else "unknown",
        },
        "source": {
            "branch": branch,
            "commit": commit,
            "base": base,
            "commits": commits,
            # Last commit that changed application/runtime/build sources; the
            # DMGs and runtime archives in this dist were built from this code.
            "binarySourceCommit": binary_commit,
            "binarySourceSubject": binary_subject,
        },
        "runtime": {
            "runtimeVersion": runtime_manifest.get("runtimeVersion"),
            "dshVersion": runtime_manifest.get("dshVersion"),
            "nodeVersion": runtime_manifest.get("nodeVersion"),
            "archives": runtime_archives,
        },
        "assets": {f"{arch}-{kind}": dmgs[(arch, kind)] for arch in ("arm64", "x64") for kind in ("full", "slim")},
        "insights": (
            {
                "package": str(insights_tar[0].relative_to(dist)),
                "bytes": insights_tar[0].stat().st_size,
                "sha256": sha256(insights_tar[0]),
            }
            if insights_tar
            else None
        ),
        "signing": "ad-hoc signed, not notarized (no Developer ID certificate on the build host)",
    }
    (dist / "BUILD_INFO.json").write_text(json.dumps(info, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")

    tag = f"v{version}"
    release_base = f"https://github.com/BillWGong/dsh-go-mac/releases/download/{tag}"

    def asset_entry(entry: dict) -> dict:
        return {
            "name": entry["name"],
            "url": f"{release_base}/{entry['name']}",
            "size": entry["bytes"],
            "sha256": entry["sha256"],
        }

    manifest = {
        "schema": 1,
        "version": version,
        "tag": tag,
        "title": f"DSH Go Mac v{version} 现已发布",
        "notes": notes_zh,
        "notesByLocale": {"zh": notes_zh, "en": notes_en},
        "publishedAt": info["builtAt"],
        "page": f"https://github.com/BillWGong/dsh-go-mac/releases/tag/{tag}",
        "assets": {
            "macos-arm64": asset_entry(dmgs[("arm64", "full")]),
            "macos-x64": asset_entry(dmgs[("x64", "full")]),
            # Extra keys are ignored by existing clients; slim packages are
            # listed for mirrors and manual downloads.
            "macos-arm64-slim": asset_entry(dmgs[("arm64", "slim")]),
            "macos-x64-slim": asset_entry(dmgs[("x64", "slim")]),
        },
    }
    (dist / "update.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(f"dist_metadata: {version} ({commit[:8]}) -> SHA256SUMS.txt, BUILD_INFO.json, update.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
