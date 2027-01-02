// Period comparison and rule-based anomaly signals for the read-only API.
// Every rule works on complete UTC days (today is excluded) and only uses the
// same aggregated tables as the dashboard. Signals are statistical hints, not
// confirmed root causes.
import type { ApiScope } from './api_keys.ts';
import { addDays, compareVersions, isPrereleaseVersion, utcDay, type InsightsStore, type Row } from './store.ts';

const round = (value: number, digits = 3): number => {
  const factor = 10 ** digits;
  return Math.round(value * factor) / factor;
};

function num(value: unknown): number {
  return typeof value === 'number' ? value : Number(value ?? 0) || 0;
}

interface WindowStats {
  activeInstalls: number;
  newInstalls: number;
  activeInstallDays: number;
  featureInstalls: number;
  taskDone: number;
  taskFailed: number;
  taskCancelled: number;
  errorUses: number;
  unknownErrorUses: number;
  abnormalInstallDays: number;
  systemQuitInstalls: number;
  updateDetected: number;
  updateUpgraded: number;
  flutterErrorUses: number;
}

function windowStats(store: InsightsStore, from: string, to: string): WindowStats {
  const one = (sql: string, ...params: (string | number)[]): number =>
    num((store.db.prepare(sql).get(...params) as Row | undefined)?.n);
  const eventCounts = (type: string, names: string[]): Record<string, number> => {
    const rows = store.db
      .prepare(
        `SELECT name, SUM(count) AS n FROM events WHERE type = ? AND day BETWEEN ? AND ? AND name IN (${names
          .map(() => '?')
          .join(',')}) GROUP BY name`,
      )
      .all(type, from, to, ...names) as Row[];
    return Object.fromEntries(rows.map((row) => [String(row.name), num(row.n)]));
  };
  const tasks = eventCounts('feature_use', ['task_done', 'task_failed', 'task_cancelled']);
  const updateInstalls = (name: string) => one(
    "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'update_event' AND name = ? AND day BETWEEN ? AND ?",
    name, from, to,
  );
  return {
    activeInstalls: one('SELECT COUNT(DISTINCT install_id) AS n FROM daily_active WHERE day BETWEEN ? AND ?', from, to),
    newInstalls: one('SELECT COUNT(*) AS n FROM installs WHERE first_day BETWEEN ? AND ?', from, to),
    activeInstallDays: one('SELECT COUNT(*) AS n FROM daily_active WHERE day BETWEEN ? AND ?', from, to),
    featureInstalls: one(
      "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'feature_use' AND day BETWEEN ? AND ?",
      from,
      to,
    ),
    taskDone: tasks.task_done ?? 0,
    taskFailed: tasks.task_failed ?? 0,
    taskCancelled: tasks.task_cancelled ?? 0,
    errorUses: one("SELECT COALESCE(SUM(count), 0) AS n FROM events WHERE type = 'stability' AND name LIKE 'error_%' AND day BETWEEN ? AND ?", from, to),
    unknownErrorUses: one(
      "SELECT COALESCE(SUM(count), 0) AS n FROM events WHERE type = 'stability' AND name IN ('error_unknown','diag_unknown') AND day BETWEEN ? AND ?",
      from,
      to,
    ),
    abnormalInstallDays: one(
      "SELECT COUNT(DISTINCT install_id || '|' || day) AS n FROM events WHERE type = 'stability' AND name = 'abnormal_exit' AND day BETWEEN ? AND ?",
      from,
      to,
    ),
    systemQuitInstalls: one(
      "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'stability' AND name = 'system_quit' AND day BETWEEN ? AND ?",
      from,
      to,
    ),
    updateDetected: updateInstalls('detected'),
    updateUpgraded: updateInstalls('upgraded'),
    flutterErrorUses: one(
      "SELECT COALESCE(SUM(count), 0) AS n FROM events WHERE type = 'stability' AND name IN ('error_flutter','diag_flutter_framework_exception') AND day BETWEEN ? AND ?",
      from,
      to,
    ),
  };
}

