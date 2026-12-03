// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

/// Secret bytes on their way back from a worker (moved, not copied).
typedef SecretTransfer = TransferableTypedData;

/// Runs [job] on a short-lived worker isolate.
Future<T> runInWorker<T>(FutureOr<T> Function() job) =>
    Isolate.run(job, debugName: 'liso-crypto');

/// Wraps [bytes] for the trip back; the caller still wipes its own copy.
SecretTransfer packSecret(Uint8List bytes) =>
    TransferableTypedData.fromList([bytes]);

Uint8List unpackSecret(SecretTransfer t) => t.materialize().asUint8List();
