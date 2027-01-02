#!/usr/bin/env node
// Local rehearsal of the packaged DSH Insights server against a temporary
// SQLite database on 127.0.0.1. No production host, no real client data.
//
//   node scripts/rehearse.mjs        (after `npm run package`)
//
// Exercises: old (v2.4.0) and new (v2.4.1-rc.3) client payloads, duplicate
// batch dedup, cross-day counts, retention rejection, small-sample geo
// privacy, dashboard login + analytics, consent deletion, and a real
// backup/restore into a second server instance.
import { spawn, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { gunzipSync } from 'node:zlib';

const here = dirname(fileURLToPath(import.meta.url));
const service = resolve(here, '..');
const deploy = join(service, 'dist/deploy');
const serverMjs = join(deploy, 'app/server.mjs');
if (!existsSync(serverMjs) || !existsSync(join(deploy, 'VERSION.json'))) {
  console.error('rehearse: run `npm run package` first (missing dist/deploy)');
  process.exit(1);
}

const results = [];
function check(name, ok, detail = '') {
  results.push({ name, ok: Boolean(ok), detail });
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${detail ? `  — ${detail}` : ''}`);
}
function assert(name, ok, detail = '') {
  if (!ok) throw new Error(`${name}: ${detail}`);
  check(name, true, detail);
}

const work = mkdtempSync(join(tmpdir(), 'dsh-insights-rehearsal-'));
const servers = [];
let failed = false;

function freePort() {
  return new Promise((resolvePort, reject) => {
    const srv = createServer();
    srv.once('error', reject);
    srv.listen(0, '127.0.0.1', () => {
      const { port } = srv.address();
      srv.close(() => resolvePort(port));
    });
  });
}

async function waitForHealth(port, timeoutMs = 10000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const res = await fetch(`http://127.0.0.1:${port}/api/insights/v1/health`);
      if (res.ok) return res.json();
    } catch {
      // not listening yet
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`server on ${port} did not become healthy`);
}

