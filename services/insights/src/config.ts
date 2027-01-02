export interface Config {
  host: string;
  port: number;
  dbPath: string;
  adminUser: string;
  adminPasswordHash: string;
  sessionTtlMs: number;
  retentionDays: number;
  geoMinSample: number;
  maxBodyBytes: number;
  /** Public origin used only in log-free diagnostics headers (not required). */
  trustProxyHeaders: boolean;
  /** Optional server-side pepper mixed into API key secret digests. */
  apiKeyPepper?: string;
  /** Default requests per minute for a new API key (1-600). */
  apiDefaultRateLimit?: number;
  apiKeyDefaultTtlDays?: number;
  apiKeyMaxTtlDays?: number;
  /** Invalid-authorization attempts allowed per minute per client hash. */
  apiInvalidAuthLimit?: number;
}

function intEnv(env: NodeJS.ProcessEnv, name: string, fallback: number): number {
  const raw = env[name];
  if (raw === undefined || raw.trim() === '') return fallback;
  const value = Number.parseInt(raw, 10);
  if (!Number.isFinite(value) || value <= 0) throw new Error(`invalid ${name}`);
  return value;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  return {
    host: env.INSIGHTS_HOST?.trim() || '127.0.0.1',
    port: intEnv(env, 'INSIGHTS_PORT', 8787),
    dbPath: env.INSIGHTS_DB?.trim() || './data/insights.db',
    adminUser: env.INSIGHTS_ADMIN_USER?.trim() || 'admin',
    adminPasswordHash: env.INSIGHTS_ADMIN_PASSWORD_HASH?.trim() || '',
    sessionTtlMs: intEnv(env, 'INSIGHTS_SESSION_TTL_HOURS', 12) * 3_600_000,
    retentionDays: intEnv(env, 'INSIGHTS_RETENTION_DAYS', 400),
    geoMinSample: intEnv(env, 'INSIGHTS_GEO_MIN_SAMPLE', 5),
    maxBodyBytes: intEnv(env, 'INSIGHTS_MAX_BODY_BYTES', 64 * 1024),
    trustProxyHeaders: env.INSIGHTS_TRUST_PROXY?.trim() !== '0',
    apiKeyPepper: env.INSIGHTS_API_KEY_PEPPER?.trim() || '',
    apiDefaultRateLimit: intEnv(env, 'INSIGHTS_API_DEFAULT_RATE_LIMIT', 30),
    apiKeyDefaultTtlDays: intEnv(env, 'INSIGHTS_API_KEY_DEFAULT_TTL_DAYS', 90),
    apiKeyMaxTtlDays: intEnv(env, 'INSIGHTS_API_KEY_MAX_TTL_DAYS', 730),
    apiInvalidAuthLimit: intEnv(env, 'INSIGHTS_API_INVALID_AUTH_LIMIT', 60),
  };
}
