import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { hashPassword } from '../src/auth.ts';
import type { Config } from '../src/config.ts';
import { createInsightsServer } from '../src/server.ts';
import { addDays, InsightsStore, utcDay } from '../src/store.ts';

const PASSWORD = 'correct horse battery staple 42';

interface Harness {
  base: string;
  store: InsightsStore;
  close: () => Promise<void>;
  config: Config;
}

async function harness(now = new Date(), overrides: Partial<Config> = {}): Promise<Harness> {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-test-'));
  const store = new InsightsStore(join(dir, 'test.db'));
  const config: Config = {
    host: '127.0.0.1',
    port: 0,
    dbPath: join(dir, 'test.db'),
    adminUser: 'admin',
    adminPasswordHash: hashPassword(PASSWORD),
    sessionTtlMs: 3_600_000,
    retentionDays: 400,
    geoMinSample: 5,
    maxBodyBytes: 4096,
    trustProxyHeaders: true,
    ...overrides,
  };
  const server = createInsightsServer({ store, config, now: () => now });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as AddressInfo).port;
  return {
    base: `http://127.0.0.1:${port}`,
    store,
    config,
    close: async () => {
      await new Promise<void>((resolve) => server.close(() => resolve()));
      store.close();
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

function installId(n: number): string {
  return `install_${String(n).padStart(16, '0')}`;
}
const TOKEN = 'A'.repeat(43);

function batch(id: string, day: string, extra: Record<string, unknown> = {}) {
  return {
    schema: 1,
    client: 'dsh-go-mac/2.0.0-mac',
    appVersion: '2.0.0',
    installId: id,
    deleteToken: TOKEN,
    privacyVersion: '2026-12-17',
    active: { day, version: '2.0.0', macos: '15', arch: 'arm64' },
    ...extra,
  };
}

async function post(base: string, path: string, body: unknown, headers: Record<string, string> = {}) {
  return fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...headers },
    body: JSON.stringify(body),
  });
}

async function login(base: string): Promise<string> {
  const response = await post(base, '/api/dashboard/v1/login', { username: 'admin', password: PASSWORD });
  assert.equal(response.status, 200);
  const cookie = response.headers.get('set-cookie');
  assert.ok(cookie && cookie.includes('HttpOnly'));
  return cookie.split(';')[0]!;
}

test('health and meta are public and minimal', async () => {
  const h = await harness();
  try {
    const health = await fetch(`${h.base}/api/insights/v1/health`);
    assert.equal(health.status, 200);
    const healthBody = (await health.json()) as Record<string, unknown>;
    assert.equal(healthBody.ok, true);
    assert.equal(healthBody.service, 'dsh-insights');

    const meta = await fetch(`${h.base}/api/insights/v1/meta`);
    assert.equal(meta.status, 200);
    const metaBody = (await meta.json()) as Record<string, unknown>;
    assert.equal(metaBody.schema, 1);
    assert.equal(typeof metaBody.privacyVersion, 'string');
  } finally {
    await h.close();
  }
});

