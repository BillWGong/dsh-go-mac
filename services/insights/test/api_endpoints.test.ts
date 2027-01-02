import assert from 'node:assert/strict';
import { test } from 'node:test';
import { addDays } from '../src/store.ts';
import { adminJson, apiGet, createKey, harness, ingest, installId, login, type Harness } from './helpers.ts';

const NOW = new Date('2027-01-02T12:00:00Z');
const TODAY = '2027-01-02';

function feature(day: string, name: string, count = 1, version = '2.4.1-rc.3') {
  return { key: `feature_use:${name}:${version}:${day.replace(/-/g, '')}`, day, type: 'feature_use', name, version, count };
}
function stability(day: string, name: string, version = '2.4.1-rc.3', count = 1) {
  return { key: `stability:${name}:${version}:${day.replace(/-/g, '')}`, day, type: 'stability', name, version, count };
}
function update(day: string, name: string, version = '2.4.1') {
  return { key: `update_event:${name}:${version}:${day.replace(/-/g, '')}`, day, type: 'update_event', name, version };
}
function model(day: string, name: string) {
  return { key: `model_use:${name}:${day.replace(/-/g, '')}`, day, type: 'model_use', name };
}

/** Seeds a small but varied synthetic dataset around NOW (oldest batches first). */
async function seed(h: Harness) {
  // 6 installs first seen 8..10 days ago (previous comparison window).
  for (let i = 1; i <= 6; i += 1) {
    for (const offset of [10, 9, 8]) {
      const day = addDays(TODAY, -offset);
      await ingest(h, installId(i), day, {
        active: { day, version: '2.4.0', macos: '15', arch: 'arm64' },
        events: offset === 8 && i === 1 ? [feature(day, 'chat'), feature(day, 'first_send'), feature(day, 'task_done')] : [],
      });
    }
  }
  // One install first seen 3 days ago with a settled D1 cohort (returns next day).
  const cohortDay = addDays(TODAY, -3);
  const returnDay = addDays(TODAY, -2);
  await ingest(h, installId(100), cohortDay, {
    active: { day: cohortDay, version: '2.4.0', macos: '15', arch: 'arm64' },
  });
  await ingest(h, installId(100), returnDay, {
    active: { day: returnDay, version: '2.4.0', macos: '15', arch: 'arm64' },
  });
  // 6 installs active yesterday and two days ago (current comparison window).
  for (let i = 1; i <= 6; i += 1) {
    for (const offset of [2, 1]) {
      const day = addDays(TODAY, -offset);
      await ingest(h, installId(i), day, {
        active: { day, version: i <= 2 ? '2.4.1-rc.3' : i <= 4 ? '2.4.0' : '2.1.1', macos: '15', arch: 'arm64' },
      });
    }
  }
  // Today: 6 installs active in JP/FR with features, models, stability and update events.
  for (let i = 1; i <= 6; i += 1) {
    const events = [];
    if (i <= 2) events.push(feature(TODAY, 'chat', 2), model(TODAY, 'deepseek-chat'));
    if (i === 1) {
      events.push(
        feature(TODAY, 'first_send'),
        feature(TODAY, 'task_done', 2),
        feature(TODAY, 'task_failed'),
        feature(TODAY, 'engine_start_ok'),
        feature(TODAY, 'remote_try'),
        feature(TODAY, 'remote_ok'),
        update(TODAY, 'detected'),
        update(TODAY, 'upgraded'),
        stability(TODAY, 'session_start'),
        stability(TODAY, 'error_network', '2.4.1-rc.3', 2),
        stability(TODAY, 'diag_engine_start_timeout'),
        stability(TODAY, 'system_quit'),
      );
    }
    if (i === 2) events.push(stability(TODAY, 'session_start'), stability(TODAY, 'abnormal_exit'));
    if (i >= 5) events.push(feature(TODAY, 'chat'));
    await ingest(
      h,
      installId(i),
      TODAY,
      {
        active: { day: TODAY, version: i <= 2 ? '2.4.1-rc.3' : i <= 4 ? '2.4.0' : '2.1.1', macos: '15', arch: 'arm64' },
        events,
      },
      i === 6 ? 'FR' : 'JP',
    );
  }
}

