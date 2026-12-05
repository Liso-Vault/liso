// SPDX-License-Identifier: Apache-2.0
import assert from 'node:assert/strict';
import test from 'node:test';
import { buildArgs, platformTarget, resolveBinaryPath } from './lib/resolve.mjs';

test('platformTarget maps all 5 supported targets and rejects unknown ones', () => {
  assert.deepEqual(platformTarget('darwin', 'arm64'), {
    pkg: '@liso-vault/cli-darwin-arm64',
    bin: 'bundle/bin/liso',
  });
  assert.deepEqual(platformTarget('darwin', 'x64'), {
    pkg: '@liso-vault/cli-darwin-x64',
    bin: 'bundle/bin/liso',
  });
  assert.deepEqual(platformTarget('linux', 'arm64'), {
    pkg: '@liso-vault/cli-linux-arm64',
    bin: 'bundle/bin/liso',
  });
  assert.deepEqual(platformTarget('linux', 'x64'), {
    pkg: '@liso-vault/cli-linux-x64',
    bin: 'bundle/bin/liso',
  });
  assert.deepEqual(platformTarget('win32', 'x64'), {
    pkg: '@liso-vault/cli-win32-x64',
    bin: 'bundle/bin/liso.exe',
  });
  assert.equal(platformTarget('freebsd', 'x64'), null);
});

test('resolveBinaryPath resolves installed platform package and errors cleanly when missing', () => {
  const bin = resolveBinaryPath({
    platform: 'darwin',
    arch: 'arm64',
    resolveFn: (spec) => {
      assert.equal(spec, '@liso-vault/cli-darwin-arm64/package.json');
      return '/fake/node_modules/@liso-vault/cli-darwin-arm64/package.json';
    },
  });
  assert.equal(bin, '/fake/node_modules/@liso-vault/cli-darwin-arm64/bundle/bin/liso');

  assert.throws(
    () =>
      resolveBinaryPath({
        platform: 'linux',
        arch: 'x64',
        resolveFn: () => {
          throw new Error('MODULE_NOT_FOUND');
        },
      }),
    /Missing platform package @liso-vault\/cli-linux-x64/,
  );

  assert.throws(
    () => resolveBinaryPath({ platform: 'sunos', arch: 'x64' }),
    /Unsupported platform sunos-x64/,
  );
});

test('buildArgs prepends mcp when invoked as liso-mcp', () => {
  assert.deepEqual(buildArgs('/usr/local/bin/liso', ['status']), ['status']);
  assert.deepEqual(buildArgs('/usr/local/bin/liso-mcp', []), ['mcp']);
  assert.deepEqual(buildArgs('/usr/local/bin/liso-mcp', ['--http']), ['mcp', '--http']);
  assert.deepEqual(buildArgs('/usr/local/bin/liso-mcp', ['mcp', '--http']), ['mcp', '--http']);
});
