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
  {
    // Read-only REST API: hashed API keys, per-day usage counters and a small
    // audit trail. Additive only: no analytics table is touched, and an older
    // server can still open the database (it ignores these tables).
    version: 4,
    sql: `
      CREATE TABLE IF NOT EXISTS api_keys (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        description TEXT NOT NULL DEFAULT '',
        secret_hash TEXT NOT NULL,
        prefix TEXT NOT NULL,
        suffix TEXT NOT NULL,
        scopes TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        expires_at INTEGER NOT NULL,
        last_used_at INTEGER,
        request_count INTEGER NOT NULL DEFAULT 0,
        rate_limit INTEGER NOT NULL DEFAULT 30,
        revoked_at INTEGER,
        disabled_at INTEGER,
        rotated_at INTEGER
      );
      CREATE TABLE IF NOT EXISTS api_usage (
        day TEXT NOT NULL,
        key_id TEXT NOT NULL,
        endpoint TEXT NOT NULL,
        requests INTEGER NOT NULL DEFAULT 0,
        errors INTEGER NOT NULL DEFAULT 0,
        rate_limited INTEGER NOT NULL DEFAULT 0,
        duration_ms INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (day, key_id, endpoint)
      );
      CREATE TABLE IF NOT EXISTS api_audit_logs (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        at INTEGER NOT NULL,
        key_id TEXT NOT NULL,
        endpoint TEXT NOT NULL,
        status INTEGER NOT NULL,
        duration_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_api_usage_day ON api_usage(day);
      CREATE INDEX IF NOT EXISTS idx_api_audit_at ON api_audit_logs(at);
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

export function isPrereleaseVersion(version: string): boolean {
  return /^\d+(\.\d+)*[-+]/.test(version);
}

function versionParts(version: string): { numbers: number[]; prerelease: string[] | null } {
  const withoutBuild = version.split('+')[0] ?? version;
  const dash = withoutBuild.indexOf('-');
  const core = dash >= 0 ? withoutBuild.slice(0, dash) : withoutBuild;
  const pre = dash >= 0 ? withoutBuild.slice(dash + 1) : '';
  const numbers = core.split('.').map((part) => Number.parseInt(part, 10));
  if (numbers.length === 0 || numbers.some((n) => !Number.isFinite(n))) return { numbers: [0, 0, 0], prerelease: null };
  return { numbers, prerelease: pre ? pre.split('.') : null };
}

/**
 * Order versions including release candidates: 2.4.1-rc.3 < 2.4.1,
 * 2.4.1-rc.3 < 2.4.1-rc.10, and legacy four-part builds (2.4.1.2) still sort
 * by their numeric segments.
 */
export function compareVersions(a: string, b: string): number {
  const left = versionParts(a);
  const right = versionParts(b);
  const length = Math.max(left.numbers.length, right.numbers.length);
  for (let i = 0; i < length; i += 1) {
    const x = left.numbers[i] ?? 0;
    const y = right.numbers[i] ?? 0;
    if (x !== y) return x - y;
  }
  if (left.prerelease === null && right.prerelease === null) return 0;
  if (left.prerelease === null) return 1;
  if (right.prerelease === null) return -1;
  const count = Math.max(left.prerelease.length, right.prerelease.length);
  for (let i = 0; i < count; i += 1) {
    const x = left.prerelease[i];
    const y = right.prerelease[i];
    if (x === undefined) return -1;
    if (y === undefined) return 1;
    if (x === y) continue;
    const xNum = /^\d+$/.test(x);
    const yNum = /^\d+$/.test(y);
    if (xNum && yNum) return Number(x) - Number(y);
    if (xNum !== yNum) return xNum ? -1 : 1;
    return x < y ? -1 : 1;
  }
  return 0;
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
      this.db.prepare('DELETE FROM api_usage WHERE day < ?').run(cutoff);
      this.db.prepare('DELETE FROM api_audit_logs WHERE at < ?').run(now.getTime() - 30 * 86_400_000);
      this.db
        .prepare('DELETE FROM api_audit_logs WHERE id NOT IN (SELECT id FROM api_audit_logs ORDER BY id DESC LIMIT 10000)')
        .run();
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

  // ── API keys, usage and audit ─────────────────────────────────────────────

  createApiKey(record: {
    id: string;
    name: string;
    description: string;
    secretHash: string;
    prefix: string;
    suffix: string;
    scopes: string[];
    createdAt: number;
    expiresAt: number;
    rateLimit: number;
  }): void {
    this.db
      .prepare(
        `INSERT INTO api_keys(id, name, description, secret_hash, prefix, suffix, scopes, created_at, expires_at, rate_limit)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      )
      .run(
        record.id,
        record.name,
        record.description,
        record.secretHash,
        record.prefix,
        record.suffix,
        JSON.stringify(record.scopes),
        record.createdAt,
        record.expiresAt,
        record.rateLimit,
      );
  }

  listApiKeys(): Row[] {
    return this.db.prepare('SELECT * FROM api_keys ORDER BY created_at DESC, id ASC').all() as Row[];
  }

  getApiKey(id: string): Row | undefined {
    return this.db.prepare('SELECT * FROM api_keys WHERE id = ?').get(id) as Row | undefined;
  }

  updateApiKey(
    id: string,
    patch: { name?: string; description?: string; scopes?: string[]; rateLimit?: number },
  ): boolean {
    const sets: string[] = [];
    const params: (string | number)[] = [];
    if (patch.name !== undefined) {
      sets.push('name = ?');
      params.push(patch.name);
    }
    if (patch.description !== undefined) {
      sets.push('description = ?');
      params.push(patch.description);
    }
    if (patch.scopes !== undefined) {
      sets.push('scopes = ?');
      params.push(JSON.stringify(patch.scopes));
    }
    if (patch.rateLimit !== undefined) {
      sets.push('rate_limit = ?');
      params.push(patch.rateLimit);
    }
    if (sets.length === 0) return false;
    params.push(id);
    const result = this.db.prepare(`UPDATE api_keys SET ${sets.join(', ')} WHERE id = ?`).run(...params) as {
      changes: number;
    };
    return num(result.changes) > 0;
  }

  disableApiKey(id: string, nowMs: number): boolean {
    const result = this.db
      .prepare('UPDATE api_keys SET disabled_at = ? WHERE id = ? AND revoked_at IS NULL')
      .run(nowMs, id) as { changes: number };
    return num(result.changes) > 0;
  }

  enableApiKey(id: string): boolean {
    const result = this.db
      .prepare('UPDATE api_keys SET disabled_at = NULL WHERE id = ? AND revoked_at IS NULL')
      .run(id) as { changes: number };
    return num(result.changes) > 0;
  }

  revokeApiKey(id: string, nowMs: number): boolean {
    const result = this.db
      .prepare('UPDATE api_keys SET revoked_at = COALESCE(revoked_at, ?) WHERE id = ?')
      .run(nowMs, id) as { changes: number };
    return num(result.changes) > 0;
  }

  rotateApiKey(id: string, secretHash: string, prefix: string, suffix: string, nowMs: number): boolean {
    const result = this.db
      .prepare(
        'UPDATE api_keys SET secret_hash = ?, prefix = ?, suffix = ?, rotated_at = ?, disabled_at = NULL WHERE id = ? AND revoked_at IS NULL',
      )
      .run(secretHash, prefix, suffix, nowMs, id) as { changes: number };
    return num(result.changes) > 0;
  }

  deleteApiKey(id: string): 'deleted' | 'not_found' | 'not_revoked' {
    const row = this.getApiKey(id);
    if (!row) return 'not_found';
    if (row.revoked_at === null) return 'not_revoked';
    this.db.prepare('DELETE FROM api_keys WHERE id = ?').run(id);
    return 'deleted';
  }

  /**
   * Records one API call: aggregated per-day usage, one audit row (key id,
   * endpoint, status, duration, time only) and the key's usage counters.
   */
  recordApiCall(input: {
    keyId: string | null;
    endpoint: string;
    status: number;
    durationMs: number;
    now: Date;
    authenticated: boolean;
  }): void {
    const day = utcDay(input.now);
    const nowMs = input.now.getTime();
    const keyId = input.keyId ?? 'invalid';
    const errors = input.status >= 400 ? 1 : 0;
    const limited = input.status === 429 ? 1 : 0;
    this.db.exec('BEGIN IMMEDIATE');
    try {
      this.db
        .prepare(
          `INSERT INTO api_usage(day, key_id, endpoint, requests, errors, rate_limited, duration_ms)
           VALUES (?, ?, ?, 1, ?, ?, ?)
           ON CONFLICT(day, key_id, endpoint) DO UPDATE SET
             requests = api_usage.requests + 1,
             errors = api_usage.errors + excluded.errors,
             rate_limited = api_usage.rate_limited + excluded.rate_limited,
             duration_ms = api_usage.duration_ms + excluded.duration_ms`,
        )
        .run(day, keyId, input.endpoint, errors, limited, Math.max(0, Math.round(input.durationMs)));
      this.db
        .prepare('INSERT INTO api_audit_logs(at, key_id, endpoint, status, duration_ms) VALUES (?, ?, ?, ?, ?)')
        .run(nowMs, keyId, input.endpoint, input.status, Math.max(0, Math.round(input.durationMs)));
      if (input.authenticated && input.keyId) {
        this.db
          .prepare('UPDATE api_keys SET last_used_at = ?, request_count = request_count + 1 WHERE id = ?')
          .run(nowMs, input.keyId);
      }
      this.db.exec('COMMIT');
    } catch (error) {
      this.db.exec('ROLLBACK');
      throw error;
    }
  }

  apiUsage(now: Date): Record<string, unknown> {
    const today = utcDay(now);
    const nowMs = now.getTime();
    const since7 = addDays(today, -6);
    const since30 = addDays(today, -29);
    const sum = (sql: string, ...params: (string | number)[]): number =>
      num((this.db.prepare(sql).get(...params) as Row | undefined)?.n);
    const keys = this.listApiKeys().map((row) => {
      const revoked = row.revoked_at !== null;
      const disabled = row.disabled_at !== null;
      const expired = num(row.expires_at) <= nowMs;
      const status = revoked ? 'revoked' : disabled ? 'disabled' : expired ? 'expired' : 'active';
      return { row, status };
    });
    const byEndpoint = (
      this.db
        .prepare(
          `SELECT endpoint, SUM(requests) AS requests, SUM(errors) AS errors, SUM(rate_limited) AS rate_limited,
                  SUM(duration_ms) AS duration_ms
           FROM api_usage WHERE day >= ? GROUP BY endpoint ORDER BY requests DESC, endpoint ASC`,
        )
        .all(since30) as Row[]
    ).map((row) => {
      const requests = num(row.requests);
      return {
        endpoint: str(row.endpoint),
        requests,
        errors: num(row.errors),
        rateLimited: num(row.rate_limited),
        avgDurationMs: requests ? Math.round(num(row.duration_ms) / requests) : 0,
      };
    });
    const usageByKey = new Map(
      (
        this.db
          .prepare('SELECT key_id, SUM(requests) AS requests, SUM(errors) AS errors, SUM(rate_limited) AS rate_limited FROM api_usage WHERE day >= ? GROUP BY key_id')
          .all(since30) as Row[]
      ).map((row) => [str(row.key_id), row]),
    );
    const byKey = keys.map(({ row, status }) => {
      const usage = usageByKey.get(str(row.id));
      return {
        id: str(row.id),
        name: str(row.name),
        masked: `${str(row.prefix)}…${str(row.suffix)}`,
        status,
        requests30d: num(usage?.requests),
        errors30d: num(usage?.errors),
        rateLimited30d: num(usage?.rate_limited),
        lastUsedAt: row.last_used_at === null || row.last_used_at === undefined ? null : num(row.last_used_at),
        requestCount: num(row.request_count),
        expiresAt: num(row.expires_at),
      };
    });
    const names = new Map(keys.map(({ row }) => [str(row.id), str(row.name)]));
    const recent = (
      this.db
        .prepare('SELECT at, key_id, endpoint, status, duration_ms FROM api_audit_logs ORDER BY id DESC LIMIT 50')
        .all() as Row[]
    ).map((row) => ({
      at: num(row.at),
      keyId: str(row.key_id),
      keyName: names.get(str(row.key_id)) ?? null,
      endpoint: str(row.endpoint),
      status: num(row.status),
      durationMs: num(row.duration_ms),
    }));
    const requests30d = sum('SELECT COALESCE(SUM(requests), 0) AS n FROM api_usage WHERE day >= ?', since30);
    const errors30d = sum('SELECT COALESCE(SUM(errors), 0) AS n FROM api_usage WHERE day >= ?', since30);
    const expiringSoon = keys.filter(
      ({ row, status }) => status === 'active' && num(row.expires_at) <= nowMs + 7 * 86_400_000,
    ).length;
    return {
      today: today,
      callsToday: sum('SELECT COALESCE(SUM(requests), 0) AS n FROM api_usage WHERE day = ?', today),
      calls7d: sum('SELECT COALESCE(SUM(requests), 0) AS n FROM api_usage WHERE day >= ?', since7),
      calls30d: requests30d,
      activeKeys: keys.filter(({ status }) => status === 'active').length,
      disabledKeys: keys.filter(({ status }) => status === 'disabled').length,
      expiredKeys: keys.filter(({ status }) => status === 'expired').length,
      revokedKeys: keys.filter(({ status }) => status === 'revoked').length,
      expiringSoonKeys: expiringSoon,
      successRate30d: requests30d ? Math.round(((requests30d - errors30d) / requests30d) * 1000) / 1000 : null,
      rateLimited30d: sum('SELECT COALESCE(SUM(rate_limited), 0) AS n FROM api_usage WHERE day >= ?', since30),
      invalidAuth30d: sum("SELECT COALESCE(SUM(requests), 0) AS n FROM api_usage WHERE day >= ? AND key_id = 'invalid'", since30),
      byEndpoint,
      byKey,
      recentCalls: recent,
      auditRetentionDays: 30,
      auditMaxRows: 10000,
    };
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
    let latestStable = '';
    let latestPrerelease = '';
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
      if (version) {
        if (isPrereleaseVersion(version)) {
          if (!latestPrerelease || compareVersions(version, latestPrerelease) > 0) latestPrerelease = version;
        } else if (!latestStable || compareVersions(version, latestStable) > 0) {
          latestStable = version;
        }
      }
    }
    // A release candidate is never presented as the newest official release
    // when any stable version is known; with only prereleases it is labelled.
    const latestVersion = latestStable || latestPrerelease;
    const latestVersionIsPrerelease = !latestStable && latestPrerelease !== '';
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
      prerelease: isPrereleaseVersion(v.name),
      isLatestPrerelease: latestVersionIsPrerelease && v.name === latestVersion,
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
      // Only installs that reported a task outcome enter the denominator:
      // older clients without outcome events are missing data, not failures.
      firstTaskCompletionRate: observed ? Math.round((completed / observed) * 1000) / 1000 : null,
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
        observed,
        observed,
        observed >= 5,
        'Installs that sent a first prompt and reported any task outcome: completed / observed. Sends without any outcome report (older clients) are excluded, not counted as failures.',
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
    // The series covers the last 14 UTC days; the totals in `meta` are
    // lifetime counters. Both are reported explicitly so the window of a
    // number is never ambiguous (the legacy fields stay as lifetime aliases).
    const lifetimeBatches = metaRow('total_batches');
    const lifetimeEvents = metaRow('total_events');
    const lifetimeRejected = metaRow('rejected_batches');
    const windowBatches = ingestionSeries.reduce((sum, row) => sum + num(row.batches), 0);
    const windowEvents = ingestionSeries.reduce((sum, row) => sum + num(row.events), 0);
    const windowRejected = ingestionSeries.reduce((sum, row) => sum + num(row.rejected), 0);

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
        latestVersionIsPrerelease,
        latestPrerelease: latestPrerelease || null,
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
        windowDays: 14,
        windowBatches,
        windowEvents,
        windowRejected,
        lifetimeBatches,
        lifetimeEvents,
        lifetimeRejected,
        // Legacy aliases kept for older dashboards/clients; they are lifetime totals.
        totalBatches: lifetimeBatches,
        totalEvents: lifetimeEvents,
        rejectedBatches: lifetimeRejected,
        lastBatchAt: num(lastBatchRow?.t) || null,
        installsToday: num(
          (this.db.prepare('SELECT COUNT(*) AS n FROM installs WHERE first_day = ?').get(today) as Row | undefined)?.n,
        ),
        activeToday: distinctActive(today, today),
      },
    };
  }
}
