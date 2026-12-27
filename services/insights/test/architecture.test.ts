import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { parseBatch, ValidationError } from '../src/schema.ts';
import { InsightsStore, utcDay } from '../src/store.ts';
import type { ActiveReport, WireBatch } from '../src/types.ts';

const TOKEN = 'A'.repeat(43);

function rawBatch(install: string, day: string, active: Record<string, unknown> = {}, version = '2.4.0') {
  return {
    schema: 1,
    client: 'dsh-go-mac/2.4.0-mac',
    appVersion: version,
    installId: install,
    deleteToken: TOKEN,
    privacyVersion: '2026-12-17',
    active: { day, version, macos: '27', arch: 'arm64', ...active },
  };
}

function batch(install: string, day: string, active: Partial<ActiveReport> = {}, version = '2.4.0'): WireBatch {
  return {
    schema: 1,
    client: 'dsh-go-mac/2.4.0-mac',
    appVersion: version,
    installId: install,
    deleteToken: TOKEN,
    privacyVersion: '2026-12-17',
    active: { day, version, macos: '27', arch: 'arm64', ...active },
  };
}

function tempStore(t: { after: (fn: () => void) => void }): InsightsStore {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-arch-'));
  const store = new InsightsStore(join(dir, 'test.db'));
  t.after(() => {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  });
  return store;
}

test('active reports accept native architecture facts and reject bad values', () => {
  const now = new Date('2026-12-27T12:00:00Z');
  const parsed = parseBatch(
    rawBatch('install_0000000000000001', '2026-12-27', {
      arch: 'x64',
      hardware_arch: 'arm64',
      process_arch: 'x64',
      translation: 'rosetta',
    }),
    now,
  );
  assert.equal(parsed.active?.arch, 'x64');
  assert.equal(parsed.active?.hardwareArch, 'arm64');
  assert.equal(parsed.active?.processArch, 'x64');
  assert.equal(parsed.active?.translation, 'rosetta');

  // Older clients: only the three original fields.
  const legacy = parseBatch(rawBatch('install_0000000000000002', '2026-12-27', { arch: 'x64' }), now);
  assert.equal(legacy.active?.arch, 'x64');
  assert.equal(legacy.active?.hardwareArch, undefined);
  assert.equal(legacy.active?.translation, undefined);

  assert.throws(
    () => parseBatch(rawBatch('install_0000000000000003', '2026-12-27', { hardware_arch: 'ppc' }), now),
    ValidationError,
  );
  assert.throws(
    () => parseBatch(rawBatch('install_0000000000000004', '2026-12-27', { translation: 'emulated' }), now),
    ValidationError,
  );
});

test('store keeps hardware facts and does not let a later batch erase them', (t) => {
  const now = new Date('2026-12-27T12:00:00Z');
  const store = tempStore(t);
  const day = utcDay(now);
  store.ingest(
    batch('install_0000000000000001', day, {
      arch: 'x64',
      hardwareArch: 'arm64',
      processArch: 'x64',
      translation: 'rosetta',
    }),
    'ZZ',
    now,
  );
  // A retransmit from a build without the native fields must keep what was recorded.
  store.ingest(batch('install_0000000000000001', day, { arch: 'x64' }), 'ZZ', now);
  const row = store.db
    .prepare('SELECT hardware_arch, process_arch, translation FROM daily_active WHERE install_id = ? AND day = ?')
    .get('install_0000000000000001', day) as Record<string, unknown>;
  assert.equal(row.hardware_arch, 'arm64');
  assert.equal(row.process_arch, 'x64');
  assert.equal(row.translation, 'rosetta');
});

