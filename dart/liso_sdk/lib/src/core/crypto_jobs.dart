// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import 'worker_io.dart' if (dart.library.js_interop) 'worker_web.dart';

export 'worker_io.dart'
    if (dart.library.js_interop) 'worker_web.dart'
    show SecretTransfer, unpackSecret;

/// Runs slow crypto (Argon2id, BIP-39 PBKDF2) off the calling isolate so a Flutter UI or the
/// CLI event loop keeps running. Each job runs on a short-lived worker isolate
/// (`Isolate.run`) that loads libsodium first. With `isolate: false` the job runs inline
/// (tests, or hosts that are already on a background isolate). On the web there are no
/// isolates: the job runs inline after yielding one frame (see `worker_web.dart`).
///
/// Jobs are built by the synchronous `*Job` functions below so the closures sent to the worker
/// capture only the plain data they need (never a `Liso`, a store or a socket).
Future<T> runCryptoJob<T>(T Function() job, {required bool isolate}) =>
    isolate ? runInWorker(_inWorker(job)) : Future.sync(job);

/// [runCryptoJob] for a secret byte result: it comes back as a [SecretTransfer] and the
/// worker's copy is wiped. The caller owns (and must wipe) the returned bytes.
Future<Uint8List> runSecretJob(
  Uint8List Function() job, {
  required bool isolate,
}) => isolate
    ? runInWorker(_secretInWorker(job)).then(unpackSecret)
    : Future.sync(job);

Future<T> Function() _inWorker<T>(T Function() job) => () async {
  await cr.ready();
  return job();
};

Future<SecretTransfer> Function() _secretInWorker(Uint8List Function() job) =>
    () async {
      await cr.ready();
      final out = job();
      try {
        return packSecret(out);
      } finally {
        cr.wipe(out);
      }
    };

/// Sends secret bytes back from a worker job that returns more than one value.
SecretTransfer sendSecret(Uint8List bytes) {
  try {
    return packSecret(bytes);
  } finally {
    cr.wipe(bytes);
  }
}

// ------------------------------------------------------------------ jobs

/// SPEC §4.3 password slot (Argon2id). [amk] is copied; the copy is wiped after use.
Future<Uint8List> createPasswordSlotOffloaded({
  required String password,
  required Uint8List amk,
  required Uint8List accountId,
  required cr.KdfParams params,
  required bool isolate,
  bool allowWeakForTesting = false,
}) async {
  final copy = Uint8List.fromList(amk);
  try {
    return await runCryptoJob(
      _createPasswordSlotJob(
        password,
        copy,
        accountId,
        params,
        allowWeakForTesting,
      ),
      isolate: isolate,
    );
  } finally {
    cr.wipe(copy);
  }
}

Uint8List Function() _createPasswordSlotJob(
  String password,
  Uint8List amk,
  Uint8List accountId,
  cr.KdfParams params,
  bool allowWeakForTesting,
) => () {
  try {
    return cr.createPasswordSlot(
      password: password,
      amk: amk,
      accountId: accountId,
      params: params,
      allowWeakForTesting: allowWeakForTesting,
    );
  } finally {
    cr.wipe(amk); // the worker's copy (or the caller's private copy inline)
  }
};

/// Opens a password slot (Argon2id); returns the AMK. Throws `LisoCryptoException` on a wrong
/// password.
Future<Uint8List> openPasswordSlotOffloaded({
  required String password,
  required Uint8List slot,
  required Uint8List accountId,
  required bool isolate,
}) => runSecretJob(
  _openPasswordSlotJob(password, slot, accountId),
  isolate: isolate,
);

Uint8List Function() _openPasswordSlotJob(
  String password,
  Uint8List slot,
  Uint8List accountId,
) =>
    () => cr.openPasswordSlot(
      password: password,
      slot: slot,
      accountId: accountId,
    );

/// SPEC §4.5 PIN slot (Argon2id). [amk] is copied; the copy is wiped after use.
Future<Uint8List> createPinSlotOffloaded({
  required String pin,
  required Uint8List amk,
  required Uint8List accountId,
  required cr.KdfParams params,
  required bool isolate,
}) async {
  final copy = Uint8List.fromList(amk);
  try {
    return await runCryptoJob(
      _createPinSlotJob(pin, copy, accountId, params),
      isolate: isolate,
    );
  } finally {
    cr.wipe(copy);
  }
}

Uint8List Function() _createPinSlotJob(
  String pin,
  Uint8List amk,
  Uint8List accountId,
  cr.KdfParams params,
) => () {
  try {
    return cr.createPinSlot(
      pin: pin,
      amk: amk,
      accountId: accountId,
      params: params,
    );
  } finally {
    cr.wipe(amk);
  }
};

/// Opens a PIN slot (Argon2id); returns the AMK. Throws `LisoCryptoException` on a wrong PIN.
Future<Uint8List> openPinSlotOffloaded({
  required String pin,
  required Uint8List slot,
  required Uint8List accountId,
  required bool isolate,
}) => runSecretJob(_openPinSlotJob(pin, slot, accountId), isolate: isolate);

Uint8List Function() _openPinSlotJob(
  String pin,
  Uint8List slot,
  Uint8List accountId,
) =>
    () => cr.openPinSlot(pin: pin, slot: slot, accountId: accountId);

/// BIP-39 seed (PBKDF2-HMAC-SHA512, 2048 rounds). The caller wipes the result.
Future<Uint8List> mnemonicToSeedOffloaded(
  String phrase, {
  required bool isolate,
}) => runSecretJob(_mnemonicToSeedJob(phrase), isolate: isolate);

Uint8List Function() _mnemonicToSeedJob(String phrase) =>
    () => cr.mnemonicToSeed(phrase);
