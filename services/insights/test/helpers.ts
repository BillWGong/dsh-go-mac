// Shared harness for the Insights API tests: isolated temporary SQLite file,
// in-process server on 127.0.0.1 with a controllable clock, and helpers to
// ingest synthetic batches and authenticate as admin or with an API key.
import assert from 'node:assert/strict';
import { mkdtempSync, rmSync } from 'node:fs';
import type { AddressInfo } from 'node:net';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { hashPassword } from '../src/auth.ts';
import type { Config } from '../src/config.ts';
import { createInsightsServer } from '../src/server.ts';
import { InsightsStore } from '../src/store.ts';

export const PASSWORD = 'correct horse battery staple 42';
export const TOKEN = 'A'.repeat(43);

export interface Clock {
  now: Date;
}

export interface Harness {
  base: string;
  store: InsightsStore;
  config: Config;
  clock: Clock;
  close: () => Promise<void>;
}

export async function harness(clock: Clock = { now: new Date('2026-12-17T12:00:00Z') }, overrides: Partial<Config> = {}): Promise<Harness> {
  const dir = mkdtempSync(join(tmpdir(), 'dsh-insights-api-'));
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
    maxBodyBytes: 65536,
    trustProxyHeaders: true,
    ...overrides,
  };
  const server = createInsightsServer({ store, config, now: () => clock.now });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  const port = (server.address() as AddressInfo).port;
  return {
    base: `http://127.0.0.1:${port}`,
    store,
    config,
    clock,
    close: async () => {
      await new Promise<void>((resolve) => server.close(() => resolve()));
      store.close();
      rmSync(dir, { recursive: true, force: true });
    },
  };
}

export function installId(n: number): string {
  return `install_${String(n).padStart(16, '0')}`;
}

export function batch(id: string, day: string, extra: Record<string, unknown> = {}) {
  return {
    schema: 1,
    client: 'dsh-go-mac/2.4.1-mac',
    appVersion: '2.4.1-rc.3',
    installId: id,
    deleteToken: TOKEN,
    privacyVersion: '2027-01-01',
    active: { day, version: '2.4.1-rc.3', macos: '15', arch: 'arm64' },
    ...extra,
  };
}

export async function post(base: string, path: string, body: unknown, headers: Record<string, string> = {}) {
  return fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', ...headers },
    body: JSON.stringify(body),
  });
}

export async function ingest(h: Harness, id: string, day: string, extra: Record<string, unknown> = {}, country = 'JP') {
  // Spread synthetic installs across distinct client addresses so the ingest
  // rate limit (60/min per address) does not interfere with seeding.
  let hash = 0;
  for (const ch of id) hash = (hash * 31 + ch.charCodeAt(0)) >>> 0;
  const ip = `10.${(hash >>> 16) & 255}.${(hash >>> 8) & 255}.${(hash & 255) || 1}`;
  const response = await post(h.base, '/api/insights/v1/batch', batch(id, day, extra), { 'cf-ipcountry': country, 'x-real-ip': ip });
  assert.equal(response.status, 200, `ingest ${id} ${day}: ${await response.clone().text()}`);
  return response;
}

export async function login(base: string): Promise<string> {
  const response = await post(base, '/api/dashboard/v1/login', { username: 'admin', password: PASSWORD });
  assert.equal(response.status, 200);
  const cookie = response.headers.get('set-cookie');
  assert.ok(cookie && cookie.includes('HttpOnly'));
  return cookie.split(';')[0]!;
}

export async function adminJson<T = Record<string, any>>(
  h: Harness,
  cookie: string,
  path: string,
  method = 'GET',
  body?: unknown,
): Promise<{ status: number; body: T; headers: Headers }> {
  const headers: Record<string, string> = { cookie };
  if (body !== undefined) headers['content-type'] = 'application/json';
  const response = await fetch(`${h.base}${path}`, {
    method,
    headers,
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await response.text();
  return { status: response.status, body: (text ? JSON.parse(text) : {}) as T, headers: response.headers };
}

export async function createKey(
  h: Harness,
  cookie: string,
  input: Record<string, unknown> = { name: 'Test key', scopes: ['summary:read'] },
): Promise<{ key: Record<string, any>; secret: string; status: number; body: Record<string, any> }> {
  const result = await adminJson(h, cookie, '/api/dashboard/v1/api-keys', 'POST', input);
  assert.equal(result.status, 201, JSON.stringify(result.body));
  return { key: result.body.key, secret: result.body.secret, status: result.status, body: result.body };
}

export async function apiGet(
  h: Harness,
  path: string,
  key: string | null,
  headers: Record<string, string> = {},
): Promise<{ status: number; body: Record<string, any>; headers: Headers; text: string }> {
  const response = await fetch(`${h.base}${path}`, {
    headers: { ...(key ? { authorization: `Bearer ${key}` } : {}), ...headers },
  });
  const text = await response.text();
  let body: Record<string, any> = {};
  try {
    body = text ? (JSON.parse(text) as Record<string, any>) : {};
  } catch {
    body = {};
  }
  return { status: response.status, body, headers: response.headers, text };
}
