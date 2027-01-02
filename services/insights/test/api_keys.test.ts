import assert from 'node:assert/strict';
import { test } from 'node:test';
import { API_SCOPES, parseApiKey } from '../src/api_keys.ts';
import { adminJson, apiGet, createKey, harness, ingest, installId, login } from './helpers.ts';

test('admin creates an API key; the full key is shown once and never stored in plaintext', async (t) => {
  const h = await harness();
  t.after(() => h.close());
  const cookie = await login(h.base);

  // Anonymous and API-key requests cannot manage keys.
  assert.equal((await fetch(`${h.base}/api/dashboard/v1/api-keys`)).status, 401);
  assert.equal((await fetch(`${h.base}/api/dashboard/v1/api-keys`, { method: 'POST', body: '{}' })).status, 401);

  const created = await createKey(h, cookie, {
    name: 'Claude analytics',
    description: 'weekly report',
    scopes: ['summary:read', 'trends:read'],
    ttlDays: 30,
    rateLimit: 20,
  });
  const secret: string = created.secret;
  assert.match(secret, /^dshi_live_[0-9a-f]{12}_[0-9a-f]{64}$/);
  const parsed = parseApiKey(secret);
  assert.ok(parsed);
  assert.equal(created.key.id, parsed.id);
  assert.equal(created.key.status, 'active');
  assert.equal(created.key.masked, `dshi_live_${parsed.id}…${secret.slice(-4)}`);
  assert.deepEqual(created.key.scopes, ['summary:read', 'trends:read']);
  assert.equal(created.key.rateLimit, 20);
  assert.equal(created.key.requestCount, 0);
  assert.ok(created.body.notice.includes('only time'));

  // The database stores no plaintext secret or full key anywhere.
  const row = h.store.db.prepare('SELECT * FROM api_keys WHERE id = ?').get(parsed.id) as Record<string, unknown>;
  const serializedRow = JSON.stringify(row);
  assert.ok(!serializedRow.includes(secret));
  assert.ok(!serializedRow.includes(parsed.secret));
  assert.equal(String(row.secret_hash).length, 64);
  assert.notEqual(String(row.secret_hash), parsed.secret);
  const allText = h.store.db.prepare('SELECT * FROM api_keys').all().map((r) => JSON.stringify(r)).join('\n');
  assert.ok(!allText.includes(parsed.secret));

  // Listing never returns the secret or its digest.
  const listed = await adminJson(h, cookie, '/api/dashboard/v1/api-keys');
  assert.equal(listed.status, 200);
  assert.equal(listed.body.keys.length, 1);
  const listText = JSON.stringify(listed.body);
  assert.ok(!listText.includes(parsed.secret));
  assert.ok(!listText.includes(String(row.secret_hash)));
  assert.equal(listed.body.keys[0].masked, created.key.masked);
  assert.deepEqual(listed.body.scopes, [...API_SCOPES]);
  assert.ok(listed.body.templates['ai-agent'].length === API_SCOPES.length);
  assert.equal(listed.body.defaults.ttlDays, 90);
  assert.equal(listed.body.defaults.rateLimit, 30);

  // The key works for /api/v1 but never for dashboard admin routes.
  const me = await apiGet(h, '/api/v1/me', secret);
  assert.equal(me.status, 200);
  assert.equal(me.body.data.key.name, 'Claude analytics');
  assert.equal(me.body.data.key.masked, created.key.masked);
  assert.deepEqual(me.body.data.key.scopes, ['summary:read', 'trends:read']);
  assert.deepEqual(me.body.data.key.quota, { rateLimitPerMinute: 20, windowSeconds: 60 });
  assert.ok(!me.text.includes(parsed.secret));
  assert.ok(!me.text.includes('secret_hash'));
  const meKeys = Object.keys(me.body.data.key).sort();
  assert.deepEqual(meKeys, ['expiresAt', 'masked', 'name', 'quota', 'scopes', 'status']);

  const adminWithKey = await fetch(`${h.base}/api/dashboard/v1/analytics`, { headers: { authorization: `Bearer ${secret}` } });
  assert.equal(adminWithKey.status, 401);
  const keysWithKey = await fetch(`${h.base}/api/dashboard/v1/api-keys`, { headers: { authorization: `Bearer ${secret}` } });
  assert.equal(keysWithKey.status, 401);

  // Admin cookie is never accepted by the public API.
  const apiWithCookie = await fetch(`${h.base}/api/v1/summary`, { headers: { cookie } });
  assert.equal(apiWithCookie.status, 401);

  // Request accounting: one authenticated call touched the key.
  const row2 = h.store.db.prepare('SELECT request_count, last_used_at FROM api_keys WHERE id = ?').get(parsed.id) as Record<string, unknown>;
  assert.equal(Number(row2.request_count), 1);
  assert.ok(Number(row2.last_used_at) > 0);
});

