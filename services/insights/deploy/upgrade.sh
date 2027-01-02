#!/usr/bin/env bash
# Existing single-node Insights installations only. Run after verifying both downloads.
set -Eeuo pipefail
umask 077
root=/opt/dsh-insights
unit=dsh-insights.service
base=http://127.0.0.1:8787
db=/var/lib/dsh-insights/insights.db
pkg=$(realpath "${1:?pass the verified deployment archive}")
[[ $EUID == 0 ]] || { echo 'Root required'; exit 1; }
exec 9>/run/dsh-insights-upgrade.lock
flock -n 9
cd "$root"
[[ -s app/server.mjs && -f dashboard/index.html && -s "$db" && ! -L dashboard && ! -L app && ! -L app/server.mjs ]]
systemctl is-active --quiet "$unit"
pid=$(systemctl show "$unit" -p MainPID --value)
python3 - "$pid" "$db" <<'PY'
import sys,os,pathlib
proc=pathlib.Path('/proc')/sys.argv[1]
args=(proc/'cmdline').read_bytes().split(b'\0')
if b'/opt/dsh-insights/app/server.mjs' not in args:
    sys.exit('Unexpected service entry point. Stopped before upgrade.')
files={os.path.realpath(f) for f in (proc/'fd').iterdir()}
if os.path.realpath(sys.argv[2]) not in files:
    sys.exit('Live database path mismatch. Stopped before upgrade.')
PY
health() { curl --noproxy '*' -fsS --max-time 4 "$base/api/insights/v1/health"; }
health | python3 -c 'import json,sys; d=json.load(sys.stdin);sys.exit(0 if d.get("ok") and d.get("schema") in (3,4) else 1)'
node/bin/node -e "require('node:sqlite')"
stage=$(mktemp -d "$root/.upgrade.XXXXXXXX")
backup=$(mktemp -d "$root/.rollback.XXXXXXXX")
echo "Backup: $backup"
trap 'rm -rf -- "$stage"' EXIT
tar --no-same-owner -xzf "$pkg" -C "$stage"
(cd "$stage"; sha256sum --quiet -c SHA256SUMS)
node/bin/node --check "$stage/app/server.mjs"
test -s "$stage/dashboard/openapi.yaml"
chmod -R u=rwX,go=rX "$stage/dashboard"
chmod 644 "$stage/app/server.mjs"
cp -a app/server.mjs "$backup/server.mjs"
cp -a dashboard "$backup/dashboard"
for f in VERSION.json SHA256SUMS backup.sh licenses; do
  if [[ -e "$f" ]]; then cp -a "$f" "$backup/"; fi
done
rollback() {
  trap - ERR INT TERM
  set +e
  echo "Upgrade failed. Restoring application from $backup" >&2
  systemctl stop "$unit"
  cp -a "$backup/server.mjs" app/server.mjs
  if [[ -d "$backup/previous-ui" ]]; then
    if [[ -d dashboard ]]; then mv dashboard "$backup/failed-ui"; fi
    mv "$backup/previous-ui" dashboard
  fi
  for f in VERSION.json SHA256SUMS backup.sh licenses; do
    if [[ -e "$f" ]]; then mv "$f" "$backup/new-$f"; fi
    if [[ -e "$backup/$f" ]]; then cp -a "$backup/$f" .; fi
  done
  systemctl start "$unit"
  sleep 2
  health || echo "Manual recovery required. Backup: $backup" >&2
  exit 1
}
trap rollback ERR INT TERM
systemctl stop "$unit"
INSIGHTS_DB="$db" INSIGHTS_BACKUP_DIR="$backup" bash "$stage/deploy/backup.sh"
mv "$stage/app/server.mjs" app/server.mjs
mv dashboard "$backup/previous-ui"
mv "$stage/dashboard" dashboard
cp "$stage"/{VERSION.json,SHA256SUMS} .
install -m 755 "$stage/deploy/backup.sh" backup.sh
mkdir -p licenses
cp -R "$stage/licenses/." licenses/
systemctl start "$unit"
for i in {1..20}; do
  if health >/dev/null 2>&1; then break; fi
  sleep 1
done
health | python3 -c 'import json,sys;d=json.load(sys.stdin);sys.exit(0 if d.get("ok") and d.get("schema")==4 and d.get("version")=="1.1.0" else 1)'
code=$(curl --noproxy '*' --max-time 5 -sS -o /dev/null -w '%{http_code}' "$base/api/v1/agent/context")
test "$code" = 401
systemctl is-active --quiet "$unit"
trap - ERR INT TERM
echo "Insights 1.1.0 ready. Schema 4, anonymous access rejected. Backup: $backup"
