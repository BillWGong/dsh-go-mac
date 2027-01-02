// Response builders for the read-only REST API v1. Every aggregate comes from
// InsightsStore.analytics(), the same call the dashboard uses, so the API and
// the dashboard cannot drift apart.
import type { ApiScope } from './api_keys.ts';
import { API_SCOPES } from './api_keys.ts';
import { detectAnomalies, periodComparison, type Anomaly, type PeriodComparison } from './api_stats.ts';
import type { InsightsStore } from './store.ts';

export const API_VERSION = 'v1';
export const API_RESPONSE_SCHEMA = 1;
export const ALLOWED_DAYS = [7, 14, 30, 90] as const;
export const DEFAULT_DAYS = 30;

export class ApiQueryError extends Error {}

export interface EndpointSpec {
  path: string;
  id: string;
  scope: ApiScope | 'any' | 'any-data';
  params: readonly string[];
  description: string;
}

export const API_ENDPOINTS: EndpointSpec[] = [
  { path: '/api/v1/summary', id: 'summary', scope: 'summary:read', params: ['days'], description: 'Headline KPIs (DAU/WAU/MAU, installs, latest version, crash-free rate).' },
  { path: '/api/v1/overview', id: 'overview', scope: 'summary:read', params: ['days'], description: 'KPIs plus recent activity and top versions when the key has those scopes.' },
  { path: '/api/v1/trends', id: 'trends', scope: 'trends:read', params: ['days'], description: 'Daily DAU / WAU / MAU and new installs.' },
  { path: '/api/v1/versions', id: 'versions', scope: 'versions:read', params: ['days'], description: 'Version distribution; release candidates are flagged, never reported as latest official.' },
  { path: '/api/v1/platforms', id: 'platforms', scope: 'platforms:read', params: ['days'], description: 'macOS versions, process/hardware architecture, translation, runtime.' },
  { path: '/api/v1/features', id: 'features', scope: 'features:read', params: ['days'], description: 'Feature usage and telemetry coverage.' },
  { path: '/api/v1/retention', id: 'retention', scope: 'retention:read', params: ['days'], description: 'Cohort D1/D7/D30 retention and weighted retention.' },
  { path: '/api/v1/stability', id: 'stability', scope: 'stability:read', params: ['days'], description: 'Error categories, diagnostic codes, abnormal exits, crash-free rate.' },
  { path: '/api/v1/updates', id: 'updates', scope: 'updates:read', params: ['days'], description: 'Update funnel and adoption metrics.' },
  { path: '/api/v1/activation', id: 'activation', scope: 'activation:read', params: ['days'], description: 'Activation funnel and task outcomes.' },
  { path: '/api/v1/models', id: 'models', scope: 'models:read', params: ['days'], description: 'Model family usage.' },
  { path: '/api/v1/geo', id: 'geo', scope: 'geo:read', params: ['days'], description: 'Coarse country distribution with small-sample suppression.' },
  { path: '/api/v1/ingestion', id: 'ingestion', scope: 'ingestion:read', params: ['days'], description: 'Ingestion windows, lifetime totals and rejected batches.' },
  { path: '/api/v1/compare', id: 'compare', scope: 'any-data', params: ['period'], description: 'Period comparison (7d/14d/30d vs previous) and anomaly signals, filtered by scope.' },
  { path: '/api/v1/agent/context', id: 'agent/context', scope: 'any-data', params: ['mode', 'days'], description: 'AI-agent optimized analytics context (compact or full), filtered by scope.' },
  { path: '/api/v1/me', id: 'me', scope: 'any', params: [], description: 'The calling key: name, masked id, scopes, expiry and rate quota.' },
];

export const COMPARE_SCOPES: ApiScope[] = ['trends:read', 'activation:read', 'stability:read', 'updates:read', 'features:read'];

