import { createServer, type IncomingMessage, type Server, type ServerResponse } from 'node:http';
import { fileURLToPath } from 'node:url';
import { hashPassword, newToken, SESSION_COOKIE, sha256Hex, verifyPassword } from './auth.ts';
import { loadConfig, type Config } from './config.ts';
import { coarseCountry } from './geo.ts';
import {
  BadJsonError,
  clientKey,
  parseCookies,
  PayloadTooLargeError,
  RateLimiter,
  readJson,
  sendJson,
} from './http.ts';
import { handleAdminApiKeys, handlePublicApi, type ApiContext } from './api_routes.ts';
import { parseBatch, parseDeleteRequest, ValidationError } from './schema.ts';
import { InsightsStore, TokenMismatchError } from './store.ts';
import { PRIVACY_VERSION, SCHEMA_VERSION } from './types.ts';

export interface ServerDeps {
  store: InsightsStore;
  config: Config;
  now?: () => Date;
}

const SERVICE_NAME = 'dsh-insights';
const SERVICE_VERSION = '1.1.0';

type Handler = (req: IncomingMessage, res: ServerResponse, url: URL) => Promise<void> | void;

export function createInsightsServer(deps: ServerDeps): Server {
  const { store, config } = deps;
  const now = deps.now ?? (() => new Date());

  const ingestLimit = new RateLimiter(60, 60_000);
  const generalLimit = new RateLimiter(240, 60_000);
  const loginFailures = new RateLimiter(5, 15 * 60_000);
  // Per-key limit is passed per call (key.rate_limit); invalid auth attempts
  // are limited per hashed client address to bound resource use.
  const keyLimiter = new RateLimiter(config.apiDefaultRateLimit ?? 30, 60_000);
  const invalidAuthLimiter = new RateLimiter(config.apiInvalidAuthLimit ?? 60, 60_000);
  const apiCtx: ApiContext = { store, config, now, keyLimiter, invalidAuthLimiter };

  const sessionCookie = (token: string, maxAgeSeconds: number, secure: boolean): string =>
    [
      `${SESSION_COOKIE}=${encodeURIComponent(token)}`,
      'Path=/',
      'HttpOnly',
      'SameSite=Strict',
      `Max-Age=${maxAgeSeconds}`,
      secure ? 'Secure' : '',
    ]
      .filter(Boolean)
      .join('; ');

  function isSecure(req: IncomingMessage): boolean {
    if (req.headers['x-forwarded-proto'] === 'https') return true;
    return (req.socket as { encrypted?: boolean }).encrypted === true;
  }

  function requireAdmin(req: IncomingMessage, res: ServerResponse): string | null {
    const token = parseCookies(req.headers.cookie).get(SESSION_COOKIE);
    if (!token) {
      sendJson(res, 401, { ok: false, error: 'unauthorized' });
      return null;
    }
    const user = store.sessionUser(sha256Hex(token), now().getTime());
    if (!user) {
      sendJson(res, 401, { ok: false, error: 'unauthorized' });
      return null;
    }
    return user;
  }

  async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
    const url = new URL(req.url ?? '/', 'http://localhost');
    const path = url.pathname.replace(/\/+$/, '') || '/';
    const method = (req.method ?? 'GET').toUpperCase();
    const key = clientKey(req);

    // Conservative headers on every API response.
    res.setHeader('x-frame-options', 'DENY');
    res.setHeader('x-content-type-options', 'nosniff');
    res.setHeader('referrer-policy', 'no-referrer');

    if (path === '/api/insights/v1/health' && method === 'GET') {
      const healthy = store.ping();
      sendJson(res, healthy ? 200 : 503, {
        ok: healthy,
        service: SERVICE_NAME,
        version: SERVICE_VERSION,
        schema: store.schemaVersion(),
        time: now().toISOString(),
      });
      return;
    }

    if (path === '/api/insights/v1/meta' && method === 'GET') {
      sendJson(res, 200, {
        ok: true,
        schema: SCHEMA_VERSION,
        privacyVersion: PRIVACY_VERSION,
        retentionDays: config.retentionDays,
      });
      return;
    }

    if (path === '/api/insights/v1/batch' && method === 'POST') {
      if (!ingestLimit.allow(key)) {
        sendJson(res, 429, { ok: false, error: 'rate_limited' }, { 'retry-after': String(ingestLimit.retryAfterSeconds(key)) });
        return;
      }
      let raw: unknown;
      try {
        raw = await readJson(req, config.maxBodyBytes);
      } catch (error) {
        store.recordRejected(now());
        if (error instanceof PayloadTooLargeError) return sendJson(res, 413, { ok: false, error: 'payload_too_large' });
        return sendJson(res, 400, { ok: false, error: 'invalid_json' });
      }
      try {
        const batch = parseBatch(raw, now(), config.retentionDays);
        const country = coarseCountry(req.headers, config.trustProxyHeaders);
        const result = store.ingest(batch, country, now());
        sendJson(res, 200, { ok: true, ...result });
      } catch (error) {
        if (error instanceof ValidationError) {
          store.recordRejected(now());
          return sendJson(res, 400, { ok: false, error: 'invalid_batch' });
        }
        if (error instanceof TokenMismatchError) {
          store.recordRejected(now());
          return sendJson(res, 403, { ok: false, error: 'token_mismatch' });
        }
        sendJson(res, 500, { ok: false, error: 'internal' });
      }
      return;
    }

    if (path === '/api/insights/v1/install' && (method === 'DELETE' || method === 'POST')) {
      if (!generalLimit.allow(key)) {
        sendJson(res, 429, { ok: false, error: 'rate_limited' });
        return;
      }
      let raw: unknown;
      try {
        raw = await readJson(req, 4096);
      } catch (error) {
        if (error instanceof PayloadTooLargeError) return sendJson(res, 413, { ok: false, error: 'payload_too_large' });
        return sendJson(res, 400, { ok: false, error: 'invalid_json' });
      }
      try {
        const request = parseDeleteRequest(raw);
        const result = store.deleteInstall(request.installId, request.deleteToken);
        sendJson(res, 200, { ok: true, ...result });
      } catch (error) {
        if (error instanceof ValidationError) return sendJson(res, 400, { ok: false, error: 'invalid_request' });
        if (error instanceof TokenMismatchError) return sendJson(res, 403, { ok: false, error: 'token_mismatch' });
        sendJson(res, 500, { ok: false, error: 'internal' });
      }
      return;
    }

    // ── Read-only REST API v1 (API key auth only) ────────────────────────────
    if (path.startsWith('/api/v1/')) {
      await handlePublicApi(req, res, url, path, method, apiCtx);
      return;
    }

    // ── Dashboard API ────────────────────────────────────────────────────────

    if (path === '/api/dashboard/v1/login' && method === 'POST') {
      if (!generalLimit.allow(key)) {
        sendJson(res, 429, { ok: false, error: 'rate_limited' });
        return;
      }
      if (!loginFailures.allow(key)) {
        sendJson(
          res,
          429,
          { ok: false, error: 'rate_limited' },
          { 'retry-after': String(loginFailures.retryAfterSeconds(key)) },
        );
        return;
      }
      let body: unknown;
      try {
        body = await readJson(req, 4096);
      } catch (error) {
        if (error instanceof PayloadTooLargeError) return sendJson(res, 413, { ok: false, error: 'payload_too_large' });
        return sendJson(res, 400, { ok: false, error: 'invalid_json' });
      }
      const record = body as Record<string, unknown> | null;
      const username = typeof record?.username === 'string' ? record.username : '';
      const password = typeof record?.password === 'string' ? record.password : '';
      const configured = config.adminPasswordHash.startsWith('scrypt$') && config.adminUser.length > 0;
      const userOk = username === config.adminUser;
      const passwordOk = configured && verifyPassword(password, config.adminPasswordHash);
      if (!userOk || !passwordOk) {
        sendJson(res, 401, { ok: false, error: 'invalid_credentials' });
        return;
      }
      const token = newToken();
      const tokenHash = sha256Hex(token);
      store.createSession(username, tokenHash, now().getTime(), config.sessionTtlMs);
      res.setHeader('set-cookie', sessionCookie(token, Math.floor(config.sessionTtlMs / 1000), isSecure(req)));
      sendJson(res, 200, { ok: true, username });
      return;
    }

    if (path === '/api/dashboard/v1/logout' && method === 'POST') {
      const token = parseCookies(req.headers.cookie).get(SESSION_COOKIE);
      if (token) store.deleteSession(sha256Hex(token));
      res.setHeader('set-cookie', sessionCookie('', 0, isSecure(req)));
      sendJson(res, 200, { ok: true });
      return;
    }

    if (path === '/api/dashboard/v1/session' && method === 'GET') {
      const token = parseCookies(req.headers.cookie).get(SESSION_COOKIE);
      const user = token ? store.sessionUser(sha256Hex(token), now().getTime()) : null;
      sendJson(res, 200, { ok: true, authenticated: user !== null, username: user });
      return;
    }

    if (path.startsWith('/api/dashboard/v1/api-keys') || path.startsWith('/api/dashboard/v1/api-usage')) {
      if (!generalLimit.allow(key)) {
        sendJson(res, 429, { ok: false, error: 'rate_limited' });
        return;
      }
      const user = requireAdmin(req, res);
      if (!user) return;
      await handleAdminApiKeys(req, res, path, method, apiCtx);
      return;
    }

    if (path.startsWith('/api/dashboard/v1/') && method === 'GET') {
      if (!generalLimit.allow(key)) {
        sendJson(res, 429, { ok: false, error: 'rate_limited' });
        return;
      }
      const user = requireAdmin(req, res);
      if (!user) return;
      if (path === '/api/dashboard/v1/analytics') {
        const rawDays = Number.parseInt(url.searchParams.get('days') ?? '30', 10);
        const days = Number.isFinite(rawDays) ? Math.min(180, Math.max(7, rawDays)) : 30;
        sendJson(res, 200, { ok: true, ...store.analytics(days, config.geoMinSample, now()) });
        return;
      }
      sendJson(res, 404, { ok: false, error: 'not_found' });
      return;
    }

    if (path.startsWith('/api/')) {
      sendJson(res, 404, { ok: false, error: 'not_found' });
      return;
    }
    sendJson(res, 404, { ok: false, error: 'not_found' });
  }

  const server = createServer((req, res) => {
    handle(req, res).catch(() => {
      if (!res.headersSent) sendJson(res, 500, { ok: false, error: 'internal' });
      else res.end();
    });
  });
  server.requestTimeout = 15_000;
  server.headersTimeout = 10_000;
  server.keepAliveTimeout = 5_000;
  return server;
}

