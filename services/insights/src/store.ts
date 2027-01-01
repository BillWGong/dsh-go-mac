import { mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { constantTimeEqual, sha256Hex } from './auth.ts';
import type { WireBatch } from './types.ts';

export class TokenMismatchError extends Error {}

interface Migration {
  version: number;
  sql: string;
}

const MIGRATIONS: Migration[] = [
  {
    version: 1,
    sql: `
      CREATE TABLE IF NOT EXISTS installs (
        install_id TEXT PRIMARY KEY,
        delete_token_hash TEXT NOT NULL,
        first_day TEXT NOT NULL,
        first_version TEXT,
        last_version TEXT,
        country TEXT NOT NULL DEFAULT 'ZZ',
        privacy_version TEXT,
        created_at INTEGER NOT NULL,
        last_seen_at INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS daily_active (
        day TEXT NOT NULL,
        install_id TEXT NOT NULL,
        version TEXT NOT NULL,
        macos TEXT NOT NULL,
        arch TEXT NOT NULL,
        country TEXT NOT NULL DEFAULT 'ZZ',
        first_seen_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (day, install_id)
      );

      CREATE TABLE IF NOT EXISTS events (
        install_id TEXT NOT NULL,
        event_key TEXT NOT NULL,
        day TEXT NOT NULL,
        type TEXT NOT NULL,
        name TEXT NOT NULL,
        version TEXT NOT NULL DEFAULT '',
        count INTEGER NOT NULL DEFAULT 1,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (install_id, event_key)
      );

      CREATE TABLE IF NOT EXISTS ingest_daily (
        day TEXT PRIMARY KEY,
        batches INTEGER NOT NULL DEFAULT 0,
        events INTEGER NOT NULL DEFAULT 0,
        rejected INTEGER NOT NULL DEFAULT 0,
        last_batch_at INTEGER
      );

      CREATE TABLE IF NOT EXISTS meta (
        key TEXT PRIMARY KEY,
        value TEXT NOT NULL
      );

      CREATE TABLE IF NOT EXISTS admin_sessions (
        token_hash TEXT PRIMARY KEY,
        username TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL
      );

      CREATE INDEX IF NOT EXISTS idx_daily_active_day ON daily_active(day);
      CREATE INDEX IF NOT EXISTS idx_daily_active_install ON daily_active(install_id);
      CREATE INDEX IF NOT EXISTS idx_events_day_type ON events(day, type);
      CREATE INDEX IF NOT EXISTS idx_events_type_name_day ON events(type, name, day);
      CREATE INDEX IF NOT EXISTS idx_installs_first_day ON installs(first_day);
      CREATE INDEX IF NOT EXISTS idx_sessions_expires ON admin_sessions(expires_at);
    `,
  },
  {
    // Events are identified by (install, key, UTC day): the same key on a
    // different day is a different row that accumulates instead of colliding.
    version: 2,
    sql: `
      CREATE TABLE IF NOT EXISTS events_v2 (
        install_id TEXT NOT NULL,
        event_key TEXT NOT NULL,
        day TEXT NOT NULL,
        type TEXT NOT NULL,
        name TEXT NOT NULL,
        version TEXT NOT NULL DEFAULT '',
        count INTEGER NOT NULL DEFAULT 1,
        updated_at INTEGER NOT NULL,
        PRIMARY KEY (install_id, event_key, day)
      );
      INSERT INTO events_v2(install_id, event_key, day, type, name, version, count, updated_at)
        SELECT install_id, event_key, day, type, name, version, count, updated_at FROM events;
      DROP TABLE events;
      ALTER TABLE events_v2 RENAME TO events;
      CREATE INDEX IF NOT EXISTS idx_events_day_type ON events(day, type);
      CREATE INDEX IF NOT EXISTS idx_events_type_name_day ON events(type, name, day);
    `,
  },
  {
    // Native-detected architecture facts (hardware vs process vs Rosetta
    // translation). Nullable: older clients only reported the process `arch`,
    // and their rows must stay "unknown" hardware instead of being read as Intel.
    version: 3,
    sql: `
      ALTER TABLE daily_active ADD COLUMN hardware_arch TEXT;
      ALTER TABLE daily_active ADD COLUMN process_arch TEXT;
      ALTER TABLE daily_active ADD COLUMN translation TEXT;
    `,
  },
];

export interface IngestResult {
  accepted: number;
  duplicates: number;
  firstSeen: boolean;
}

export type Row = Record<string, unknown>;

function num(value: unknown): number {
  return typeof value === 'number' ? value : Number(value ?? 0) || 0;
}

function str(value: unknown): string {
  return typeof value === 'string' ? value : '';
}

export function addDays(day: string, delta: number): string {
  const date = new Date(`${day}T00:00:00Z`);
  date.setUTCDate(date.getUTCDate() + delta);
  return date.toISOString().slice(0, 10);
}

export function utcDay(date: Date): string {
  return date.toISOString().slice(0, 10);
}

function compareVersions(a: string, b: string): number {
  const parse = (v: string) => {
    const match = /^(\d+)\.(\d+)\.(\d+)/.exec(v);
    return match ? [Number(match[1]), Number(match[2]), Number(match[3])] : [0, 0, 0];
  };
  const [a1, a2, a3] = parse(a);
  const [b1, b2, b3] = parse(b);
  if (a1 !== b1) return a1! - b1!;
  if (a2 !== b2) return a2! - b2!;
  return a3! - b3!;
}

export class InsightsStore {
  readonly db: DatabaseSync;

  constructor(path: string) {
    if (path !== ':memory:') mkdirSync(dirname(path), { recursive: true });
    this.db = new DatabaseSync(path);
    this.db.exec('PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;');
    this.migrate();
  }

  close(): void {
    this.db.close();
  }

  private migrate(): void {
    this.db.exec('CREATE TABLE IF NOT EXISTS schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL)');
    const applied = new Set(
      (this.db.prepare('SELECT version FROM schema_migrations').all() as Row[]).map((row) => num(row.version)),
    );
    for (const migration of MIGRATIONS) {
      if (applied.has(migration.version)) continue;
      this.db.exec('BEGIN IMMEDIATE');
      try {
        this.db.exec(migration.sql);
        this.db.prepare('INSERT INTO schema_migrations(version, applied_at) VALUES (?, ?)').run(migration.version, Date.now());
        this.db.exec('COMMIT');
      } catch (error) {
        this.db.exec('ROLLBACK');
        throw error;
      }
    }
  }

  /** Version of the newest applied schema migration (health / diagnostics). */
  schemaVersion(): number {
    const row = this.db.prepare('SELECT MAX(version) AS v FROM schema_migrations').get() as Row | undefined;
    return num(row?.v);
  }

  ping(): boolean {
    try {
      this.db.prepare('SELECT 1').get();
      return true;
    } catch {
      return false;
    }
  }

  private bumpMeta(key: string, delta: number): void {
    this.db
      .prepare(
        'INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = CAST(CAST(meta.value AS INTEGER) + ? AS TEXT)',
      )
      .run(key, String(delta), delta);
  }

  private bumpIngest(day: string, batches: number, events: number, rejected: number, nowMs: number | null): void {
    this.db
      .prepare(
        `INSERT INTO ingest_daily(day, batches, events, rejected, last_batch_at)
         VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(day) DO UPDATE SET
           batches = ingest_daily.batches + excluded.batches,
           events = ingest_daily.events + excluded.events,
           rejected = ingest_daily.rejected + excluded.rejected,
           last_batch_at = CASE
             WHEN excluded.last_batch_at IS NULL THEN ingest_daily.last_batch_at
             WHEN ingest_daily.last_batch_at IS NULL THEN excluded.last_batch_at
             ELSE MAX(ingest_daily.last_batch_at, excluded.last_batch_at) END`,
      )
      .run(day, batches, events, rejected, nowMs);
  }

  recordRejected(now = new Date()): void {
    const day = utcDay(now);
    this.db.exec('BEGIN IMMEDIATE');
    try {
      this.bumpIngest(day, 0, 0, 1, null);
      this.bumpMeta('rejected_batches', 1);
      this.db.exec('COMMIT');
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  ingest(batch: WireBatch, country: string, now = new Date()): IngestResult {
    const nowMs = now.getTime();
    const tokenHash = sha256Hex(batch.deleteToken);
    const days = [batch.active?.day, ...(batch.events ?? []).map((e) => e.day)].filter((d): d is string => !!d);
    const earliest = days.sort()[0] ?? utcDay(now);

    this.db.exec('BEGIN IMMEDIATE');
    try {
      const existing = this.db
        .prepare('SELECT delete_token_hash, first_day, country, first_version FROM installs WHERE install_id = ?')
        .get(batch.installId) as Row | undefined;
      if (existing && !constantTimeEqual(str(existing.delete_token_hash), tokenHash)) {
        this.db.exec('ROLLBACK');
        throw new TokenMismatchError('delete token does not match this install');
      }
      const firstSeen = !existing;
      if (existing) {
        this.db
          .prepare(
            `UPDATE installs SET last_seen_at = ?, last_version = COALESCE(?, last_version),
               first_day = MIN(first_day, ?),
               country = CASE WHEN ? != 'ZZ' THEN ? ELSE country END,
               privacy_version = ?
             WHERE install_id = ?`,
          )
          .run(
            nowMs,
            batch.active?.version ?? null,
            earliest,
            country,
            country,
            batch.privacyVersion,
            batch.installId,
          );
      } else {
        this.db
          .prepare(
            `INSERT INTO installs(install_id, delete_token_hash, first_day, first_version, last_version, country, privacy_version, created_at, last_seen_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`,
          )
          .run(
            batch.installId,
            tokenHash,
            earliest,
            batch.active?.version ?? batch.appVersion,
            batch.active?.version ?? batch.appVersion,
            country,
            batch.privacyVersion,
            nowMs,
            nowMs,
          );
      }

      let accepted = 0;
      let duplicates = 0;
      if (batch.active) {
        const active = batch.active;
        const prior = this.db
          .prepare('SELECT 1 AS x FROM daily_active WHERE day = ? AND install_id = ?')
          .get(active.day, batch.installId);
        this.db
          .prepare(
            `INSERT INTO daily_active(day, install_id, version, macos, arch, hardware_arch, process_arch, translation, country, first_seen_at, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(day, install_id) DO UPDATE SET
               version = excluded.version,
               macos = excluded.macos,
               arch = excluded.arch,
               hardware_arch = COALESCE(excluded.hardware_arch, daily_active.hardware_arch),
               process_arch = COALESCE(excluded.process_arch, daily_active.process_arch),
               translation = COALESCE(excluded.translation, daily_active.translation),
               country = CASE WHEN excluded.country != 'ZZ' THEN excluded.country ELSE daily_active.country END,
               updated_at = excluded.updated_at`,
          )
          .run(
            active.day,
            batch.installId,
            active.version,
            active.macos,
            active.arch,
            active.hardwareArch ?? null,
            active.processArch ?? null,
            active.translation ?? null,
            country,
            nowMs,
            nowMs,
          );
        accepted += 1;
        if (prior) duplicates += 1;
      }

      for (const event of batch.events ?? []) {
        const prior = this.db
          .prepare('SELECT 1 AS x FROM events WHERE install_id = ? AND event_key = ? AND day = ?')
          .get(batch.installId, event.key, event.day);
        this.db
          .prepare(
            `INSERT INTO events(install_id, event_key, day, type, name, version, count, updated_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?)
             ON CONFLICT(install_id, event_key, day) DO UPDATE SET
               count = MAX(events.count, excluded.count),
               version = CASE WHEN excluded.version != '' THEN excluded.version ELSE events.version END,
               updated_at = excluded.updated_at`,
          )
          .run(batch.installId, event.key, event.day, event.type, event.name, event.version ?? '', event.count ?? 1, nowMs);
        accepted += 1;
        if (prior) duplicates += 1;
      }

      this.bumpIngest(utcDay(now), 1, accepted, 0, nowMs);
      this.bumpMeta('total_batches', 1);
      this.bumpMeta('total_events', accepted);
      this.db.exec('COMMIT');
      return { accepted, duplicates, firstSeen };
    } catch (error) {
      try {
        this.db.exec('ROLLBACK');
      } catch {
        // already rolled back
      }
      throw error;
    }
  }

  /** Deletes everything tied to an install. Idempotent once gone. */
  deleteInstall(installId: string, deleteToken: string): { deleted: boolean; existed: boolean } {
    const tokenHash = sha256Hex(deleteToken);
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const row = this.db
        .prepare('SELECT delete_token_hash FROM installs WHERE install_id = ?')
        .get(installId) as Row | undefined;
      if (!row) {
        this.db.exec('COMMIT');
        return { deleted: true, existed: false };
      }
      if (!constantTimeEqual(str(row.delete_token_hash), tokenHash)) {
        this.db.exec('ROLLBACK');
        throw new TokenMismatchError('delete token does not match this install');
      }
      this.db.prepare('DELETE FROM events WHERE install_id = ?').run(installId);
      this.db.prepare('DELETE FROM daily_active WHERE install_id = ?').run(installId);
      this.db.prepare('DELETE FROM installs WHERE install_id = ?').run(installId);
      this.db.exec('COMMIT');
      return { deleted: true, existed: true };
    } catch (error) {
      try {
        this.db.exec('ROLLBACK');
      } catch {
        // already rolled back
      }
      throw error;
    }
  }

  cleanup(retentionDays: number, now = new Date()): { events: number; active: number } {
    const cutoff = addDays(utcDay(now), -retentionDays);
    const staleInstallMs = now.getTime() - (retentionDays + 90) * 86_400_000;
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const events = num((this.db.prepare('DELETE FROM events WHERE day < ?').run(cutoff) as { changes: number }).changes);
      const active = num(
        (this.db.prepare('DELETE FROM daily_active WHERE day < ?').run(cutoff) as { changes: number }).changes,
      );
      this.db.prepare('DELETE FROM ingest_daily WHERE day < ?').run(cutoff);
      this.db
        .prepare(
          'DELETE FROM installs WHERE last_seen_at < ? AND NOT EXISTS (SELECT 1 FROM daily_active d WHERE d.install_id = installs.install_id)',
        )
        .run(staleInstallMs);
      this.db.prepare('DELETE FROM admin_sessions WHERE expires_at < ?').run(now.getTime());
      this.db.exec('COMMIT');
      return { events, active };
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  // ── Admin sessions ─────────────────────────────────────────────────────────

  createSession(username: string, tokenHash: string, nowMs: number, ttlMs: number): void {
    this.db
      .prepare('INSERT INTO admin_sessions(token_hash, username, created_at, expires_at) VALUES (?, ?, ?, ?)')
      .run(tokenHash, username, nowMs, nowMs + ttlMs);
  }

  sessionUser(tokenHash: string, nowMs: number): string | null {
    const row = this.db
      .prepare('SELECT username FROM admin_sessions WHERE token_hash = ? AND expires_at > ?')
      .get(tokenHash, nowMs) as Row | undefined;
    return row ? str(row.username) : null;
  }

  deleteSession(tokenHash: string): void {
    this.db.prepare('DELETE FROM admin_sessions WHERE token_hash = ?').run(tokenHash);
  }

  // ── Aggregates ────────────────────────────────────────────────────────────

  analytics(days: number, geoMinSample: number, now = new Date()): Record<string, unknown> {
    const today = utcDay(now);
    const start = addDays(today, -(days - 1));
    const activeStart = addDays(today, -29);

    const latestDayRow = this.db.prepare('SELECT MAX(day) AS d FROM daily_active').get() as Row | undefined;
    const latestDay = str(latestDayRow?.d) || today;
    const asOf = latestDay;

    const distinctActive = (from: string, to: string): number =>
      num(
        (this.db.prepare('SELECT COUNT(DISTINCT install_id) AS n FROM daily_active WHERE day BETWEEN ? AND ?').get(from, to) as Row | undefined)?.n,
      );

    const asOfDau = distinctActive(asOf, asOf);
    const asOfWau = distinctActive(addDays(asOf, -6), asOf);
    const asOfMau = distinctActive(addDays(asOf, -29), asOf);
    const activeInstalls = distinctActive(activeStart, today);
    const installsTotal = num((this.db.prepare('SELECT COUNT(*) AS n FROM installs').get() as Row | undefined)?.n);
    const newInstalls30d = num(
      (this.db.prepare('SELECT COUNT(*) AS n FROM installs WHERE first_day >= ?').get(activeStart) as Row | undefined)?.n,
    );

    // Latest known version per install (within the last 30 days).
    const latestRows = this.db
      .prepare(
        `WITH latest AS (
           SELECT install_id, version, macos, arch, hardware_arch, process_arch, translation, country,
                  ROW_NUMBER() OVER (PARTITION BY install_id ORDER BY day DESC) AS rn
           FROM daily_active WHERE day >= ? AND day <= ?
         )
         SELECT * FROM latest WHERE rn = 1`,
      )
      .all(activeStart, today) as Row[];

    const versionCounts = new Map<string, number>();
    const macosCounts = new Map<string, number>();
    const archCounts = new Map<string, number>();
    const hardwareArchCounts = new Map<string, number>();
    const processArchCounts = new Map<string, number>();
    const translationCounts = new Map<string, number>();
    const runtimeCounts = new Map<string, number>();
    const countryCounts = new Map<string, number>();
    let latestVersion = '';
    for (const row of latestRows) {
      const version = str(row.version);
      versionCounts.set(version, (versionCounts.get(version) ?? 0) + 1);
      const macos = str(row.macos) || 'unknown';
      macosCounts.set(macos, (macosCounts.get(macos) ?? 0) + 1);
      const arch = str(row.arch) || 'unknown';
      archCounts.set(arch, (archCounts.get(arch) ?? 0) + 1);
      // Rows from clients that predate native detection have no hardware facts: "unknown", never Intel.
      const hardwareArch = str(row.hardware_arch) || 'unknown';
      const processArch = str(row.process_arch) || 'unknown';
      const translation = str(row.translation) || 'unknown';
      hardwareArchCounts.set(hardwareArch, (hardwareArchCounts.get(hardwareArch) ?? 0) + 1);
      processArchCounts.set(processArch, (processArchCounts.get(processArch) ?? 0) + 1);
      translationCounts.set(translation, (translationCounts.get(translation) ?? 0) + 1);
      const runtime =
        hardwareArch === 'arm64' && translation === 'native'
          ? 'appleSiliconNative'
          : hardwareArch === 'arm64' && translation === 'rosetta'
            ? 'appleSiliconRosetta'
            : hardwareArch === 'x64' && translation === 'native'
              ? 'intelNative'
              : 'unknown';
      runtimeCounts.set(runtime, (runtimeCounts.get(runtime) ?? 0) + 1);
      const country = str(row.country) || 'ZZ';
      countryCounts.set(country, (countryCounts.get(country) ?? 0) + 1);
      if (version && (!latestVersion || compareVersions(version, latestVersion) > 0)) latestVersion = version;
    }
    const latestPerInstallTotal = latestRows.length;
    const share = (n: number) => (latestPerInstallTotal === 0 ? 0 : Math.round((n / latestPerInstallTotal) * 1000) / 1000);
    const sortedCounts = (counts: Map<string, number>) =>
      [...counts.entries()]
        .map(([name, installs]) => ({ name, installs, share: share(installs) }))
        .sort((a, b) => b.installs - a.installs || a.name.localeCompare(b.name));

    const versions = sortedCounts(versionCounts).map((v) => ({
      version: v.name,
      installs: v.installs,
      share: v.share,
      isLatest: v.name === latestVersion,
    }));
    const latestVersionInstalls = versionCounts.get(latestVersion) ?? 0;

    // Geo: coarse country, small samples suppressed into one bucket.
    const geoBuckets: { country: string; installs: number }[] = [];
    let suppressedTotal = 0;
    for (const [country, installs] of countryCounts) {
      if (installs >= geoMinSample) geoBuckets.push({ country, installs });
      else suppressedTotal += installs;
    }
    geoBuckets.sort((a, b) => b.installs - a.installs);
    const geoTotal = latestPerInstallTotal;
    const geo = geoBuckets.map((b) => ({
      country: b.country,
      installs: b.installs,
      share: geoTotal ? Math.round((b.installs / geoTotal) * 1000) / 1000 : 0,
      suppressed: false,
    }));
    if (suppressedTotal > 0) {
      geo.push({
        country: 'other',
        installs: suppressedTotal,
        share: geoTotal ? Math.round((suppressedTotal / geoTotal) * 1000) / 1000 : 0,
        suppressed: true,
      });
    }

    // Trends.
    const trends: Record<string, unknown>[] = [];
    for (let offset = -(days - 1); offset <= 0; offset += 1) {
      const day = addDays(today, offset);
      const dau = distinctActive(day, day);
      const wau = distinctActive(addDays(day, -6), day);
      const mau = distinctActive(addDays(day, -29), day);
      const newInstalls = num(
        (this.db.prepare('SELECT COUNT(*) AS n FROM installs WHERE first_day = ?').get(day) as Row | undefined)?.n,
      );
      trends.push({ day, dau, wau, mau, newInstalls });
    }

    // Models & features (last 30 days).
    const models = (
      this.db
        .prepare(
          `SELECT name, COUNT(DISTINCT install_id) AS installs FROM events
           WHERE type = 'model_use' AND day >= ? AND day <= ? GROUP BY name ORDER BY installs DESC, name ASC`,
        )
        .all(activeStart, today) as Row[]
    ).map((row) => ({
      model: str(row.name),
      installs: num(row.installs),
      share: activeInstalls ? Math.round((num(row.installs) / activeInstalls) * 1000) / 1000 : 0,
    }));

    // Legacy clients kept a running daily total under "feature_use:name:".
    // Since 2.4.0 the wire key also has YYYYMMDD. Both can represent the
    // same snapshot after an in-place upgrade. Normalize only that exact
    // pair on read, so old overlaps are corrected without rewriting history.
    const features = (
      this.db
        .prepare(
          `WITH daily AS (
             SELECT install_id, day, name, MAX(count) AS uses FROM events
             WHERE type = 'feature_use' AND day BETWEEN ? AND ?
             GROUP BY install_id, day, name, version,
               CASE WHEN event_key = 'feature_use:' || name || ':' || version || replace(day, '-', '')
                    THEN 'feature_use:' || name || ':' || version ELSE event_key END
           )
           SELECT name, COUNT(DISTINCT install_id) AS installs,
                  CASE WHEN name IN ('first_send','first_reply','first_task_done')
                       THEN COUNT(DISTINCT install_id) ELSE SUM(uses) END AS uses
           FROM daily GROUP BY name ORDER BY uses DESC, name ASC`,
        )
        .all(activeStart, today) as Row[]
    ).map((row) => ({
      feature: str(row.name),
      installs: num(row.installs),
      uses: num(row.uses),
      share: activeInstalls ? Math.round((num(row.installs) / activeInstalls) * 1000) / 1000 : 0,
    }));

    // Use the same deduplicated totals in both sections.
    const featureStat = (name: string) => features.find((f) => f.feature === name) ?? { installs: 0, uses: 0 };
    const activationStages = [
      'first_send',
      'engine_install_ok',
      'engine_start_ok',
      'model_configured',
      'first_reply',
      'first_task_done',
      'remote_try',
      'remote_ok',
      'remote_task_ok',
      'cua_auth',
      'cua_exec',
      'cua_ok',
      'quick_task',
      'menu_bar',
      'deliverable_verified',
    ].map((name) => {
      const stat = featureStat(name);
      return {
        stage: name,
        installs: stat.installs,
        uses: stat.uses,
        share: installsTotal ? Math.round((stat.installs / installsTotal) * 1000) / 1000 : 0,
      };
    });
    const sentInstalls = featureStat('first_send').installs;
    const done = featureStat('task_done');
    const failed = featureStat('task_failed');
    const cancelled = featureStat('task_cancelled');
    const taskTotal = done.uses + failed.uses + cancelled.uses;
    // Match task results to a sending install within the window. Daily
    // aggregates cannot establish the order of events on the same UTC date.
    const outcomes = this.db.prepare(
      `WITH sends AS (
         SELECT install_id, MIN(day) AS sent FROM events
         WHERE type = 'feature_use' AND name = 'first_send' AND day BETWEEN ? AND ?
         GROUP BY install_id
       ), results AS (
         SELECT s.install_id, s.sent, COUNT(e.name) AS observed,
                MAX(CASE WHEN e.name IN ('task_done','first_task_done') THEN 1 ELSE 0 END) AS completed
         FROM sends s LEFT JOIN events e ON e.install_id = s.install_id AND e.day BETWEEN s.sent AND ?
           AND e.type = 'feature_use' AND e.name IN ('task_done','first_task_done','task_failed','task_cancelled')
         GROUP BY s.install_id, s.sent
       )
       SELECT SUM(completed) AS completed, SUM(observed > 0) AS observed,
              SUM(sent < ?) AS eligible,
              SUM(EXISTS(SELECT 1 FROM daily_active d WHERE d.install_id = r.install_id
                          AND d.day > r.sent AND d.day <= ?)) AS returned
       FROM results r`,
    ).get(activeStart, today, today, today, today) as Row;
    const completed = num(outcomes.completed);
    const observed = num(outcomes.observed);
    const eligible = num(outcomes.eligible);
    const returned = num(outcomes.returned);
    const repeat = this.db.prepare(
      `SELECT COUNT(*) AS n FROM (
         SELECT install_id FROM events WHERE type = 'feature_use' AND name = 'task_done' AND day BETWEEN ? AND ?
         GROUP BY install_id HAVING COUNT(DISTINCT day) >= 2
       )`,
    ).get(addDays(today, -6), today) as Row;
    const activation = {
      stages: activationStages,
      firstSendInstalls: sentInstalls,
      firstTaskCompletedInstalls: completed,
      resultObservedInstalls: observed,
      firstTaskCompletionRate: observed && sentInstalls ? Math.round((completed / sentInstalls) * 1000) / 1000 : null,
      taskSuccessRate: taskTotal ? Math.round((done.uses / taskTotal) * 1000) / 1000 : null,
      revisitEligibleInstalls: eligible,
      revisitedInstalls: returned,
      revisitAfterFirstSendRate: eligible ? Math.round((returned / eligible) * 1000) / 1000 : null,
      repeatTaskInstalls7d: num(repeat.n),
      tasks: { done: done.uses, failed: failed.uses, cancelled: cancelled.uses },
    };

    // Update funnel per target version (last 90 days).
    const funnelStart = addDays(today, -89);
    const funnelMap = new Map<string, Record<string, number>>();
    for (const row of this.db
      .prepare(
        `SELECT version, name, COUNT(DISTINCT install_id) AS n FROM events
         WHERE type = 'update_event' AND day >= ? AND day <= ? GROUP BY version, name`,
      )
      .all(funnelStart, today) as Row[]) {
      const target = str(row.version) || 'unknown';
      const bucket = funnelMap.get(target) ?? {};
      bucket[str(row.name)] = num(row.n);
      funnelMap.set(target, bucket);
    }
    const updateFunnel = [...funnelMap.entries()]
      .map(([targetVersion, stages]) => {
        const detected = stages.detected ?? 0;
        const noticeShown = stages.notice_shown ?? 0;
        const clicked = stages.clicked ?? 0;
        const upgraded = stages.upgraded ?? 0;
        return {
          targetVersion,
          detected,
          noticeShown,
          clicked,
          upgraded,
          conversion: detected > 0 ? Math.round((upgraded / detected) * 1000) / 1000 : 0,
        };
      })
      .sort((a, b) => compareVersions(b.targetVersion, a.targetVersion));

    // Telemetry coverage and headline product metrics. Each metric carries its
    // own numerator, denominator, sample size and a sufficiency flag so a
    // missing signal reads as "not enough data", never as a zero rate.
    const activeSet = new Set(
      (
        this.db.prepare('SELECT DISTINCT install_id FROM daily_active WHERE day BETWEEN ? AND ?').all(activeStart, today) as Row[]
      ).map((row) => str(row.install_id)),
    );
    const installsWith = (sql: string, ...params: (string | number)[]): Set<string> =>
      new Set((this.db.prepare(sql).all(...params) as Row[]).map((row) => str(row.install_id)));
    const featureInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'feature_use' AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const taskOutcomeInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'feature_use' AND name IN ('task_done','task_failed','task_cancelled') AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const engineStartOkInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'feature_use' AND name = 'engine_start_ok' AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const engineStartErrorInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'stability' AND name = 'error_engine_start' AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const remoteTryInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'feature_use' AND name = 'remote_try' AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const remoteOkInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'feature_use' AND name = 'remote_ok' AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const remoteTaskOkInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'feature_use' AND name = 'remote_task_ok' AND day BETWEEN ? AND ?",
      activeStart,
      today,
    );
    const updateDetectedInstalls = installsWith(
      "SELECT DISTINCT install_id FROM events WHERE type = 'update_event' AND name = 'detected' AND day BETWEEN ? AND ?",
      funnelStart,
      today,
    );
    const hardwareFactInstalls = new Set(
      latestRows.filter((row) => str(row.hardware_arch) !== '').map((row) => str(row.install_id)),
    );
    const inActive = (set: Set<string>): number => {
      let n = 0;
      for (const id of activeSet) if (set.has(id)) n += 1;
      return n;
    };
    const ratio = (numerator: number, denominator: number): number | null =>
      denominator > 0 ? Math.round((numerator / denominator) * 1000) / 1000 : null;
    const metric = (
      value: number | null,
      numerator: number | null,
      denominator: number | null,
      sample: number,
      sufficient: boolean,
      note: string,
    ) => ({ value, numerator, denominator, sample, sufficient, note });

    const versionOfInstall = new Map(latestRows.map((row) => [str(row.install_id), str(row.version) || 'unknown']));
    const installsByVersion = new Map<string, string[]>();
    for (const [installId, version] of versionOfInstall) {
      const list = installsByVersion.get(version) ?? [];
      list.push(installId);
      installsByVersion.set(version, list);
    }
    const countIn = (ids: string[], set: Set<string>): number => ids.filter((id) => set.has(id)).length;
    const engineReportInstalls = new Set([...engineStartOkInstalls, ...engineStartErrorInstalls]);
    const coverageByVersion = [...installsByVersion.entries()]
      .map(([version, ids]) => ({
        version,
        installs: ids.length,
        withFeatureEvent: countIn(ids, featureInstalls),
        withTaskOutcome: countIn(ids, taskOutcomeInstalls),
        withEngineReport: countIn(ids, engineReportInstalls),
        withHardwareFacts: countIn(ids, hardwareFactInstalls),
        telemetryCoverage: ratio(countIn(ids, featureInstalls), ids.length),
      }))
      .sort((a, b) => compareVersions(b.version, a.version));

    const engineStartOk = inActive(engineStartOkInstalls);
    const engineStartAttempts = inActive(engineReportInstalls);
    const remoteTry = inActive(remoteTryInstalls);
    const remoteOk = inActive(remoteOkInstalls);
    const remoteTaskOk = inActive(remoteTaskOkInstalls);
    const featureActive = inActive(featureInstalls);
    const metrics = {
      firstTaskCompletionRate: metric(
        activation.firstTaskCompletionRate,
        completed,
        sentInstalls,
        sentInstalls,
        sentInstalls >= 5 && observed > 0,
        'Installs that sent a first prompt and reported a completed task; only installs with Insights enabled are observed.',
      ),
      taskSuccessRate: metric(
        activation.taskSuccessRate,
        done.uses,
        taskTotal,
        taskTotal,
        taskTotal >= 10,
        'Event counts, not installs. Clients that do not report task outcomes are missing, not failures.',
      ),
      firstSuccessfulTaskLatencySeconds: metric(
        null,
        null,
        null,
        0,
        false,
        'Daily aggregates carry no timestamps; the time from first send to first completed task cannot be computed.',
      ),
      repeatTaskInstalls7d: metric(
        activation.repeatTaskInstalls7d,
        activation.repeatTaskInstalls7d,
        activeInstalls,
        activeInstalls,
        activeInstalls >= 5,
        'Distinct authorized installs with a completed task on at least two different UTC days in the last 7 days.',
      ),
      engineStartupSuccessRate: metric(
        ratio(engineStartOk, engineStartAttempts),
        engineStartOk,
        engineStartAttempts,
        engineStartAttempts,
        engineStartAttempts >= 5,
        'Installs reporting engine_start_ok or an engine_start error. A silent failed start without an error report is indistinguishable from missing telemetry.',
      ),
      remoteConnectionSuccessRate: metric(
        ratio(remoteOk, remoteTry),
        remoteOk,
        remoteTry,
        remoteTry,
        remoteTry >= 5,
        'Installs that reported trying a remote connection and later reporting success; the same install can appear in both.',
      ),
      remoteTaskSuccessRate: metric(
        null,
        remoteTaskOk,
        null,
        remoteTaskOk,
        false,
        'Only successful remote tasks (remote_task_ok) are reported; there is no remote task attempt or failure event.',
      ),
      updateAdoption: metric(
        ratio(latestVersionInstalls, latestPerInstallTotal),
        latestVersionInstalls,
        latestPerInstallTotal,
        latestPerInstallTotal,
        latestPerInstallTotal >= 5,
        'Installs last seen on the newest version divided by installs seen in the last 30 days.',
      ),
      updateReach: metric(
        ratio(inActive(updateDetectedInstalls), activeInstalls),
        inActive(updateDetectedInstalls),
        activeInstalls,
        activeInstalls,
        activeInstalls >= 5,
        'Installs that reported detecting an update in the last 90 days over installs active in the last 30 days; the windows differ.',
      ),
      telemetryCoverage: metric(
        ratio(featureActive, activeInstalls),
        featureActive,
        activeInstalls,
        activeInstalls,
        activeInstalls >= 5,
        'Installs with at least one feature event in the last 30 days over active installs. Older clients may report fewer events.',
      ),
    };
    const coverage = {
      activeInstalls,
      withFeatureEvent: featureActive,
      withTaskOutcome: inActive(taskOutcomeInstalls),
      withEngineReport: engineStartAttempts,
      withHardwareFacts: inActive(hardwareFactInstalls),
      telemetryCoverage: ratio(featureActive, activeInstalls),
      byVersion: coverageByVersion,
    };

    // Cohort retention D1/D7/D30 (eligible cohorts only; ineligible reported as such).
    const cohortStart = addDays(today, -Math.max(days, 30));
    const cohortRows = this.db
      .prepare('SELECT first_day AS c, COUNT(*) AS n FROM installs WHERE first_day >= ? AND first_day <= ? GROUP BY first_day')
      .all(cohortStart, today) as Row[];
    const cohortMap = new Map(cohortRows.map((row) => [str(row.c), num(row.n)]));
    const retainedFor = (n: number): Map<string, number> => {
      const rows = this.db
        .prepare(
          `SELECT i.first_day AS cohort, COUNT(DISTINCT i.install_id) AS retained
           FROM installs i JOIN daily_active da ON da.install_id = i.install_id AND da.day = date(i.first_day, '+${n} day')
           WHERE i.first_day >= ? AND i.first_day <= ? GROUP BY i.first_day`,
        )
        .all(cohortStart, today) as Row[];
      return new Map(rows.map((row) => [str(row.cohort), num(row.retained)]));
    };
    const d1 = retainedFor(1);
    const d7 = retainedFor(7);
    const d30 = retainedFor(30);
    const retentionWindow = (cohort: string, n: number, retainedMap: Map<string, number>) => {
      const size = cohortMap.get(cohort) ?? 0;
      // A retention day only counts once that UTC day has fully elapsed: a
      // cohort from yesterday has not settled its D1 while today is still open.
      const eligible = addDays(cohort, n) < today;
      if (!eligible) return { retained: null, eligible: size, rate: null, pending: true };
      const retained = retainedMap.get(cohort) ?? 0;
      return {
        retained,
        eligible: size,
        rate: size ? Math.round((retained / size) * 1000) / 1000 : null,
        pending: false,
      };
    };
    const retention = [...cohortMap.entries()]
      .filter(([cohort]) => cohort >= cohortStart)
      .sort((a, b) => (a[0] < b[0] ? 1 : -1))
      .map(([cohort, size]) => ({
        cohortDay: cohort,
        cohortSize: size,
        d1: retentionWindow(cohort, 1, d1),
        d7: retentionWindow(cohort, 7, d7),
        d30: retentionWindow(cohort, 30, d30),
      }));

    // Stability (last 30 days).
    const errorCategories = (
      this.db
        .prepare(
          `SELECT name, SUM(count) AS uses, COUNT(DISTINCT install_id) AS installs FROM events
           WHERE type = 'stability' AND name LIKE 'error_%' AND day >= ? AND day <= ?
           GROUP BY name ORDER BY uses DESC`,
        )
        .all(activeStart, today) as Row[]
    ).map((row) => ({ category: str(row.name).replace(/^error_/, ''), uses: num(row.uses), installs: num(row.installs) }));
    // Fixed diagnostic codes: which failure, as opposed to the coarse category.
    const diagnosticCodes = (
      this.db
        .prepare(
          `SELECT name, SUM(count) AS uses, COUNT(DISTINCT install_id) AS installs FROM events
           WHERE type = 'stability' AND name LIKE 'diag_%' AND day >= ? AND day <= ?
           GROUP BY name ORDER BY uses DESC`,
        )
        .all(activeStart, today) as Row[]
    ).map((row) => ({ code: str(row.name).replace(/^diag_/, ''), uses: num(row.uses), installs: num(row.installs) }));
    const systemQuitInstalls = num(
      (this.db
        .prepare(
          `SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'stability' AND name = 'system_quit' AND day >= ? AND day <= ?`,
        )
        .get(activeStart, today) as Row | undefined)?.n,
    );

    const sessionRows = this.db
      .prepare(
        `SELECT version, COUNT(DISTINCT install_id || '|' || day) AS sessions FROM events
         WHERE type = 'stability' AND name = 'session_start' AND day >= ? AND day <= ? GROUP BY version`,
      )
      .all(activeStart, today) as Row[];
    // Sessions and abnormal exits are both counted as install-days so the
    // numerator and denominator describe the same unit.
    const abnormalRows = this.db
      .prepare(
        `SELECT version, COUNT(DISTINCT install_id || '|' || day) AS sessions FROM events
         WHERE type = 'stability' AND name = 'abnormal_exit' AND day >= ? AND day <= ? GROUP BY version`,
      )
      .all(activeStart, today) as Row[];
    const abnormalMap = new Map(abnormalRows.map((row) => [str(row.version), num(row.sessions)]));
    const stabilityByVersion = sessionRows
      .map((row) => {
        const version = str(row.version);
        const sessions = num(row.sessions);
        const abnormal = abnormalMap.get(version) ?? 0;
        return {
          version,
          sessions,
          abnormalSessions: abnormal,
          sessionCrashFreeRate: sessions ? Math.round((1 - Math.min(abnormal, sessions) / sessions) * 1000) / 1000 : null,
        };
      })
      .sort((a, b) => compareVersions(b.version, a.version));
    const abnormalInstallsAll = num(
      (this.db
        .prepare(
          `SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'stability' AND name = 'abnormal_exit' AND day >= ? AND day <= ?`,
        )
        .get(activeStart, today) as Row | undefined)?.n,
    );
    const crashFreeRate =
      activeInstalls > 0 ? Math.max(0, Math.round((1 - abnormalInstallsAll / activeInstalls) * 1000) / 1000) : null;

    // Ingestion status (last 14 days).
    const ingestRows = this.db
      .prepare('SELECT day, batches, events, rejected, last_batch_at FROM ingest_daily WHERE day >= ? ORDER BY day ASC')
      .all(addDays(today, -13)) as Row[];
    const ingestByDay = new Map(ingestRows.map((row) => [str(row.day), row]));
    const ingestionSeries: Record<string, unknown>[] = [];
    for (let offset = -13; offset <= 0; offset += 1) {
      const day = addDays(today, offset);
      const row = ingestByDay.get(day);
      ingestionSeries.push({
        day,
        batches: num(row?.batches),
        events: num(row?.events),
        rejected: num(row?.rejected),
      });
    }
    const metaRow = (key: string): number =>
      num((this.db.prepare('SELECT value FROM meta WHERE key = ?').get(key) as Row | undefined)?.value);
    const lastBatchRow = this.db.prepare('SELECT MAX(last_batch_at) AS t FROM ingest_daily').get() as Row | undefined;

    return {
      generatedAt: new Date(now.getTime()).toISOString(),
      utcDay: today,
      asOfDay: asOf,
      rangeDays: days,
      note: 'Counts describe authorized installs (devices), not natural persons. Days are UTC.',
      kpis: {
        dau: asOfDau,
        wau: asOfWau,
        mau: asOfMau,
        activeInstalls,
        installsTotal,
        newInstalls30d,
        latestVersion,
        latestVersionInstalls,
        latestVersionAdoption: latestPerInstallTotal ? Math.round((latestVersionInstalls / latestPerInstallTotal) * 1000) / 1000 : 0,
        crashFreeRate,
        lastBatchAt: num(lastBatchRow?.t) || null,
      },
      trends,
      versions,
      platforms: {
        macos: sortedCounts(macosCounts),
        // `arch` is the legacy process architecture older clients reported.
        arch: sortedCounts(archCounts),
        hardware_arch: sortedCounts(hardwareArchCounts),
        process_arch: sortedCounts(processArchCounts),
        translation: sortedCounts(translationCounts),
        runtime: sortedCounts(runtimeCounts),
      },
      geo: {
        minSample: geoMinSample,
        buckets: geo,
      },
      models,
      features,
      activation,
      metrics,
      coverage,
      updateFunnel,
      retention,
      stability: {
        errorCategories,
        diagnosticCodes,
        byVersion: stabilityByVersion,
        abnormalInstalls: abnormalInstallsAll,
        systemQuitInstalls,
        crashFreeRate,
      },
      ingestion: {
        series: ingestionSeries,
        totalBatches: metaRow('total_batches'),
        totalEvents: metaRow('total_events'),
        rejectedBatches: metaRow('rejected_batches'),
        lastBatchAt: num(lastBatchRow?.t) || null,
        installsToday: num(
          (this.db.prepare('SELECT COUNT(*) AS n FROM installs WHERE first_day = ?').get(today) as Row | undefined)?.n,
        ),
        activeToday: distinctActive(today, today),
      },
    };
  }
}
