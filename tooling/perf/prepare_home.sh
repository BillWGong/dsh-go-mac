#!/usr/bin/env bash
# Prepares an isolated app home (DSH_GO_ISOLATED_HOME) with the runtime
# already installed and onboarding skipped, so the app starts the engine on
# its normal automatic path without touching the user's own data.
#
#   bash tooling/perf/prepare_home.sh <arch> <home-dir> [runtime-archive]
#
# <home-dir> gets runtime/ (extracted), runtime-state.json and
# shared_preferences.json. Re-running resets only those files.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
arch="${1:?usage: prepare_home.sh <arm64|x64> <home-dir> [archive]}"
home="${2:?usage: prepare_home.sh <arm64|x64> <home-dir> [archive]}"
archive="${3:-$ROOT/app/assets/runtime-macos/runtime-${arch}.tar.xz}"
manifest="$ROOT/app/assets/runtime-macos/manifest.json"

[[ -f "$archive" ]] || { echo "missing runtime archive: $archive" >&2; exit 1; }
mkdir -p "$home"
if [[ -d "$home/runtime" && "${KEEP_RUNTIME:-0}" == 1 ]]; then
  echo "keeping existing runtime in $home/runtime"
else
  rm -rf "$home/runtime"
  tar -xf "$archive" -C "$home"
fi
[[ -x "$home/runtime/node/bin/node" ]] || { echo "runtime archive had no runtime/node/bin/node" >&2; exit 1; }

python3 - "$manifest" "$home" "$arch" <<'PY'
import json, os, sys
manifest_path, home, arch = sys.argv[1:4]
manifest = json.load(open(manifest_path, encoding="utf-8"))
state = {
    "installedVersion": manifest["runtimeVersion"],
    "dshVersion": manifest["dshVersion"],
    "nodeVersion": manifest["nodeVersion"],
    "safeState": "off",
    "safeReason": None,
    "strikes": 0,
    "autoSafe": True,
    "mode": "normal",
    "managedSkillGeneration": 0,
}
with open(os.path.join(home, "runtime-state.json"), "w", encoding="utf-8") as f:
    json.dump(state, f, indent=2)
prefs = {
    "flutter.onboarding_welcome_seen": True,
    "flutter.onboarding_official_channels_seen": True,
    "flutter.onboarding_key_skipped": True,
    "flutter.newyear_2027_shown": True,
    "flutter.mac.official_dsh": False,
}
with open(os.path.join(home, "shared_preferences.json"), "w", encoding="utf-8") as f:
    json.dump(prefs, f, indent=2)
print(f"prepared {home}: runtime {manifest['runtimeVersion']} ({arch}, dsh {manifest['dshVersion']})")
PY