test('invalid, missing, query-string, disabled, expired and revoked keys are rejected', async (t) => {
  const clock = { now: new Date('2027-01-02T10:00:00Z') };
  const h = await harness(clock);
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { key, secret } = await createKey(h, cookie, { name: 'short', scopes: ['summary:read'], ttlDays: 7 });

  assert.equal((await apiGet(h, '/api/v1/summary', null)).status, 401);
  assert.equal((await apiGet(h, '/api/v1/summary', 'dshi_live_000000000000_' + '0'.repeat(64))).status, 401);
  const wrongSecret = `${secret.slice(0, -1)}${secret.endsWith('0') ? '1' : '0'}`;
  assert.equal((await apiGet(h, '/api/v1/summary', wrongSecret)).status, 401);
  const inQuery = await apiGet(h, `/api/v1/summary?api_key=${secret}`, null);
  assert.equal(inQuery.status, 400);
  assert.equal(inQuery.body.error.code, 'invalid_request');
  const authHeader = await apiGet(h, '/api/v1/summary', null);
  assert.equal(authHeader.headers.get('www-authenticate'), 'Bearer');
  assert.equal(authHeader.headers.get('cache-control'), 'no-store');

  // Disable → immediate 401; enable → works again.
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}/disable`, 'POST')).status, 200);
  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 401);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}/enable`, 'POST')).status, 200);
  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 200);

  // Expiry: advance past the TTL (the admin session expires too, so log in again).
  clock.now = new Date('2027-01-10T10:00:00Z');
  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 401);
  const laterCookie = await login(h.base);
  const listed = await adminJson(h, laterCookie, '/api/dashboard/v1/api-keys');
  assert.equal(listed.body.keys[0].status, 'expired');
  clock.now = new Date('2027-01-02T10:00:00Z');

  // Revoke → immediate 401 and cannot be re-enabled or rotated.
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}/revoke`, 'POST')).status, 200);
  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 401);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}/enable`, 'POST')).status, 409);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}/rotate`, 'POST')).status, 409);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}`, 'PATCH', { name: 'x' })).status, 409);
});