const ENDPOINTS = [
  '/api/v1/summary',
  '/api/v1/overview',
  '/api/v1/trends',
  '/api/v1/versions',
  '/api/v1/platforms',
  '/api/v1/features',
  '/api/v1/retention',
  '/api/v1/stability',
  '/api/v1/updates',
  '/api/v1/activation',
  '/api/v1/models',
  '/api/v1/geo',
  '/api/v1/ingestion',
  '/api/v1/compare?period=7d',
  '/api/v1/agent/context',
  '/api/v1/agent/context?mode=full',
  '/api/v1/me',
];

test('every endpoint returns the shared envelope and matches the dashboard analytics', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  await seed(h);
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Full agent', template: 'ai-agent' });

  const dashboard = (await adminJson(h, cookie, '/api/dashboard/v1/analytics?days=30')).body;
  for (const path of ENDPOINTS) {
    const res = await apiGet(h, path, secret);
    assert.equal(res.status, 200, `${path}: ${res.text.slice(0, 200)}`);
    assert.equal(res.headers.get('cache-control'), 'no-store', path);
    assert.match(res.headers.get('content-type') ?? '', /application\/json/, path);
    assert.equal(res.body.ok, true, path);
    assert.equal(res.body.apiVersion, 'v1', path);
    assert.equal(res.body.schemaVersion, 1, path);
    assert.equal(typeof res.body.generatedAt, 'string', path);
    assert.equal(res.body.asOfDay, '2027-01-02', path);
    assert.equal(typeof res.body.data, 'object', path);
    assert.ok(res.body.completeness && res.body.completeness.todayOpen === true, path);
    assert.ok(res.body.definitions && typeof res.body.definitions.unit === 'string', path);
    assert.ok(!res.text.includes('install_0000'), path);
    assert.ok(!res.text.includes('127.0.0.1'), path);
  }

  // The API and the dashboard share the same analytics service: identical values.
  const summary = (await apiGet(h, '/api/v1/summary', secret)).body;
  assert.deepEqual(summary.data.kpis, dashboard.kpis);
  assert.deepEqual((await apiGet(h, '/api/v1/trends?days=30', secret)).body.data.trends, dashboard.trends);
  assert.deepEqual((await apiGet(h, '/api/v1/versions', secret)).body.data.versions, dashboard.versions);
  assert.deepEqual((await apiGet(h, '/api/v1/platforms', secret)).body.data.platforms, dashboard.platforms);
  const features = (await apiGet(h, '/api/v1/features', secret)).body.data;
  assert.deepEqual(features.features, dashboard.features);
  assert.deepEqual(features.coverage, dashboard.coverage);
  assert.deepEqual((await apiGet(h, '/api/v1/retention?days=30', secret)).body.data.retention, dashboard.retention);
  assert.deepEqual((await apiGet(h, '/api/v1/stability', secret)).body.data.stability, dashboard.stability);
  assert.deepEqual((await apiGet(h, '/api/v1/updates', secret)).body.data.updateFunnel, dashboard.updateFunnel);
  assert.deepEqual((await apiGet(h, '/api/v1/activation', secret)).body.data.activation, dashboard.activation);
  assert.deepEqual((await apiGet(h, '/api/v1/models', secret)).body.data.models, dashboard.models);
  assert.deepEqual((await apiGet(h, '/api/v1/geo', secret)).body.data.geo, dashboard.geo);
  assert.deepEqual((await apiGet(h, '/api/v1/ingestion', secret)).body.data.ingestion, dashboard.ingestion);

  // Copy for AI consistency: the compact context carries the same KPI numbers.
  const compact = (await apiGet(h, '/api/v1/agent/context?mode=compact', secret)).body.data;
  assert.deepEqual(compact.kpis, dashboard.kpis);
  assert.deepEqual(compact.comparison.metrics.activeInstalls.current, 7);

  // Summary must not smuggle in other sections.
  assert.deepEqual(Object.keys(summary.data).sort(), ['kpis', 'note']);
});

