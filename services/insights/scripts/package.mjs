#!/usr/bin/env node
// Builds the DSH Insights deployment package from the checked-in source
// builds (`npm run build` -> dist/server.mjs, `npm run dashboard:build` ->
// dashboard/dist). No network access, no secrets, no production changes.
//
//   npm run package
//
// Output:
//   dist/deploy/                     deployable tree (same layout as /opt/dsh-insights)
//     app/server.mjs                 bundled API server (node built-ins only)
//     dashboard/index.html, dashboard/assets/*
//     deploy/backup.sh, dsh-insights.service, nginx.dshgomac.lz-s.cn.conf, INSTALL.md
//     licenses/{react,react-dom,scheduler}.txt
//     VERSION.json                   version metadata (commit, schema, privacy, files)
//     SHA256SUMS                     sha256 of every other file, sorted by path
//   dist/dsh-insights-<version>.tar.gz
//
// Set SOURCE_DATE_EPOCH (seconds) to pin timestamps for byte-identical output.
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import {
  chmodSync,
  cpSync,
  existsSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  utimesSync,
  writeFileSync,
} from 'node:fs';
import { dirname, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const service = resolve(here, '..');
const repo = resolve(service, '../..');
const dist = join(service, 'dist');
const out = join(dist, 'deploy');

function fail(message) {
  console.error(`insights package: ${message}`);
  process.exit(1);
}

function sha256(file) {
  return createHash('sha256').update(readFileSync(file)).digest('hex');
}

function walk(dir) {
  const files = [];
  // Sorted by name so the tar archive order does not depend on readdir order.
  const entries = readdirSync(dir, { withFileTypes: true }).sort((a, b) => a.name.localeCompare(b.name));
  for (const entry of entries) {
    const full = join(dir, entry.name);
    if (entry.isDirectory()) files.push(...walk(full));
    else if (entry.isFile()) files.push(full);
  }
  return files;
}

function gitCommit() {
  if (process.env.GITHUB_SHA) return process.env.GITHUB_SHA;
  try {
    return execFileSync('git', ['-C', repo, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
  } catch {
    return 'unknown';
  }
}

function version() {
  const server = readFileSync(join(service, 'src/server.ts'), 'utf8');
  const match = server.match(/const SERVICE_VERSION = '([0-9.]+)'/);
  if (!match) fail('missing Insights service version');
  return match[1];
}

const serverBundle = join(dist, 'server.mjs');
const dashboardDist = join(service, 'dashboard/dist');
if (!existsSync(serverBundle)) fail('missing dist/server.mjs — run `npm run build` first');
if (!existsSync(join(dashboardDist, 'index.html'))) fail('missing dashboard/dist — run `npm run dashboard:build` first');

const typesSource = readFileSync(join(service, 'src/types.ts'), 'utf8');
const wireSchema = Number((typesSource.match(/SCHEMA_VERSION\s*=\s*(\d+)/) ?? [])[1]);
const storeSource = readFileSync(join(service, 'src/store.ts'), 'utf8');
const migrations = storeSource.match(/const MIGRATIONS[\s\S]*?\n\];/)?.[0] ?? '';
const schemaVersions = [...migrations.matchAll(/version:\s*(\d+)/g)].map((m) => Number(m[1]));
const schema = schemaVersions.length ? Math.max(...schemaVersions) : 0;
const privacyVersion = (typesSource.match(/PRIVACY_VERSION\s*=\s*'([^']+)'/) ?? [])[1] ?? 'unknown';
const pkgVersion = version();
const epoch = process.env.SOURCE_DATE_EPOCH ? Number(process.env.SOURCE_DATE_EPOCH) : null;
const builtAt = epoch ? new Date(epoch * 1000).toISOString() : new Date().toISOString();

rmSync(out, { recursive: true, force: true });
mkdirSync(join(out, 'app'), { recursive: true });
mkdirSync(join(out, 'dashboard'), { recursive: true });
mkdirSync(join(out, 'deploy'), { recursive: true });
mkdirSync(join(out, 'licenses'), { recursive: true });

cpSync(serverBundle, join(out, 'app/server.mjs'));
cpSync(dashboardDist, join(out, 'dashboard'), { recursive: true });
cpSync(join(service, 'deploy/openapi.yaml'), join(out, 'dashboard/openapi.yaml'));

for (const name of ['openapi.yaml', 'backup.sh', 'dsh-insights.service', 'nginx.dshgomac.lz-s.cn.conf', 'INSTALL.md']) {
  const source = join(service, 'deploy', name);
  if (!existsSync(source)) fail(`missing deploy/${name}`);
  cpSync(source, join(out, 'deploy', name));
}
chmodSync(join(out, 'deploy/backup.sh'), 0o755);

for (const name of ['react', 'react-dom', 'scheduler']) {
  const license = join(service, 'dashboard/node_modules', name, 'LICENSE');
  if (existsSync(license)) cpSync(license, join(out, 'licenses', `${name}.txt`));
}

const files = walk(out)
  .map((file) => relative(out, file).split(sep).join('/'))
  .sort();

const metadata = {
  name: 'dsh-insights',
  version: pkgVersion,
  commit: gitCommit(),
  builtAt,
  node: '>=22',
  schema,
  wireSchema,
  privacyVersion,
  entry: 'app/server.mjs',
  dashboard: 'dashboard/index.html',
  service: 'deploy/dsh-insights.service',
  files: files.map((path) => ({ path, bytes: statSync(join(out, path)).size, sha256: sha256(join(out, path)) })),
};
writeFileSync(join(out, 'VERSION.json'), `${JSON.stringify(metadata, null, 2)}\n`);

const sums = [...files, 'VERSION.json']
  .sort()
  .map((path) => `${sha256(join(out, path))}  ${path}`)
  .join('\n');
writeFileSync(join(out, 'SHA256SUMS'), `${sums}\n`);

if (epoch !== null) {
  const stamp = new Date(epoch * 1000);
  const pin = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const full = join(dir, entry.name);
      if (entry.isDirectory()) pin(full);
      else utimesSync(full, stamp, stamp);
    }
    utimesSync(dir, stamp, stamp);
  };
  pin(out);
}

const tarball = join(dist, `dsh-insights-${pkgVersion}.tar.gz`);
rmSync(tarball, { force: true });
// Explicit sorted member list: tar's own directory iteration order depends on
// the filesystem, which would make the archive differ between identical builds.
const members = walk(out).map((file) => relative(out, file).split(sep).join('/'));
const tarList = join(dist, '.tar-members');
// Files only: listing a directory member would make tar archive its contents
// again. Parent directories are created implicitly on extraction.
writeFileSync(tarList, `${members.sort((a, b) => a.localeCompare(b)).join('\n')}\n`);
const tarArgs = ['-czf', tarball];
if (process.platform === 'darwin') tarArgs.push('--no-mac-metadata');
tarArgs.push('-C', out, '-T', tarList);
try {
  execFileSync('tar', tarArgs, { env: { ...process.env, COPYFILE_DISABLE: '1' } });
} finally {
  rmSync(tarList, { force: true });
}

console.log(`insights package: ${pkgVersion} (${metadata.commit.slice(0, 12)}) schema=${schema} privacy=${privacyVersion}`);
console.log(`tree:    ${relative(repo, out)} (${files.length + 2} files)`);
console.log(`tarball: ${relative(repo, tarball)} ${statSync(tarball).size} bytes sha256=${sha256(tarball)}`);
