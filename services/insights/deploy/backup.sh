#!/usr/bin/env bash
# Backup the DSH Insights SQLite database with the SQLite online backup API.
# Install on the server at /opt/dsh-insights/backup.sh and run from cron:
#   15 3 * * * /opt/dsh-insights/backup.sh >> /var/log/dsh-insights-backup.log 2>&1
set -euo pipefail

SRC="${INSIGHTS_DB:-/var/lib/dsh-insights/insights.db}"
DEST_DIR="${INSIGHTS_BACKUP_DIR:-/var/backups/dsh-insights}"
KEEP_DAYS="${INSIGHTS_BACKUP_KEEP_DAYS:-14}"

mkdir -p "$DEST_DIR"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
target="$DEST_DIR/insights-$stamp.db"
sqlite3 "$SRC" ".backup '$target'"
gzip -f "$target"
find "$DEST_DIR" -name 'insights-*.db.gz' -mtime "+$KEEP_DAYS" -delete
echo "[dsh-insights] backup written: $target.gz"

# Restore:
#   systemctl stop dsh-insights
#   gunzip -c /var/backups/dsh-insights/insights-<stamp>.db.gz > /var/lib/dsh-insights/insights.db
#   chmod 600 /var/lib/dsh-insights/insights.db   # remove -wal/-shm next to it
#   systemctl start dsh-insights