function startRetentionJob(store: InsightsStore, config: Config): NodeJS.Timeout {
  const timer = setInterval(
    () => {
      try {
        store.cleanup(config.retentionDays, new Date());
      } catch {
        // The next pass tries again; cleanup failures never take the API down.
      }
    },
    6 * 60 * 60 * 1000,
  );
  timer.unref();
  return timer;
}

export function startFromEnv(): void {
  const args = process.argv.slice(2);
  if (args.includes('--hash-password')) {
    const password = process.env.INSIGHTS_ADMIN_PASSWORD;
    if (!password || password.length < 12) {
      console.error('set INSIGHTS_ADMIN_PASSWORD (>= 12 chars) to hash it');
      process.exit(2);
    }
    process.stdout.write(`${hashPassword(password)}\n`);
    return;
  }
  const config = loadConfig();
  if (!config.adminPasswordHash.startsWith('scrypt$')) {
    console.error('INSIGHTS_ADMIN_PASSWORD_HASH is missing or invalid; dashboard login stays disabled');
  }
  const store = new InsightsStore(config.dbPath);
  try {
    store.cleanup(config.retentionDays, new Date());
  } catch {
    // first run / empty db
  }
  startRetentionJob(store, config);
  const server = createInsightsServer({ store, config });
  server.listen(config.port, config.host, () => {
    // Deliberately minimal: no install ids, IPs or tokens in logs.
    console.log(`${SERVICE_NAME} listening on http://${config.host}:${config.port}`);
  });
  const shutdown = (): void => {
    server.close(() => {
      store.close();
      process.exit(0);
    });
    setTimeout(() => process.exit(0), 3000).unref();
  };
  process.on('SIGTERM', shutdown);
  process.on('SIGINT', shutdown);
}

const isEntry = process.argv[1] === fileURLToPath(import.meta.url);
if (isEntry) startFromEnv();
