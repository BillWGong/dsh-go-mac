import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { DatabaseSync } from 'node:sqlite';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { InsightsStore, utcDay } from '../src/store.ts';
import type { WireBatch, WireEvent } from '../src/types.ts';

const TOKEN = 'A'.repeat(43);

function event(day: string, name = 'chat', count = 1, key = `feature_use:${name}`): WireEvent {
  return { key, day, type: 'feature_use', name, count };
}

function batch(day: string, events: WireEvent[], install = 'install_0000000000000001'): WireBatch {
  return {
    schema: 1,
    client: 'dsh-go-mac/2.1.1',
    appVersion: '2.1.1',
    installId: install,
    deleteToken: TOKEN,
    privacyVersion: '2026-12-17',
    active: { day, version: '2.1.1', macos: '26', arch: 'arm64' },
    events,
  };
}

function tempStore(t: { after: (fn: () => void) => void }): InsightsStore {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-crossday-'));
  const store = new InsightsStore(join(dir, 'test.db'));
  t.after(() => {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  });
  return store;
}

function chatTotal(store: InsightsStore, install = 'install_0000000000000001'): number {
  const row = store.db
    .prepare(`SELECT COALESCE(SUM(count), 0) AS n FROM events WHERE install_id = ? AND type = 'feature_use' AND name = 'chat'`)
    .get(install) as Record<string, unknown>;
  return Number(row.n);
}

function chatByDay(store: InsightsStore): Record<string, number> {
  const rows = store.db
    .prepare(`SELECT day, count FROM events WHERE type = 'feature_use' AND name = 'chat' ORDER BY day`)
    .all() as Record<string, unknown>[];
  return Object.fromEntries(rows.map((row) => [String(row.day), Number(row.count)]));
}

test('same-day snapshots stay idempotent at the highest count', (t) => {
  const now = new Date('2026-12-25T12:00:00Z');
  const store = tempStore(t);
  const day = utcDay(now);
  store.ingest(batch(day, [event(day, 'chat', 3)]), 'ZZ', now);
  store.ingest(batch(day, [event(day, 'chat', 5)]), 'ZZ', now);
  store.ingest(batch(day, [event(day, 'chat', 5)]), 'ZZ', now);
  // A stale snapshot retransmitted after a newer one must not lower the count.
  store.ingest(batch(day, [event(day, 'chat', 3)]), 'ZZ', now);
  assert.equal(chatTotal(store), 5);
  assert.deepEqual(chatByDay(store), { [day]: 5 });
});

test('cross-day events with the same key accumulate; retransmits and reordering stay exact', (t) => {
  const now = new Date('2026-12-25T12:00:00Z');
  const day1 = '2026-12-23';
  const day2 = '2026-12-24';
  // Out of order: the newer day arrives first.
  const store = tempStore(t);
  store.ingest(batch(day2, [event(day2, 'chat', 5)]), 'ZZ', now);
  store.ingest(batch(day1, [event(day1, 'chat', 3)]), 'ZZ', now);
  assert.equal(chatTotal(store), 8);
  assert.deepEqual(chatByDay(store), { [day1]: 3, [day2]: 5 });
  // Retransmitting both days changes nothing.
  store.ingest(batch(day1, [event(day1, 'chat', 3)]), 'ZZ', now);
  store.ingest(batch(day2, [event(day2, 'chat', 5)]), 'ZZ', now);
  assert.equal(chatTotal(store), 8);
  assert.deepEqual(chatByDay(store), { [day1]: 3, [day2]: 5 });
});

test('in-order cross-day snapshots add up to the sum of daily maxima', (t) => {
  const now = new Date('2026-12-25T12:00:00Z');
  const store = tempStore(t);
  store.ingest(batch('2026-12-24', [event('2026-12-24', 'chat', 3)]), 'ZZ', now);
  store.ingest(batch('2026-12-25', [event('2026-12-25', 'chat', 5)]), 'ZZ', now);
  store.ingest(batch('2026-12-25', [event('2026-12-25', 'chat', 5)]), 'ZZ', now);
  assert.equal(chatTotal(store), 8);
});

test('deleting an install clears every day of its events', (t) => {
  const now = new Date('2026-12-25T12:00:00Z');
  const store = tempStore(t);
  store.ingest(batch('2026-12-23', [event('2026-12-23')]), 'ZZ', now);
  store.ingest(batch('2026-12-24', [event('2026-12-24')]), 'ZZ', now);
  store.deleteInstall('install_0000000000000001', TOKEN);
  assert.equal(chatTotal(store), 0);
});