export const AGGREGATION_DEFINITIONS = {
  unit: 'Authorized install instances (devices), not natural persons and not total downloads.',
  dayBoundary: 'UTC calendar days (YYYY-MM-DD).',
  todayIncomplete: 'Today (UTC) is still open; today\'s counts may be incomplete.',
  windows: {
    trends: 'Requested days ending today (UTC); today may be partial.',
    distributions: 'Last 30 UTC days, latest report per install.',
    features: 'Last 30 UTC days; same-day snapshots deduplicated; first_* events count once per install.',
    activation: 'Last 30 UTC days.',
    retention: 'Cohorts since max(days, 30) days ago; exact UTC day; pending windows are excluded from weighted rates.',
    stability: 'Last 30 UTC days; sessions and abnormal exits are counted as install-days; error uses are throttled report counts.',
    updates: 'Last 90 UTC days; each stage deduplicated by install.',
    ingestion: 'Daily series covers the last 14 UTC days (window*); lifetime totals are all-time counters (lifetime*); legacy total* fields are lifetime aliases.',
    geo: 'Coarse country; buckets below minSample are merged into the suppressed "other" bucket.',
  },
  dauWauMau: 'Distinct authorized installs active on 1 / 7 / 30 consecutive UTC days ending at asOfDay; rolling dedupe, never summed from daily DAU.',
  rates: 'Shares and rates are fractions 0..1; null means not computable; 0 is a real zero.',
  versionOrdering: 'Release candidates (e.g. 2.4.1-rc.3) sort before their stable release and are never reported as latest official while a stable version exists.',
  comparison: 'Complete UTC days only (today excluded); the previous window is the adjacent window of equal length; relativeChange is null when the previous value is 0.',
  anomalies: 'Rule-based statistical signals, not confirmed root causes; small samples are not escalated.',
} as const;

export const DATA_LIMITATIONS = [
  'The statistical unit is an authorized install instance; natural persons and total downloads cannot be inferred.',
  'Today (UTC) may be incomplete; complete-day comparisons exclude it.',
  'DAU/WAU/MAU are rolling distinct-install counts over 1/7/30 UTC days ending at asOfDay; daily DAU must not be summed into WAU/MAU.',
  'Older clients may not report task outcome events; missing outcomes are excluded from the completion-rate denominator, not counted as failures.',
  'Unknown error counts (error_unknown / diag_unknown) are unclassified reports, not confirmed crashes.',
  'The legacy arch field is the process architecture and does not by itself prove hardware architecture (Rosetta vs Intel).',
  'Retention excludes pending (not yet elapsed) observation windows.',
  'Do not draw conclusions from samples below the sufficientData thresholds (sampleSize < 5 or metric sufficient=false).',
  'Metrics that cannot be computed from stored aggregates are returned as null, never as 0.',
  'Only aggregates are exposed; there is no per-install or raw-event access.',
];

const round = (value: number): number => Math.round(value * 1000) / 1000;

export function weightedRetention(rows: Record<string, any>[]): { key: string; eligible: number; retained: number; rate: number | null }[] {
  return (['d1', 'd7', 'd30'] as const).map((key) => {
    const valid = rows.map((row) => row[key]).filter((w) => w && !w.pending && w.retained !== null);
    const eligible = valid.reduce((sum, w) => sum + Number(w.eligible ?? 0), 0);
    const retained = valid.reduce((sum, w) => sum + Number(w.retained ?? 0), 0);
    return { key, eligible, retained, rate: eligible ? round(retained / eligible) : null };
  });
}

export function parseDays(value: string | null | undefined, fallback = DEFAULT_DAYS): number {
  if (value === null || value === undefined || value === '') return fallback;
  if (!/^\d+$/.test(value)) throw new ApiQueryError('days must be one of 7, 14, 30, 90');
  const days = Number.parseInt(value, 10);
  if (!(ALLOWED_DAYS as readonly number[]).includes(days)) throw new ApiQueryError('days must be one of 7, 14, 30, 90');
  return days;
}

export function parseMode(value: string | null): 'compact' | 'full' {
  if (value === null || value === '') return 'compact';
  if (value === 'compact' || value === 'full') return value;
  throw new ApiQueryError('mode must be compact or full');
}

export function parsePeriod(value: string | null): number {
  if (value === null || value === '') return 7;
  if (value === '7d') return 7;
  if (value === '14d') return 14;
  if (value === '30d') return 30;
  throw new ApiQueryError('period must be one of 7d, 14d, 30d');
}

export function validateQuery(url: URL, allowed: readonly string[]): void {
  for (const key of url.searchParams.keys()) {
    if (!allowed.includes(key)) throw new ApiQueryError(`unsupported query parameter: ${key}`);
    if ((url.searchParams.getAll(key) ?? []).length > 1) throw new ApiQueryError(`duplicate query parameter: ${key}`);
  }
}

export interface EnvelopeContext {
  analytics: Record<string, any>;
  rangeDays: number;
  data: Record<string, unknown>;
  definitions?: Record<string, unknown>;
}

