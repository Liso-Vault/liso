// SPDX-License-Identifier: Apache-2.0

/// Version of the `liso` CLI (keep in sync with pubspec.yaml).
const String lisoCliVersion = '0.1.2';

/// Git commit the binary was built from. The release workflow rewrites this line before
/// `dart build cli` (it has no `--define`); local builds report `dev`.
const String lisoCliCommit = 'dev';

/// What `liso --version` prints: `<version> (<commit>)`, e.g. `0.1.0 (1a2b3c4d5e6f)`.
const String lisoCliVersionLine = '$lisoCliVersion ($lisoCliCommit)';