test('query parameters are whitelisted and days is limited to 7/14/30/90', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  await seed(h);
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Full', template: 'ai-agent' });

  for (const days of [7, 14, 30, 90]) {
    const res = await apiGet(h, `/api/v1/trends?days=${days}`, secret);
    assert.equal(res.status, 200);
    assert.equal(res.body.rangeDays, days);
    assert.equal(res.body.data.trends.length, days);
  }
  for (const bad of ['days=60', 'days=1', 'days=abc', 'days=-7', 'foo=bar', 'days=7&days=30', 'api_key=x']) {
    const res = await apiGet(h, `/api/v1/trends?${bad}`, secret);
    assert.equal(res.status, 400, bad);
    assert.equal(res.body.ok, false);
    assert.equal(res.body.error.code, 'invalid_request');
    assert.equal(typeof res.body.error.message, 'string');
    assert.equal(res.headers.get('cache-control'), 'no-store');
  }
  assert.equal((await apiGet(h, '/api/v1/agent/context?mode=verbose', secret)).status, 400);
  assert.equal((await apiGet(h, '/api/v1/agent/context?days=14&mode=full', secret)).body.rangeDays, 14);
  assert.equal((await apiGet(h, '/api/v1/compare?period=14d', secret)).status, 200);
  assert.equal((await apiGet(h, '/api/v1/compare?period=30d', secret)).status, 200);
  assert.equal((await apiGet(h, '/api/v1/compare?period=90d', secret)).status, 400);
  assert.equal((await apiGet(h, '/api/v1/compare?days=7', secret)).status, 400);
  assert.equal((await apiGet(h, '/api/v1/me?days=7', secret)).status, 400);
});

test('wrong methods and unknown endpoints are rejected with unified errors', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Full', template: 'ai-agent' });

  for (const method of ['POST', 'PUT', 'DELETE', 'PATCH']) {
    const res = await fetch(`${h.base}/api/v1/summary`, { method, headers: { authorization: `Bearer ${secret}` } });
    assert.equal(res.status, 405, method);
    assert.equal(res.headers.get('allow'), 'GET');
    const body = (await res.json()) as Record<string, any>;
    assert.equal(body.error.code, 'method_not_allowed');
  }
  const unknown = await apiGet(h, '/api/v1/does-not-exist', secret);
  assert.equal(unknown.status, 404);
  assert.equal(unknown.body.error.code, 'not_found');
  const anonymous = await apiGet(h, '/api/v1/does-not-exist', null);
  assert.equal(anonymous.status, 401);
  // No stack traces or internal paths in errors.
  assert.ok(!JSON.stringify(unknown.body).includes('/Users/'));
  assert.ok(!JSON.stringify(unknown.body).includes('sqlite'));
});

test('scopes gate every endpoint and aggregate contexts cannot bypass them', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  await seed(h);
  const cookie = await login(h.base);
  const summaryOnly = await createKey(h, cookie, { name: 'Summary only', scopes: ['summary:read'] });
  const geoOnly = await createKey(h, cookie, { name: 'Geo only', scopes: ['geo:read'] });

  assert.equal((await apiGet(h, '/api/v1/summary', summaryOnly.secret)).status, 200);
  const denied = await apiGet(h, '/api/v1/trends', summaryOnly.secret);
  assert.equal(denied.status, 403);
  assert.equal(denied.body.error.code, 'insufficient_scope');
  assert.deepEqual(denied.body.error.required, ['trends:read']);
  assert.equal((await apiGet(h, '/api/v1/stability', summaryOnly.secret)).status, 403);
  assert.equal((await apiGet(h, '/api/v1/geo', summaryOnly.secret)).status, 403);
  assert.equal((await apiGet(h, '/api/v1/compare?period=7d', summaryOnly.secret)).status, 403);

  const compact = (await apiGet(h, '/api/v1/agent/context?mode=compact', summaryOnly.secret)).body.data;
  assert.ok(compact.kpis);
  for (const key of ['trends', 'versions', 'platforms', 'features', 'activation', 'updateFunnel', 'retention', 'stability', 'models', 'geo', 'ingestion']) {
    assert.equal(key in compact, false, `compact must not include ${key}`);
  }
  assert.ok(compact.omittedForScope.includes('trends'));
  assert.ok(compact.omittedForScope.includes('geo'));
  assert.deepEqual(compact.comparison.metrics, {});
  assert.deepEqual(compact.anomalies ?? [], []);

  const full = (await apiGet(h, '/api/v1/agent/context?mode=full', summaryOnly.secret)).body.data;
  assert.ok(full.kpis);
  for (const key of ['trends', 'versions', 'platforms', 'geo', 'models', 'features', 'activation', 'updateFunnel', 'retention', 'weightedRetention', 'stability', 'ingestion', 'coverage']) {
    assert.equal(key in full, false, `full must not include ${key}`);
  }
  assert.ok(!('metrics' in full) || Object.keys(full.metrics).length === 0);
  assert.ok(full.omittedForScope.includes('geo'));
  assert.ok(!JSON.stringify(full).includes('cohortDay'));
  assert.ok(!JSON.stringify(full).includes('buckets'));

  // A geo-only key sees geo but no KPI block.
  assert.equal((await apiGet(h, '/api/v1/geo', geoOnly.secret)).status, 200);
  assert.equal((await apiGet(h, '/api/v1/summary', geoOnly.secret)).status, 403);
  const geoContext = (await apiGet(h, '/api/v1/agent/context?mode=full', geoOnly.secret)).body.data;
  assert.ok(geoContext.geo);
  assert.equal('kpis' in geoContext, false);
  assert.ok(geoContext.omittedForScope.includes('kpis'));
  assert.ok(!JSON.stringify(geoContext).includes('crashFreeRate'));
});