export function envelope(ctx: EnvelopeContext): Record<string, unknown> {
  const a = ctx.analytics;
  return {
    ok: true,
    apiVersion: API_VERSION,
    schemaVersion: API_RESPONSE_SCHEMA,
    generatedAt: a.generatedAt,
    asOfDay: a.asOfDay,
    utcDay: a.utcDay,
    rangeDays: ctx.rangeDays,
    data: ctx.data,
    completeness: {
      asOfDay: a.asOfDay,
      utcDay: a.utcDay,
      todayOpen: true,
      lastBatchAt: a.kpis?.lastBatchAt ?? null,
      lastBatchAtIso: a.kpis?.lastBatchAt ? new Date(a.kpis.lastBatchAt).toISOString() : null,
      dataThroughDay: a.asOfDay,
      caveats: [DATA_LIMITATIONS[0], DATA_LIMITATIONS[1], DATA_LIMITATIONS[6]],
    },
    definitions: ctx.definitions ?? AGGREGATION_DEFINITIONS,
  };
}

function pickMetrics(metrics: Record<string, unknown>, scopes: readonly ApiScope[]): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  const map: Record<string, ApiScope> = {
    firstTaskCompletionRate: 'activation:read',
    taskSuccessRate: 'activation:read',
    firstSuccessfulTaskLatencySeconds: 'activation:read',
    repeatTaskInstalls7d: 'activation:read',
    engineStartupSuccessRate: 'activation:read',
    remoteConnectionSuccessRate: 'activation:read',
    remoteTaskSuccessRate: 'activation:read',
    updateAdoption: 'updates:read',
    updateReach: 'updates:read',
    telemetryCoverage: 'features:read',
  };
  for (const [name, scope] of Object.entries(map)) {
    if (scopes.includes(scope) && name in metrics) out[name] = metrics[name];
  }
  return out;
}

function filterComparison(comparison: PeriodComparison, scopes: readonly ApiScope[]): PeriodComparison {
  const metrics: PeriodComparison['metrics'] = {};
  for (const [name, entry] of Object.entries(comparison.metrics)) {
    if (scopes.includes(entry.scope)) metrics[name] = entry;
  }
  return { ...comparison, metrics };
}

function filterAnomalies(anomalies: Anomaly[], scopes: readonly ApiScope[]): Anomaly[] {
  return anomalies.filter((anomaly) => scopes.includes(anomaly.scope));
}

export interface EndpointInput {
  store: InsightsStore;
  analytics: Record<string, any>;
  scopes: ApiScope[];
  days: number;
  url: URL;
  now: Date;
  keyInfo: Record<string, unknown>;
}

/** Builds the response body for one authenticated /api/v1 request. */
export function buildEndpointResponse(spec: EndpointSpec, input: EndpointInput): Record<string, unknown> {
  const { store, analytics: source, scopes, days, url, now } = input;
  const has = (scope: ApiScope): boolean => scopes.includes(scope);
  // Filter shared fields before any serializer (including completeness metadata).
  const kpis = { ...source.kpis };
  const coverage = { ...source.coverage };
  if (!has('ingestion:read')) delete kpis.lastBatchAt;
  if (!has('stability:read')) delete kpis.crashFreeRate;
  if (!has('versions:read')) {
    for (const field of ['latestVersion', 'latestPrerelease', 'latestVersionIsPrerelease',
      'latestVersionInstalls', 'latestVersionAdoption']) delete kpis[field];
    delete coverage.byVersion;
  }
  const a: typeof source = { ...source, kpis, coverage };
  const ok = (data: Record<string, unknown>, rangeDays = days) => envelope({ analytics: a, rangeDays, data });

  switch (spec.id) {
    case 'summary':
      return ok({ kpis: a.kpis, note: a.note });
    case 'overview': {
      const data: Record<string, unknown> = { kpis: a.kpis };
      const omitted: string[] = [];
      if (has('trends:read')) data.recentTrends = a.trends.slice(-Math.min(7, a.trends.length));
      else omitted.push('recentTrends');
      if (has('versions:read')) data.topVersions = a.versions.slice(0, 5);
      else omitted.push('topVersions');
      if (has('stability:read')) {
        data.stabilitySummary = {
          crashFreeRate: a.stability.crashFreeRate,
          abnormalInstalls: a.stability.abnormalInstalls,
          systemQuitInstalls: a.stability.systemQuitInstalls,
        };
      } else omitted.push('stabilitySummary');
      if (omitted.length) data.omittedForScope = omitted;
      return ok(data);
    }
    case 'trends':
      return ok({ trends: a.trends });
    case 'versions':
      return ok({
        latestVersion: a.kpis.latestVersion,
        latestVersionIsPrerelease: a.kpis.latestVersionIsPrerelease,
        latestPrerelease: a.kpis.latestPrerelease,
        versions: a.versions,
      });
    case 'platforms':
      return ok({ platforms: a.platforms });
    case 'features':
      return ok({ features: a.features, coverage: a.coverage });
    case 'retention':
      return ok({ retention: a.retention, weightedRetention: weightedRetention(a.retention) });
    case 'stability':
      return ok({ stability: a.stability });
    case 'updates':
      return ok({
        updateFunnel: a.updateFunnel,
        metrics: { updateAdoption: a.metrics.updateAdoption, updateReach: a.metrics.updateReach },
      });
    case 'activation':
      return ok({
        activation: a.activation,
        metrics: pickMetrics(a.metrics, ['activation:read']),
      });
    case 'models':
      return ok({ models: a.models });
    case 'geo':
      return ok({ geo: a.geo });
    case 'ingestion':
      return ok({ ingestion: a.ingestion });
    case 'compare': {
      const periodDays = parsePeriod(url.searchParams.get('period'));
      const comparison = filterComparison(periodComparison(store, periodDays, now), scopes);
      const anomalies = filterAnomalies(detectAnomalies(store, periodDays, now), scopes);
      return ok({ comparison, anomalies }, periodDays);
    }
    case 'agent/context': {
      const mode = parseMode(url.searchParams.get('mode'));
      const comparison = filterComparison(periodComparison(store, days, now), scopes);
      const anomalies = filterAnomalies(detectAnomalies(store, days, now), scopes);
      const data =
        mode === 'compact'
          ? compactContext(a, scopes, comparison, anomalies)
          : fullContext(a, scopes, comparison, anomalies);
      return envelope({
        analytics: a,
        rangeDays: days,
        data,
        definitions: mode === 'compact' ? COMPACT_DEFINITIONS : AGGREGATION_DEFINITIONS,
      });
    }
    case 'me':
      return envelope({ analytics: a, rangeDays: days, data: { key: input.keyInfo } });
    default:
      throw new ApiQueryError('unknown endpoint');
  }
}

