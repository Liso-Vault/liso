// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:typed_data';

/// On the web there are no isolates: secret results are plain copies.
typedef SecretTransfer = Uint8List;

/// The web has no `Isolate.run`, so [job] runs on the calling (UI) thread. It first waits for
/// one frame so a progress indicator the caller just showed is painted before the slow
/// derivation blocks the event loop.
Future<T> runInWorker<T>(FutureOr<T> Function() job) async {
  await Future<void>.delayed(const Duration(milliseconds: 32));
  return job();
}

/// A copy of [bytes]: the caller wipes the original.
SecretTransfer packSecret(Uint8List bytes) => Uint8List.fromList(bytes);

Uint8List unpackSecret(SecretTransfer t) => t;