test('agent context: compact is smaller than full, keeps definitions and limitations', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  // Seed 30 days with activity only in the last 10..5 days (long leading zero run).
  for (let offset = 10; offset >= 5; offset -= 1) {
    await ingest(h, installId(900), addDays(TODAY, -offset), { active: { day: addDays(TODAY, -offset), version: '2.4.0', macos: '15', arch: 'arm64' } });
  }
  await seed(h);
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Full', template: 'ai-agent' });

  const compactRes = await apiGet(h, '/api/v1/agent/context?days=30', secret);
  const explicit = await apiGet(h, '/api/v1/agent/context?days=30&mode=compact', secret);
  const fullRes = await apiGet(h, '/api/v1/agent/context?days=30&mode=full', secret);
  assert.equal(compactRes.status, 200);
  assert.deepEqual(compactRes.body.data, explicit.body.data, 'compact is the default mode');
  assert.ok(compactRes.text.length < fullRes.text.length, 'compact must use fewer bytes than full');

  const compact = compactRes.body.data;
  assert.equal(compact.project, 'DSH Go Mac');
  assert.ok(compact.kpis && compact.trends && compact.comparison && compact.versions);
  assert.ok(compact.retention.weightedRetention.length === 3);
  assert.ok(compact.stability && compact.ingestion);
  assert.ok(compact.limitations.length >= 8);
  assert.ok(compact.trends.length < 30, 'leading all-zero days are trimmed in compact mode');
  assert.equal(compact.trends.at(-1).day, TODAY);

  const full = fullRes.body.data;
  for (const key of [
    'kpis', 'trends', 'versions', 'platforms', 'geo', 'models', 'features', 'activation', 'updateFunnel',
    'retention', 'weightedRetention', 'stability', 'ingestion', 'coverage', 'metrics', 'comparison',
    'anomalies', 'limitations',
  ]) {
    assert.ok(key in full, `full context must include ${key}`);
  }
  assert.equal(full.trends.length, 30);
  assert.deepEqual(full.kpis, compact.kpis);
  assert.ok(full.metrics.firstTaskCompletionRate && full.metrics.taskSuccessRate);
  assert.ok(full.limitations.some((line: string) => line.includes('install instance')));
  assert.ok(full.limitations.some((line: string) => line.includes('DAU/WAU/MAU')));
  assert.ok(full.limitations.some((line: string) => line.includes('Retention excludes pending')));
  assert.equal(full.comparison.periodDays, 30);
  assert.deepEqual(full.comparison.currentWindow, { from: addDays(TODAY, -30), to: addDays(TODAY, -1) });
});

