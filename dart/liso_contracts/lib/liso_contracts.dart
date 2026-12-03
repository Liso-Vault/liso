// SPDX-License-Identifier: Apache-2.0

/// Liso v2 sync wire contracts and decrypted record payloads.
///
/// Models, protocol constants and decoders are generated from `packages/contracts`
/// (`pnpm --filter @liso/contracts gen`). Hand-written and checked against shared fixtures:
/// `canonical.dart` (= `src/canonical.ts`), `records.dart` (= `src/records.ts` codec) and
/// `merge.dart` (= `src/merge.ts`). Record rules: `packages/contracts/RECORDS.md`.
library;

export 'src/canonical.dart';
export 'src/merge.dart';
export 'src/models.g.dart';
export 'src/protocol.g.dart';
export 'src/records.dart';
export 'src/registry.g.dart';
