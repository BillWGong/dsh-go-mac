#!/usr/bin/env bash
# Backup the DSH Insights SQLite database with the SQLite online backup API.
# Install on the server at /opt/dsh-insights/backup.sh and run from cron:
#   15 3 * * * /opt/dsh-insights/backup.sh >> /var/log/dsh-insights-backup.log 2>&1
set -euo pipefail

SRC="${INSIGHTS_DB:-/var/lib/dsh-insights/insights.db}"
DEST_DIR="${INSIGHTS_BACKUP_DIR:-/var/backups/dsh-insights}"
KEEP_DAYS="${INSIGHTS_BACKUP_KEEP_DAYS:-14}"

umask 077
[[ -s "$SRC" ]] || { echo "Missing database" >&2; exit 1; }
mkdir -p "$DEST_DIR"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
target="$DEST_DIR/insights-$stamp.db"
[[ ! -e "$target" && ! -e "$target.gz" ]] || exit 1
if command -v python3 >/dev/null; then
  python3 - "$SRC" "$target" <<'PYTHON'
import sqlite3, sys, pathlib
with sqlite3.connect(pathlib.Path(sys.argv[1]).resolve().as_uri() + '?mode=ro', uri=True) as src, sqlite3.connect(sys.argv[2]) as out:
    src.backup(out)
    if out.execute('PRAGMA quick_check').fetchall() != [('ok',)]:
        raise SystemExit('Backup validation failed')
PYTHON
else
  sqlite3 -readonly "$SRC" ".backup '$target'"
fi
gzip -f "$target"
find "$DEST_DIR" -name 'insights-*.db.gz' -mtime "+$KEEP_DAYS" -delete
echo "[dsh-insights] backup written: $target.gz"

# Restore:
#   systemctl stop dsh-insights
#   gunzip -c /var/backups/dsh-insights/insights-<stamp>.db.gz > /var/lib/dsh-insights/insights.db
#   chmod 600 /var/lib/dsh-insights/insights.db   # remove -wal/-shm next to it
#   systemctl start dsh-insights
