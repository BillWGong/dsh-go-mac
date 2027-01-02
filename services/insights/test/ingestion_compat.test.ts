import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { DIAGNOSTIC_CODES } from '../src/types.ts';
import { addDays, compareVersions, InsightsStore, isPrereleaseVersion } from '../src/store.ts';
import { adminJson, apiGet, createKey, harness, ingest, installId, login, post } from './helpers.ts';

test('ingestion reports window (14 d) and lifetime totals explicitly', async (t) => {
  const clock = { now: new Date('2027-01-02T12:00:00Z') };
  const h = await harness(clock);
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Ingestion', scopes: ['ingestion:read'] });

  await ingest(h, installId(1), '2027-01-02', {
    events: [{ key: 'feature_use:chat:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'feature_use', name: 'chat', version: '2.4.1-rc.3', count: 3 }],
  });
  await ingest(h, installId(2), '2027-01-02');

  // Simulate a long-lived deployment: old daily row + lifetime counters.
  const oldDay = addDays('2027-01-02', -30);
  h.store.db
    .prepare('INSERT INTO ingest_daily(day, batches, events, rejected, last_batch_at) VALUES (?, 40, 400, 2, ?)')
    .run(oldDay, clock.now.getTime() - 30 * 86_400_000);
  h.store.db.prepare("UPDATE meta SET value = CAST(value AS INTEGER) + 40 WHERE key = 'total_batches'").run();
  h.store.db.prepare("UPDATE meta SET value = CAST(value AS INTEGER) + 400 WHERE key = 'total_events'").run();
  h.store.db
    .prepare("INSERT INTO meta(key, value) VALUES ('rejected_batches', '2') ON CONFLICT(key) DO UPDATE SET value = CAST(CAST(meta.value AS INTEGER) + 2 AS TEXT)")
    .run();

  const dashboard = (await adminJson(h, cookie, '/api/dashboard/v1/analytics?days=30')).body.ingestion;
  const api = (await apiGet(h, '/api/v1/ingestion', secret)).body.data.ingestion;
  for (const ingestion of [dashboard, api]) {
    assert.equal(ingestion.windowDays, 14);
    assert.equal(ingestion.series.length, 14);
    assert.equal(ingestion.windowBatches, 2);
    assert.equal(ingestion.windowEvents, 3);
    assert.equal(ingestion.windowRejected, 0);
    assert.equal(ingestion.lifetimeBatches, 42);
    assert.equal(ingestion.lifetimeEvents, 403);
    assert.equal(ingestion.lifetimeRejected, 2);
    // Legacy fields stay as lifetime aliases.
    assert.equal(ingestion.totalBatches, ingestion.lifetimeBatches);
    assert.equal(ingestion.totalEvents, ingestion.lifetimeEvents);
    assert.equal(ingestion.rejectedBatches, ingestion.lifetimeRejected);
    assert.ok(!ingestion.series.some((row: any) => row.day === oldDay), 'window series must not include days older than 14');
  }
  assert.deepEqual(api, dashboard);

  // Agent context compact/ full annotate the same windows.
  const fullKey = await createKey(h, cookie, { name: 'Full', template: 'ai-agent' });
  const full = (await apiGet(h, '/api/v1/agent/context?mode=full', fullKey.secret)).body.data;
  assert.equal(full.ingestion.windowBatches, 2);
  assert.equal(full.ingestion.lifetimeBatches, 42);
  const compact = (await apiGet(h, '/api/v1/agent/context', fullKey.secret)).body.data;
  assert.equal(compact.ingestion.windowBatches, 2);
  assert.equal(compact.ingestion.lifetimeBatches, 42);
});

test('release candidates are accepted, ordered correctly and never reported as latest official', async (t) => {
  assert.ok(compareVersions('2.4.1-rc.3', '2.4.1') < 0);
  assert.ok(compareVersions('2.4.1-rc.3', '2.4.1-rc.10') < 0);
  assert.ok(compareVersions('2.4.1-rc.2', '2.4.1-rc.3') < 0);
  assert.ok(compareVersions('2.4.1', '2.4.0') > 0);
  assert.ok(compareVersions('2.4.1.2', '2.4.1') > 0);
  assert.ok(compareVersions('2.4.1-rc.3', '2.4.0') > 0);
  assert.equal(compareVersions('2.4.1', '2.4.1'), 0);
  assert.equal(isPrereleaseVersion('2.4.1-rc.3'), true);
  assert.equal(isPrereleaseVersion('2.4.1'), false);

  const h = await harness({ now: new Date('2027-01-02T12:00:00Z') });
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Versions', scopes: ['versions:read', 'summary:read'] });

  // Only a release candidate exists: it is labelled as prerelease.
  await ingest(h, installId(1), '2027-01-02', {
    active: { day: '2027-01-02', version: '2.4.1-rc.3', macos: '15', arch: 'arm64' },
    events: [{ key: 'update_event:detected:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'update_event', name: 'detected', version: '2.4.1-rc.3' }],
  });
  let versions = (await apiGet(h, '/api/v1/versions', secret)).body.data;
  assert.equal(versions.latestVersion, '2.4.1-rc.3');
  assert.equal(versions.latestVersionIsPrerelease, true);
  assert.equal(versions.latestPrerelease, '2.4.1-rc.3');
  assert.equal(versions.versions[0].prerelease, true);
  assert.equal(versions.versions[0].isLatest, true);
  assert.equal(versions.versions[0].isLatestPrerelease, true);

  // A stable version exists: the candidate is no longer the latest official version.
  await ingest(h, installId(2), '2027-01-02', { active: { day: '2027-01-02', version: '2.4.0', macos: '15', arch: 'arm64' } });
  versions = (await apiGet(h, '/api/v1/versions', secret)).body.data;
  assert.equal(versions.latestVersion, '2.4.0');
  assert.equal(versions.latestVersionIsPrerelease, false);
  assert.equal(versions.latestPrerelease, '2.4.1-rc.3');
  const rc = versions.versions.find((v: any) => v.version === '2.4.1-rc.3');
  assert.equal(rc.isLatest, false);
  assert.equal(rc.prerelease, true);
  assert.equal(versions.versions.find((v: any) => v.version === '2.4.0').isLatest, true);

  // Both the candidate and its stable release are present: 2.4.1 wins.
  await ingest(h, installId(3), '2027-01-02', { active: { day: '2027-01-02', version: '2.4.1', macos: '15', arch: 'arm64' } });
  versions = (await apiGet(h, '/api/v1/versions', secret)).body.data;
  assert.equal(versions.latestVersion, '2.4.1');
  assert.equal(versions.latestVersionIsPrerelease, false);
  assert.equal(versions.latestPrerelease, '2.4.1-rc.3');
  const summary = (await apiGet(h, '/api/v1/summary', secret)).body.data.kpis;
  assert.equal(summary.latestVersion, '2.4.1');
  assert.equal(summary.latestVersionInstalls, 1);
  assert.equal(summary.latestVersionAdoption, 0.333);
});

test('clients without task outcome events are not counted as task failures', async (t) => {
  const h = await harness({ now: new Date('2027-01-02T12:00:00Z') });
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Activation', template: 'ai-agent' });

  // Three old clients (2.1.1) active with a chat event but no task outcome events.
  for (let i = 1; i <= 3; i += 1) {
    await ingest(h, installId(i), '2027-01-02', {
      active: { day: '2027-01-02', version: '2.1.1', macos: '13', arch: 'x64' },
      events: [{ key: `feature_use:chat:2.1.1:20270102`, day: '2027-01-02', type: 'feature_use', name: 'chat', version: '2.1.1' }],
    });
  }
  // Two installs that do report outcomes: one done, one failed.
  await ingest(h, installId(4), '2027-01-02', {
    events: [
      { key: 'feature_use:first_send:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'feature_use', name: 'first_send', version: '2.4.1-rc.3' },
      { key: 'feature_use:task_done:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'feature_use', name: 'task_done', version: '2.4.1-rc.3' },
    ],
  });
  await ingest(h, installId(5), '2027-01-02', {
    events: [
      { key: 'feature_use:first_send:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'feature_use', name: 'first_send', version: '2.4.1-rc.3' },
      { key: 'feature_use:task_failed:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'feature_use', name: 'task_failed', version: '2.4.1-rc.3' },
    ],
  });

  const dashboard = (await adminJson(h, cookie, '/api/dashboard/v1/analytics?days=30')).body;
  const api = (await apiGet(h, '/api/v1/activation', secret)).body.data;
  assert.deepEqual(api.activation, dashboard.activation);
  assert.equal(api.activation.firstSendInstalls, 2);
  assert.equal(api.activation.resultObservedInstalls, 2);
  assert.equal(api.activation.firstTaskCompletedInstalls, 1);
  assert.equal(api.activation.firstTaskCompletionRate, 0.5);
  assert.equal(api.metrics.firstTaskCompletionRate.value, 0.5);
  assert.equal(api.metrics.firstTaskCompletionRate.denominator, 2, 'old clients are excluded from the denominator');
  assert.ok(api.metrics.firstTaskCompletionRate.note.includes('excluded, not counted as failures'));
  assert.equal(dashboard.coverage.withTaskOutcome, 2);
  assert.equal(dashboard.coverage.activeInstalls, 5);
});

test('UTC day boundaries and last batch time are consistent', async (t) => {
  const clock = { now: new Date('2027-01-02T23:59:59Z') };
  const h = await harness(clock);
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'UTC', template: 'ai-agent' });

  await ingest(h, installId(1), '2027-01-02');
  let analytics = (await adminJson(h, cookie, '/api/dashboard/v1/analytics?days=7')).body;
  assert.equal(analytics.utcDay, '2027-01-02');
  assert.equal(analytics.asOfDay, '2027-01-02');
  assert.equal(analytics.ingestion.lastBatchAt, clock.now.getTime());
  assert.equal(analytics.ingestion.series.at(-1).day, '2027-01-02');
  assert.equal(analytics.ingestion.series.at(-1).batches, 1);

  // One second later it is the next UTC day.
  clock.now = new Date('2027-01-03T00:00:01Z');
  await ingest(h, installId(2), '2027-01-03');
  analytics = (await adminJson(h, cookie, '/api/dashboard/v1/analytics?days=7')).body;
  assert.equal(analytics.utcDay, '2027-01-03');
  assert.equal(analytics.asOfDay, '2027-01-03');
  assert.equal(analytics.ingestion.lastBatchAt, clock.now.getTime());
  assert.equal(analytics.ingestion.series.at(-1).day, '2027-01-03');
  assert.equal(analytics.ingestion.series.at(-1).batches, 1);
  const summary = (await apiGet(h, '/api/v1/summary', secret)).body;
  assert.equal(summary.asOfDay, '2027-01-03');
  assert.equal(summary.completeness.lastBatchAtIso, '2027-01-03T00:00:01.000Z');

  // A client in UTC+8 at 00:30 local still reports the previous UTC day.
  clock.now = new Date('2027-01-03T16:30:00Z'); // 2027-01-04 00:30 in UTC+8
  await ingest(h, installId(3), '2027-01-03');
  const stored = h.store.db.prepare('SELECT day FROM daily_active WHERE install_id = ?').get(installId(3)) as Record<string, unknown>;
  assert.equal(stored.day, '2027-01-03', 'the reported UTC day is stored as-is, not shifted by the server day');
  // Future UTC days are rejected.
  const future = await post(h.base, '/api/insights/v1/batch', {
    schema: 1,
    client: 'dsh-go-mac/2.4.1-mac',
    appVersion: '2.4.1-rc.3',
    installId: installId(4),
    deleteToken: 'A'.repeat(43),
    privacyVersion: '2027-01-01',
    active: { day: '2027-01-05', version: '2.4.1-rc.3', macos: '15', arch: 'arm64' },
  });
  assert.equal(future.status, 400);
});

test('all 25 rc.3 diagnostic codes and system_quit are ingested and exposed', async (t) => {
  const h = await harness({ now: new Date('2027-01-02T12:00:00Z') });
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Diag', template: 'ai-agent' });

  assert.equal(DIAGNOSTIC_CODES.length, 25);
  const events = DIAGNOSTIC_CODES.map((code) => ({
    key: `stability:${code}:2.4.1-rc.3:20270102`,
    day: '2027-01-02',
    type: 'stability',
    name: code,
    version: '2.4.1-rc.3',
    count: 1,
  }));
  events.push({ key: 'stability:system_quit:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'stability', name: 'system_quit', version: '2.4.1-rc.3', count: 1 } as any);
  events.push({ key: 'stability:error_network:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'stability', name: 'error_network', version: '2.4.1-rc.3', count: 2 } as any);
  events.push({ key: 'stability:session_start:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'stability', name: 'session_start', version: '2.4.1-rc.3', count: 1 } as any);
  await ingest(h, installId(1), '2027-01-02', {
    active: { day: '2027-01-02', version: '2.4.1-rc.3', macos: '15', arch: 'arm64' },
    events,
  });
  const stability = (await apiGet(h, '/api/v1/stability', secret)).body.data.stability;
  const codes = stability.diagnosticCodes.map((entry: any) => `diag_${entry.code}`);
  for (const code of DIAGNOSTIC_CODES) assert.ok(codes.includes(code), `missing diagnostic code ${code}`);
  assert.equal(stability.diagnosticCodes.length, 25);
  assert.equal(stability.systemQuitInstalls, 1);
  assert.equal(stability.errorCategories.find((c: any) => c.category === 'network')?.uses, 2);
  assert.equal(stability.byVersion[0].version, '2.4.1-rc.3');
});

test('database migration v4 is additive, repeatable and keeps existing data', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-migrate-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  const path = join(dir, 'prod-like.db');

  // Create a v4 database with data, then rewind it to a v3 database
  // (no API tables, migration version 3) to simulate upgrading an old server.
  const first = new InsightsStore(path);
  first.ingest(
    {
      schema: 1,
      client: 'dsh-go-mac/2.4.1-mac',
      appVersion: '2.4.1-rc.3',
      installId: installId(7),
      deleteToken: 'A'.repeat(43),
      privacyVersion: '2027-01-01',
      active: { day: '2027-01-02', version: '2.4.1-rc.3', macos: '15', arch: 'arm64' },
      events: [{ key: 'feature_use:chat:2.4.1-rc.3:20270102', day: '2027-01-02', type: 'feature_use', name: 'chat', version: '2.4.1-rc.3' }],
    } as any,
    'JP',
    new Date('2027-01-02T12:00:00Z'),
  );
  first.createApiKey({
    id: 'abcdef012345',
    name: 'Existing key',
    description: '',
    secretHash: 'f'.repeat(64),
    prefix: 'dshi_live_abcdef012345',
    suffix: '1234',
    scopes: ['summary:read'],
    createdAt: 1,
    expiresAt: 2,
    rateLimit: 30,
  });
  const before = JSON.stringify({
    installs: first.db.prepare('SELECT * FROM installs').all(),
    daily: first.db.prepare('SELECT * FROM daily_active').all(),
    events: first.db.prepare('SELECT * FROM events').all(),
    ingest: first.db.prepare('SELECT * FROM ingest_daily').all(),
    meta: first.db.prepare('SELECT * FROM meta ORDER BY key').all(),
  });
  const analyticsBefore = JSON.stringify(first.analytics(30, 5, new Date('2027-01-02T12:00:00Z')));
  first.close();

  // Simulate a v3 database: drop API tables and remove migration 4.
  const raw = new InsightsStore(path);
  raw.db.exec('DROP TABLE api_keys; DROP TABLE api_usage; DROP TABLE api_audit_logs; DELETE FROM schema_migrations WHERE version = 4;');
  assert.equal(raw.schemaVersion(), 3);
  const tables = (raw.db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").all() as Record<string, unknown>[]).map((r) => r.name);
  assert.ok(!tables.includes('api_keys'));
  raw.close();

  // Re-open: migration 4 runs on the old database.
  const upgraded = new InsightsStore(path);
  assert.equal(upgraded.schemaVersion(), 4);
  const after = JSON.stringify({
    installs: upgraded.db.prepare('SELECT * FROM installs').all(),
    daily: upgraded.db.prepare('SELECT * FROM daily_active').all(),
    events: upgraded.db.prepare('SELECT * FROM events').all(),
    ingest: upgraded.db.prepare('SELECT * FROM ingest_daily').all(),
    meta: upgraded.db.prepare('SELECT * FROM meta ORDER BY key').all(),
  });
  assert.equal(after, before, 'migration must not rewrite existing analytics rows');
  assert.equal(JSON.stringify(upgraded.analytics(30, 5, new Date('2027-01-02T12:00:00Z'))), analyticsBefore);
  const tablesAfter = (upgraded.db.prepare("SELECT name FROM sqlite_master WHERE type = 'table'").all() as Record<string, unknown>[]).map((r) => r.name);
  for (const name of ['api_keys', 'api_usage', 'api_audit_logs']) assert.ok(tablesAfter.includes(name), name);
  const indexes = (upgraded.db.prepare("SELECT name FROM sqlite_master WHERE type = 'index'").all() as Record<string, unknown>[]).map((r) => r.name);
  assert.ok(indexes.includes('idx_api_usage_day'));
  assert.ok(indexes.includes('idx_api_audit_at'));
  upgraded.close();

  // Running the migration again is a no-op (repeatable).
  const again = new InsightsStore(path);
  assert.equal(again.schemaVersion(), 4);
  assert.equal(JSON.stringify(again.analytics(30, 5, new Date('2027-01-02T12:00:00Z'))), analyticsBefore);
  const migrations = again.db.prepare('SELECT version FROM schema_migrations ORDER BY version').all() as Record<string, unknown>[];
  assert.deepEqual(migrations.map((row) => Number(row.version)), [1, 2, 3, 4]);
  again.close();

  // A fresh database runs all migrations in order.
  const fresh = new InsightsStore(join(dir, 'fresh.db'));
  assert.equal(fresh.schemaVersion(), 4);
  fresh.close();
});
