#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
import { spawn } from 'node:child_process';
import { buildArgs, resolveBinaryPath } from '../lib/resolve.mjs';

let binPath;
try {
  binPath = resolveBinaryPath();
} catch (err) {
  process.stderr.write(`liso: ${err.message}\n`);
  process.exit(1);
}

const args = buildArgs(process.argv[1], process.argv.slice(2));
const child = spawn(binPath, args, { stdio: 'inherit' });

for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
  process.on(sig, () => {
    if (!child.killed) child.kill(sig);
  });
}

child.on('error', (err) => {
  process.stderr.write(`liso: failed to start ${binPath}: ${err.message}\n`);
  process.exit(127);
});

child.on('exit', (code, signal) => {
  if (signal) {
    process.kill(process.pid, signal);
  } else {
    process.exit(code ?? 1);
  }
});
