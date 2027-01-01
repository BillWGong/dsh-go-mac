#!/usr/bin/env bash
# Verifies a built DSH Go Mac DMG: image integrity, mount/unmount, bundle
# identity/version/build, single-architecture Mach-O files, runtime manifest
# and archive integrity, code signature and SHA-256.
#
#   bash tooling/verify/verify_dmg.sh <path/to/dmg> <arm64|x64> [expected-version]
#
# expected-version defaults to the version in app/pubspec.yaml (without +build).
# Exit 0 only when every check passes; prints one "check: value" line each.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
dmg="${1:?usage: verify_dmg.sh <dmg> <arm64|x64> [expected-version]}"
arch="${2:?usage: verify_dmg.sh <dmg> <arm64|x64> [expected-version]}"
full="$(grep -m1 '^version:' "$ROOT/app/pubspec.yaml" | awk '{print $2}')"
want_user="${full%%+*}"
expected="${3:-$want_user}"
want_short="${expected%%-*}"
want_build="${full##*+}"
case "$arch" in
  arm64) expect_arch=arm64 ;;
  x64) expect_arch=x86_64 ;;
  *) echo "verify_dmg: arch must be arm64 or x64" >&2; exit 2 ;;
esac

fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok: $*"; }

[[ -f "$dmg" ]] || fail "missing dmg: $dmg"
hdiutil verify "$dmg" >/dev/null || fail "hdiutil verify failed"
ok "hdiutil verify"

mountpoint="$(mktemp -d /tmp/dsh-verify-XXXXXX)"
cleanup() {
  if [[ -n "${mountpoint:-}" ]]; then
    hdiutil detach "$mountpoint" -quiet >/dev/null 2>&1 || true
    rmdir "$mountpoint" 2>/dev/null || true
  fi
}
trap cleanup EXIT
hdiutil attach "$dmg" -nobrowse -readonly -mountpoint "$mountpoint" >/dev/null || fail "hdiutil attach failed"
[[ -d "$mountpoint/DSH Go Mac.app" ]] || fail "app bundle missing at mount point"

app="$mountpoint/DSH Go Mac.app"
[[ -d "$app" ]] || fail "app bundle missing in DMG"
ok "mount: $mountpoint"

plist="$app/Contents/Info.plist"
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$plist"; }
bundle_id="$(pb CFBundleIdentifier)"
bundle_short="$(pb CFBundleShortVersionString)"
bundle_build="$(pb CFBundleVersion)"
bundle_user="$(pb DSHUserVersion 2>/dev/null || true)"
[[ "$bundle_id" == "io.github.billwgong.dshgomac" ]] || fail "bundle id $bundle_id"
[[ "$bundle_short" == "$want_short" ]] || fail "CFBundleShortVersionString=$bundle_short want $want_short"
[[ "$bundle_build" == "$want_build" ]] || fail "CFBundleVersion=$bundle_build want $want_build"
[[ "$bundle_user" == "$expected" ]] || fail "DSHUserVersion=$bundle_user want $expected"
ok "bundle: $bundle_id $bundle_user (short $bundle_short, build $bundle_build)"

# Every Mach-O must be the target architecture only.
count=0
bad=0
while IFS= read -r -d '' bin; do
  if file -b "$bin" | grep -q 'Mach-O'; then
    count=$((count + 1))
    archs="$(lipo -archs "$bin" 2>/dev/null || true)"
    if [[ "$archs" != "$expect_arch" ]]; then
      echo "bad arch: $bin [$archs]" >&2
      bad=1
    fi
  fi
done < <(find "$app" -type f -print0)
[[ "$count" -gt 0 && "$bad" == 0 ]] || fail "architecture check failed ($count Mach-O files)"
ok "architecture: $count Mach-O files, all $expect_arch"

codesign --verify --deep --strict "$app" || fail "codesign verify failed"
ok "codesign: valid (ad-hoc unless Developer ID signed)"

rt="$app/Contents/Frameworks/App.framework/Resources/flutter_assets/assets/runtime-macos"
[[ -f "$rt/manifest.json" ]] || fail "runtime manifest missing"
manifest_abi="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("abi",""))' "$rt/manifest.json")"
manifest_arch="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("archive",""))' "$rt/manifest.json")"
manifest_sha="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("archiveSha256",""))' "$rt/manifest.json")"
manifest_ver="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("runtimeVersion",""))' "$rt/manifest.json")"
manifest_dsh="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("dshVersion",""))' "$rt/manifest.json")"
[[ "$manifest_abi" == "$arch" ]] || fail "runtime manifest abi=$manifest_abi want $arch"
ok "runtime manifest: $manifest_ver / $manifest_abi / dsh $manifest_dsh"

if [[ "$(basename "$dmg")" == *-slim.dmg ]]; then
  if [[ -n "$(ls "$rt"/runtime-*.tar.* 2>/dev/null || true)" ]]; then
    fail "slim dmg still bundles a runtime archive"
  fi
  ok "slim: no bundled runtime archive"
else
  archive_name="$(basename "$manifest_arch")"
  [[ -f "$rt/$archive_name" ]] || fail "bundled runtime archive missing: $archive_name"
  actual_sha="$(shasum -a 256 "$rt/$archive_name" | awk '{print $1}')"
  [[ "$actual_sha" == "$manifest_sha" ]] || fail "runtime archive sha256 mismatch"
  xz -t "$rt/$archive_name" || fail "runtime archive is not a valid xz stream"
  ok "runtime archive: $archive_name sha256 matches manifest"
fi

dmg_sha="$(shasum -a 256 "$dmg" | awk '{print $1}')"
dmg_bytes="$(stat -f %z "$dmg")"
ok "sha256: $dmg_sha ($dmg_bytes bytes)"
echo "VERIFIED: $(basename "$dmg")"