test('batch ingest is idempotent and rejects unknown or invalid fields', async () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const h = await harness(now);
  try {
    const day = utcDay(now);
    const payload = batch(installId(1), day, {
      events: [
        { key: `model_use:${day}:deepseek-chat`, day, type: 'model_use', name: 'deepseek-chat' },
        { key: `feature_use:${day}:chat`, day, type: 'feature_use', name: 'chat', count: 3 },
      ],
    });
    const first = await post(h.base, '/api/insights/v1/batch', payload, { 'cf-ipcountry': 'JP' });
    assert.equal(first.status, 200);
    const firstBody = (await first.json()) as Record<string, unknown>;
    assert.equal(firstBody.accepted, 3);
    assert.equal(firstBody.duplicates, 0);

    // Same batch again: no double counting.
    const second = await post(h.base, '/api/insights/v1/batch', payload, { 'cf-ipcountry': 'JP' });
    const secondBody = (await second.json()) as Record<string, unknown>;
    assert.equal(secondBody.duplicates, 3);

    const count = (sql: string) => h.store.db.prepare(sql).get() as Record<string, unknown>;
    assert.equal(Number(count('SELECT COUNT(*) AS n FROM events').n), 2);
    assert.equal(Number(count('SELECT COUNT(*) AS n FROM daily_active').n), 1);

    const unknownField = await post(h.base, '/api/insights/v1/batch', { ...payload, email: 'x@example.com' });
    assert.equal(unknownField.status, 400);

    const badModel = await post(
      h.base,
      '/api/insights/v1/batch',
      batch(installId(2), day, {
        events: [{ key: 'k', day, type: 'model_use', name: 'some-private-model-name' }],
      }),
    );
    assert.equal(badModel.status, 400);

    const futureDay = await post(h.base, '/api/insights/v1/batch', batch(installId(3), addDays(day, 1)));
    assert.equal(futureDay.status, 400);

    const malformed = await fetch(`${h.base}/api/insights/v1/batch`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: '{not json',
    });
    assert.equal(malformed.status, 400);

    const tooLarge = await post(h.base, '/api/insights/v1/batch', { ...payload, pad: 'x'.repeat(5000) });
    assert.equal(tooLarge.status, 413);

    const rawIpLeak = JSON.stringify(payload).includes('city') || JSON.stringify(payload).includes('region');
    assert.equal(rawIpLeak, false);
  } finally {
    await h.close();
  }
});

test('a different delete token cannot overwrite an existing install', async () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const h = await harness(now);
  try {
    const day = utcDay(now);
    assert.equal((await post(h.base, '/api/insights/v1/batch', batch(installId(1), day))).status, 200);
    const hijack = await post(h.base, '/api/insights/v1/batch', {
      ...batch(installId(1), day),
      deleteToken: 'B'.repeat(43),
    });
    assert.equal(hijack.status, 403);
  } finally {
    await h.close();
  }
});

test('delete removes all rows for the install and is idempotent', async () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const h = await harness(now);
  try {
    const day = utcDay(now);
    for (let i = 1; i <= 2; i += 1) {
      await post(
        h.base,
        '/api/insights/v1/batch',
        batch(installId(i), day, {
          events: [{ key: 'f', day, type: 'feature_use', name: 'chat', count: 1 }],
        }),
      );
    }
    const wrong = await fetch(`${h.base}/api/insights/v1/install`, {
      method: 'DELETE',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ installId: installId(1), deleteToken: 'B'.repeat(43) }),
    });
    assert.equal(wrong.status, 403);

    const del = await fetch(`${h.base}/api/insights/v1/install`, {
      method: 'DELETE',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ installId: installId(1), deleteToken: TOKEN }),
    });
    assert.equal(del.status, 200);
    const rows = h.store.db.prepare('SELECT COUNT(*) AS n FROM events WHERE install_id = ?').get(installId(1)) as Record<
      string,
      unknown
    >;
    assert.equal(Number(rows.n), 0);
    const active = h.store.db
      .prepare('SELECT COUNT(*) AS n FROM daily_active WHERE install_id = ?')
      .get(installId(1)) as Record<string, unknown>;
    assert.equal(Number(active.n), 0);
    const other = h.store.db
      .prepare('SELECT COUNT(*) AS n FROM daily_active WHERE install_id = ?')
      .get(installId(2)) as Record<string, unknown>;
    assert.equal(Number(other.n), 1);

    const again = await fetch(`${h.base}/api/insights/v1/install`, {
      method: 'DELETE',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ installId: installId(1), deleteToken: TOKEN }),
    });
    assert.equal(again.status, 200);
  } finally {
    await h.close();
  }
});

