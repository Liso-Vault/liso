// SPDX-License-Identifier: Apache-2.0
// Assembles @liso-vault/cli and its 5 platform packages from signed GitHub release archives.
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i += 2) {
    const k = argv[i];
    const v = argv[i + 1];
    if (!k?.startsWith('--') || v === undefined) {
      throw new Error('Usage: node build-platform-packages.mjs --version <ver> --dist <dir> --out <dir>');
    }
    out[k.slice(2)] = v;
  }
  for (const req of ['version', 'dist', 'out']) {
    if (!out[req]) throw new Error(`Missing --${req}`);
  }
  return out;
}

const TARGETS = [
  { os: 'darwin', cpu: 'arm64', archive: 'macos-arm64.zip', ext: 'zip' },
  { os: 'darwin', cpu: 'x64', archive: 'macos-x64.zip', ext: 'zip' },
  { os: 'linux', cpu: 'arm64', archive: 'linux-arm64.tar.gz', ext: 'tar.gz' },
  { os: 'linux', cpu: 'x64', archive: 'linux-x64.tar.gz', ext: 'tar.gz' },
  { os: 'win32', cpu: 'x64', archive: 'windows-x64.zip', ext: 'zip' },
];

const { version, dist, out } = parseArgs(process.argv.slice(2));
fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(out, { recursive: true });

for (const t of TARGETS) {
  const pkgName = `@liso-vault/cli-${t.os}-${t.cpu}`;
  const pkgDir = path.join(out, `cli-${t.os}-${t.cpu}`);
  const bundleDir = path.join(pkgDir, 'bundle');
  fs.mkdirSync(bundleDir, { recursive: true });

  const archivePath = path.join(dist, `liso-${version}-${t.archive}`);
  if (!fs.existsSync(archivePath)) {
    throw new Error(`Missing release archive: ${archivePath}`);
  }
  const tmpExtract = path.join(out, `_tmp-${t.os}-${t.cpu}`);
  fs.mkdirSync(tmpExtract, { recursive: true });
  if (t.ext === 'zip') {
    execFileSync('unzip', ['-q', archivePath, '-d', tmpExtract]);
  } else {
    execFileSync('tar', ['-xzf', archivePath, '-C', tmpExtract]);
  }
  const entries = fs.readdirSync(tmpExtract);
  const inner = entries.length === 1 && fs.statSync(path.join(tmpExtract, entries[0])).isDirectory()
    ? path.join(tmpExtract, entries[0])
    : tmpExtract;
  fs.cpSync(path.join(inner, 'bin'), path.join(bundleDir, 'bin'), { recursive: true });
  if (fs.existsSync(path.join(inner, 'lib'))) {
    fs.cpSync(path.join(inner, 'lib'), path.join(bundleDir, 'lib'), { recursive: true });
  }
  fs.rmSync(tmpExtract, { recursive: true, force: true });

  fs.writeFileSync(
    path.join(pkgDir, 'package.json'),
    `${JSON.stringify(
      {
        name: pkgName,
        version,
        description: `Prebuilt native liso CLI binary for ${t.os}-${t.cpu}`,
        license: 'Apache-2.0',
        os: [t.os],
        cpu: [t.cpu],
        files: ['bundle/'],
        repository: {
          type: 'git',
          url: 'https://github.com/Liso-Vault/liso.git',
          directory: 'dart/cli/npm',
        },
      },
      null,
      2,
    )}\n`,
  );
}

const mainDir = path.join(out, 'cli');
fs.mkdirSync(mainDir, { recursive: true });
fs.cpSync(path.join(rootDir, 'bin'), path.join(mainDir, 'bin'), { recursive: true });
fs.cpSync(path.join(rootDir, 'lib'), path.join(mainDir, 'lib'), { recursive: true });
fs.cpSync(path.join(rootDir, 'README.md'), path.join(mainDir, 'README.md'));
const mainPkg = JSON.parse(fs.readFileSync(path.join(rootDir, 'package.json'), 'utf8'));
mainPkg.version = version;
for (const k of Object.keys(mainPkg.optionalDependencies)) {
  mainPkg.optionalDependencies[k] = version;
}
fs.writeFileSync(path.join(mainDir, 'package.json'), `${JSON.stringify(mainPkg, null, 2)}\n`);
console.log(`Assembled @liso-vault/cli@${version} and ${TARGETS.length} platform packages in ${out}`);
