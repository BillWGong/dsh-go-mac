// API keys for the read-only REST API (v1).
// Only the public id, a digest of the secret and masked display parts are
// stored; the full key is returned exactly once at creation or rotation.
import { randomBytes } from 'node:crypto';
import { constantTimeEqual, sha256Hex } from './auth.ts';

export const API_KEY_PREFIX = 'dshi_live_';
export const API_SCOPES = [
  'summary:read',
  'trends:read',
  'versions:read',
  'platforms:read',
  'features:read',
  'retention:read',
  'stability:read',
  'updates:read',
  'activation:read',
  'models:read',
  'geo:read',
  'ingestion:read',
] as const;
export type ApiScope = (typeof API_SCOPES)[number];

export const SCOPE_DESCRIPTIONS: Record<ApiScope, string> = {
  'summary:read': 'Headline KPIs and data completeness',
  'trends:read': 'Daily DAU / WAU / MAU and new installs',
  'versions:read': 'Client version distribution and latest version',
  'platforms:read': 'macOS, architecture, translation and runtime distribution',
  'features:read': 'Feature usage aggregates and telemetry coverage',
  'retention:read': 'Cohort D1 / D7 / D30 retention and weighted retention',
  'stability:read': 'Error categories, diagnostic codes, abnormal exits, crash-free rate',
  'updates:read': 'Update funnel (detected, notice shown, clicked, upgraded)',
  'activation:read': 'Activation funnel and task outcomes',
  'models:read': 'Model family usage',
  'geo:read': 'Coarse country distribution with small-sample suppression',
  'ingestion:read': 'Ingestion windows, totals and rejected batches',
};

export const SCOPE_TEMPLATES: Record<string, ApiScope[]> = {
  'ai-agent': [...API_SCOPES],
  growth: [
    'summary:read',
    'trends:read',
    'versions:read',
    'platforms:read',
    'features:read',
    'retention:read',
    'activation:read',
    'models:read',
    'geo:read',
  ],
  stability: [
    'summary:read',
    'stability:read',
    'updates:read',
    'versions:read',
    'platforms:read',
    'ingestion:read',
  ],
  custom: [],
};

export const DEFAULT_RATE_LIMIT = 30;
export const MAX_RATE_LIMIT = 600;
export const DEFAULT_TTL_DAYS = 90;
export const MAX_TTL_DAYS = 730;
export const AUDIT_RETENTION_DAYS = 30;

export class ApiInputError extends Error {}

export interface GeneratedKey {
  id: string;
  secret: string;
  fullKey: string;
  prefix: string;
  suffix: string;
  masked: string;
}

export function newSecret(): string {
  return randomBytes(32).toString('hex');
}

/** `dshi_live_<public_id>_<secret>`; the secret carries 256 bits of entropy. */
export function generateApiKey(): GeneratedKey {
  const id = randomBytes(6).toString('hex');
  const secret = newSecret();
  const prefix = `${API_KEY_PREFIX}${id}`;
  const suffix = secret.slice(-4);
  return { id, secret, fullKey: `${prefix}_${secret}`, prefix, suffix, masked: `${prefix}…${suffix}` };
}

export function parseApiKey(raw: string): { id: string; secret: string } | null {
  if (!raw.startsWith(API_KEY_PREFIX)) return null;
  const rest = raw.slice(API_KEY_PREFIX.length);
  const index = rest.indexOf('_');
  if (index <= 0) return null;
  const id = rest.slice(0, index);
  const secret = rest.slice(index + 1);
  if (!/^[0-9a-f]{8,32}$/.test(id) || !/^[0-9a-f]{64}$/.test(secret)) return null;
  return { id, secret };
}

/** Server-side digest of the secret; optional pepper comes from the environment. */
export function digestSecret(secret: string, pepper: string): string {
  return sha256Hex(pepper ? `${pepper}:${secret}` : secret);
}

export function verifySecret(secret: string, storedDigest: string, pepper: string): boolean {
  return constantTimeEqual(digestSecret(secret, pepper), storedDigest);
}

export type ApiKeyStatus = 'active' | 'disabled' | 'expired' | 'revoked';

export interface ApiKeyRow {
  id: string;
  name: string;
  description: string;
  secret_hash: string;
  prefix: string;
  suffix: string;
  scopes: string;
  created_at: number;
  expires_at: number;
  last_used_at: number | null;
  request_count: number;
  rate_limit: number;
  revoked_at: number | null;
  disabled_at: number | null;
  rotated_at: number | null;
}

export function keyStatus(row: ApiKeyRow, nowMs: number): ApiKeyStatus {
  if (row.revoked_at !== null) return 'revoked';
  if (row.disabled_at !== null) return 'disabled';
  if (row.expires_at <= nowMs) return 'expired';
  return 'active';
}

export function parseScopes(raw: string): ApiScope[] {
  try {
    const value = JSON.parse(raw) as unknown;
    if (!Array.isArray(value)) return [];
    return value.filter((item): item is ApiScope => typeof item === 'string' && (API_SCOPES as readonly string[]).includes(item));
  } catch {
    return [];
  }
}

export interface ApiKeyView {
  id: string;
  name: string;
  description: string;
  masked: string;
  prefix: string;
  suffix: string;
  status: ApiKeyStatus;
  scopes: ApiScope[];
  createdAt: string;
  expiresAt: string;
  lastUsedAt: string | null;
  requestCount: number;
  rateLimit: number;
  revokedAt: string | null;
  disabledAt: string | null;
  rotatedAt: string | null;
}

const iso = (ms: number | null): string | null => (ms === null ? null : new Date(ms).toISOString());