test('compare uses complete UTC days, handles zero denominators and unavailable metrics', async (t) => {
  const empty = await harness({ now: NOW });
  t.after(() => empty.close());
  const emptyCookie = await login(empty.base);
  const emptyKey = await createKey(empty, emptyCookie, { name: 'Empty', template: 'ai-agent' });
  const emptyCompare = (await apiGet(empty, '/api/v1/compare?period=7d', emptyKey.secret)).body.data.comparison;
  assert.deepEqual(emptyCompare.currentWindow, { from: '2026-12-26', to: '2027-01-01' });
  assert.deepEqual(emptyCompare.previousWindow, { from: '2026-12-19', to: '2026-12-25' });
  assert.equal(emptyCompare.metrics.activeInstalls.current, 0);
  assert.equal(emptyCompare.metrics.activeInstalls.previous, 0);
  assert.equal(emptyCompare.metrics.activeInstalls.absoluteChange, 0);
  assert.equal(emptyCompare.metrics.activeInstalls.relativeChange, null);
  assert.equal(emptyCompare.metrics.activeInstalls.sufficientData, false);
  assert.equal(emptyCompare.metrics.telemetryCoverage.current, null);
  assert.equal(emptyCompare.metrics.telemetryCoverage.relativeChange, null);
  assert.equal((await apiGet(empty, '/api/v1/summary', emptyKey.secret)).body.data.kpis.dau, 0);

  const h = await harness({ now: NOW });
  t.after(() => h.close());
  await seed(h);
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Compare', template: 'ai-agent' });
  const comparison = (await apiGet(h, '/api/v1/compare?period=7d', secret)).body.data.comparison;
  assert.equal(comparison.periodDays, 7);
  assert.equal(comparison.currentWindow.to, '2027-01-01', 'today is excluded from complete-day windows');
  const active = comparison.metrics.activeInstalls;
  assert.equal(active.current, 7); // installs 1..6 active Dec 31/Jan 1 + cohort install 100 on Dec 30/31
  assert.equal(active.previous, 6);
  assert.equal(active.absoluteChange, 1);
  assert.equal(active.relativeChange, 0.1667);
  assert.equal(active.sufficientData, true);
  assert.equal(active.sampleSize, 7);
  const newInstalls = comparison.metrics.newInstalls;
  assert.equal(newInstalls.current, 1); // install 100 first seen 3 days ago
  assert.equal(newInstalls.previous, 6);
  assert.equal(newInstalls.relativeChange, -0.8333);
  // A zero previous value yields null relativeChange, never Infinity.
  const updateDetected = comparison.metrics.updateDetected;
  assert.equal(updateDetected.current, 0); // today's update events are excluded
  assert.equal(updateDetected.previous, 0);
  assert.equal(updateDetected.relativeChange, null);
  assert.equal(comparison.metrics.taskDone.current, 0);
  assert.equal(comparison.metrics.taskDone.previous, 1);
  assert.equal(comparison.metrics.telemetryCoverage.current, 0);
  assert.equal(comparison.metrics.telemetryCoverage.previous, 0.167);
  assert.equal(comparison.metrics.telemetryCoverage.relativeChange, -1);
  assert.equal(comparison.metrics.telemetryCoverage.sufficientData, true);
  for (const entry of Object.values(comparison.metrics) as Record<string, unknown>[]) {
    assert.deepEqual(Object.keys(entry).sort(), ['absoluteChange', 'current', 'previous', 'relativeChange', 'sampleSize', 'scope', 'sufficientData', 'unit']);
  }
  const period14 = (await apiGet(h, '/api/v1/compare?period=14d', secret)).body.data.comparison;
  assert.equal(period14.currentWindow.from, addDays('2027-01-01', -13));
  assert.equal(period14.previousWindow.to, addDays(period14.currentWindow.from, -1));
});

