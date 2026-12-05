// SPDX-License-Identifier: Apache-2.0
import { createRequire } from 'node:module';
import path from 'node:path';

export const PLATFORM_PACKAGES = {
  'darwin-arm64': { pkg: '@liso-vault/cli-darwin-arm64', bin: 'bundle/bin/liso' },
  'darwin-x64': { pkg: '@liso-vault/cli-darwin-x64', bin: 'bundle/bin/liso' },
  'linux-arm64': { pkg: '@liso-vault/cli-linux-arm64', bin: 'bundle/bin/liso' },
  'linux-x64': { pkg: '@liso-vault/cli-linux-x64', bin: 'bundle/bin/liso' },
  'win32-x64': { pkg: '@liso-vault/cli-win32-x64', bin: 'bundle/bin/liso.exe' },
};

/**
 * Returns the platform package descriptor for (platform, arch), or null when unsupported.
 */
export function platformTarget(platform = process.platform, arch = process.arch) {
  return PLATFORM_PACKAGES[`${platform}-${arch}`] ?? null;
}

/**
 * Resolves the native `liso` executable path from the installed platform optionalDependency.
 */
export function resolveBinaryPath({
  platform = process.platform,
  arch = process.arch,
  resolveFn,
} = {}) {
  const target = platformTarget(platform, arch);
  if (!target) {
    throw new Error(
      `Unsupported platform ${platform}-${arch}. Download a release or build from source: https://github.com/Liso-Vault/liso/releases`,
    );
  }
  const resolver = resolveFn ?? createRequire(import.meta.url).resolve;
  try {
    const pkgJson = resolver(`${target.pkg}/package.json`);
    return path.join(path.dirname(pkgJson), target.bin);
  } catch {
    throw new Error(
      `Missing platform package ${target.pkg}. Reinstall without --no-optional, or install directly from https://github.com/Liso-Vault/liso/releases`,
    );
  }
}

/**
 * Computes the forwarded argv; invoking as `liso-mcp` automatically prepends `mcp`.
 */
export function buildArgs(argv1 = '', restArgs = []) {
  const invokedAs = path.basename(argv1 || '').replace(/\.(m?js|cmd|exe)$/i, '');
  if (invokedAs === 'liso-mcp' && restArgs[0] !== 'mcp') {
    return ['mcp', ...restArgs];
  }
  return [...restArgs];
}