const METRIC_DEFS: {
  key: string;
  scope: ApiScope;
  unit: 'installs' | 'events' | 'installDays' | 'rate';
  pick: (s: WindowStats) => number | null;
}[] = [
  { key: 'activeInstalls', scope: 'trends:read', unit: 'installs', pick: (s) => s.activeInstalls },
  { key: 'newInstalls', scope: 'trends:read', unit: 'installs', pick: (s) => s.newInstalls },
  { key: 'activeInstallDays', scope: 'trends:read', unit: 'installDays', pick: (s) => s.activeInstallDays },
  { key: 'taskDone', scope: 'activation:read', unit: 'events', pick: (s) => s.taskDone },
  { key: 'taskFailed', scope: 'activation:read', unit: 'events', pick: (s) => s.taskFailed },
  { key: 'taskCancelled', scope: 'activation:read', unit: 'events', pick: (s) => s.taskCancelled },
  { key: 'errorUses', scope: 'stability:read', unit: 'events', pick: (s) => s.errorUses },
  { key: 'unknownErrorUses', scope: 'stability:read', unit: 'events', pick: (s) => s.unknownErrorUses },
  { key: 'abnormalInstallDays', scope: 'stability:read', unit: 'installDays', pick: (s) => s.abnormalInstallDays },
  { key: 'systemQuitInstalls', scope: 'stability:read', unit: 'installs', pick: (s) => s.systemQuitInstalls },
  { key: 'updateDetected', scope: 'updates:read', unit: 'installs', pick: (s) => s.updateDetected },
  { key: 'updateUpgraded', scope: 'updates:read', unit: 'installs', pick: (s) => s.updateUpgraded },
  { key: 'featureInstalls', scope: 'features:read', unit: 'installs', pick: (s) => s.featureInstalls },
  {
    key: 'telemetryCoverage',
    scope: 'features:read',
    unit: 'rate',
    pick: (s) => (s.activeInstalls > 0 ? round(s.featureInstalls / s.activeInstalls) : null),
  },
];

export interface ComparisonEntry {
  current: number | null;
  previous: number | null;
  absoluteChange: number | null;
  relativeChange: number | null;
  sampleSize: number;
  sufficientData: boolean;
  unit: string;
  scope: ApiScope;
}

export interface PeriodComparison {
  periodDays: number;
  currentWindow: { from: string; to: string };
  previousWindow: { from: string; to: string };
  note: string;
  metrics: Record<string, ComparisonEntry>;
}

/** Compares two adjacent windows of complete UTC days (today excluded). */
export function periodComparison(store: InsightsStore, days: number, now: Date): PeriodComparison {
  const today = utcDay(now);
  const end = addDays(today, -1);
  const start = addDays(end, -(days - 1));
  const previousEnd = addDays(start, -1);
  const previousStart = addDays(previousEnd, -(days - 1));
  const current = windowStats(store, start, end);
  const previous = windowStats(store, previousStart, previousEnd);
  const metrics: Record<string, ComparisonEntry> = {};
  for (const def of METRIC_DEFS) {
    const cur = def.pick(current);
    const prev = def.pick(previous);
    const sampleSize = def.unit === 'rate' ? current.activeInstalls : Math.max(cur ?? 0, prev ?? 0);
    const absoluteChange = cur === null || prev === null ? null : round(cur - prev, 3);
    const relativeChange =
      cur === null || prev === null || prev === 0 ? null : round((cur - prev) / prev, 4);
    metrics[def.key] = {
      current: cur === null ? null : round(cur, 3),
      previous: prev === null ? null : round(prev, 3),
      absoluteChange,
      relativeChange,
      sampleSize,
      sufficientData: def.unit === 'rate' ? current.activeInstalls >= 5 && previous.activeInstalls >= 5 : sampleSize >= 5,
      unit: def.unit,
      scope: def.scope,
    };
  }
  return {
    periodDays: days,
    currentWindow: { from: start, to: end },
    previousWindow: { from: previousStart, to: previousEnd },
    note: 'Both windows cover complete UTC days only; today is excluded. Daily DAU values are never summed to derive WAU/MAU.',
    metrics,
  };
}

export interface Anomaly {
  code: string;
  severity: 'info' | 'warning' | 'critical';
  scope: ApiScope;
  observedValue: number | null;
  comparisonValue: number | null;
  evidence: string;
  sampleSize: number;
  limitation: string;
}

const STATISTICAL_LIMITATION = 'Rule-based signal on aggregated counts; statistical correlation, not a confirmed root cause.';