export function keyView(row: ApiKeyRow, nowMs: number): ApiKeyView {
  return {
    id: row.id,
    name: row.name,
    description: row.description,
    masked: `${row.prefix}…${row.suffix}`,
    prefix: row.prefix,
    suffix: row.suffix,
    status: keyStatus(row, nowMs),
    scopes: parseScopes(row.scopes),
    createdAt: iso(row.created_at)!,
    expiresAt: iso(row.expires_at)!,
    lastUsedAt: iso(row.last_used_at),
    requestCount: row.request_count,
    rateLimit: row.rate_limit,
    revokedAt: iso(row.revoked_at),
    disabledAt: iso(row.disabled_at),
    rotatedAt: iso(row.rotated_at),
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function rejectUnknown(value: Record<string, unknown>, allowed: readonly string[]): void {
  for (const key of Object.keys(value)) {
    if (!allowed.includes(key)) throw new ApiInputError(`unknown field: ${key}`);
  }
}

function checkName(value: unknown): string {
  if (typeof value !== 'string') throw new ApiInputError('name must be a string');
  const name = value.trim();
  if (name.length < 1 || name.length > 80) throw new ApiInputError('name must be 1-80 characters');
  return name;
}

function checkDescription(value: unknown): string {
  if (value === undefined || value === null) return '';
  if (typeof value !== 'string') throw new ApiInputError('description must be a string');
  const text = value.trim();
  if (text.length > 500) throw new ApiInputError('description must be at most 500 characters');
  return text;
}

function checkScopes(value: unknown): ApiScope[] {
  if (!Array.isArray(value) || value.length === 0) throw new ApiInputError('scopes must be a non-empty array');
  const out: ApiScope[] = [];
  for (const item of value) {
    if (typeof item !== 'string' || !(API_SCOPES as readonly string[]).includes(item)) {
      throw new ApiInputError(`unknown scope: ${String(item)}`);
    }
    if (!out.includes(item as ApiScope)) out.push(item as ApiScope);
  }
  return out.sort();
}

function checkRateLimit(value: unknown): number {
  if (value === undefined || value === null) return DEFAULT_RATE_LIMIT;
  if (typeof value !== 'number' || !Number.isInteger(value) || value < 1 || value > MAX_RATE_LIMIT) {
    throw new ApiInputError(`rateLimit must be an integer between 1 and ${MAX_RATE_LIMIT}`);
  }
  return value;
}

function checkExpiry(
  raw: Record<string, unknown>,
  nowMs: number,
  maxTtlDays: number,
): number {
  const ttlDays = raw.ttlDays ?? raw.expiresInDays;
  if (ttlDays !== undefined && raw.expiresAt !== undefined) {
    throw new ApiInputError('use either ttlDays or expiresAt, not both');
  }
  if (raw.expiresAt !== undefined) {
    if (typeof raw.expiresAt !== 'string') throw new ApiInputError('expiresAt must be an ISO timestamp');
    const ms = Date.parse(raw.expiresAt);
    if (!Number.isFinite(ms)) throw new ApiInputError('expiresAt is not a valid timestamp');
    if (ms <= nowMs + 60_000) throw new ApiInputError('expiresAt must be in the future');
    if (ms > nowMs + maxTtlDays * 86_400_000) throw new ApiInputError(`expiresAt is more than ${maxTtlDays} days away`);
    return ms;
  }
  const days = ttlDays === undefined ? DEFAULT_TTL_DAYS : ttlDays;
  if (typeof days !== 'number' || !Number.isInteger(days) || days < 1 || days > maxTtlDays) {
    throw new ApiInputError(`ttlDays must be an integer between 1 and ${maxTtlDays}`);
  }
  return nowMs + days * 86_400_000;
}

export interface CreateKeyInput {
  name: string;
  description: string;
  scopes: ApiScope[];
  expiresAt: number;
  rateLimit: number;
}

export function validateCreateKey(raw: unknown, nowMs: number, maxTtlDays: number): CreateKeyInput {
  if (!isRecord(raw)) throw new ApiInputError('expected a JSON object');
  rejectUnknown(raw, ['name', 'description', 'scopes', 'ttlDays', 'expiresInDays', 'expiresAt', 'rateLimit', 'template']);
  let scopesRaw = raw.scopes;
  if (scopesRaw === undefined && typeof raw.template === 'string') {
    const template = SCOPE_TEMPLATES[raw.template];
    if (!template) throw new ApiInputError('unknown template');
    scopesRaw = template;
  }
  return {
    name: checkName(raw.name),
    description: checkDescription(raw.description),
    scopes: checkScopes(scopesRaw),
    expiresAt: checkExpiry(raw, nowMs, maxTtlDays),
    rateLimit: checkRateLimit(raw.rateLimit),
  };
}

export interface UpdateKeyInput {
  name?: string;
  description?: string;
  scopes?: ApiScope[];
  rateLimit?: number;
}

export function validateUpdateKey(raw: unknown): UpdateKeyInput {
  if (!isRecord(raw)) throw new ApiInputError('expected a JSON object');
  rejectUnknown(raw, ['name', 'description', 'scopes', 'rateLimit']);
  const out: UpdateKeyInput = {};
  if (raw.name !== undefined) out.name = checkName(raw.name);
  if (raw.description !== undefined) out.description = checkDescription(raw.description);
  if (raw.scopes !== undefined) out.scopes = checkScopes(raw.scopes);
  if (raw.rateLimit !== undefined) out.rateLimit = checkRateLimit(raw.rateLimit);
  if (Object.keys(out).length === 0) throw new ApiInputError('nothing to update');
  return out;
}
