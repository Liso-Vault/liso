// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

const _password = 'correct horse';

/// A software authenticator: PRF output = HMAC-SHA256(credential secret, salt), like CTAP2
/// hmac-secret. The user "picks" [pick] (or the first allowed credential).
class FakePasskeyAuthenticator implements PasskeyAuthenticator {
  final Map<String, Uint8List> secrets = {};
  bool available = true;
  bool supportsPrf = true;
  bool prfAtCreate = false;
  bool cancel = false;
  String? pick;
  int creates = 0;
  int assertions = 0;
  List<Uint8List> lastExclude = [];
  Uint8List? lastUserHandle;

  @override
  String rpId = 'liso.dev';

  @override
  Future<bool> get isAvailable async => available;

  Uint8List _prf(String id, Uint8List salt) =>
      cr.hmacSha256(secrets[id]!, salt);

  @override
  Future<PasskeyCreation?> create({
    required String rpId,
    required Uint8List challenge,
    required Uint8List userHandle,
    required String userName,
    required String userDisplayName,
    required Uint8List prfSalt,
    required List<Uint8List> excludeCredentialIds,
  }) async {
    creates++;
    lastExclude = excludeCredentialIds;
    lastUserHandle = userHandle;
    if (cancel) return null;
    final id = cr.randomBytes(16);
    final key = cr.toBase64Url(id);
    secrets[key] = cr.randomBytes(32);
    return PasskeyCreation(
      credentialId: id,
      prfEnabled: supportsPrf,
      prfOutput: supportsPrf && prfAtCreate ? _prf(key, prfSalt) : null,
    );
  }

  @override
  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  }) async {
    assertions++;
    if (cancel) return null;
    final req = pick == null
        ? allow.first
        : allow.firstWhere((r) => cr.toBase64Url(r.credentialId) == pick);
    final key = cr.toBase64Url(req.credentialId);
    return PasskeyAssertion(
      credentialId: req.credentialId,
      prfOutput: supportsPrf ? _prf(key, req.prfSalt) : null,
    );
  }
}

