# DSH Insights deployment package

Built from the repository source by `services/insights/scripts/package.mjs`
(`npm run package` after `npm run build` and `npm run dashboard:build`).
Nothing in this package talks to production; it only contains the built files
and instructions.

## Package layout

```
app/server.mjs                     bundled API server (Node >= 22, built-ins only)
dashboard/index.html, assets/*     static dashboard (Vite production build)
deploy/backup.sh                   SQLite online backup + retention script
deploy/dsh-insights.service        systemd unit (standard host layout)
deploy/nginx.dshgomac.lz-s.cn.conf nginx vhost (API proxy + static dashboard)
deploy/INSTALL.md                  this file
licenses/*.txt                     React / React DOM / Scheduler licenses
VERSION.json                       version, commit, schema, privacy version, file hashes
SHA256SUMS                         sha256 of every other file (sorted by path)
```

Target host layout (matches `deploy/dsh-insights.service` and nginx config):

```
/opt/dsh-insights/app/server.mjs
/opt/dsh-insights/dashboard/...
/opt/dsh-insights/backup.sh
/opt/dsh-insights/node/bin/node          existing Node >= 22 runtime
/var/lib/dsh-insights/insights.db        SQLite database (0600)
/etc/dsh-insights/env                    INSIGHTS_ADMIN_PASSWORD_HASH, INSIGHTS_DB, ...
/var/backups/dsh-insights/               backups (0600, sensitive)
```

## Agent API upgrade

Insights 1.1.0 uses SQLite migration 4 (three additive API tables). Wire schema remains 1. Build independently on Node 24 with `npm ci && npm --prefix dashboard ci && npm run release`. The server bundle needs no npm packages at runtime. Existing login and database settings are reused. Optional variables in the systemd environment file are INSIGHTS_API_KEY_PEPPER (keep stable and private), INSIGHTS_API_DEFAULT_RATE_LIMIT (30), INSIGHTS_API_KEY_DEFAULT_TTL_DAYS (90), INSIGHTS_API_KEY_MAX_TTL_DAYS (730) and INSIGHTS_API_INVALID_AUTH_LIMIT (60). No new required secrets.

Run deploy/upgrade.sh as root with a verified archive argument on the standard systemd layout. The database must be the live database at the documented path. The script briefly stops the service, backs up the code and database in a private rollback directory, then verifies local health and anonymous denial. Failure after stopping restores the application, retaining the additive database migration and subsequent data. Protect backups and expire them manually. Existing nginx and env files stay unchanged. Verify public TLS and authenticated access separately. Only trust forwarded addresses from configured edge proxies.

After login create one scoped key per Agent under API Keys. Send it only in the Authorization Bearer header over HTTPS. GET /api/v1/agent/context?mode=compact&days=30 returns authorized aggregates. See /dashboard/openapi.yaml for all endpoints. Audit details expire after 30 days or 10000 rows on cleanup.

## 1. Verify the package

```sh
cd dsh-insights-<version>            # extracted from the tarball
sha256sum -c SHA256SUMS              # macOS: shasum -a 256 -c SHA256SUMS
python3 -m json.tool VERSION.json | head
```

`VERSION.json` records the source commit, `schema`, `privacyVersion`, and the
size + sha256 of every file. Rebuild with `SOURCE_DATE_EPOCH=<seconds>` to get
byte-identical output for the same commit.

## 2. First install (no previous DSH Insights on the host)

```sh
install -d -m 0755 /opt/dsh-insights/app /opt/dsh-insights/dashboard /opt/dsh-insights/licenses
install -d -m 0700 -o root -g root /var/lib/dsh-insights /var/backups/dsh-insights
install -m 0644 app/server.mjs /opt/dsh-insights/app/server.mjs
cp -R dashboard/. /opt/dsh-insights/dashboard/
cp -R licenses /opt/dsh-insights/licenses/
install -m 0755 deploy/backup.sh /opt/dsh-insights/backup.sh
install -m 0644 VERSION.json SHA256SUMS /opt/dsh-insights/
install -m 0644 deploy/dsh-insights.service /etc/systemd/system/dsh-insights.service

# /etc/dsh-insights/env (0600): secrets never live in the package.
install -d -m 0700 /etc/dsh-insights
cat > /etc/dsh-insights/env <<'EOF'
INSIGHTS_HOST=127.0.0.1
INSIGHTS_PORT=8787
INSIGHTS_DB=/var/lib/dsh-insights/insights.db
INSIGHTS_ADMIN_USER=admin
INSIGHTS_ADMIN_PASSWORD_HASH=scrypt$...   # node /opt/dsh-insights/app/server.mjs --hash-password
INSIGHTS_RETENTION_DAYS=400
INSIGHTS_GEO_MIN_SAMPLE=5
EOF
chmod 600 /etc/dsh-insights/env

systemctl daemon-reload
systemctl enable --now dsh-insights.service
curl -fsS http://127.0.0.1:8787/api/insights/v1/health
```

