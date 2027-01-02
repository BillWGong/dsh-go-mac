// HTTP handlers for the read-only REST API v1 and the dashboard's API key
// management endpoints. Admin sessions and API keys are completely separate:
// a Bearer key never authenticates dashboard routes and an admin cookie is
// never accepted by /api/v1.
import type { IncomingMessage, ServerResponse } from 'node:http';
import {
  API_ENDPOINTS,
  ApiQueryError,
  COMPARE_SCOPES,
  buildEndpointResponse,
  parseDays,
  validateQuery,
  type EndpointSpec,
} from './api_analytics.ts';
import {
  API_KEY_PREFIX,
  API_SCOPES,
  ApiInputError,
  DEFAULT_RATE_LIMIT,
  DEFAULT_TTL_DAYS,
  MAX_RATE_LIMIT,
  MAX_TTL_DAYS,
  SCOPE_TEMPLATES,
  digestSecret,
  generateApiKey,
  keyStatus,
  keyView,
  newSecret,
  parseApiKey,
  parseScopes,
  validateCreateKey,
  validateUpdateKey,
  verifySecret,
  type ApiKeyRow,
  type ApiScope,
} from './api_keys.ts';
import type { Config } from './config.ts';
import { BadJsonError, PayloadTooLargeError, RateLimiter, clientKey, readJson, sendJson } from './http.ts';
import { InsightsStore, utcDay } from './store.ts';

export interface ApiContext {
  store: InsightsStore;
  config: Config;
  now: () => Date;
  keyLimiter: RateLimiter;
  invalidAuthLimiter: RateLimiter;
}

const iso = (ms: number | null): string | null => (ms === null ? null : new Date(ms).toISOString());

function apiError(code: string, message: string, extra: Record<string, unknown> = {}): Record<string, unknown> {
  return { ok: false, error: { code, message, ...extra } };
}

function bearerToken(req: IncomingMessage): string | null {
  const header = req.headers.authorization;
  if (!header || Array.isArray(header)) return null;
  const match = /^Bearer\s+(\S+)$/i.exec(header.trim());
  return match ? match[1]! : null;
}

function findEndpoint(path: string): EndpointSpec | null {
  if (!path.startsWith('/api/v1/')) return null;
  const id = path.slice('/api/v1/'.length);
  return API_ENDPOINTS.find((endpoint) => endpoint.id === id) ?? null;
}

