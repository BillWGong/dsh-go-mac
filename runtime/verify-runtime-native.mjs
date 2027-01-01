// Exercises the native modules of a DSH runtime tree, not just their files:
// a cross-built runtime (npm ci --ignore-scripts) must still load and run
// every prebuilt addon. Run with the runtime's own Node:
//
//   node runtime/verify-runtime-native.mjs <runtime dir>
//
// <runtime dir> is an extracted runtime/ tree (node/, dsh/, bridge/).
// Exits non-zero when any module fails, printing one line per check.

import { createRequire } from 'node:module';
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, openSync, closeSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { pathToFileURL } from 'node:url';

const root = process.argv[2];
if (!root) {
  console.error('usage: node verify-runtime-native.mjs <runtime dir>');
  process.exit(2);
}
const nm = join(root, 'dsh', 'node_modules');
const require = createRequire(join(nm, 'x.js'));
const arch = process.arch === 'arm64' ? 'arm64' : 'x64';
const platform = `darwin-${arch}`;

const results = [];
const check = async (name, fn) => {
  try {
    const detail = await fn();
    results.push(['OK', name, detail ?? '']);
  } catch (error) {
    results.push(['FAIL', name, String(error?.message ?? error)]);
  }
};

// 1. node-pty: a real PTY spawn runs the bundled spawn-helper (its executable
// bit is lost when install scripts are skipped).
await check('node-pty', async () => {
  const pty = require('node-pty');
  const proc = pty.spawn('/bin/sh', ['-c', 'printf pty-ok'], {
    name: 'xterm',
    cols: 80,
    rows: 24,
    cwd: tmpdir(),
    env: { ...process.env, PATH: `${join(root, 'node', 'bin')}:/usr/bin:/bin` },
  });
  let out = '';
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('pty timed out')), 10000);
    proc.onData((d) => {
      out += d;
    });
    proc.onExit(() => {
      clearTimeout(timer);
      resolve();
    });
  });
  if (!out.includes('pty-ok')) throw new Error(`unexpected pty output: ${JSON.stringify(out)}`);
  return out.trim();
});

// 2. koffi: loads its prebuilt addon and calls libc.
await check('koffi', async () => {
  const koffi = require('koffi');
  const libc = koffi.load('libc.dylib');
  const getpid = libc.func('int getpid()');
  const pid = getpid();
  if (!Number.isInteger(pid) || pid <= 0) throw new Error(`bad pid ${pid}`);
  return `pid=${pid} koffi=${koffi.version}`;
});

// 3. sharp: loads libvips and encodes an image.
await check('sharp', async () => {
  const sharp = require('sharp');
  const png = await sharp({ create: { width: 4, height: 4, channels: 3, background: { r: 255, g: 0, b: 0 } } })
    .png()
    .toBuffer();
  if (png.length < 8 || png.readUInt32BE(0) !== 0x89504e47) throw new Error('not a png');
  return `${png.length} bytes`;
});

// 4. ripgrep: the platform binary exists and runs.
await check('ripgrep', async () => {
  const rg = require('@vscode/ripgrep');
  const version = execFileSync(rg.rgPath, ['--version'], { encoding: 'utf8' }).split('\n')[0];
  if (!version.startsWith('ripgrep ')) throw new Error(`unexpected output: ${version}`);
  return version;
});

// 5. sherpa-onnx: loads its addon.
await check('sherpa-onnx', async () => {
  const sherpa = require('sherpa-onnx-node');
  for (const name of ['OnlineRecognizer', 'OfflineRecognizer', 'OfflineTts']) {
    if (typeof sherpa[name] !== 'function') throw new Error(`missing ${name}`);
  }
  return 'OnlineRecognizer,OfflineRecognizer,OfflineTts';
});

// 6. node-addon-require-builtin: loads its N-API addon.
await check('node-addon-require-builtin', async () => {
  const addon = require('node-addon-require-builtin');
  if (typeof addon.requireBuiltin !== 'function') throw new Error('missing requireBuiltin');
  return Object.keys(addon).join(',');
});

// 7. node-addon-system: loads the platform binding and takes a real flock.
await check('node-addon-system', async () => {
  const binding = require(join(nm, `@deepseek-ai/node-addon-system-${platform}`, 'bin', 'system.node'));
  if (typeof binding.tryLock !== 'function') throw new Error('missing tryLock');
  const flock = await import(pathToFileURL(join(nm, '@deepseek-ai/node-addon-system', 'lib', 'flock.js')).href);
  const dir = mkdtempSync(join(tmpdir(), 'dsh-flock-'));
  const file = join(dir, 'lock');
  const fd = openSync(file, 'w');
  try {
    await flock.tryLockExclusive(fd);
    return 'flock acquired';
  } finally {
    closeSync(fd);
    rmSync(dir, { recursive: true, force: true });
  }
});

// 8. libreoffice-kit: resolves its native engine for this architecture.
await check('libreoffice-kit', async () => {
  const kit = require('@deepseek-ai/libreoffice-kit');
  const runtime = await kit.discoverRuntime();
  if (runtime.backend !== 'native') throw new Error(`unexpected backend ${runtime.backend}`);
  if (!runtime.cliPath || !existsSync(runtime.cliPath)) throw new Error('cli.js missing');
  return `backend=${runtime.backend} version=${runtime.version}`;
});

// 9. DSH Computer Use helper: present for this architecture and executable.
await check('dsh-cua-macos', async () => {
  const base = join(nm, '@deepseek-ai', 'dsh-cua-macos', 'native', 'bin', platform);
  const current = join(base, 'current.json');
  if (!existsSync(current)) throw new Error(`missing ${platform}/current.json`);
  const bundle = JSON.parse(await (await import('node:fs/promises')).readFile(current, 'utf8')).bundle;
  const app = join(base, bundle, 'DSH Computer Use.app', 'Contents', 'MacOS');
  const bin = join(app, 'dsh-cua-native');
  if (!existsSync(bin)) throw new Error(`missing helper binary ${bin}`);
  const mode = statSync(bin).mode & 0o111;
  if (!mode) throw new Error('helper is not executable');
  const file = execFileSync('/usr/bin/file', ['-b', bin], { encoding: 'utf8' });
  const expect = arch === 'arm64' ? 'arm64' : 'x86_64';
  if (!file.includes(expect)) throw new Error(`helper arch mismatch: ${file.trim()}`);
  return `${bundle.slice(0, 8)} ${expect}`;
});

let failed = 0;
for (const [state, name, detail] of results) {
  if (state === 'FAIL') failed++;
  console.log(`${state} ${name}${detail ? ` - ${detail}` : ''}`);
}
console.log(`${results.length - failed}/${results.length} native checks passed (${platform}, node ${process.version})`);
process.exit(failed === 0 ? 0 : 1);
