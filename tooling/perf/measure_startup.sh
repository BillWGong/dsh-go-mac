#!/usr/bin/env bash
# Measures launch -> engine HTTP readiness, idle CPU, memory, quit time and
# leftover processes for DSH Go Mac in an isolated home.
#
#   bash tooling/perf/measure_startup.sh <app-binary> <isolated-home> <label> [runs] [idle-seconds]
#
# idles for 45 s before sampling CPU/RSS (pass 0 to skip the idle window for a
# quick startup-only run). Every run prints one machine-readable line.
set -uo pipefail

APP="$1"
HOME_DIR="$2"
LABEL="$3"
RUNS="${4:-3}"
IDLE="${5:-45}"
mkdir -p "$HOME_DIR"

now() { python3 -c 'import time; print(f"{time.time():.3f}")'; }

wait_for_exit() {
  local pid="$1" limit="$2" start="$3"
  while kill -0 "$pid" 2>/dev/null; do
    local t
    t="$(now)"
    if python3 -c "import sys; sys.exit(0 if float('$t') - float('$start') > $limit else 1)"; then
      return 1
    fi
    sleep 0.1
  done
  return 0
}

for i in $(seq 1 "$RUNS"); do
  # Clean leftover processes from a previous run of this isolated home.
  pkill -f "$HOME_DIR/runtime" 2>/dev/null || true
  sleep 1
  rm -f "$HOME_DIR/run.log"
  t0="$(now)"
  DSH_GO_ISOLATED_HOME="$HOME_DIR" "$APP" >"$HOME_DIR/run.log" 2>&1 &
  app_pid=$!
  node_pid=""
  node_at=""
  bridge_at=""
  while true; do
    if [[ -z "$node_pid" ]]; then
      node_pid="$(pgrep -f "$HOME_DIR/runtime/node/bin/node" | head -1 || true)"
      [[ -n "$node_pid" ]] && node_at="$(now)"
    fi
    if [[ -n "$node_pid" && -z "$bridge_at" ]]; then
      port="$(lsof -nP -a -p "$node_pid" -iTCP -sTCP:LISTEN 2>/dev/null | awk 'NR==2 {sub(/.*:/, "", $9); print $9}')"
      # Any HTTP answer (even 401 without the session token) proves the
      # engine's HTTP server is accepting connections.
      if [[ -n "$port" ]] && ! /usr/bin/curl -s -m 1 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/" 2>/dev/null | grep -q '^000$'; then
        bridge_at="$(now)"
      fi
    fi
    [[ -n "$bridge_at" ]] && break
    t="$(now)"
    if python3 -c "import sys; sys.exit(0 if float('$t') - float('$t0') > 180 else 1)"; then break; fi
    sleep 0.1
  done
  [[ -z "$bridge_at" ]] && bridge_at=""
  cpu0=""; cpu1=""; n_cpu0=""; n_cpu1=""; app_rss=""; node_rss=""
  if [[ "$IDLE" != 0 ]]; then
    sleep "$IDLE"
    cpu0="$(ps -o cputime= -p "$app_pid" 2>/dev/null | tr -d ' ' || true)"
    [[ -n "$node_pid" ]] && n_cpu0="$(ps -o cputime= -p "$node_pid" 2>/dev/null | tr -d ' ' || true)"
    app_rss="$(ps -o rss= -p "$app_pid" 2>/dev/null | tr -d ' ' || true)"
    [[ -n "$node_pid" ]] && node_rss="$(ps -o rss= -p "$node_pid" 2>/dev/null | tr -d ' ' || true)"
    sleep 10
    cpu1="$(ps -o cputime= -p "$app_pid" 2>/dev/null | tr -d ' ' || true)"
    [[ -n "$node_pid" ]] && n_cpu1="$(ps -o cputime= -p "$node_pid" 2>/dev/null | tr -d ' ' || true)"
  fi

  q0="$(now)"
  /tmp/quitapp "$app_pid" >/dev/null 2>&1 || /tmp/dsh-perf/quitapp "$app_pid" >/dev/null 2>&1 || kill -TERM "$app_pid" 2>/dev/null || true
  wait_for_exit "$app_pid" 30 "$q0" || true
  q1="$(now)"
  [[ -n "$node_pid" ]] && wait_for_exit "$node_pid" 10 "$q0" || true
  leftover="$(pgrep -f "$HOME_DIR/runtime/node/bin/node" | wc -l | tr -d ' ')"
  python3 - "$i" "$t0" "$node_at" "$bridge_at" "$q0" "$q1" "$app_pid" "$node_pid" "$cpu0" "$cpu1" "$n_cpu0" "$n_cpu1" "$app_rss" "$node_rss" "$leftover" "$LABEL" <<'PY'
import sys

def cputime(text):
    text = text.strip()
    if not text:
        return None
    parts = text.split(':')
    try:
        if len(parts) == 2:
            return int(parts[0]) * 60 + float(parts[1])
        if len(parts) == 3:
            return int(parts[0]) * 3600 + int(parts[1]) * 60 + float(parts[2])
    except ValueError:
        return None
    return None

(run, t0, node_at, bridge_at, q0, q1, app_pid, node_pid, cpu0, cpu1, n0, n1, app_rss, node_rss, leftover, label) = sys.argv[1:17]
t0 = float(t0)
node_s = f"{float(node_at) - t0:.2f}" if node_at else "n/a"
bridge_s = f"{float(bridge_at) - t0:.2f}" if bridge_at else "timeout"
quit_s = f"{float(q1) - float(q0):.2f}"
a0, a1 = cputime(cpu0), cputime(cpu1)
n0v, n1v = cputime(n0), cputime(n1)
app_cpu = f"{(a1 - a0) * 10:.2f}%" if a0 is not None and a1 is not None else "n/a"
node_cpu = f"{(n1v - n0v) * 10:.2f}%" if n0v is not None and n1v is not None else "n/a"
app_mb = f"{int(app_rss) / 1024:.0f}" if app_rss.strip() else "n/a"
node_mb = f"{int(node_rss) / 1024:.0f}" if node_rss.strip() else "n/a"
print(f"label={label} run={run} node_spawn_s={node_s} bridge_ready_s={bridge_s} quit_s={quit_s} "
      f"idle_app_cpu={app_cpu} idle_node_cpu={node_cpu} app_rss_mb={app_mb} node_rss_mb={node_mb} leftover={leftover}")
PY
done