/** Public read-only API: authenticated only by `Authorization: Bearer <key>`. */
export async function handlePublicApi(
  req: IncomingMessage,
  res: ServerResponse,
  url: URL,
  path: string,
  method: string,
  ctx: ApiContext,
): Promise<void> {
  const started = process.hrtime.bigint();
  const { store, config } = ctx;
  const nowDate = ctx.now();
  const nowMs = nowDate.getTime();
  const endpoint = findEndpoint(path);
  const endpointId = endpoint?.id ?? 'unknown';
  const elapsed = (): number => Number(process.hrtime.bigint() - started) / 1e6;
  const record = (keyId: string | null, status: number, authenticated: boolean): void => {
    try {
      store.recordApiCall({ keyId, endpoint: endpointId, status, durationMs: elapsed(), now: ctx.now(), authenticated });
    } catch {
      // Usage accounting must never turn a successful read into a 500.
    }
  };
  const fail = (status: number, code: string, message: string, keyId: string | null, extra: Record<string, unknown> = {}, headers: Record<string, string> = {}): void => {
    record(keyId, status, false);
    sendJson(res, status, apiError(code, message, extra), headers);
  };

  // Keys are never accepted from the query string.
  for (const forbidden of ['api_key', 'apikey', 'key', 'access_token', 'token']) {
    if (url.searchParams.has(forbidden)) {
      fail(400, 'invalid_request', 'API keys must be sent in the Authorization header, not the query string', null);
      return;
    }
  }

  const raw = bearerToken(req);
  const parsed = raw ? parseApiKey(raw) : null;
  const row = parsed ? (store.getApiKey(parsed.id) as unknown as ApiKeyRow | undefined) : undefined;
  const secretOk = Boolean(parsed && row && verifySecret(parsed.secret, row.secret_hash, config.apiKeyPepper ?? ''));
  if (!parsed || !row || !secretOk) {
    const limit = config.apiInvalidAuthLimit ?? 60;
    const bucket = clientKey(req);
    if (!ctx.invalidAuthLimiter.allow(bucket, nowMs, limit)) {
      fail(429, 'rate_limited', 'Too many invalid authentication attempts', null, {}, {
        'retry-after': String(ctx.invalidAuthLimiter.retryAfterSeconds(bucket, nowMs)),
        'www-authenticate': 'Bearer',
      });
      return;
    }
    fail(401, 'unauthorized', 'Missing or invalid API key', null, {}, { 'www-authenticate': 'Bearer' });
    return;
  }

  const status = keyStatus(row, nowMs);
  if (status !== 'active') {
    fail(401, 'unauthorized', 'Missing or invalid API key', row.id);
    return;
  }

  if (!endpoint) {
    fail(404, 'not_found', 'Unknown endpoint', row.id);
    return;
  }
  if (method !== 'GET') {
    record(row.id, 405, false);
    sendJson(res, 405, apiError('method_not_allowed', 'Only GET is allowed'), { allow: 'GET' });
    return;
  }

  const scopes = parseScopes(row.scopes);
  const rateLimit = row.rate_limit || DEFAULT_RATE_LIMIT;
  if (!ctx.keyLimiter.allow(row.id, nowMs, rateLimit)) {
    const retryAfter = ctx.keyLimiter.retryAfterSeconds(row.id, nowMs);
    fail(
      429,
      'rate_limited',
      'Rate limit exceeded for this API key',
      row.id,
      { retryAfterSeconds: retryAfter, limitPerMinute: rateLimit },
      {
        'retry-after': String(retryAfter),
        'x-ratelimit-limit': String(rateLimit),
        'x-ratelimit-remaining': '0',
      },
    );
    return;
  }

  const rateHeaders = {
    'x-ratelimit-limit': String(rateLimit),
    'x-ratelimit-remaining': String(ctx.keyLimiter.remaining(row.id, rateLimit, nowMs)),
  };

  // Scope check before query parsing so a key without access cannot probe parameters.
  let required: ApiScope[] = [];
  if (endpoint.scope === 'any-data') {
    if (endpoint.id === 'compare') {
      required = COMPARE_SCOPES.filter((scope) => scopes.includes(scope));
      if (required.length === 0) {
        record(row.id, 403, false);
        sendJson(res, 403, apiError('insufficient_scope', 'This API key has no scope for this endpoint', { required: COMPARE_SCOPES }), rateHeaders);
        return;
      }
    } else if (scopes.length === 0) {
      record(row.id, 403, false);
      sendJson(res, 403, apiError('insufficient_scope', 'This API key has no scopes', { required: API_SCOPES }), rateHeaders);
      return;
    }
  } else if (endpoint.scope !== 'any' && !scopes.includes(endpoint.scope)) {
    record(row.id, 403, false);
    sendJson(res, 403, apiError('insufficient_scope', `This endpoint requires the ${endpoint.scope} scope`, { required: [endpoint.scope] }), rateHeaders);
    return;
  }

  let days = 30;
  try {
    validateQuery(url, endpoint.params);
    if (endpoint.params.includes('days')) days = parseDays(url.searchParams.get('days'));
  } catch (error) {
    if (error instanceof ApiQueryError) {
      record(row.id, 400, false);
      sendJson(res, 400, apiError('invalid_request', error.message), rateHeaders);
      return;
    }
    throw error;
  }

  try {
    const keyInfo = {
      name: row.name,
      masked: `${row.prefix}…${row.suffix}`,
      scopes,
      expiresAt: iso(row.expires_at),
      status,
      quota: { rateLimitPerMinute: rateLimit, windowSeconds: 60 },
    };
    const analytics =
      endpoint.id === 'me'
        ? { generatedAt: nowDate.toISOString(), asOfDay: utcDay(nowDate), utcDay: utcDay(nowDate), kpis: { lastBatchAt: null } }
        : store.analytics(days, config.geoMinSample, nowDate);
    const body = buildEndpointResponse(endpoint, {
      store,
      analytics,
      scopes,
      days,
      url,
      now: nowDate,
      keyInfo,
    });
    record(row.id, 200, true);
    sendJson(res, 200, body, rateHeaders);
  } catch (error) {
    if (error instanceof ApiQueryError) {
      record(row.id, 400, false);
      sendJson(res, 400, apiError('invalid_request', error.message), rateHeaders);
      return;
    }
    record(row.id, 500, false);
    sendJson(res, 500, apiError('internal_error', 'Internal server error'), rateHeaders);
  }
}

