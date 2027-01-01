import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { addDays, InsightsStore, utcDay } from '../src/store.ts';
import { DIAGNOSTIC_CODES, type WireBatch, type WireEvent } from '../src/types.ts';
import { parseBatch, ValidationError } from '../src/schema.ts';

const TOKEN = 'A'.repeat(43);

function batch(day: string, install: string, version: string, events: WireEvent[] = []): WireBatch {
  return {
    schema: 1,
    client: `dsh-go-mac/${version}`,
    appVersion: version,
    installId: install,
    deleteToken: TOKEN,
    privacyVersion: '2026-12-17',
    active: { day, version, macos: '26', arch: 'arm64' },
    events,
  };
}

function feature(day: string, name: string, count = 1): WireEvent {
  return { key: `feature_use:${name}:${day.replaceAll('-', '')}`, day, type: 'feature_use', name, count };
}

function stability(day: string, name: string, version: string): WireEvent {
  return { key: `stability:${name}:${version}:${day.replaceAll('-', '')}`, day, type: 'stability', name, version, count: 1 };
}

function updateEvent(day: string, stage: string, target: string): WireEvent {
  return { key: `update_event:${stage}:${target}:${day.replaceAll('-', '')}`, day, type: 'update_event', name: stage, version: target, count: 1 };
}

function tempStore(t: { after: (fn: () => void) => void }): InsightsStore {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-metrics-'));
  const store = new InsightsStore(join(dir, 'test.db'));
  t.after(() => {
    store.close();
    rmSync(dir, { recursive: true, force: true });
  });
  return store;
}

const INSTALL_A = 'install_0000000000000001';
const INSTALL_B = 'install_0000000000000002';
const INSTALL_C = 'install_0000000000000003';
const INSTALL_D = 'install_0000000000000004';
const INSTALL_E = 'install_0000000000000005';

test('metrics carry numerators, samples and honest sufficiency; coverage is per version', (t) => {
  const now = new Date('2026-12-31T12:00:00Z');
  const today = utcDay(now);
  const yesterday = addDays(today, -1);
  const store = tempStore(t);

  // A (2.4.0): complete reporter, tasks completed on two UTC days.
  store.ingest(
    batch(yesterday, INSTALL_A, '2.4.0', [
      feature(yesterday, 'chat', 2),
      feature(yesterday, 'task_done'),
      feature(yesterday, 'engine_start_ok'),
      feature(yesterday, 'remote_try'),
    ]),
    'ZZ',
    now,
  );
  store.ingest(
    batch(today, INSTALL_A, '2.4.0', [
      feature(today, 'task_done'),
      feature(today, 'remote_ok'),
      feature(today, 'engine_start_ok'),
      updateEvent(today, 'detected', '2.4.1'),
    ]),
    'ZZ',
    now,
  );
  // B and D (2.1.1): active but report nothing (older telemetry).
  store.ingest(batch(today, INSTALL_B, '2.1.1'), 'ZZ', now);
  store.ingest(batch(today, INSTALL_D, '2.1.1'), 'ZZ', now);
  // C (2.4.0): a failed engine start, a failed task, a remote task that finished.
  store.ingest(
    batch(today, INSTALL_C, '2.4.0', [
      feature(today, 'chat'),
      feature(today, 'task_done'),
      feature(today, 'task_failed'),
      feature(today, 'remote_try'),
      feature(today, 'remote_task_ok'),
      stability(today, 'error_engine_start', '2.4.0'),
    ]),
    'ZZ',
    now,
  );
  // E (2.4.0): active, silent.
  store.ingest(batch(today, INSTALL_E, '2.4.0'), 'ZZ', now);

  const report = store.analytics(30, 5, now) as Record<string, any>;
  const { metrics, coverage } = report;

  assert.equal(coverage.activeInstalls, 5);
  assert.equal(coverage.withFeatureEvent, 2);
  assert.equal(coverage.withTaskOutcome, 2);
  assert.equal(coverage.withEngineReport, 2);
  assert.equal(coverage.withHardwareFacts, 0);
  assert.equal(coverage.telemetryCoverage, 0.4);

  const byVersion = Object.fromEntries(coverage.byVersion.map((row: Record<string, unknown>) => [row.version, row]));
  assert.equal(byVersion['2.4.0'].installs, 3);
  assert.equal(byVersion['2.4.0'].withFeatureEvent, 2);
  assert.equal(byVersion['2.4.0'].telemetryCoverage, 0.667);
  // Old clients without any feature event show a real zero coverage, not null.
  assert.equal(byVersion['2.1.1'].installs, 2);
  assert.equal(byVersion['2.1.1'].withFeatureEvent, 0);
  assert.equal(byVersion['2.1.1'].telemetryCoverage, 0);

  assert.equal(metrics.telemetryCoverage.value, 0.4);
  assert.equal(metrics.telemetryCoverage.numerator, 2);
  assert.equal(metrics.telemetryCoverage.denominator, 5);
  assert.equal(metrics.telemetryCoverage.sufficient, true);

  assert.equal(metrics.engineStartupSuccessRate.value, 0.5);
  assert.equal(metrics.engineStartupSuccessRate.numerator, 1);
  assert.equal(metrics.engineStartupSuccessRate.denominator, 2);
  assert.equal(metrics.engineStartupSuccessRate.sufficient, false);

  assert.equal(metrics.remoteConnectionSuccessRate.value, 0.5);
  assert.equal(metrics.remoteConnectionSuccessRate.denominator, 2);

  assert.equal(metrics.remoteTaskSuccessRate.value, null);
  assert.equal(metrics.remoteTaskSuccessRate.numerator, 1);
  assert.equal(metrics.remoteTaskSuccessRate.sufficient, false);

  assert.equal(metrics.firstSuccessfulTaskLatencySeconds.value, null);
  assert.equal(metrics.firstSuccessfulTaskLatencySeconds.sufficient, false);

  assert.equal(metrics.updateReach.value, 0.2);
  assert.equal(metrics.updateReach.numerator, 1);

  assert.equal(metrics.updateAdoption.value, 0.6);
  assert.equal(metrics.updateAdoption.numerator, 3);
  assert.equal(metrics.updateAdoption.denominator, 5);

  assert.equal(metrics.repeatTaskInstalls7d.value, 1);

  // task_done: A on two days + C today = 3; task_failed: 1.
  assert.equal(metrics.taskSuccessRate.numerator, 3);
  assert.equal(metrics.taskSuccessRate.denominator, 4);
  assert.equal(metrics.taskSuccessRate.value, 0.75);
  assert.equal(metrics.taskSuccessRate.sufficient, false);
});