void main() {
  late MemoryLocalStore store;
  late InMemorySecureKeyStore keyStore;
  late FakeClock clock;
  late FakePasskeyAuthenticator auth;
  late Liso liso;

  setUp(() async {
    store = MemoryLocalStore();
    keyStore = InMemorySecureKeyStore();
    clock = FakeClock();
    auth = FakePasskeyAuthenticator();
    liso = await openLiso(
      store: store,
      keyStore: keyStore,
      clock: clock,
      passkeyAuthenticator: auth,
    );
    await liso.createAccount(password: _password);
  });

  tearDown(() => liso.close());

  Future<void> restart() async {
    await liso.close();
    liso = await openLiso(
      store: store,
      keyStore: keyStore,
      clock: clock,
      passkeyAuthenticator: auth,
    );
  }

  test('add a passkey, lock, unlock with it, survive a restart', () async {
    expect(await liso.passkeyAvailable, isTrue);
    expect(liso.passkeyEnabled, isFalse);
    final info = await liso.addPasskey(label: 'Laptop');
    expect(info, isNotNull);
    expect(info!.label, 'Laptop');
    expect(info.rpId, 'liso.dev');
    // create reported only prf.enabled, so one assertion evaluated the PRF
    expect(auth.creates, 1);
    expect(auth.assertions, 1);
    expect(liso.passkeys.map((p) => p.id), [info.id]);
    // Device-local: in the secure store under liso.quick.*, never in the local store.
    expect(
      keyStore.plainKeys,
      contains('liso.quick.passkeys.${liso.accountId}'),
    );
    expect(
      await store.getMeta(StoredAccount.metaKey),
      isNot(contains('passkey')),
    );

    await restart();
    expect(liso.state, LisoState.locked);
    expect(liso.passkeyEnabled, isTrue);
    expect(liso.passkeyUsable, isTrue);
    expect(await liso.unlockWithPasskey(), isTrue);
    expect(liso.isUnlocked, isTrue);
  });

  test('PRF output at create needs no extra assertion', () async {
    auth.prfAtCreate = true;
    await liso.addPasskey();
    expect(auth.assertions, 0);
    await liso.lock();
    expect(await liso.unlockWithPasskey(), isTrue);
  });

  test('several passkeys; each unlocks; remove one', () async {
    final a = (await liso.addPasskey(label: 'A'))!;
    final b = (await liso.addPasskey(label: 'B'))!;
    expect(auth.lastExclude.map(cr.toBase64Url), [a.id]);
    expect(liso.passkeys.map((p) => p.label), ['A', 'B']);
    await liso.lock();
    auth.pick = b.id;
    expect(await liso.unlockWithPasskey(), isTrue);
    await liso.removePasskey(b.id);
    expect(liso.passkeys.map((p) => p.id), [a.id]);
    await liso.lock();
    auth.pick = null;
    expect(await liso.unlockWithPasskey(), isTrue);
  });

  test('each passkey gets its own user handle', () async {
    await liso.addPasskey();
    final h1 = auth.lastUserHandle;
    await liso.addPasskey();
    expect(cr.bytesEqual(h1!, auth.lastUserHandle!), isFalse);
  });

  test('no PRF output: clear error, nothing stored', () async {
    auth.supportsPrf = false;
    await expectLater(
      liso.addPasskey(),
      throwsA(isA<LisoPasskeyPrfUnsupportedException>()),
    );
    expect(liso.passkeyEnabled, isFalse);
    expect(
      keyStore.plainKeys,
      isNot(contains('liso.quick.passkeys.${liso.accountId}')),
    );
  });

  test('prf.enabled unknown and the assertion gives no output', () async {
    auth.supportsPrf = true;
    await liso.addPasskey();
    await liso.lock();
    auth.supportsPrf = false;
    await expectLater(
      liso.unlockWithPasskey(),
      throwsA(isA<LisoPasskeyPrfUnsupportedException>()),
    );
    expect(liso.isUnlocked, isFalse);
  });

  test('cancelled enrolment and unlock return null / false', () async {
    auth.cancel = true;
    expect(await liso.addPasskey(), isNull);
    expect(liso.passkeyEnabled, isFalse);
    auth.cancel = false;
    await liso.addPasskey();
    await liso.lock();
    auth.cancel = true;
    expect(await liso.unlockWithPasskey(), isFalse);
    expect(liso.isUnlocked, isFalse);
  });

  test('a wrong PRF output is an auth failure', () async {
    final info = (await liso.addPasskey())!;
    await liso.lock();
    auth.secrets[info.id] = cr.randomBytes(
      32,
    ); // the authenticator lost the old secret
    await expectLater(
      liso.unlockWithPasskey(),
      throwsA(isA<LisoAuthException>()),
    );
    expect(liso.isUnlocked, isFalse);
  });

  test('the 14-day master-password rule applies', () async {
    await liso.addPasskey();
    await liso.lock();
    clock.advance(const Duration(days: 13));
    expect(liso.passkeyUsable, isTrue);
    expect(await liso.unlockWithPasskey(), isTrue);
    await liso.lock();
    clock.advance(const Duration(days: 2));
    expect(liso.quickUnlockNeedsPassword, isTrue);
    expect(liso.passkeyUsable, isFalse);
    expect(await liso.unlockWithPasskey(), isFalse);
    expect(
      auth.assertions,
      2,
    ); // enrolment + the first unlock; no prompt when stale
    await liso.unlockWithPassword(_password);
    await liso.lock();
    expect(await liso.unlockWithPasskey(), isTrue);
  });

  test('verifyPasskey re-authenticates without changing state', () async {
    await liso.addPasskey();
    expect(await liso.verifyPasskey(), isTrue);
    expect(liso.isUnlocked, isTrue);
    auth.cancel = true;
    expect(await liso.verifyPasskey(), isFalse);
  });

  test('a password change and a phrase rotation wipe passkey slots', () async {
    await liso.addPasskey();
    expect(liso.quickUnlockConfigured, isTrue);
    await liso.changePassword('a new password');
    expect(liso.passkeyEnabled, isFalse);
    expect(liso.quickUnlockConfigured, isFalse);
    expect(
      keyStore.plainKeys,
      isNot(contains('liso.quick.passkeys.${liso.accountId}')),
    );
    await liso.addPasskey();
    await liso.rotateRecoveryPhrase();
    expect(liso.passkeyEnabled, isFalse);
    await liso.lock();
    expect(await liso.unlockWithPasskey(), isFalse);
  });

  test('a new passkey reuses the device salt', () async {
    final a = (await liso.addPasskey())!;
    final b = (await liso.addPasskey())!;
    final raw = await keyStore.read('liso.quick.passkeys.${liso.accountId}');
    final entries = PasskeySlotEntry.decodeList(raw);
    expect(entries.map((e) => e.id), [a.id, b.id]);
    expect(
      cr.bytesEqual(entries[0].parsed.prfSalt, entries[1].parsed.prfSalt),
      isTrue,
    );
  });

  test('sign-out wipes passkey slots', () async {
    await liso.addPasskey();
    final id = liso.accountId;
    await liso.signOut();
    expect(keyStore.plainKeys, isNot(contains('liso.quick.passkeys.$id')));
    expect(liso.passkeyEnabled, isFalse);
  });

  test('without an authenticator there is no passkey unlock', () async {
    await liso.addPasskey();
    await liso.close();
    liso = await openLiso(store: store, keyStore: keyStore, clock: clock);
    expect(await liso.passkeyAvailable, isFalse);
    expect(liso.passkeyEnabled, isTrue);
    expect(liso.passkeyUsable, isFalse);
    expect(await liso.unlockWithPasskey(), isFalse);
    await liso.unlockWithPassword(_password);
    await expectLater(
      liso.addPasskey(),
      throwsA(isA<LisoUnsupportedException>()),
    );
  });
}