function sameOrigin(req: IncomingMessage): boolean {
  const origin = req.headers.origin;
  if (!origin || Array.isArray(origin)) return true;
  try {
    return new URL(origin).host === req.headers.host;
  } catch {
    return false;
  }
}

function hasJsonContentType(req: IncomingMessage): boolean {
  const header = req.headers['content-type'];
  const value = Array.isArray(header) ? header[0] : header;
  return (value ?? '').toLowerCase().includes('application/json');
}

/** Dashboard-only management of API keys and usage (admin session required). */
export async function handleAdminApiKeys(
  req: IncomingMessage,
  res: ServerResponse,
  path: string,
  method: string,
  ctx: ApiContext,
): Promise<void> {
  const { store, config } = ctx;
  const nowDate = ctx.now();
  const nowMs = nowDate.getTime();
  const mutating = method !== 'GET' && method !== 'HEAD';
  if (mutating) {
    if (!sameOrigin(req)) {
      sendJson(res, 403, { ok: false, error: 'cross_origin_rejected' });
      return;
    }
    // Only routes that accept a JSON body require the JSON content type;
    // action POSTs (disable/enable/revoke/rotate) carry no body.
    const expectsJson = method === 'PATCH' || (method === 'POST' && path === '/api/dashboard/v1/api-keys');
    if (expectsJson && !hasJsonContentType(req)) {
      sendJson(res, 415, { ok: false, error: 'unsupported_media_type' });
      return;
    }
  }

  if (path === '/api/dashboard/v1/api-usage') {
    if (method !== 'GET') {
      sendJson(res, 405, { ok: false, error: 'method_not_allowed' }, { allow: 'GET' });
      return;
    }
    sendJson(res, 200, { ok: true, ...store.apiUsage(nowDate) });
    return;
  }

  if (path === '/api/dashboard/v1/api-keys') {
    if (method === 'GET') {
      const keys = (store.listApiKeys() as unknown as ApiKeyRow[]).map((row) => keyView(row, nowMs));
      sendJson(res, 200, {
        ok: true,
        keys,
        scopes: API_SCOPES,
        templates: SCOPE_TEMPLATES,
        defaults: {
          ttlDays: config.apiKeyDefaultTtlDays ?? DEFAULT_TTL_DAYS,
          maxTtlDays: config.apiKeyMaxTtlDays ?? MAX_TTL_DAYS,
          rateLimit: config.apiDefaultRateLimit ?? DEFAULT_RATE_LIMIT,
          maxRateLimit: MAX_RATE_LIMIT,
        },
      });
      return;
    }
    if (method === 'POST') {
      let body: unknown;
      try {
        body = await readJson(req, 4096);
      } catch (error) {
        if (error instanceof PayloadTooLargeError) return sendJson(res, 413, { ok: false, error: 'payload_too_large' });
        if (error instanceof BadJsonError) return sendJson(res, 400, { ok: false, error: 'invalid_json' });
        throw error;
      }
      try {
        if (body && typeof body === 'object' && !Array.isArray(body)) {
          const fields = body as Record<string, unknown>;
          if (fields.rateLimit === undefined) fields.rateLimit = config.apiDefaultRateLimit ?? DEFAULT_RATE_LIMIT;
          if (fields.ttlDays === undefined && fields.expiresInDays === undefined && fields.expiresAt === undefined) {
            fields.ttlDays = Math.min(config.apiKeyDefaultTtlDays ?? DEFAULT_TTL_DAYS, config.apiKeyMaxTtlDays ?? MAX_TTL_DAYS);
          }
        }
        const input = validateCreateKey(body, nowMs, config.apiKeyMaxTtlDays ?? MAX_TTL_DAYS);
        const generated = generateApiKey();
        store.createApiKey({
          id: generated.id,
          name: input.name,
          description: input.description,
          secretHash: digestSecret(generated.secret, config.apiKeyPepper ?? ''),
          prefix: generated.prefix,
          suffix: generated.suffix,
          scopes: input.scopes,
          createdAt: nowMs,
          expiresAt: input.expiresAt,
          rateLimit: input.rateLimit,
        });
        const row = store.getApiKey(generated.id) as unknown as ApiKeyRow;
        sendJson(res, 201, {
          ok: true,
          key: keyView(row, nowMs),
          secret: generated.fullKey,
          notice: 'This is the only time the full key is shown. Store it now; only a digest is kept on the server.',
        });
      } catch (error) {
        if (error instanceof ApiInputError) return sendJson(res, 400, { ok: false, error: 'invalid_request', message: error.message });
        throw error;
      }
      return;
    }
    sendJson(res, 405, { ok: false, error: 'method_not_allowed' }, { allow: 'GET, POST' });
    return;
  }

  const rest = path.slice('/api/dashboard/v1/api-keys/'.length);
  const segments = rest.split('/');
  const id = segments[0] ?? '';
  const action = segments[1] ?? '';
  if (!/^[0-9a-f]{8,32}$/.test(id) || segments.length > 2) {
    sendJson(res, 404, { ok: false, error: 'not_found' });
    return;
  }
  const row = store.getApiKey(id) as unknown as ApiKeyRow | undefined;
  if (!row) {
    sendJson(res, 404, { ok: false, error: 'not_found' });
    return;
  }

  if (action === '') {
    if (method === 'PATCH') {
      let body: unknown;
      try {
        body = await readJson(req, 4096);
      } catch (error) {
        if (error instanceof PayloadTooLargeError) return sendJson(res, 413, { ok: false, error: 'payload_too_large' });
        if (error instanceof BadJsonError) return sendJson(res, 400, { ok: false, error: 'invalid_json' });
        throw error;
      }
      if (row.revoked_at !== null) {
        sendJson(res, 409, { ok: false, error: 'key_revoked' });
        return;
      }
      try {
        const patch = validateUpdateKey(body);
        store.updateApiKey(id, patch);
        const updated = store.getApiKey(id) as unknown as ApiKeyRow;
        sendJson(res, 200, { ok: true, key: keyView(updated, nowMs) });
      } catch (error) {
        if (error instanceof ApiInputError) return sendJson(res, 400, { ok: false, error: 'invalid_request', message: error.message });
        throw error;
      }
      return;
    }
    if (method === 'DELETE') {
      const result = store.deleteApiKey(id);
      if (result === 'not_found') return sendJson(res, 404, { ok: false, error: 'not_found' });
      if (result === 'not_revoked') return sendJson(res, 409, { ok: false, error: 'not_revoked', message: 'Revoke a key before deleting it' });
      sendJson(res, 200, { ok: true, deleted: true });
      return;
    }
    sendJson(res, 405, { ok: false, error: 'method_not_allowed' }, { allow: 'PATCH, DELETE' });
    return;
  }

  if (method !== 'POST') {
    sendJson(res, 405, { ok: false, error: 'method_not_allowed' }, { allow: 'POST' });
    return;
  }

  switch (action) {
    case 'disable': {
      if (row.revoked_at !== null) return sendJson(res, 409, { ok: false, error: 'key_revoked' });
      store.disableApiKey(id, nowMs);
      sendJson(res, 200, { ok: true, key: keyView(store.getApiKey(id) as unknown as ApiKeyRow, nowMs) });
      return;
    }
    case 'enable': {
      if (row.revoked_at !== null) return sendJson(res, 409, { ok: false, error: 'key_revoked' });
      store.enableApiKey(id);
      sendJson(res, 200, { ok: true, key: keyView(store.getApiKey(id) as unknown as ApiKeyRow, nowMs) });
      return;
    }
    case 'revoke': {
      store.revokeApiKey(id, nowMs);
      sendJson(res, 200, { ok: true, key: keyView(store.getApiKey(id) as unknown as ApiKeyRow, nowMs) });
      return;
    }
    case 'rotate': {
      if (row.revoked_at !== null) return sendJson(res, 409, { ok: false, error: 'key_revoked' });
      // Same public id, fresh 256-bit secret; the previous secret stops working immediately.
      const secret = newSecret();
      const prefix = `${API_KEY_PREFIX}${id}`;
      const suffix = secret.slice(-4);
      store.rotateApiKey(id, digestSecret(secret, config.apiKeyPepper ?? ''), prefix, suffix, nowMs);
      const updated = store.getApiKey(id) as unknown as ApiKeyRow;
      sendJson(res, 200, {
        ok: true,
        key: keyView(updated, nowMs),
        secret: `${prefix}_${secret}`,
        notice: 'The previous secret is now invalid. This is the only time the new full key is shown.',
      });
      return;
    }
    default:
      sendJson(res, 404, { ok: false, error: 'not_found' });
  }
}
