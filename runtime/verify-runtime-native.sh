#!/usr/bin/env bash
# Verifies that a macOS runtime archive (or an extracted runtime directory)
# really loads and runs its native modules with its own Node.
#
#   bash runtime/verify-runtime-native.sh arm64
#   bash runtime/verify-runtime-native.sh x64 app/assets/runtime-macos/runtime-x64.tar.xz
#   bash runtime/verify-runtime-native.sh x64 /path/to/extracted/runtime
#
# The target architecture must be executable on this host: arm64 natively on
# Apple Silicon, x64 natively on Intel or through Rosetta 2 on Apple Silicon.
# Without Rosetta the x64 check reports SKIP (exit 0) so CI on a runner without
# Rosetta is not a false failure; pass --require to turn that into an error.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

require=0
args=()
for arg in "$@"; do
  case "$arg" in
    --require) require=1 ;;
    *) args+=("$arg") ;;
  esac
done
arch="${args[0]:-}"
source="${args[1]:-$ROOT/app/assets/runtime-macos/runtime-${arch}.tar.xz}"

case "$arch" in
  arm64 | x64) ;;
  *) echo "usage: verify-runtime-native.sh <arm64|x64> [archive|runtime-dir]" >&2; exit 2 ;;
esac

host="$(uname -m)"
case "$host" in
  arm64 | aarch64) host=arm64 ;;
  x86_64 | x86-64) host=x64 ;;
esac
prefix=()
if [[ "$arch" != "$host" ]]; then
  if [[ "$arch" == x64 && "$host" == arm64 ]]; then
    if ! /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
      echo "SKIP native runtime check for $arch: Rosetta 2 is not available on this host"
      ((require)) && exit 1
      exit 0
    fi
    prefix=(/usr/bin/arch -x86_64)
  else
    echo "SKIP native runtime check for $arch on $host: cannot execute that architecture here"
    ((require)) && exit 1
    exit 0
  fi
fi

cleanup=""
if [[ -d "$source" ]]; then
  runtime="$source"
  [[ -d "$runtime/runtime" && -x "$runtime/runtime/node/bin/node" ]] && runtime="$runtime/runtime"
elif [[ -f "$source" ]]; then
  work="$(mktemp -d "${TMPDIR:-/tmp}/dsh-verify-native.XXXXXX")"
  cleanup="$work"
  tar -xf "$source" -C "$work"
  runtime="$work/runtime"
else
  echo "verify-runtime-native: missing $source (build the runtime first)" >&2
  exit 2
fi

status=0
# bash 3.2 treats an empty array expansion as unbound under set -u.
# shellcheck disable=SC2068
${prefix[@]+"${prefix[@]}"} "$runtime/node/bin/node" "$HERE/verify-runtime-native.mjs" "$runtime" || status=$?
if [[ -n "$cleanup" ]]; then rm -rf "$cleanup"; fi
exit "$status"
