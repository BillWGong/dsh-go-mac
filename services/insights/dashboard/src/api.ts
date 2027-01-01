export interface TrendPoint {
  day: string;
  dau: number;
  wau: number;
  mau: number;
  newInstalls: number;
}

export interface NamedCount {
  name: string;
  installs: number;
  share: number;
}

export interface VersionBucket {
  version: string;
  installs: number;
  share: number;
  isLatest: boolean;
}

export interface GeoBucket {
  country: string;
  installs: number;
  share: number;
  suppressed: boolean;
}

export interface RetentionWindow {
  retained: number | null;
  eligible: number;
  rate: number | null;
  pending: boolean;
}

export interface CohortRow {
  cohortDay: string;
  cohortSize: number;
  d1: RetentionWindow;
  d7: RetentionWindow;
  d30: RetentionWindow;
}

export interface Metric {
  value: number | null;
  numerator: number | null;
  denominator: number | null;
  sample: number;
  sufficient: boolean;
  note: string;
}

export interface CoverageRow {
  version: string;
  installs: number;
  withFeatureEvent: number;
  withTaskOutcome: number;
  withEngineReport: number;
  withHardwareFacts: number;
  telemetryCoverage: number | null;
}

export interface Analytics {
  ok: boolean;
  generatedAt: string;
  utcDay: string;
  asOfDay: string;
  rangeDays: number;
  note: string;
  kpis: {
    dau: number;
    wau: number;
    mau: number;
    activeInstalls: number;
    installsTotal: number;
    newInstalls30d: number;
    latestVersion: string;
    latestVersionInstalls: number;
    latestVersionAdoption: number;
    crashFreeRate: number | null;
    lastBatchAt: number | null;
  };
  trends: TrendPoint[];
  versions: VersionBucket[];
  platforms: {
    macos: NamedCount[];
    arch: NamedCount[];
    hardware_arch?: NamedCount[];
    process_arch?: NamedCount[];
    translation?: NamedCount[];
    runtime?: NamedCount[];
  };
  geo: { minSample: number; buckets: GeoBucket[] };
  models: { model: string; installs: number; share: number }[];
  features: { feature: string; installs: number; uses: number; share: number }[];
  activation: {
    stages: { stage: string; installs: number; uses: number; share: number }[];
    firstSendInstalls: number;
    firstTaskCompletedInstalls: number;
    resultObservedInstalls: number;
    revisitEligibleInstalls: number;
    revisitedInstalls: number;
    repeatTaskInstalls7d: number;
    firstTaskCompletionRate: number | null;
    taskSuccessRate: number | null;
    revisitAfterFirstSendRate: number | null;
    tasks: { done: number; failed: number; cancelled: number };
  };
  metrics: {
    firstTaskCompletionRate: Metric;
    taskSuccessRate: Metric;
    firstSuccessfulTaskLatencySeconds: Metric;
    repeatTaskInstalls7d: Metric;
    engineStartupSuccessRate: Metric;
    remoteConnectionSuccessRate: Metric;
    remoteTaskSuccessRate: Metric;
    updateAdoption: Metric;
    updateReach: Metric;
    telemetryCoverage: Metric;
  };
  coverage: {
    activeInstalls: number;
    withFeatureEvent: number;
    withTaskOutcome: number;
    withEngineReport: number;
    withHardwareFacts: number;
    telemetryCoverage: number | null;
    byVersion: CoverageRow[];
  };
  updateFunnel: {
    targetVersion: string;
    detected: number;
    noticeShown: number;
    clicked: number;
    upgraded: number;
    conversion: number;
  }[];
  retention: CohortRow[];
  stability: {
    errorCategories: { category: string; uses: number; installs: number }[];
    diagnosticCodes?: { code: string; uses: number; installs: number }[];
    byVersion: { version: string; sessions: number; abnormalSessions: number; sessionCrashFreeRate: number | null }[];
    abnormalInstalls: number;
    systemQuitInstalls?: number;
    crashFreeRate: number | null;
  };
  ingestion: {
    series: { day: string; batches: number; events: number; rejected: number }[];
    totalBatches: number;
    totalEvents: number;
    rejectedBatches: number;
    lastBatchAt: number | null;
    installsToday: number;
    activeToday: number;
  };
}

export async function getSession(): Promise<{ authenticated: boolean; username: string | null }> {
  const response = await fetch('/api/dashboard/v1/session', { credentials: 'same-origin' });
  if (!response.ok) return { authenticated: false, username: null };
  return (await response.json()) as { authenticated: boolean; username: string | null };
}

export async function login(username: string, password: string): Promise<{ ok: boolean; error?: string }> {
  const response = await fetch('/api/dashboard/v1/login', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ username, password }),
  });
  if (response.ok) return { ok: true };
  if (response.status === 429) return { ok: false, error: '尝试次数过多，请稍后再试。' };
  return { ok: false, error: '用户名或密码不正确。' };
}

export async function logout(): Promise<void> {
  await fetch('/api/dashboard/v1/logout', {
    method: 'POST',
    credentials: 'same-origin',
    headers: { 'content-type': 'application/json' },
    body: '{}',
  });
}

export async function fetchAnalytics(days: number): Promise<Analytics> {
  const response = await fetch(`/api/dashboard/v1/analytics?days=${days}`, { credentials: 'same-origin' });
  if (response.status === 401) throw new AuthError();
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return (await response.json()) as Analytics;
}

export class AuthError extends Error {}