test('anomaly rules emit structured signals with evidence and limitations', async (t) => {
  const shape = (anomalies: Record<string, any>[]) => {
    for (const anomaly of anomalies) {
      assert.deepEqual(Object.keys(anomaly).sort(), ['code', 'comparisonValue', 'evidence', 'limitation', 'observedValue', 'sampleSize', 'scope', 'severity']);
      assert.ok(['info', 'warning', 'critical'].includes(anomaly.severity));
      assert.ok(anomaly.evidence.length > 10);
      assert.ok(anomaly.limitation.includes('not a confirmed root cause'));
    }
  };

  // A) New installs stalled + active installs dropped.
  const a = await harness({ now: NOW });
  t.after(() => a.close());
  const cookieA = await login(a.base);
  const keyA = await createKey(a, cookieA, { name: 'A', template: 'ai-agent' });
  for (let offset = 8; offset <= 10; offset += 1) {
    const day = addDays(TODAY, -offset);
    for (let i = 1; i <= 6; i += 1) {
      await ingest(a, installId(i), day, { active: { day, version: '2.4.0', macos: '15', arch: 'arm64' } });
    }
  }
  // Today only (excluded from complete-day rules).
  await ingest(a, installId(50), TODAY, { active: { day: TODAY, version: '2.4.0', macos: '15', arch: 'arm64' } });
  const signalsA = (await apiGet(a, '/api/v1/compare?period=7d', keyA.secret)).body.data.anomalies as Record<string, any>[];
  shape(signalsA);
  const byA = Object.fromEntries(signalsA.map((x) => [x.code, x]));
  assert.equal(byA.new_installs_stalled?.severity, 'warning');
  assert.equal(byA.new_installs_stalled?.observedValue, 0);
  assert.equal(byA.new_installs_stalled?.comparisonValue, 6);
  assert.equal(byA.active_installs_drop?.observedValue, 0);
  assert.equal(byA.active_installs_drop?.comparisonValue, 6);
  assert.equal(byA.active_installs_drop?.severity, 'warning');
  assert.equal(byA.flutter_errors_up, undefined);

  // B) Flutter and unknown error reports increased.
  const b = await harness({ now: NOW });
  t.after(() => b.close());
  const cookieB = await login(b.base);
  const keyB = await createKey(b, cookieB, { name: 'B', template: 'ai-agent' });
  for (let offset = 8; offset <= 13; offset += 1) {
    const day = addDays(TODAY, -offset);
    for (let i = 1; i <= 6; i += 1) {
      await ingest(b, installId(i), day, {
        active: { day, version: '2.4.0', macos: '15', arch: 'arm64' },
        events: offset === 8 && i === 1
          ? [stability(day, 'error_flutter', '2.4.0', 4), stability(day, 'error_unknown', '2.4.0', 4)]
          : [],
      });
    }
  }
  for (let offset = 1; offset <= 7; offset += 1) {
    const day = addDays(TODAY, -offset);
    for (let i = 1; i <= 6; i += 1) {
      await ingest(b, installId(i), day, {
        active: { day, version: '2.4.1-rc.3', macos: '15', arch: 'arm64' },
        events: offset === 2 && i === 1
          ? [stability(day, 'error_flutter', '2.4.1-rc.3', 9), stability(day, 'error_unknown', '2.4.1-rc.3', 9)]
          : [],
      });
    }
  }
  const signalsB = (await apiGet(b, '/api/v1/compare?period=7d', keyB.secret)).body.data.anomalies as Record<string, any>[];
  shape(signalsB);
  const byB = Object.fromEntries(signalsB.map((x) => [x.code, x]));
  assert.equal(byB.flutter_errors_up?.observedValue, 9);
  assert.equal(byB.flutter_errors_up?.comparisonValue, 4);
  assert.equal(byB.flutter_errors_up?.severity, 'warning');
  assert.equal(byB.unknown_errors_up?.observedValue, 9);
  assert.equal(byB.unknown_errors_up?.comparisonValue, 4);
  assert.equal(byB.active_installs_drop, undefined);

  // C) Update funnel stalled: detections without any upgrade report.
  const c = await harness({ now: NOW });
  t.after(() => c.close());
  const cookieC = await login(c.base);
  const keyC = await createKey(c, cookieC, { name: 'C', template: 'ai-agent' });
  for (let i = 0; i < 10; i += 1) {
    const day = addDays(TODAY, -(3 + i));
    await ingest(c, installId(200 + i), day, {
      active: { day, version: '2.4.0', macos: '15', arch: 'arm64' },
      events: [update(day, 'detected', '2.4.1')],
    });
  }
  const signalsC = (await apiGet(c, '/api/v1/compare?period=7d', keyC.secret)).body.data.anomalies as Record<string, any>[];
  shape(signalsC);
  const stalled = signalsC.find((x) => x.code === 'update_funnel_stalled');
  assert.ok(stalled);
  assert.equal(stalled.observedValue, 0);
  assert.equal(stalled.comparisonValue, 10);
  assert.equal(stalled.scope, 'updates:read');

  // D) Ingestion rejections rose and the last batch is older than 48 h.
  const d = await harness({ now: NOW });
  t.after(() => d.close());
  const cookieD = await login(d.base);
  const keyD = await createKey(d, cookieD, { name: 'D', template: 'ai-agent' });
  for (let i = 1; i <= 2; i += 1) {
    const day = addDays(TODAY, -2);
    await ingest(d, installId(i), day, { active: { day, version: '2.4.0', macos: '15', arch: 'arm64' } });
  }
  const stale = NOW.getTime() - 72 * 3_600_000;
  d.store.db.prepare('UPDATE ingest_daily SET last_batch_at = ?').run(stale);
  const insertIngest = d.store.db.prepare(
    'INSERT INTO ingest_daily(day, batches, events, rejected, last_batch_at) VALUES (?, ?, ?, ?, ?)',
  );
  // Previous 7 complete days: 5 rejected batches; last 7 complete days: 10.
  insertIngest.run(addDays(TODAY, -9), 10, 10, 5, stale);
  const rejectedDay = addDays(TODAY, -2);
  d.store.db.prepare('DELETE FROM ingest_daily WHERE day = ?').run(rejectedDay);
  insertIngest.run(rejectedDay, 10, 10, 10, stale);
  const signalsD = (await apiGet(d, '/api/v1/compare?period=7d', keyD.secret)).body.data.anomalies as Record<string, any>[];
  shape(signalsD);
  const byD = Object.fromEntries(signalsD.map((x) => [x.code, x]));
  assert.equal(byD.ingestion_rejections_up?.observedValue, 10);
  assert.equal(byD.ingestion_rejections_up?.comparisonValue, 5);
  assert.equal(byD.ingestion_rejections_up?.scope, 'ingestion:read');
  assert.ok(byD.ingestion_delay, 'expected ingestion_delay');
  assert.ok(byD.ingestion_delay.observedValue > 48);
  assert.equal(byD.ingestion_delay.comparisonValue, 48);

  // E) Newest version adoption stalled: 2.4.1 seen for 20 days on 1 of 13 installs.
  const e = await harness({ now: NOW });
  t.after(() => e.close());
  const cookieE = await login(e.base);
  const keyE = await createKey(e, cookieE, { name: 'E', template: 'ai-agent' });
  for (let i = 0; i < 12; i += 1) {
    await ingest(e, installId(300 + i), TODAY, { active: { day: TODAY, version: '2.4.0', macos: '15', arch: 'arm64' } });
  }
  await ingest(e, installId(400), TODAY, { active: { day: TODAY, version: '2.4.1', macos: '15', arch: 'arm64' } });
  e.store.db.prepare(
    "INSERT INTO daily_active(day, install_id, version, macos, arch, country, first_seen_at, updated_at) VALUES (?, ?, ?, '15', 'arm64', 'ZZ', ?, ?)",
  ).run(addDays(TODAY, -20), installId(400), '2.4.1', NOW.getTime(), NOW.getTime());
  const signalsE = (await apiGet(e, '/api/v1/compare?period=7d', keyE.secret)).body.data.anomalies as Record<string, any>[];
  shape(signalsE);
  const stalledAdoption = signalsE.find((x) => x.code === 'version_adoption_stalled');
  assert.ok(stalledAdoption);
  assert.equal(stalledAdoption.severity, 'info');
  assert.equal(stalledAdoption.scope, 'versions:read');
  assert.ok(stalledAdoption.observedValue < 0.1);
  assert.equal(stalledAdoption.comparisonValue, 0.1);
  assert.equal(stalledAdoption.sampleSize, 13);

  // Anomalies obey scopes as well.
  const stabilityOnly = await createKey(b, cookieB, { name: 'Stability only', scopes: ['stability:read'] });
  const filtered = (await apiGet(b, '/api/v1/compare?period=7d', stabilityOnly.secret)).body.data;
  assert.deepEqual(Object.keys(filtered.comparison.metrics).sort(), ['abnormalInstallDays', 'errorUses', 'systemQuitInstalls', 'unknownErrorUses']);
  assert.ok(filtered.anomalies.length > 0);
  assert.ok(filtered.anomalies.every((x: any) => x.scope === 'stability:read'));
  assert.ok(filtered.anomalies.some((x: any) => x.code === 'flutter_errors_up'));
});

