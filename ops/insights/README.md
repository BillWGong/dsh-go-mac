# DSH Insights migration utility

Maintenance bundle for the standard systemd layout in services/insights/deploy.
Built from DSH Go Mac v2.4.0. The dashboard labels the existing ratio as
upgraded installs divided by detected installs. When no installs have reported
detection the cell is blank (—). Counts at each stage are independent.

Review upgrade.py and verify the bundle digest before running. Run as root on
the host with Python 3.11, systemd, and the existing service's Node runtime.
Running without --apply only checks and rehearses on a private SQLite copy.
With --apply, expect a short interruption of DSH Insights. The tool keeps the
old database and application in a private subdirectory of /var/backups/dsh-insights.
Treat snapshots as sensitive and apply the same retention and deletion policies
as the production database. No credentials or telemetry are sent by the tool.
It does not update Nginx, mirrors, clients or unrelated services.

The live database is migrated by the packaged upstream server at startup.
Before that, the tool verifies a migration on a snapshot and both clients'
payloads on an isolated in-memory store. If startup verification fails, the
tool attempts to restore the previous version. It refuses to overwrite a
database with changed original-column data. In that case reconcile the two
snapshots before a manual rollback. Dashboard installation follows backend
validation, so a dashboard error does not revert a healthy backend. Existing
asset URLs are retained for open tabs.

To reproduce with Node 24, npm 11 and Python 3.11+ from the repository root:

```sh
(cd services/insights && npm ci --ignore-scripts && npm test && npm run build)
(cd services/insights/dashboard && npm ci --ignore-scripts && npm run build)
python3 ops/insights/pack.py services/insights
```

The zipapp contains the source of the runner, the built ESM server, the static
dashboard and runtime dependency notices. Inspect with python3 -m zipfile -l.