const COMPACT_DEFINITIONS = {
  unit: AGGREGATION_DEFINITIONS.unit,
  dayBoundary: AGGREGATION_DEFINITIONS.dayBoundary,
  todayIncomplete: AGGREGATION_DEFINITIONS.todayIncomplete,
  dauWauMau: AGGREGATION_DEFINITIONS.dauWauMau,
  rates: AGGREGATION_DEFINITIONS.rates,
  versionOrdering: AGGREGATION_DEFINITIONS.versionOrdering,
  comparison: AGGREGATION_DEFINITIONS.comparison,
  anomalies: AGGREGATION_DEFINITIONS.anomalies,
};

/** Drops leading all-zero days (long zero runs) without changing any value. */
function trimLeadingZeroTrends(trends: Record<string, number | string>[]): Record<string, number | string>[] {
  const first = trends.findIndex((t) => Number(t.dau) > 0 || Number(t.wau) > 0 || Number(t.mau) > 0 || Number(t.newInstalls) > 0);
  if (first < 0) return trends.slice(-3);
  return trends.slice(Math.max(0, first - 1));
}

function compactContext(
  a: Record<string, any>,
  scopes: ApiScope[],
  comparison: PeriodComparison,
  anomalies: Anomaly[],
): Record<string, unknown> {
  const has = (scope: ApiScope): boolean => scopes.includes(scope);
  const out: Record<string, unknown> = { project: 'DSH Go Mac' };
  const omitted: string[] = [];
  if (has('summary:read')) out.kpis = a.kpis;
  else omitted.push('kpis');
  if (has('trends:read')) out.trends = trimLeadingZeroTrends(a.trends);
  else omitted.push('trends');
  out.comparison = {
    periodDays: comparison.periodDays,
    currentWindow: comparison.currentWindow,
    previousWindow: comparison.previousWindow,
    metrics: comparison.metrics,
  };
  if (has('versions:read')) out.versions = a.versions.slice(0, 6);
  else omitted.push('versions');
  if (has('platforms:read')) {
    out.platforms = {
      runtime: a.platforms.runtime,
      translation: a.platforms.translation,
      hardware_arch: a.platforms.hardware_arch,
    };
  } else omitted.push('platforms');
  if (has('features:read')) {
    out.features = a.features.slice(0, 10).map((f: Record<string, unknown>) => ({
      feature: f.feature,
      installs: f.installs,
      share: f.share,
    }));
    out.coverage = {
      activeInstalls: a.coverage.activeInstalls,
      withFeatureEvent: a.coverage.withFeatureEvent,
      withTaskOutcome: a.coverage.withTaskOutcome,
      telemetryCoverage: a.coverage.telemetryCoverage,
    };
  } else omitted.push('features');
  if (has('activation:read')) {
    const act = a.activation;
    out.activation = {
      stages: act.stages,
      firstSendInstalls: act.firstSendInstalls,
      resultObservedInstalls: act.resultObservedInstalls,
      firstTaskCompletedInstalls: act.firstTaskCompletedInstalls,
      firstTaskCompletionRate: act.firstTaskCompletionRate,
      taskSuccessRate: act.taskSuccessRate,
      revisitAfterFirstSendRate: act.revisitAfterFirstSendRate,
      repeatTaskInstalls7d: act.repeatTaskInstalls7d,
      tasks: act.tasks,
    };
  } else omitted.push('activation');
  if (has('updates:read')) out.updateFunnel = a.updateFunnel;
  else omitted.push('updateFunnel');
  if (has('retention:read')) {
    out.retention = {
      weightedRetention: weightedRetention(a.retention),
      recentCohorts: a.retention.slice(0, 7),
    };
  } else omitted.push('retention');
  if (has('stability:read')) {
    out.stability = {
      crashFreeRate: a.stability.crashFreeRate,
      abnormalInstalls: a.stability.abnormalInstalls,
      systemQuitInstalls: a.stability.systemQuitInstalls,
      errorCategories: a.stability.errorCategories.slice(0, 6),
      diagnosticCodes: a.stability.diagnosticCodes.slice(0, 8),
      byVersion: a.stability.byVersion.slice(0, 5),
    };
  } else omitted.push('stability');
  if (has('models:read')) out.models = a.models.slice(0, 6);
  else omitted.push('models');
  if (has('geo:read')) out.geo = { minSample: a.geo.minSample, buckets: a.geo.buckets };
  else omitted.push('geo');
  if (has('ingestion:read')) {
    const ing = a.ingestion;
    out.ingestion = {
      windowDays: ing.windowDays,
      windowBatches: ing.windowBatches,
      windowEvents: ing.windowEvents,
      windowRejected: ing.windowRejected,
      lifetimeBatches: ing.lifetimeBatches,
      lifetimeEvents: ing.lifetimeEvents,
      lastBatchAt: ing.lastBatchAt,
      installsToday: ing.installsToday,
      activeToday: ing.activeToday,
    };
  } else omitted.push('ingestion');
  if (anomalies.length) out.anomalies = anomalies;
  if (omitted.length) out.omittedForScope = omitted;
  out.limitations = DATA_LIMITATIONS;
  return out;
}