test('small samples and quiet data are not escalated to warnings', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Small', template: 'ai-agent' });

  // Empty database: no crash, no exaggerated warnings.
  const empty = (await apiGet(h, '/api/v1/compare?period=7d', secret)).body.data.anomalies;
  assert.ok(empty.every((a: any) => a.severity === 'info'));

  // One install 10 days ago, nothing since: stalled installs is only info.
  await ingest(h, installId(1), addDays(TODAY, -10), {
    active: { day: addDays(TODAY, -10), version: '2.4.0', macos: '15', arch: 'arm64' },
  });
  const anomalies = (await apiGet(h, '/api/v1/compare?period=7d', secret)).body.data.anomalies as Record<string, any>[];
  const stalled = anomalies.find((a) => a.code === 'new_installs_stalled');
  assert.ok(stalled);
  assert.equal(stalled.severity, 'info');
  assert.equal(stalled.sampleSize, 1);
  assert.equal(anomalies.some((a) => a.code === 'active_installs_drop'), false, 'drop rule needs a previous sample of at least 5');
  assert.equal(anomalies.some((a) => a.code === 'flutter_errors_up'), false);

  // Ingestion delay: last batch older than 48 h while installs were active recently.
  const clock = { now: new Date('2027-01-02T12:00:00Z') };
  const delayed = await harness(clock);
  t.after(() => delayed.close());
  const delayedCookie = await login(delayed.base);
  const delayedKey = await createKey(delayed, delayedCookie, { name: 'Delay', template: 'ai-agent' });
  for (let i = 1; i <= 3; i += 1) {
    await ingest(delayed, installId(i), addDays(TODAY, -2), {
      active: { day: addDays(TODAY, -2), version: '2.4.0', macos: '15', arch: 'arm64' },
    });
  }
  clock.now = new Date('2027-01-05T12:00:00Z');
  const delaySignals = (await apiGet(delayed, '/api/v1/compare?period=7d', delayedKey.secret)).body.data.anomalies as Record<string, any>[];
  const delay = delaySignals.find((a) => a.code === 'ingestion_delay');
  assert.ok(delay, 'expected ingestion_delay');
  assert.equal(delay.scope, 'ingestion:read');
  assert.ok(delay.observedValue > 48);
  assert.equal(delay.comparisonValue, 48);
});