test('v1 database migrates to day-scoped keys without losing rows', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-migrate-'));
  const path = join(dir, 'legacy.db');
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const legacy = new DatabaseSync(path);
  legacy.exec(`
    CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at INTEGER NOT NULL);
    INSERT INTO schema_migrations(version, applied_at) VALUES (1, 1);
    CREATE TABLE installs (
      install_id TEXT PRIMARY KEY, delete_token_hash TEXT NOT NULL, first_day TEXT NOT NULL,
      first_version TEXT, last_version TEXT, country TEXT NOT NULL DEFAULT 'ZZ', privacy_version TEXT,
      created_at INTEGER NOT NULL, last_seen_at INTEGER NOT NULL
    );
    CREATE TABLE daily_active (
      day TEXT NOT NULL, install_id TEXT NOT NULL, version TEXT NOT NULL, macos TEXT NOT NULL,
      arch TEXT NOT NULL, country TEXT NOT NULL DEFAULT 'ZZ', first_seen_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL, PRIMARY KEY (day, install_id)
    );
    CREATE TABLE events (
      install_id TEXT NOT NULL, event_key TEXT NOT NULL, day TEXT NOT NULL, type TEXT NOT NULL,
      name TEXT NOT NULL, version TEXT NOT NULL DEFAULT '', count INTEGER NOT NULL DEFAULT 1,
      updated_at INTEGER NOT NULL, PRIMARY KEY (install_id, event_key)
    );
    CREATE TABLE ingest_daily (
      day TEXT PRIMARY KEY, batches INTEGER NOT NULL DEFAULT 0, events INTEGER NOT NULL DEFAULT 0,
      rejected INTEGER NOT NULL DEFAULT 0, last_batch_at INTEGER
    );
    CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE admin_sessions (
      token_hash TEXT PRIMARY KEY, username TEXT NOT NULL, created_at INTEGER NOT NULL, expires_at INTEGER NOT NULL
    );
    INSERT INTO events(install_id, event_key, day, type, name, version, count, updated_at)
      VALUES ('install_legacy00000001', 'feature_use:chat', '2026-12-20', 'feature_use', 'chat', '', 4, 1);
  `);
  legacy.close();

  const store = new InsightsStore(path);
  t.after(() => store.close());
  assert.equal(store.schemaVersion(), 4);
  const legacyRow = store.db.prepare('SELECT day, count FROM events').get() as Record<string, unknown>;
  assert.equal(legacyRow.day, '2026-12-20');
  assert.equal(Number(legacyRow.count), 4);

  // The legacy key can now be stored again on a new day without overwriting history.
  const now = new Date('2026-12-25T12:00:00Z');
  store.ingest(batch('2026-12-21', [event('2026-12-21', 'chat', 6)], 'install_legacy00000001'), 'ZZ', now);
  const total = store.db
    .prepare("SELECT COALESCE(SUM(count), 0) AS n FROM events WHERE install_id = 'install_legacy00000001'")
    .get() as Record<string, unknown>;
  assert.equal(Number(total.n), 10);
});

test('activation metrics: first task completion, task success and revisit after first send', (t) => {
  const now = new Date('2026-12-25T12:00:00Z');
  const day = utcDay(now);
  const store = tempStore(t);
  const install1 = 'install_activation0001';
  const install2 = 'install_activation0002';
  store.ingest(
    batch(
      addDay(day, -2),
      [
        event(addDay(day, -2), 'first_send', 1),
        event(addDay(day, -2), 'first_reply', 1),
        event(addDay(day, -2), 'first_task_done', 1),
        event(addDay(day, -2), 'task_done', 2),
        event(addDay(day, -2), 'task_failed', 1),
      ],
      install1,
    ),
    'ZZ',
    new Date(`${addDay(day, -2)}T12:00:00Z`),
  );
  store.ingest(batch(day, [event(day, 'chat', 1)], install1), 'ZZ', now);
  store.ingest(
    batch(addDay(day, -1), [event(addDay(day, -1), 'first_send', 1), event(addDay(day, -1), 'task_cancelled', 1)], install2),
    'ZZ',
    new Date(`${addDay(day, -1)}T12:00:00Z`),
  );
  const analytics = store.analytics(30, 5, now) as Record<string, any>;
  const activation = analytics.activation;
  assert.equal(activation.firstSendInstalls, 2);
  assert.equal(activation.firstTaskCompletionRate, 0.5);
  assert.equal(activation.taskSuccessRate, 0.5);
  assert.equal(activation.tasks.done, 2);
  assert.equal(activation.tasks.cancelled, 1);
  assert.equal(activation.revisitAfterFirstSendRate, 0.5);
});

