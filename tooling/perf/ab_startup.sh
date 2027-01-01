#!/usr/bin/env bash
# Interleaved A/B startup benchmark between two app binaries that share one
# prepared isolated home (same installed runtime). Alternating A, B, A, B...
# spreads machine load evenly across both builds, which matters on a busy
# machine. Every run prints one machine-readable line (see measure_startup.sh).
#
#   bash tooling/perf/ab_startup.sh <app-a> <app-b> <home> <label-a> <label-b> [rounds] [idle-seconds]
set -uo pipefail

A="$1"
B="$2"
HOME_DIR="$3"
LA="$4"
LB="$5"
ROUNDS="${6:-5}"
IDLE="${7:-30}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "# host load before: $(uptime)"
for i in $(seq 1 "$ROUNDS"); do
  bash "$DIR/measure_startup.sh" "$A" "$HOME_DIR" "$LA" 1 "$IDLE"
  bash "$DIR/measure_startup.sh" "$B" "$HOME_DIR" "$LB" 1 "$IDLE"
done
echo "# host load after: $(uptime)"