test('analytics separates hardware, process and translation instead of treating x64 as Intel', (t) => {
  const now = new Date('2026-12-27T12:00:00Z');
  const store = tempStore(t);
  const day = utcDay(now);
  // 1) legacy client: x64 process only (could be Rosetta or Intel — must stay unknown hardware)
  store.ingest(batch('install_0000000000000001', day, { arch: 'x64' }, '2.1.1'), 'ZZ', now);
  // 2) Apple Silicon running under Rosetta
  store.ingest(
    batch('install_0000000000000002', day, {
      arch: 'x64',
      hardwareArch: 'arm64',
      processArch: 'x64',
      translation: 'rosetta',
    }),
    'ZZ',
    now,
  );
  // 3) Apple Silicon native
  store.ingest(
    batch('install_0000000000000003', day, {
      arch: 'arm64',
      hardwareArch: 'arm64',
      processArch: 'arm64',
      translation: 'native',
    }),
    'ZZ',
    now,
  );
  // 4) real Intel Mac
  store.ingest(
    batch('install_0000000000000004', day, {
      arch: 'x64',
      hardwareArch: 'x64',
      processArch: 'x64',
      translation: 'native',
    }),
    'ZZ',
    now,
  );

  const analytics = store.analytics(30, 5, now) as Record<string, any>;
  const byName = (rows: { name: string; installs: number }[]) =>
    Object.fromEntries(rows.map((row) => [row.name, row.installs]));

  // Legacy x64 row stays unknown hardware; only the native Intel install is intelNative.
  assert.deepEqual(byName(analytics.platforms.hardware_arch), { arm64: 2, unknown: 1, x64: 1 });
  // Legacy row has no process_arch column value either: only `arch` carries its process arch.
  assert.deepEqual(byName(analytics.platforms.process_arch), { x64: 2, arm64: 1, unknown: 1 });
  assert.deepEqual(byName(analytics.platforms.translation), { native: 2, rosetta: 1, unknown: 1 });
  assert.deepEqual(byName(analytics.platforms.runtime), {
    appleSiliconNative: 1,
    appleSiliconRosetta: 1,
    intelNative: 1,
    unknown: 1,
  });
  // The legacy process arch view is unchanged.
  assert.deepEqual(byName(analytics.platforms.arch), { x64: 3, arm64: 1 });
});

test('a v2 database migrates in place, keeping old rows as unknown hardware', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-migrate-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const dbPath = join(dir, 'old.db');
  const old = new DatabaseSync(dbPath);
  old.exec(`
    CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL);
    CREATE TABLE installs (
      install_id TEXT PRIMARY KEY, delete_token_hash TEXT NOT NULL, first_day TEXT NOT NULL,
      first_version TEXT, last_version TEXT, country TEXT NOT NULL DEFAULT 'ZZ',
      privacy_version TEXT, created_at INTEGER NOT NULL, last_seen_at INTEGER NOT NULL
    );
    CREATE TABLE daily_active (
      day TEXT NOT NULL, install_id TEXT NOT NULL, version TEXT NOT NULL, macos TEXT NOT NULL,
      arch TEXT NOT NULL, country TEXT NOT NULL DEFAULT 'ZZ', first_seen_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL, PRIMARY KEY (day, install_id)
    );
    CREATE TABLE events (
      install_id TEXT NOT NULL, event_key TEXT NOT NULL, day TEXT NOT NULL, type TEXT NOT NULL,
      name TEXT NOT NULL, version TEXT NOT NULL DEFAULT '', count INTEGER NOT NULL DEFAULT 1,
      updated_at INTEGER NOT NULL, PRIMARY KEY (install_id, event_key, day)
    );
    CREATE TABLE ingest_daily (day TEXT PRIMARY KEY, batches INTEGER NOT NULL DEFAULT 0, events INTEGER NOT NULL DEFAULT 0, rejected INTEGER NOT NULL DEFAULT 0, last_batch_at INTEGER);
    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE admin_sessions (token_hash TEXT PRIMARY KEY, username TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL);
    INSERT INTO schema_migrations(version, applied_at) VALUES (1, 0), (2, 0);
    INSERT INTO installs(install_id, delete_token_hash, first_day, first_version, last_version, country, privacy_version, created_at, last_seen_at)
      VALUES ('install_0000000000000001', 'hash', '2026-12-20', '2.1.1', '2.1.1', 'ZZ', '2026-12-17', 0, 0);
    INSERT INTO daily_active(day, install_id, version, macos, arch, country, first_seen_at, updated_at)
      VALUES ('2026-12-26', 'install_0000000000000001', '2.1.1', '26', 'x64', 'ZZ', 0, 0);
  `);
  old.close();

  const store = new InsightsStore(dbPath);
  t.after(() => store.close());
  const columns = (store.db.prepare('PRAGMA table_info(daily_active)').all() as Record<string, unknown>[]).map((row) =>
    String(row.name),
  );
  assert.ok(columns.includes('hardware_arch'));
  assert.ok(columns.includes('process_arch'));
  assert.ok(columns.includes('translation'));

  const analytics = store.analytics(30, 5, new Date('2026-12-27T12:00:00Z')) as Record<string, any>;
  const byName = (rows: { name: string; installs: number }[]) =>
    Object.fromEntries(rows.map((row) => [row.name, row.installs]));
  assert.deepEqual(byName(analytics.platforms.hardware_arch), { unknown: 1 });
  assert.deepEqual(byName(analytics.platforms.runtime), { unknown: 1 });
  assert.deepEqual(byName(analytics.platforms.arch), { x64: 1 });
});