Install `deploy/nginx.dshgomac.lz-s.cn.conf` into the nginx vhost directory
and reload nginx. The config only exposes `/api/` (proxied to 127.0.0.1:8787)
and `/dashboard/` (static files); everything else returns 404.

## 3. Migration from an existing v2.4.0 host (schema 3)

The server applies additive SQLite schema migrations at startup and keeps
accepting older client payloads (schema 1 without the new fields). New fields
from v2.4.1-rc.3 are additive: stability names `system_quit`,
`error_runtime_install`, `error_engine_process`, `error_bridge`,
`error_model_request`, `error_dart`, `error_native`, and `diag_*` diagnostic
codes in `stability` events. Nothing is renamed or removed.

Legacy `ops/insights/*.pyz` bundles live only on the `origin/ops/*` branches
and were built for the v2.4.0 production host; they are intentionally not
merged into this package. Before switching, compare the live host with this
package:

```sh
# On the host: record what is deployed now.
sha256sum /opt/dsh-insights/app/server.mjs
python3 -m zipfile -l /path/to/old-insights.pyz    # if a .pyz was used
```

If the live host was modified by `ops/insights-240-repair` or
`ops/insights-schema3-240`, reconcile the database first (those tools only
touch schema-3 aggregates and the legacy static manifest; see the branch
README) and confirm `/api/insights/v1/health` reports schema 3 before migration or the schema this package
expects (`VERSION.json.schema`).

Migration steps (short interruption):

```sh
# 1. Backup first (online, safe while the old service runs).
INSIGHTS_DB=/var/lib/dsh-insights/insights.db \
INSIGHTS_BACKUP_DIR=/var/backups/dsh-insights /opt/dsh-insights/backup.sh

# 2. Stage the new files next to the live ones.
install -m 0644 app/server.mjs /opt/dsh-insights/app/server.mjs.new
cp -R dashboard /opt/dsh-insights/dashboard.new

# 3. Switch with a rollback copy of the previous version.
systemctl stop dsh-insights
mv /opt/dsh-insights/app/server.mjs /opt/dsh-insights/app/server.prev.mjs
mv /opt/dsh-insights/app/server.mjs.new /opt/dsh-insights/app/server.mjs
mv /opt/dsh-insights/dashboard /opt/dsh-insights/dashboard.prev
mv /opt/dsh-insights/dashboard.new /opt/dsh-insights/dashboard
cp VERSION.json SHA256SUMS /opt/dsh-insights/
systemctl start dsh-insights

# 4. Verify.
curl -fsS http://127.0.0.1:8787/api/insights/v1/health
curl -fsS http://127.0.0.1:8787/api/insights/v1/meta
curl -fsS -o /dev/null -w '%{http_code}\n' https://dshgomac.lz-s.cn/dashboard/
```

If the health check fails or the dashboard shows wrong numbers, roll back
immediately (section 5). The first startup on an older database takes a
backup-in-place copy under `/var/backups/dsh-insights`; treat those files as
sensitive.

## 4. Backup and restore

`deploy/backup.sh` uses the SQLite online backup API, gzips the copy, keeps 14
days by default and is safe while the service runs:

```cron
15 3 * * * /opt/dsh-insights/backup.sh >> /var/log/dsh-insights-backup.log 2>&1
```

Restore (service stopped, no `-wal`/`-shm` left behind):

```sh
systemctl stop dsh-insights
rm -f /var/lib/dsh-insights/insights.db-wal /var/lib/dsh-insights/insights.db-shm
gunzip -c /var/backups/dsh-insights/insights-<stamp>.db.gz > /var/lib/dsh-insights/insights.db
chmod 600 /var/lib/dsh-insights/insights.db
systemctl start dsh-insights
curl -fsS http://127.0.0.1:8787/api/insights/v1/health
```

Backups contain the same aggregate data as the live database: apply the same
retention and access rules.

## 5. Rollback

```sh
systemctl stop dsh-insights
mv /opt/dsh-insights/app/server.prev.mjs /opt/dsh-insights/app/server.mjs
rm -rf /opt/dsh-insights/dashboard && mv /opt/dsh-insights/dashboard.prev /opt/dsh-insights/dashboard
# If the new server already migrated the database and the old server cannot
# read it, restore the backup taken in step 1 of the migration:
#   rm -f /var/lib/dsh-insights/insights.db-wal /var/lib/dsh-insights/insights.db-shm
#   gunzip -c /var/backups/dsh-insights/insights-<stamp>.db.gz > /var/lib/dsh-insights/insights.db
systemctl start dsh-insights
curl -fsS http://127.0.0.1:8787/api/insights/v1/health
```

Keep the backup and `server.prev.mjs`/`dashboard.prev` until the new version
has run cleanly for a full retention cycle.

## 6. Local rehearsal (no production involved)

`services/insights/scripts/rehearse.mjs` starts the packaged `app/server.mjs`
against a temporary SQLite database on 127.0.0.1, ingests synthetic old-client
and new-client batches, checks dedup, cross-day counts, small-sample privacy,
consent deletion, retention rejection, dashboard login/analytics, and performs
a real backup + restore into a second server instance.