test('rotation issues a new secret once and invalidates the old one immediately', async (t) => {
  const h = await harness();
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { key, secret } = await createKey(h, cookie, { name: 'rotating', scopes: ['summary:read'] });

  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 200);
  const rotated = await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${key.id}/rotate`, 'POST');
  assert.equal(rotated.status, 200);
  const fresh: string = rotated.body.secret;
  assert.match(fresh, /^dshi_live_[0-9a-f]{12}_[0-9a-f]{64}$/);
  assert.equal(parseApiKey(fresh)!.id, key.id);
  assert.notEqual(fresh, secret);
  assert.ok(rotated.body.notice.includes('only time'));
  assert.equal(rotated.body.key.rotatedAt !== null, true);
  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 401);
  assert.equal((await apiGet(h, '/api/v1/summary', fresh)).status, 200);

  // List output never contains the new secret either.
  const listed = await adminJson(h, cookie, '/api/dashboard/v1/api-keys');
  assert.ok(!JSON.stringify(listed.body).includes(fresh.split('_').pop()!));
});

test('key updates, validation and delete-after-revoke rules', async (t) => {
  const h = await harness();
  t.after(() => h.close());
  const cookie = await login(h.base);

  const bad = [
    { name: '', scopes: ['summary:read'] },
    { name: 'x', scopes: [] },
    { name: 'x', scopes: ['summary:read', 'admin:all'] },
    { name: 'x', scopes: ['summary:read'], ttlDays: 0 },
    { name: 'x', scopes: ['summary:read'], ttlDays: 9999 },
    { name: 'x', scopes: ['summary:read'], rateLimit: 0 },
    { name: 'x', scopes: ['summary:read'], rateLimit: 100000 },
    { name: 'x', scopes: ['summary:read'], expiresAt: 'not-a-date' },
    { name: 'x', scopes: ['summary:read'], ttlDays: 7, expiresAt: '2030-01-01T00:00:00Z' },
    { name: 'x', scopes: ['summary:read'], unexpected: true },
  ];
  for (const input of bad) {
    const result = await adminJson(h, cookie, '/api/dashboard/v1/api-keys', 'POST', input);
    assert.equal(result.status, 400, JSON.stringify(input));
  }

  // Preset template and custom expiry.
  const pastExpiry = await adminJson(h, cookie, '/api/dashboard/v1/api-keys', 'POST', {
    name: 'Agent',
    template: 'growth',
    expiresAt: '2026-12-17T12:00:00Z',
  });
  assert.equal(pastExpiry.status, 400, 'expiry must be in the future');
  const custom = await createKey(h, cookie, {
    name: 'Custom expiry',
    template: 'stability',
    expiresAt: '2027-03-01T00:00:00Z',
    rateLimit: 120,
  });
  assert.ok(custom.key.scopes.includes('stability:read'));
  assert.equal(custom.key.expiresAt, '2027-03-01T00:00:00.000Z');

  // Default TTL is 90 days.
  const defaulted = await createKey(h, cookie, { name: 'Default TTL', scopes: ['summary:read'] });
  const ttlDays = (Date.parse(defaulted.key.expiresAt) - Date.parse(defaulted.key.createdAt)) / 86_400_000;
  assert.equal(Math.round(ttlDays), 90);
  assert.equal(defaulted.key.rateLimit, 30);

  const patched = await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}`, 'PATCH', {
    name: 'Renamed',
    description: 'new note',
    scopes: ['summary:read', 'geo:read'],
    rateLimit: 45,
  });
  assert.equal(patched.status, 200);
  assert.equal(patched.body.key.name, 'Renamed');
  assert.equal(patched.body.key.description, 'new note');
  assert.deepEqual(patched.body.key.scopes, ['geo:read', 'summary:read']);
  assert.equal(patched.body.key.rateLimit, 45);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}`, 'PATCH', { name: '' })).status, 400);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}`, 'PATCH', {})).status, 400);

  // Delete is only allowed after revoking.
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}`, 'DELETE')).status, 409);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}/revoke`, 'POST')).status, 200);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}`, 'DELETE')).status, 200);
  assert.equal((await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${defaulted.key.id}`, 'DELETE')).status, 404);
  assert.equal((await adminJson(h, cookie, '/api/dashboard/v1/api-keys/ffffffffffff', 'PATCH', { name: 'x' })).status, 404);

  // CSRF / content-type protections on mutating admin calls.
  const crossOrigin = await fetch(`${h.base}/api/dashboard/v1/api-keys`, {
    method: 'POST',
    headers: { cookie, 'content-type': 'application/json', origin: 'https://evil.example' },
    body: JSON.stringify({ name: 'x', scopes: ['summary:read'] }),
  });
  assert.equal(crossOrigin.status, 403);
  const wrongType = await fetch(`${h.base}/api/dashboard/v1/api-keys`, {
    method: 'POST',
    headers: { cookie, 'content-type': 'text/plain' },
    body: JSON.stringify({ name: 'x', scopes: ['summary:read'] }),
  });
  assert.equal(wrongType.status, 415);
});