/** Rule-based anomaly signals over complete UTC days. */
export function detectAnomalies(store: InsightsStore, _days: number, now: Date): Anomaly[] {
  const today = utcDay(now);
  const end = addDays(today, -1);
  const out: Anomaly[] = [];
  const one = (sql: string, ...params: (string | number)[]): number =>
    num((store.db.prepare(sql).get(...params) as Row | undefined)?.n);

  // 1) New installs stalled: zero on the last 3 complete days.
  const last3 = [addDays(end, -2), addDays(end, -1), end];
  const zeroDays = last3.filter(
    (day) => one('SELECT COUNT(*) AS n FROM installs WHERE first_day = ?', day) === 0,
  ).length;
  if (zeroDays === 3) {
    const prior = one(
      'SELECT COUNT(*) AS n FROM installs WHERE first_day BETWEEN ? AND ?',
      addDays(end, -9),
      addDays(end, -3),
    );
    out.push({
      code: 'new_installs_stalled',
      severity: prior >= 5 ? 'warning' : 'info',
      scope: 'trends:read',
      observedValue: 0,
      comparisonValue: prior,
      evidence: `No new authorized installs on the last 3 complete UTC days (${last3[0]}..${last3[2]}); the previous 7 complete days had ${prior}.`,
      sampleSize: prior,
      limitation: `${STATISTICAL_LIMITATION} Only installs with Insights enabled are visible.`,
    });
  }

  // 2) Active installs dropped: last 7 complete days vs the previous 7.
  const activeWindow = (from: string, to: string): number => one('SELECT COUNT(DISTINCT install_id) AS n FROM daily_active WHERE day BETWEEN ? AND ?', from, to);
  const curActive = activeWindow(addDays(end, -6), end);
  const prevActive = activeWindow(addDays(end, -13), addDays(end, -7));
  if (prevActive >= 5 && curActive <= prevActive * 0.7) {
    const drop = round((prevActive - curActive) / prevActive, 3);
    out.push({
      code: 'active_installs_drop',
      severity: drop >= 0.5 && prevActive >= 10 ? 'critical' : 'warning',
      scope: 'trends:read',
      observedValue: curActive,
      comparisonValue: prevActive,
      evidence: `Distinct active installs in the last 7 complete UTC days: ${curActive} vs ${prevActive} in the previous 7 days (-${Math.round(drop * 100)}%).`,
      sampleSize: prevActive,
      limitation: `${STATISTICAL_LIMITATION} Weekly windows can overlap the same installs.`,
    });
  }

  // 3) Newest version adoption stalled.
  const latestRows = store.db
    .prepare(
      `WITH latest AS (
         SELECT install_id, version, ROW_NUMBER() OVER (PARTITION BY install_id ORDER BY day DESC) AS rn
         FROM daily_active WHERE day >= ? AND day <= ?
       ) SELECT version, COUNT(*) AS n FROM latest WHERE rn = 1 GROUP BY version`,
    )
    .all(addDays(today, -29), today) as Row[];
  const totalLatest = latestRows.reduce((sum, row) => sum + num(row.n), 0);
  const versionCounts = new Map(latestRows.map((row) => [String(row.version ?? ''), num(row.n)]));
  // Same rule as the dashboard: the newest stable version when one exists,
  // otherwise the newest prerelease.
  const allVersions = [...versionCounts.keys()].filter(Boolean);
  const stableVersions = allVersions.filter((v) => !isPrereleaseVersion(v));
  const pool = stableVersions.length ? stableVersions : allVersions;
  const newestVersion = pool.sort((a, b) => compareVersions(b, a))[0] ?? '';
  if (newestVersion && totalLatest >= 10) {
    const firstSeen = store.db
      .prepare('SELECT MIN(day) AS d FROM daily_active WHERE version = ?')
      .get(newestVersion) as Row | undefined;
    const firstDay = String(firstSeen?.d ?? '');
    const adoption = (versionCounts.get(newestVersion) ?? 0) / totalLatest;
    const ageDays = firstDay ? Math.floor((Date.parse(`${end}T00:00:00Z`) - Date.parse(`${firstDay}T00:00:00Z`)) / 86_400_000) : 0;
    if (firstDay && ageDays >= 14 && adoption < 0.1) {
      out.push({
        code: 'version_adoption_stalled',
        severity: 'info',
        scope: 'versions:read',
        observedValue: round(adoption),
        comparisonValue: 0.1,
        evidence: `Version ${newestVersion} has been seen since ${firstDay} (${ageDays} days) and is the latest version of ${totalLatest} installs active in the last 30 days.`,
        sampleSize: totalLatest,
        limitation: `${STATISTICAL_LIMITATION} The newest version is derived from reported versions; release dates are not stored.`,
      });
    }
  }

  // 4) Flutter errors clearly increased (last 7 vs previous 7 complete days).
  const eventSum = (names: string[], from: string, to: string): number =>
    one(
      `SELECT COALESCE(SUM(count), 0) AS n FROM events WHERE type = 'stability' AND day BETWEEN ? AND ? AND name IN (${names
        .map(() => '?')
        .join(',')})`,
      from,
      to,
      ...names,
    );
  const cur7From = addDays(end, -6);
  const prev7From = addDays(end, -13);
  const prev7To = addDays(end, -7);
  const flutterCur = eventSum(['error_flutter', 'diag_flutter_framework_exception'], cur7From, end);
  const flutterPrev = eventSum(['error_flutter', 'diag_flutter_framework_exception'], prev7From, prev7To);
  if (flutterPrev >= 3 && flutterCur >= flutterPrev * 1.5 && flutterCur - flutterPrev >= 3) {
    out.push({
      code: 'flutter_errors_up',
      severity: 'warning',
      scope: 'stability:read',
      observedValue: flutterCur,
      comparisonValue: flutterPrev,
      evidence: `Flutter error reports in the last 7 complete UTC days: ${flutterCur} vs ${flutterPrev} in the previous 7 days.`,
      sampleSize: flutterPrev,
      limitation: `${STATISTICAL_LIMITATION} Errors are throttled client-side (60 s window), so counts are not raw crash counts.`,
    });
  }

  // 5) Unknown errors clearly increased.
  const unknownCur = eventSum(['error_unknown', 'diag_unknown'], cur7From, end);
  const unknownPrev = eventSum(['error_unknown', 'diag_unknown'], prev7From, prev7To);
  if (unknownPrev >= 3 && unknownCur >= unknownPrev * 1.5 && unknownCur - unknownPrev >= 3) {
    out.push({
      code: 'unknown_errors_up',
      severity: 'warning',
      scope: 'stability:read',
      observedValue: unknownCur,
      comparisonValue: unknownPrev,
      evidence: `Unknown error reports in the last 7 complete UTC days: ${unknownCur} vs ${unknownPrev} in the previous 7 days.`,
      sampleSize: unknownPrev,
      limitation: `${STATISTICAL_LIMITATION} Unknown errors are unclassified reports, not confirmed crashes.`,
    });
  }

  // 6) Update detection / upgrade funnel anomaly (last 14 complete days).
  const updateFrom = addDays(end, -13);
  const detected14 = one(
    "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'update_event' AND name = 'detected' AND day BETWEEN ? AND ?",
    updateFrom,
    end,
  );
  const upgraded14 = one(
    "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'update_event' AND name = 'upgraded' AND day BETWEEN ? AND ?",
    updateFrom,
    end,
  );
  if (detected14 >= 10 && upgraded14 === 0) {
    out.push({
      code: 'update_funnel_stalled',
      severity: 'warning',
      scope: 'updates:read',
      observedValue: upgraded14,
      comparisonValue: detected14,
      evidence: `Detected an update on ${detected14} installs in the last 14 complete UTC days but no upgraded report.`,
      sampleSize: detected14,
      limitation: `${STATISTICAL_LIMITATION} Upgraded is only reported on the first start of the new version; manual installs without the old client reporting are not visible.`,
    });
  } else {
    const detectedCur = one(
      "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'update_event' AND name = 'detected' AND day BETWEEN ? AND ?",
      cur7From,
      end,
    );
    const detectedPrev = one(
      "SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'update_event' AND name = 'detected' AND day BETWEEN ? AND ?",
      prev7From,
      prev7To,
    );
    if (detectedPrev >= 10 && detectedCur <= detectedPrev * 0.5) {
      out.push({
        code: 'update_detection_drop',
        severity: 'info',
        scope: 'updates:read',
        observedValue: detectedCur,
        comparisonValue: detectedPrev,
        evidence: `Installs reporting an update detection in the last 7 complete UTC days: ${detectedCur} vs ${detectedPrev} in the previous 7 days.`,
        sampleSize: detectedPrev,
        limitation: `${STATISTICAL_LIMITATION} A detection is reported at most once per version and day.`,
      });
    }
  }

  // 7) Ingestion rejections increased.
  const rejectWindow = (from: string, to: string): { rejected: number; batches: number } => {
    const row = store.db
      .prepare('SELECT COALESCE(SUM(rejected), 0) AS rejected, COALESCE(SUM(batches), 0) AS batches FROM ingest_daily WHERE day BETWEEN ? AND ?')
      .get(from, to) as Row | undefined;
    return { rejected: num(row?.rejected), batches: num(row?.batches) };
  };
  const curReject = rejectWindow(cur7From, end);
  const prevReject = rejectWindow(prev7From, prev7To);
  if (
    (prevReject.rejected >= 5 && curReject.rejected >= prevReject.rejected * 1.5) ||
    (curReject.batches >= 20 && curReject.rejected / Math.max(1, curReject.batches + curReject.rejected) > 0.05)
  ) {
    out.push({
      code: 'ingestion_rejections_up',
      severity: 'warning',
      scope: 'ingestion:read',
      observedValue: curReject.rejected,
      comparisonValue: prevReject.rejected,
      evidence: `Rejected batches in the last 7 complete UTC days: ${curReject.rejected} vs ${prevReject.rejected} in the previous 7 days (accepted batches ${curReject.batches}).`,
      sampleSize: Math.max(curReject.batches, prevReject.rejected),
      limitation: `${STATISTICAL_LIMITATION} Rejections include malformed, oversized, future-dated and token-mismatch requests.`,
    });
  }

  // 8) Ingestion delay: no batch for more than 48 h while installs were active.
  const lastBatch = one('SELECT COALESCE(MAX(last_batch_at), 0) AS n FROM ingest_daily');
  const active7 = activeWindow(cur7From, end);
  if (active7 > 0) {
    const hours = lastBatch ? round((now.getTime() - lastBatch) / 3_600_000, 1) : null;
    if (hours === null || hours > 48) {
      out.push({
        code: 'ingestion_delay',
        severity: 'warning',
        scope: 'ingestion:read',
        observedValue: hours,
        comparisonValue: 48,
        evidence: hours === null
          ? `No batch has been received yet; ${active7} installs were active in the last 7 complete UTC days.`
          : `Last batch received ${hours} h ago; ${active7} installs were active in the last 7 complete UTC days.`,
        sampleSize: active7,
        limitation: `${STATISTICAL_LIMITATION} A quiet install base (no app launch) produces the same signal.`,
      });
    }
  }

  // 9) Feature telemetry coverage anomaly.
  const curActive7 = activeWindow(cur7From, end);
  const prevActive7 = activeWindow(prev7From, prev7To);
  const curFeature7 = one("SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'feature_use' AND day BETWEEN ? AND ?", cur7From, end);
  const prevFeature7 = one("SELECT COUNT(DISTINCT install_id) AS n FROM events WHERE type = 'feature_use' AND day BETWEEN ? AND ?", prev7From, prev7To);
  if (curActive7 >= 10 && prevActive7 >= 10) {
    const curCoverage = curFeature7 / curActive7;
    const prevCoverage = prevFeature7 / prevActive7;
    if (curCoverage <= prevCoverage - 0.2) {
      out.push({
        code: 'feature_coverage_drop',
        severity: 'warning',
        scope: 'features:read',
        observedValue: round(curCoverage),
        comparisonValue: round(prevCoverage),
        evidence: `Feature telemetry coverage (installs with a feature event / active installs): ${round(curCoverage)} in the last 7 complete UTC days vs ${round(prevCoverage)} in the previous 7 days.`,
        sampleSize: curActive7,
        limitation: `${STATISTICAL_LIMITATION} Older clients report fewer feature events, which lowers coverage without a product regression.`,
      });
    }
  }

  return out;
}