test('feature coverage drop is detected with sufficient samples', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret } = await createKey(h, cookie, { name: 'Coverage', template: 'ai-agent' });

  // Previous 7 complete days: 10 active installs, all with a feature event.
  for (let offset = 8; offset <= 13; offset += 1) {
    const day = addDays(TODAY, -offset);
    for (let i = 0; i < 10; i += 1) {
      await ingest(h, installId(500 + i), day, {
        active: { day, version: '2.4.0', macos: '15', arch: 'arm64' },
        events: offset === 8 ? [feature(day, 'chat')] : [],
      });
    }
  }
  // Last 7 complete days: same 10 active installs, only 2 with a feature event.
  for (let offset = 1; offset <= 7; offset += 1) {
    const day = addDays(TODAY, -offset);
    for (let i = 0; i < 10; i += 1) {
      await ingest(h, installId(500 + i), day, {
        active: { day, version: '2.4.0', macos: '15', arch: 'arm64' },
        events: offset === 1 && i < 2 ? [feature(day, 'chat')] : [],
      });
    }
  }
  const anomalies = (await apiGet(h, '/api/v1/compare?period=7d', secret)).body.data.anomalies as Record<string, any>[];
  const drop = anomalies.find((a) => a.code === 'feature_coverage_drop');
  assert.ok(drop, `expected feature_coverage_drop in ${JSON.stringify(anomalies.map((a) => a.code))}`);
  assert.equal(drop.scope, 'features:read');
  assert.ok(drop.observedValue < drop.comparisonValue - 0.2);
  assert.equal(drop.sampleSize, 10);
});

test('limited keys redact nested KPIs, coverage and ingestion metadata', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  await seed(h);
  const key = await createKey(h, await login(h.base), { name: 'Minimal', scopes: ['summary:read','features:read'] });
  for (const route of ['summary','overview','agent/context','agent/context?mode=full','features']) {
    const { status, body } = await apiGet(h, '/api/v1/' + route, key.secret);
    assert.equal(status, 200);
    assert.equal(body.completeness.lastBatchAt, null);
    assert.equal(body.completeness.lastBatchAtIso, null);
    for (const field of ['latestVersion','latestVersionAdoption','crashFreeRate','lastBatchAt']) {
      assert.ok(!(field in (body.data.kpis ?? {})), route + ' ' + field);
    }
    assert.ok(!('byVersion' in (body.data.coverage ?? {})));
  }
});

test('window update counts deduplicate installations across days and versions', async (t) => {
  const h = await harness({ now: NOW });
  t.after(() => h.close());
  for (const [day, ver] of [['2026-12-31','2.4.0'],['2027-01-01','2.4.1']] as const) {
    await ingest(h, installId(5), day, {
      active: {day, version: ver, macos:'15', arch:'arm64'},
      events: [update(day,'detected',ver), update(day,'upgraded',ver)],
    });
  }
  const key = await createKey(h, await login(h.base), { name:'Updates', scopes:['updates:read'] });
  const {body} = await apiGet(h, '/api/v1/compare?period=7d', key.secret);
  assert.equal(body.data.comparison.metrics.updateDetected.current, 1);
  assert.equal(body.data.comparison.metrics.updateUpgraded.current, 1);
});