test('per-key rate limit returns 429 with Retry-After and recovers after the window', async (t) => {
  const clock = { now: new Date('2027-01-02T10:00:00Z') };
  const h = await harness(clock);
  t.after(() => h.close());
  const cookie = await login(h.base);
  const { secret, key } = await createKey(h, cookie, { name: 'limited', scopes: ['summary:read'], rateLimit: 3 });

  for (let i = 0; i < 3; i += 1) {
    const ok = await apiGet(h, '/api/v1/summary', secret);
    assert.equal(ok.status, 200);
    assert.equal(ok.headers.get('x-ratelimit-limit'), '3');
  }
  const limited = await apiGet(h, '/api/v1/summary', secret);
  assert.equal(limited.status, 429);
  assert.equal(limited.body.error.code, 'rate_limited');
  const retryAfter = Number(limited.headers.get('retry-after'));
  assert.ok(retryAfter >= 1 && retryAfter <= 60);
  assert.equal(limited.headers.get('cache-control'), 'no-store');
  assert.equal(limited.headers.get('x-ratelimit-remaining'), '0');

  // Rate-limited calls are audited but do not count as key requests.
  const row = h.store.db.prepare('SELECT request_count FROM api_keys WHERE id = ?').get(key.id) as Record<string, unknown>;
  assert.equal(Number(row.request_count), 3);
  const limitedCount = h.store.db
    .prepare('SELECT SUM(rate_limited) AS n FROM api_usage WHERE key_id = ?')
    .get(key.id) as Record<string, unknown>;
  assert.equal(Number(limitedCount.n), 1);

  clock.now = new Date('2027-01-02T10:01:01Z');
  assert.equal((await apiGet(h, '/api/v1/summary', secret)).status, 200);
});

test('invalid authentication attempts are rate limited and never log key material', async (t) => {
  const clock = { now: new Date('2027-01-02T10:00:00Z') };
  const h = await harness(clock, { apiInvalidAuthLimit: 3 });
  t.after(() => h.close());
  for (let i = 0; i < 3; i += 1) {
    assert.equal((await apiGet(h, '/api/v1/summary', 'dshi_live_abcdef012345_' + '1'.repeat(64))).status, 401);
  }
  const blocked = await apiGet(h, '/api/v1/summary', 'dshi_live_abcdef012345_' + '2'.repeat(64));
  assert.equal(blocked.status, 429);
  assert.ok(Number(blocked.headers.get('retry-after')) >= 1);
  const audits = h.store.db.prepare('SELECT * FROM api_audit_logs').all() as Record<string, unknown>[];
  assert.equal(audits.length, 4);
  const text = JSON.stringify(audits);
  assert.ok(!text.includes('11111111'));
  assert.ok(!text.includes('22222222'));
  assert.ok(audits.every((row) => row.key_id === 'invalid'));
  assert.deepEqual(Object.keys(audits[0]!).sort(), ['at', 'duration_ms', 'endpoint', 'id', 'key_id', 'status']);
});