test('dashboard requires login, sessions work, logout invalidates', async () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const h = await harness(now);
  try {
    const unauth = await fetch(`${h.base}/api/dashboard/v1/analytics`);
    assert.equal(unauth.status, 401);
    const bad = await post(h.base, '/api/dashboard/v1/login', { username: 'admin', password: 'wrong-password-123' });
    assert.equal(bad.status, 401);

    const cookie = await login(h.base);
    const session = await fetch(`${h.base}/api/dashboard/v1/session`, { headers: { cookie } });
    const sessionBody = (await session.json()) as Record<string, unknown>;
    assert.equal(sessionBody.authenticated, true);

    const analytics = await fetch(`${h.base}/api/dashboard/v1/analytics?days=30`, { headers: { cookie } });
    assert.equal(analytics.status, 200);
    const body = (await analytics.json()) as Record<string, unknown>;
    assert.equal(body.ok, true);
    assert.ok(body.kpis);
    assert.ok(body.trends);
    assert.equal((body.trends as unknown[]).length, 30);

    const loggedOut = await fetch(`${h.base}/api/dashboard/v1/logout`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', cookie },
      body: '{}',
    });
    assert.equal(loggedOut.status, 200);
    // Logout with the old cookie must invalidate the session.
    const after = await fetch(`${h.base}/api/dashboard/v1/session`, { headers: { cookie } });
    const afterBody = (await after.json()) as Record<string, unknown>;
    assert.equal(afterBody.authenticated, false);
    void h.config;
  } finally {
    await h.close();
  }
});