function startServer({ dbPath, passwordHash, port }) {
  const child = spawn(process.execPath, [serverMjs], {
    env: {
      ...process.env,
      INSIGHTS_HOST: '127.0.0.1',
      INSIGHTS_PORT: String(port),
      INSIGHTS_DB: dbPath,
      INSIGHTS_ADMIN_USER: 'admin',
      INSIGHTS_ADMIN_PASSWORD_HASH: passwordHash,
      INSIGHTS_RETENTION_DAYS: '400',
      INSIGHTS_GEO_MIN_SAMPLE: '5',
      INSIGHTS_TRUST_PROXY: '0',
    },
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let stderr = '';
  child.stderr.on('data', (chunk) => {
    stderr += chunk;
  });
  servers.push({ child, getStderr: () => stderr });
  return child;
}

async function stopServers() {
  for (const { child } of servers) {
    if (child.exitCode === null) {
      child.kill('SIGTERM');
      await new Promise((r) => {
        const timer = setTimeout(() => {
          child.kill('SIGKILL');
          r();
        }, 2000);
        child.once('exit', () => {
          clearTimeout(timer);
          r();
        });
      });
    }
  }
}

async function call(port, method, path, body, headers = {}) {
  const res = await fetch(`http://127.0.0.1:${port}${path}`, {
    method,
    headers: { ...(body !== undefined ? { 'content-type': 'application/json' } : {}), ...headers },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  let json = null;
  try {
    json = await res.json();
  } catch {
    // non-JSON
  }
  return { status: res.status, json, headers: res.headers };
}

const utcDay = (offsetDays = 0) => new Date(Date.now() + offsetDays * 86400000).toISOString().slice(0, 10);
const today = utcDay(0);
const yesterday = utcDay(-1);

const OLD = { installId: 'oldclient-install-0001', deleteToken: 'old-delete-token-0123456789abcdef' };
const NEW = { installId: 'newclient-install-0003', deleteToken: 'new-delete-token-0123456789abcdef' };
const THIRD = { installId: 'newclient-install-0004', deleteToken: 'third-delete-token-0123456789abcdef' };

const oldBatch = {
  schema: 1,
  client: 'dsh-go-mac/2.4.0',
  appVersion: '2.4.0',
  installId: OLD.installId,
  deleteToken: OLD.deleteToken,
  privacyVersion: '2026-06-01',
  active: { day: today, version: '2.4.0', macos: '15.2', arch: 'arm64' },
  events: [
    { key: 'e1', day: today, type: 'stability', name: 'session_start', count: 1 },
    { key: 'e2', day: today, type: 'feature_use', name: 'chat', count: 2 },
    { key: 'e3', day: today, type: 'model_use', name: 'deepseek-chat', count: 1 },
    { key: 'e4', day: today, type: 'update_event', name: 'detected', version: '2.4.1', count: 1 },
  ],
};

const newBatch = {
  schema: 1,
  client: 'dsh-go-mac/2.4.1-rc.3',
  appVersion: '2.4.1-rc.3',
  installId: NEW.installId,
  deleteToken: NEW.deleteToken,
  privacyVersion: '2027-01-01',
  active: {
    day: today,
    version: '2.4.1-rc.3',
    macos: '15.2',
    arch: 'x64',
    hardware_arch: 'arm64',
    process_arch: 'x64',
    translation: 'rosetta',
  },
  events: [
    { key: 'n1', day: today, type: 'stability', name: 'diag_runtime_disk_space', count: 1 },
    { key: 'n2', day: today, type: 'stability', name: 'system_quit', count: 1 },
    { key: 'n3', day: today, type: 'stability', name: 'error_runtime_install', count: 1 },
    { key: 'n4', day: today, type: 'feature_use', name: 'task_done', count: 1 },
    { key: 'n5', day: today, type: 'model_use', name: 'deepseek-reasoner', count: 1 },
    { key: 'n6', day: today, type: 'update_event', name: 'upgraded', version: '2.4.1-rc.3', count: 1 },
  ],
};

// Spans two UTC days so the trends series must show both.
const crossDayBatch = {
  schema: 1,
  client: 'dsh-go-mac/2.4.1-rc.3',
  appVersion: '2.4.1-rc.3',
  installId: THIRD.installId,
  deleteToken: THIRD.deleteToken,
  privacyVersion: '2027-01-01',
  active: { day: today, version: '2.4.1-rc.3', macos: '15.2', arch: 'arm64', hardware_arch: 'arm64', process_arch: 'arm64', translation: 'native' },
  events: [
    { key: 'c1', day: yesterday, type: 'feature_use', name: 'first_send', count: 1 },
    { key: 'c2', day: yesterday, type: 'model_use', name: 'deepseek-chat', count: 1 },
    { key: 'c3', day: today, type: 'feature_use', name: 'task_done', count: 1 },
    { key: 'c4', day: today, type: 'stability', name: 'diag_engine_start_timeout', count: 1 },
  ],
};

async function main() {
  const version = JSON.parse(readFileSync(join(deploy, 'VERSION.json'), 'utf8'));
  check('packaged version metadata', version.name === 'dsh-insights' && version.schema === 4, `${version.version} schema=${version.schema}`);

  assert("OpenAPI shipped at dashboard path", readFileSync(join(deploy, "dashboard/openapi.yaml"), "utf8").includes("/api/v1/agent/context"));
  const password = 'rehearsal-password-123';
  const hashed = spawnSync(process.execPath, [serverMjs, '--hash-password'], {
    env: { ...process.env, INSIGHTS_ADMIN_PASSWORD: password },
    encoding: 'utf8',
  });
  assert('server hashes the admin password', hashed.status === 0 && hashed.stdout.startsWith('scrypt$'), hashed.stdout.trim().slice(0, 12));

  const dbPath = join(work, 'insights.db');
  const port = await freePort();
  startServer({ dbPath, passwordHash: hashed.stdout.trim(), port });
  const health = await waitForHealth(port);
  assert('health + schema', health.ok === true && health.schema === version.schema, `schema=${health.schema}`);

  assert('anonymous Agent request rejected', (await call(port, 'GET', '/api/v1/agent/context')).status === 401);
  const meta = await call(port, 'GET', '/api/insights/v1/meta');
  assert('meta privacy version', meta.status === 200 && meta.json.privacyVersion === version.privacyVersion, meta.json?.privacyVersion);

  // 1. Old client payload (v2.4.0) is still accepted.
  const oldRes = await call(port, 'POST', '/api/insights/v1/batch', oldBatch);
  assert('old client batch accepted', oldRes.status === 200 && oldRes.json.accepted === 5 && oldRes.json.firstSeen === true, JSON.stringify(oldRes.json));

  // 2. New client payload with diagnostic codes and system_quit.
  const newRes = await call(port, 'POST', '/api/insights/v1/batch', newBatch);
  assert('new client batch accepted', newRes.status === 200 && newRes.json.accepted === 7 && newRes.json.firstSeen === true, JSON.stringify(newRes.json));

  // 3. Duplicate delivery is deduplicated, not double counted.
  const dupRes = await call(port, 'POST', '/api/insights/v1/batch', newBatch);
  assert('duplicate batch deduplicated', dupRes.status === 200 && dupRes.json.duplicates === 7 && dupRes.json.firstSeen === false, JSON.stringify(dupRes.json));

  // 4. Cross-day batch.
  const crossRes = await call(port, 'POST', '/api/insights/v1/batch', crossDayBatch);
  assert('cross-day batch accepted', crossRes.status === 200 && crossRes.json.accepted === 5, JSON.stringify(crossRes.json));

  // 5. Events outside the retention window are rejected.
  const tooOld = {
    schema: 1,
    client: 'dsh-go-mac/2.4.1-rc.3',
    appVersion: '2.4.1-rc.3',
    installId: 'oldday-install-00000005',
    deleteToken: 'oldday-delete-token-0123456789abcdef',
    privacyVersion: '2027-01-01',
    events: [{ key: 'o1', day: utcDay(-500), type: 'feature_use', name: 'chat', count: 1 }],
  };
  const oldDayRes = await call(port, 'POST', '/api/insights/v1/batch', tooOld);
  assert('event beyond retention rejected', oldDayRes.status === 400, `HTTP ${oldDayRes.status}`);

  // 6. Dashboard login and analytics.
  const login = await call(port, 'POST', '/api/dashboard/v1/login', { username: 'admin', password });
  const setCookie = login.headers.get('set-cookie') ?? '';
  const cookie = setCookie.split(';')[0];
  assert('dashboard login', login.status === 200 && cookie.startsWith('dsh_insights_session='), `HTTP ${login.status}`);
  const analyticsRes = await call(port, 'GET', '/api/dashboard/v1/analytics?days=30', undefined, { cookie });
  const a = analyticsRes.json;
  assert('analytics requires the session cookie', (await call(port, 'GET', '/api/dashboard/v1/analytics')).status === 401);
  assert('analytics ok', analyticsRes.status === 200 && a.ok === true);
  assert('three installs counted once each', a.kpis.installsTotal === 3 && a.kpis.activeInstalls === 3, `installsTotal=${a.kpis.installsTotal} active=${a.kpis.activeInstalls}`);
  assert('new version appears alongside old', a.versions.some((v) => v.version === '2.4.1-rc.3') && a.versions.some((v) => v.version === '2.4.0'), a.versions.map((v) => v.version).join(','));
  assert('Rosetta translation reported', a.platforms.translation.some((t) => t.name === 'rosetta' && t.installs === 1), JSON.stringify(a.platforms.translation));
  const diag = a.stability.diagnosticCodes.find((d) => d.code === 'runtime_disk_space');
  assert('diagnostic code counted', diag && diag.installs === 1 && diag.uses === 1, JSON.stringify(diag));
  assert('system quit counted separately', a.stability.systemQuitInstalls === 1, `systemQuitInstalls=${a.stability.systemQuitInstalls}`);
  assert('update funnel has detected stage', a.updateFunnel.some((u) => u.targetVersion === '2.4.1' && u.detected === 1), JSON.stringify(a.updateFunnel.map((u) => u.targetVersion)));
  const trendsJson = JSON.stringify(a.trends);
  assert('cross-day trends carry both days', trendsJson.includes(today) && trendsJson.includes(yesterday), `${yesterday}..${today}`);
  assert('small-sample geo is suppressed', a.geo.minSample === 5 && a.geo.buckets.every((b) => b.suppressed === true || b.installs >= 5), JSON.stringify(a.geo.buckets));
  assert('coverage metrics present', a.coverage && typeof a.coverage === 'object' && Object.keys(a.coverage).length > 0, Object.keys(a.coverage).join(','));

  // 7. Consent revocation: wrong token refused, right token removes everything.
  const wrongToken = await call(port, 'DELETE', '/api/insights/v1/install', { installId: NEW.installId, deleteToken: 'x'.repeat(40) });
  assert('delete with wrong token refused', wrongToken.status === 403 && wrongToken.json?.error === 'token_mismatch', `HTTP ${wrongToken.status}`);
  const del = await call(port, 'DELETE', '/api/insights/v1/install', { installId: NEW.installId, deleteToken: NEW.deleteToken });
  assert('consent revoke deletes the install', del.status === 200 && del.json.deleted === true && del.json.existed === true, JSON.stringify(del.json));
  const afterDelete = (await call(port, 'GET', '/api/dashboard/v1/analytics?days=30', undefined, { cookie })).json;
  assert('deleted install no longer counted', afterDelete.kpis.installsTotal === 2 && afterDelete.kpis.activeInstalls === 2, `installsTotal=${afterDelete.kpis.installsTotal}`);
  assert('deleted install diagnostic removed', !afterDelete.stability.diagnosticCodes.some((d) => d.code === 'runtime_disk_space') && afterDelete.stability.systemQuitInstalls === 0, JSON.stringify(afterDelete.stability.diagnosticCodes));

  // 8. Backup with the packaged script, then restore into a second server.
  const backupDir = join(work, 'backups');
  mkdirSync(backupDir, { recursive: true });
  const backup = spawnSync('bash', [join(deploy, 'deploy/backup.sh')], {
    env: { ...process.env, INSIGHTS_DB: dbPath, INSIGHTS_BACKUP_DIR: backupDir, INSIGHTS_BACKUP_KEEP_DAYS: '14' },
    encoding: 'utf8',
  });
  const backups = readdirSync(backupDir).filter((f) => f.endsWith('.db.gz'));
  assert('backup script writes a gzipped copy', backup.status === 0 && backups.length === 1, backups.join(','));
  const restored = gunzipSync(readFileSync(join(backupDir, backups[0])));
  assert('backup is a SQLite database', restored.subarray(0, 16).toString('latin1').startsWith('SQLite format 3'), `${restored.length} bytes`);
  const restoredDb = join(work, 'restored.db');
  writeFileSync(restoredDb, restored);
  const restorePort = await freePort();
  startServer({ dbPath: restoredDb, passwordHash: hashed.stdout.trim(), port: restorePort });
  const restoredHealth = await waitForHealth(restorePort);
  assert('restored database serves health', restoredHealth.ok === true && restoredHealth.schema === version.schema);
  const restoreLogin = await call(restorePort, 'POST', '/api/dashboard/v1/login', { username: 'admin', password });
  const restoreCookie = (restoreLogin.headers.get('set-cookie') ?? '').split(';')[0];
  const restoreAnalytics = (await call(restorePort, 'GET', '/api/dashboard/v1/analytics?days=30', undefined, { cookie: restoreCookie })).json;
  assert('restored database has the same aggregates', restoreAnalytics.kpis.installsTotal === 2 && restoreAnalytics.ingestion.totalEvents === afterDelete.ingestion.totalEvents, `installsTotal=${restoreAnalytics.kpis.installsTotal} events=${restoreAnalytics.ingestion.totalEvents}`);
}

try {
  await main();
} catch (error) {
  failed = true;
  console.error(`FAIL  rehearsal aborted: ${error.message}`);
  for (const { getStderr } of servers) {
    if (getStderr()) console.error(getStderr().trim());
  }
} finally {
  await stopServers();
  rmSync(work, { recursive: true, force: true });
}
const passed = results.filter((r) => r.ok).length;
console.log(`\nrehearsal: ${passed}/${results.length} checks passed${failed ? ' (FAILED)' : ''}`);
process.exit(failed || results.some((r) => !r.ok) ? 1 : 0);