test('API usage page aggregates calls, endpoints, keys and recent audit records', async (t) => {
  const clock = { now: new Date('2027-01-02T10:00:00Z') };
  const h = await harness(clock);
  t.after(() => h.close());
  const cookie = await login(h.base);
  const first = await createKey(h, cookie, { name: 'First', scopes: ['summary:read', 'trends:read'] });
  const second = await createKey(h, cookie, { name: 'Second', scopes: ['summary:read'], ttlDays: 3 });
  const revoked = await createKey(h, cookie, { name: 'Revoked', scopes: ['summary:read'] });
  await adminJson(h, cookie, `/api/dashboard/v1/api-keys/${revoked.key.id}/revoke`, 'POST');

  await ingest(h, installId(1), '2027-01-02');
  await apiGet(h, '/api/v1/summary', first.secret);
  await apiGet(h, '/api/v1/trends?days=7', first.secret);
  await apiGet(h, '/api/v1/summary', second.secret);
  await apiGet(h, '/api/v1/geo', first.secret); // 403 insufficient scope
  await apiGet(h, '/api/v1/summary', 'dshi_live_abcdef012345_' + '3'.repeat(64)); // 401 invalid

  const usage = await adminJson(h, cookie, '/api/dashboard/v1/api-usage');
  assert.equal(usage.status, 200);
  assert.equal(usage.body.callsToday, 5);
  assert.equal(usage.body.calls7d, 5);
  assert.equal(usage.body.calls30d, 5);
  assert.equal(usage.body.activeKeys, 2);
  assert.equal(usage.body.revokedKeys, 1);
  assert.equal(usage.body.expiringSoonKeys, 1); // Second expires in 3 days
  assert.equal(usage.body.rateLimited30d, 0);
  assert.equal(usage.body.invalidAuth30d, 1);
  // 5 calls total: 3 succeeded, one 403 and one invalid-auth 401.
  assert.equal(usage.body.successRate30d, 0.6);
  const endpoints = Object.fromEntries(usage.body.byEndpoint.map((e: any) => [e.endpoint, e]));
  // Invalid authentication attempts are recorded under the synthetic key id "invalid".
  assert.equal(endpoints.summary.requests, 3);
  assert.equal(endpoints.summary.errors, 1);
  assert.equal(endpoints.trends.requests, 1);
  assert.equal(endpoints.geo.errors, 1);
  const byKey = Object.fromEntries(usage.body.byKey.map((k: any) => [k.name, k]));
  assert.equal(byKey.First.requests30d, 3);
  assert.equal(byKey.Second.requests30d, 1);
  assert.equal(byKey.Revoked.status, 'revoked');
  assert.equal(usage.body.recentCalls.length, 5);
  assert.deepEqual(Object.keys(usage.body.recentCalls[0]).sort(), ['at', 'durationMs', 'endpoint', 'keyId', 'keyName', 'status']);
  const text = JSON.stringify(usage.body);
  assert.ok(!text.includes(first.secret.split('_').pop()!));
  assert.ok(!text.includes(second.secret.split('_').pop()!));
  assert.ok(!text.includes('days=7'));
  assert.ok(!text.includes('127.0.0.1'));
  // API keys cannot read the usage page.
  assert.equal((await apiGet(h, '/api/dashboard/v1/api-usage', first.secret)).status, 401);

  // Audit cleanup drops rows older than the retention window.
  h.store.db.prepare('INSERT INTO api_audit_logs(at, key_id, endpoint, status, duration_ms) VALUES (?, ?, ?, ?, ?)').run(
    clock.now.getTime() - 40 * 86_400_000,
    'old',
    'summary',
    200,
    1,
  );
  h.store.cleanup(400, clock.now);
  const old = h.store.db.prepare("SELECT COUNT(*) AS n FROM api_audit_logs WHERE key_id = 'old'").get() as Record<string, unknown>;
  assert.equal(Number(old.n), 0);
});

test('API key creation honors the configured defaults', async (t) => {
  const h = await harness(undefined, {apiDefaultRateLimit: 17, apiKeyDefaultTtlDays: 21});
  t.after(() => h.close());
  const {key} = await createKey(h, await login(h.base), {name:'Agent', scopes:['summary:read']});
  assert.equal(key.rateLimit, 17);
  assert.equal(Date.parse(key.expiresAt), h.clock.now.getTime() + 21 * 86400000);
});