test('stability by version compares install-days with install-days', (t) => {
  const now = new Date('2026-12-25T12:00:00Z');
  const day = utcDay(now);
  const store = tempStore(t);
  const events: WireEvent[] = [
    { key: 'stab:session', day, type: 'stability', name: 'session_start', version: '2.4.0' },
    { key: 'stab:abnormal', day, type: 'stability', name: 'abnormal_exit', version: '2.4.0' },
  ];
  store.ingest(batch(day, events), 'ZZ', now);
  const analytics = store.analytics(30, 5, now) as Record<string, any>;
  const row = analytics.stability.byVersion.find((v: any) => v.version === '2.4.0');
  assert.equal(row.sessions, 1);
  assert.equal(row.abnormalSessions, 1);
  assert.equal(row.sessionCrashFreeRate, 0);
});

function addDay(day: string, delta: number): string {
  const date = new Date(`${day}T00:00:00Z`);
  date.setUTCDate(date.getUTCDate() + delta);
  return date.toISOString().slice(0, 10);
}

test('mixed 2.1.1 and 2.4.0 daily keys reconcile on read without altering existing rows', (t) => {
  const store = tempStore(t);
  const now = new Date('2026-12-30T12:00:00Z');
  const day = utcDay(now);
  for (const [key, count] of [['feature_use:chat:', 5], ['feature_use:chat:20261230', 7], ['feature_use:chat:', 4]] as const) {
    store.ingest(batch(day, [event(day, 'chat', count, key)]), 'ZZ', now);
  }
  const read = () => (store.analytics(30, 5, now).features as { feature: string; uses: number }[]).find(f => f.feature === 'chat')!.uses;
  assert.equal(read(), 7);
  assert.equal(chatTotal(store), 12);
  store.ingest(batch(day, [event(day, 'chat', 2, 'different:20261230')]), 'ZZ', now);
  store.ingest(batch('2026-12-29', [event('2026-12-29', 'chat', 3, 'feature_use:chat:')]), 'ZZ', now);
  store.ingest(batch(day, [event(day, 'chat', 2, 'feature_use:chat:')], 'install_another_001'), 'ZZ', now);
  assert.equal(read(), 14);
});

test('first milestones deduplicate legacy repeats and require a matching sender and day', (t) => {
  const store = tempStore(t);
  const now = new Date('2026-12-30T12:00:00Z');
  const day = utcDay(now);
  const yesterday = addDay(day, -1);
  const read = () => (store.analytics(30, 5, now) as Record<string, any>).activation;
  store.ingest(batch(day, [event(day, 'first_send', 10)]), 'ZZ', now);
  store.ingest(batch(day, [event(day, 'first_task_done')], 'install_unrelated_01'), 'ZZ', now);
  store.ingest(batch(yesterday, [event(yesterday, 'first_task_done')]), 'ZZ', now);
  assert.equal(read().firstTaskCompletionRate, null);
  assert.equal(read().firstSendInstalls, 1);
  assert.equal(read().revisitAfterFirstSendRate, null);
  assert.equal(read().stages.find((s: any) => s.stage === 'first_send').uses, 1);
  store.ingest(batch(day, [event(day, 'task_failed')]), 'ZZ', now);
  assert.equal(read().firstTaskCompletionRate, 0);
  store.ingest(batch(day, [event(day, 'task_done')]), 'ZZ', now);
  assert.equal(read().firstTaskCompletionRate, 1);
  assert.equal(read().taskSuccessRate, 0.5);
});

test('repeated task use needs two distinct success days in the last seven UTC days', (t) => {
  const store = tempStore(t);
  const now = new Date('2026-12-30T12:00:00Z');
  const day = utcDay(now);
  const repeat = () => (store.analytics(30, 5, now) as Record<string, any>).activation.repeatTaskInstalls7d;
  store.ingest(batch(day, [event(day, 'task_done', 32)]), 'ZZ', now);
  store.ingest(batch(addDay(day, -7), [event(addDay(day, -7), 'task_done')]), 'ZZ', now);
  store.ingest(batch(addDay(day, -3), [event(addDay(day, -3), 'task_cancelled')]), 'ZZ', now);
  assert.equal(repeat(), 0);
  store.ingest(batch(addDay(day, -6), [event(addDay(day, -6), 'task_done')]), 'ZZ', now);
  assert.equal(repeat(), 1);
});