test('missing signals are null with a zero sample, never a fabricated zero rate', (t) => {
  const now = new Date('2026-12-31T12:00:00Z');
  const today = utcDay(now);
  const store = tempStore(t);
  for (let i = 1; i <= 5; i += 1) {
    store.ingest(batch(today, `install_${String(i).padStart(16, '0')}`, '2.1.1'), 'ZZ', now);
  }
  const report = store.analytics(30, 5, now) as Record<string, any>;
  const { metrics, coverage } = report;
  assert.equal(metrics.remoteConnectionSuccessRate.value, null);
  assert.equal(metrics.remoteConnectionSuccessRate.denominator, 0);
  assert.equal(metrics.remoteConnectionSuccessRate.sufficient, false);
  assert.equal(metrics.firstTaskCompletionRate.value, null);
  assert.equal(metrics.engineStartupSuccessRate.value, null);
  // With five active installs and no feature events the coverage is a real 0.
  assert.equal(metrics.telemetryCoverage.value, 0);
  assert.equal(metrics.telemetryCoverage.denominator, 5);
  assert.equal(coverage.byVersion[0].telemetryCoverage, 0);
});

test('diagnostic codes and system quits are reported apart from error categories', (t) => {
  const now = new Date('2027-01-02T12:00:00Z');
  const today = utcDay(now);
  const store = tempStore(t);
  store.ingest(
    batch(today, INSTALL_A, '2.4.1-rc.3', [
      stability(today, 'session_start', '2.4.1-rc.3'),
      stability(today, 'error_engine_start', '2.4.1-rc.3'),
      stability(today, 'diag_engine_start_timeout', '2.4.1-rc.3'),
      stability(today, 'system_quit', '2.4.1-rc.3'),
      stability(today, 'abnormal_exit', '2.4.1-rc.3'),
      stability(today, 'clean_exit', '2.4.1-rc.3'),
    ]),
    'ZZ',
    now,
  );
  const dashboard = store.analytics(30, 5, now) as {
    stability: {
      errorCategories: { category: string; uses: number; installs: number }[];
      diagnosticCodes: { code: string; uses: number; installs: number }[];
      systemQuitInstalls: number;
      abnormalInstalls: number;
    };
  };
  assert.deepEqual(dashboard.stability.errorCategories.map((e) => e.category), ['engine_start']);
  assert.deepEqual(dashboard.stability.diagnosticCodes, [{ code: 'engine_start_timeout', uses: 1, installs: 1 }]);
  assert.equal(dashboard.stability.systemQuitInstalls, 1);
  assert.equal(dashboard.stability.abnormalInstalls, 1);
});

test('the schema accepts every fixed diagnostic code and rejects unknown ones', () => {
  const now = new Date('2027-01-02T12:00:00Z');
  const today = utcDay(now);
  const events: WireEvent[] = DIAGNOSTIC_CODES.map((code) => stability(today, code, '2.4.1-rc.3'));
  assert.equal(
    parseBatch(batch(today, INSTALL_A, '2.4.1-rc.3', events.slice(0, 64)), now).events?.length,
    Math.min(DIAGNOSTIC_CODES.length, 64),
  );
  assert.throws(
    () => parseBatch(batch(today, INSTALL_A, '2.4.1-rc.3', [stability(today, 'diag_not_a_real_code', '2.4.1-rc.3')]), now),
    ValidationError,
  );
  // New coarse categories are accepted; an old privacy version still parses (no protocol break).
  for (const name of ['error_runtime_install', 'error_engine_process', 'error_bridge', 'error_model_request', 'error_dart', 'error_native', 'system_quit']) {
    assert.doesNotThrow(() => parseBatch(batch(today, INSTALL_A, '2.4.1-rc.3', [stability(today, name, '2.4.1-rc.3')]), now));
  }
  assert.doesNotThrow(() => parseBatch({ ...batch(today, INSTALL_A, '2.4.1-rc.3'), privacyVersion: '2026-12-17' }, now));
});