test('analytics: DAU/WAU/MAU, versions, funnel, retention, stability, geo suppression', async () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const day = utcDay(now);
  const h = await harness(now);
  try {
    // 6 installs in JP, 1 in FR (below min sample 5 -> suppressed into "other").
    for (let i = 1; i <= 6; i += 1) {
      await post(h.base, '/api/insights/v1/batch', batch(installId(i), day), { 'cf-ipcountry': 'JP' });
      await post(h.base, '/api/insights/v1/batch', batch(installId(i), addDays(day, -1)), { 'cf-ipcountry': 'JP' });
    }
    await post(h.base, '/api/insights/v1/batch', batch(installId(7), day), { 'cf-ipcountry': 'FR' });

    // Install 100 was first seen 2 days ago and returned yesterday: its D1 is
    // settled because the observed UTC day has fully elapsed.
    const cohortDay = addDays(day, -2);
    const settledDay = addDays(day, -1);
    await post(
      h.base,
      '/api/insights/v1/batch',
      batch(installId(100), cohortDay, {
        events: [
          { key: `update:detected:2.1.0`, day: cohortDay, type: 'update_event', name: 'detected', version: '2.1.0' },
          { key: `update:clicked:2.1.0`, day: cohortDay, type: 'update_event', name: 'clicked', version: '2.1.0' },
          { key: `stab:session`, day: cohortDay, type: 'stability', name: 'session_start', version: '2.1.0' },
        ],
      }),
    ).then((response) => assert.equal(response.status, 200, 'first batch for the cohort install'));
    const secondBatch = await post(
      h.base,
      '/api/insights/v1/batch',
      batch(installId(100), settledDay, {
        active: { day: settledDay, version: '2.1.0', macos: '15', arch: 'arm64' },
        events: [
          { key: `update:upgraded:2.1.0`, day: settledDay, type: 'update_event', name: 'upgraded', version: '2.1.0' },
          { key: `stab:session`, day: settledDay, type: 'stability', name: 'session_start', version: '2.1.0' },
          { key: `stab:abnormal`, day: settledDay, type: 'stability', name: 'abnormal_exit', version: '2.1.0' },
          { key: `stab:err`, day: settledDay, type: 'stability', name: 'error_network', version: '2.1.0', count: 2 },
        ],
      }),
    );
    assert.equal(secondBatch.status, 200, 'second batch for the cohort install');
    // Same key on a different day must not overwrite the earlier day.
    const thirdBatch = await post(
      h.base,
      '/api/insights/v1/batch',
      batch(installId(100), day, { active: { day, version: '2.1.0', macos: '15', arch: 'arm64' } }),
    );
    assert.equal(thirdBatch.status, 200, 'third batch for the cohort install');

    const cookie = await login(h.base);
    const response = await fetch(`${h.base}/api/dashboard/v1/analytics?days=30`, { headers: { cookie } });
    const body = (await response.json()) as Record<string, any>;
    assert.equal(body.kpis.dau, 8);
    assert.equal(body.kpis.wau, 8);
    assert.ok(body.kpis.mau >= 8);
    assert.equal(body.kpis.latestVersion, '2.1.0');

    const versions = body.versions as { version: string; installs: number; isLatest: boolean }[];
    assert.ok(versions.some((v) => v.version === '2.1.0' && v.isLatest));

    const geo = body.geo.buckets as { country: string; installs: number; share: number; suppressed: boolean }[];
    assert.equal(geo[0]!.country, 'JP');
    assert.equal(geo[0]!.installs, 6);
    assert.equal(geo[0]!.suppressed, false);
    assert.ok(geo.some((g) => g.suppressed && g.country === 'other' && g.installs === 2));
    assert.ok(!geo.some((g) => g.country === 'FR'));
    assert.ok(!geo.some((g) => g.country === 'ZZ'));

    const funnel = body.updateFunnel as Record<string, number | string>[];
    assert.equal(funnel[0]!.detected, 1);
    assert.equal(funnel[0]!.clicked, 1);
    assert.equal(funnel[0]!.upgraded, 1);

    const cohort = (body.retention as any[]).find((c) => c.cohortDay === cohortDay);
    assert.equal(cohort.cohortSize, 1);
    assert.equal(cohort.d1.pending, false);
    assert.equal(cohort.d1.retained, 1);
    assert.equal(cohort.d1.rate, 1);
    assert.equal(cohort.d7.pending, true);
    assert.equal(cohort.d7.rate, null);

    // Yesterday's cohort is still inside its D1 UTC day: it must not be settled early.
    const openCohort = (body.retention as any[]).find((c) => c.cohortDay === settledDay);
    assert.equal(openCohort.cohortSize, 6);
    assert.equal(openCohort.d1.pending, true);
    assert.equal(openCohort.d1.rate, null);

    // Activation funnel and task metrics are exposed.
    assert.ok(body.activation);
    assert.equal(body.activation.firstSendInstalls, 0);
    assert.equal(body.activation.taskSuccessRate, null);

    assert.equal(body.stability.errorCategories[0].category, 'network');
    assert.equal(body.stability.errorCategories[0].uses, 2);
    assert.ok(body.stability.crashFreeRate !== null);

    // Ingestion status counts batches; no raw IP or install ids anywhere.
    assert.ok(body.ingestion.totalBatches > 0);
    assert.ok(body.ingestion.lastBatchAt !== null);
    const serialized = JSON.stringify(body);
    assert.ok(!serialized.includes(installId(1)));
    assert.ok(!serialized.includes('127.0.0.1'));
  } finally {
    await h.close();
  }
});

test('retention cleanup drops old days and keeps recent ones', async () => {
  const now = new Date('2026-12-17T12:00:00Z');
  const h = await harness(now);
  try {
    const today = utcDay(now);
    const old = addDays(today, -30);
    await post(h.base, '/api/insights/v1/batch', batch(installId(1), old));
    await post(h.base, '/api/insights/v1/batch', batch(installId(2), today));
    const result = h.store.cleanup(14, now);
    assert.equal(result.active, 1);
    const remaining = h.store.db.prepare('SELECT COUNT(*) AS n FROM daily_active').get() as Record<string, unknown>;
    assert.equal(Number(remaining.n), 1);
  } finally {
    await h.close();
  }
});

test('data survives closing and reopening the database', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-persist-'));
  try {
    const path = join(dir, 'persist.db');
    const now = new Date('2026-12-17T12:00:00Z');
    const first = new InsightsStore(path);
    first.ingest(
      batch(installId(1), utcDay(now)) as any,
      'JP',
      now,
    );
    first.close();
    const second = new InsightsStore(path);
    const analytics = second.analytics(30, 5, now);
    assert.equal((analytics.kpis as Record<string, unknown>).dau, 1);
    second.close();
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});