function fullContext(
  a: Record<string, any>,
  scopes: ApiScope[],
  comparison: PeriodComparison,
  anomalies: Anomaly[],
): Record<string, unknown> {
  const has = (scope: ApiScope): boolean => scopes.includes(scope);
  const out: Record<string, unknown> = {};
  const omitted: string[] = [];
  const put = (name: string, scope: ApiScope, value: unknown): void => {
    if (has(scope)) out[name] = value;
    else omitted.push(name);
  };
  put('kpis', 'summary:read', a.kpis);
  put('trends', 'trends:read', a.trends);
  put('versions', 'versions:read', a.versions);
  put('platforms', 'platforms:read', a.platforms);
  put('geo', 'geo:read', a.geo);
  put('models', 'models:read', a.models);
  put('features', 'features:read', a.features);
  put('activation', 'activation:read', a.activation);
  put('updateFunnel', 'updates:read', a.updateFunnel);
  put('retention', 'retention:read', a.retention);
  put('weightedRetention', 'retention:read', weightedRetention(a.retention));
  put('stability', 'stability:read', a.stability);
  put('ingestion', 'ingestion:read', a.ingestion);
  put('coverage', 'features:read', a.coverage);
  const metrics = pickMetrics(a.metrics, scopes);
  if (Object.keys(metrics).length) out.metrics = metrics;
  else omitted.push('metrics');
  out.comparison = {
    periodDays: comparison.periodDays,
    currentWindow: comparison.currentWindow,
    previousWindow: comparison.previousWindow,
    note: comparison.note,
    metrics: comparison.metrics,
  };
  out.anomalies = anomalies;
  out.limitations = DATA_LIMITATIONS;
  if (omitted.length) out.omittedForScope = omitted;
  return out;
}

export function scopesForApi(scopes: readonly string[]): ApiScope[] {
  return scopes.filter((scope): scope is ApiScope => (API_SCOPES as readonly string[]).includes(scope));
}
