import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart';
import 'package:pqcrypto/pqcrypto.dart' show DilithiumParams, MlDsa;
import 'package:test/test.dart';

Directory _findVectorsDir() {
  var dir = Directory.current.absolute;
  while (true) {
    final candidate = Directory('${dir.path}/packages/crypto-spec/vectors');
    if (candidate.existsSync()) return candidate;
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError(
        'packages/crypto-spec/vectors not found above ${Directory.current.path}',
      );
    }
    dir = parent;
  }
}

void _expectLisoError(void Function() fn, LisoErrorCode code) {
  expect(
    fn,
    throwsA(isA<LisoCryptoException>().having((e) => e.code, 'code', code)),
  );
}

void main() {
  setUpAll(ready);

  test('X-Wing keypair derivation and SealPQ round-trip + tampering', () {
    final seed = Uint8List(32)..fillRange(0, 32, 0x11);
    final kp1 = xwingKeyPairFromSeed(seed);
    final kp2 = xwingKeyPairFromSeed(seed);
    expect(kp1.publicKey.length, xwingPublicKeyBytes);
    expect(kp1.secretKey.length, xwingSecretKeyBytes);
    expect(kp1.publicKey, kp2.publicKey);
    expect(kp1.secretKey, kp2.secretKey);

    final msg = utf8Bytes('quantum-resistant secret');
    final ad = utf8Bytes('ctx-1');
    final sealed = sealBoxPq(msg, kp1.publicKey, contextAd: ad);
    expect(sealed.length, sealPqOverhead + msg.length);
    expect(
      openSealedBoxPq(sealed, kp1.publicKey, kp1.secretKey, contextAd: ad),
      msg,
    );

    _expectLisoError(
      () => openSealedBoxPq(
        sealed,
        kp1.publicKey,
        kp1.secretKey,
        contextAd: utf8Bytes('wrong'),
      ),
      LisoErrorCode.authFailed,
    );

    final tampered = Uint8List.fromList(sealed);
    tampered[20] ^= 1;
    _expectLisoError(
      () => openSealedBoxPq(
        tampered,
        kp1.publicKey,
        kp1.secretKey,
        contextAd: ad,
      ),
      LisoErrorCode.authFailed,
    );

    final badVer = Uint8List.fromList(sealed)..[0] = 0x03;
    _expectLisoError(
      () =>
          openSealedBoxPq(badVer, kp1.publicKey, kp1.secretKey, contextAd: ad),
      LisoErrorCode.unsupported,
    );

    final other = generateXWingKeyPair();
    _expectLisoError(
      () => openSealedBoxPq(
        sealed,
        other.publicKey,
        other.secretKey,
        contextAd: ad,
      ),
      LisoErrorCode.authFailed,
    );
  });

  test('ML-DSA-65 matches @noble/post-quantum FIPS 204 byte-for-byte', () {
    final seed = Uint8List(mldsa65SeedBytes)
      ..fillRange(0, mldsa65SeedBytes, 0x42);
    final kp = mldsa65KeyPairFromSeed(seed);
    expect(kp.publicKey.length, mldsa65PublicKeyBytes);
    expect(kp.secretKey.length, mldsa65SecretKeyBytes);
    expect(
      toHex(sha256(kp.publicKey)),
      '2f40048b7202cf1d33e0af88f0695e076d00fea5be3d201d667021afe09c23c1',
    );
    expect(
      toHex(sha256(kp.secretKey)),
      '412b87e56d529ed474e03738ea6622adb8dfa7ef6eca52f737cf3290bdb9810b',
    );

    final msg = utf8Bytes('liso-fips204-parity');
    final detSig = mldsa65Sign(
      msg,
      kp.secretKey,
      deterministic: true,
      publicKey: kp.publicKey,
    );
    expect(detSig.length, mldsa65SignatureBytes);
    expect(
      toHex(sha256(detSig)),
      'cdaab81afb79c63ab0659b24af1ac9ef2eeabbec6bfc13abfd2853d486d21c57',
    );
    expect(mldsa65Verify(detSig, msg, kp.publicKey), isTrue);

    final h1 = mldsa65Sign(msg, kp.secretKey, publicKey: kp.publicKey);
    final h2 = mldsa65Sign(msg, kp.secretKey, publicKey: kp.publicKey);
    expect(bytesEqual(h1, h2), isFalse);
    expect(mldsa65Verify(h1, msg, kp.publicKey), isTrue);
    expect(mldsa65Verify(h2, msg, kp.publicKey), isTrue);

    final flipped = Uint8List.fromList(h1)..[0] ^= 1;
    expect(mldsa65Verify(flipped, msg, kp.publicKey), isFalse);
  });

  group('NIST ACVP FIPS 204 ML-DSA-65 KAT vectors', () {
    final acvp =
        jsonDecode(
              File(
                '${_findVectorsDir().path}/nist-acvp-mldsa65.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;

    for (final c in (acvp['keygen'] as List<dynamic>)
        .cast<Map<String, dynamic>>()) {
      test('keygen tcId=${c['tcId']}', () {
        final seed = fromHex(c['seed'] as String);
        final (pk, sk) = MlDsa.generateKeyPairSeeded(
          DilithiumParams.mlDsa65,
          seed,
        );
        expect(toHex(sha256(pk)), c['pk_sha256']);
        expect(toHex(sha256(sk)), c['sk_sha256']);

        final kp = mldsa65KeyPairFromSeed(seed);
        expect(toHex(sha256(kp.publicKey)), c['pk_sha256']);
        expect(toHex(sha256(kp.secretKey)), c['sk_sha256']);
      });
    }

    for (final c in (acvp['siggen'] as List<dynamic>)
        .cast<Map<String, dynamic>>()) {
      test('siggen tcId=${c['tcId']}', () {
        final sk = fromHex(c['sk'] as String);
        final msg = fromHex(c['message'] as String);
        final ctx = fromHex(c['context'] as String);
        final sig = MlDsa.signDeterministic(
          sk,
          msg,
          DilithiumParams.mlDsa65,
          ctx: ctx,
        );
        expect(toHex(sha256(sig)), c['signature_sha256']);

        if (ctx.isEmpty) {
          final lisoSig = mldsa65Sign(msg, sk, deterministic: true);
          expect(toHex(sha256(lisoSig)), c['signature_sha256']);
        }
      });
    }

    for (final c in (acvp['sigver'] as List<dynamic>)
        .cast<Map<String, dynamic>>()) {
      test('sigver tcId=${c['tcId']}', () {
        final pk = fromHex(c['pk'] as String);
        final msg = fromHex(c['message'] as String);
        final ctx = fromHex(c['context'] as String);
        final sig = fromHex(c['signature'] as String);
        final expected = c['testPassed'] as bool;
        expect(
          MlDsa.verify(pk, msg, sig, DilithiumParams.mlDsa65, ctx: ctx),
          expected,
        );

        if (ctx.isEmpty) {
          expect(mldsa65Verify(sig, msg, pk), expected);
        }
      });
    }
  });

  test(
    'mldsa65Sign and hybridSign reject malformed ML-DSA-65 secret keys and mismatched publicKey',
    () {
      final msg = utf8Bytes('malformed-sk-check');
      final edKp = generateSigningKeyPair();
      final pqKp1 = generateMldsa65KeyPair();
      final pqKp2 = generateMldsa65KeyPair();

      // 1. All 0xFF secret key (nibbles = 15 > 8 in s1/s2).
      final allFf = Uint8List(mldsa65SecretKeyBytes)
        ..fillRange(0, mldsa65SecretKeyBytes, 0xff);
      _expectLisoError(
        () => mldsa65Sign(msg, allFf),
        LisoErrorCode.invalidArgument,
      );
      _expectLisoError(
        () => hybridSign(msg, edKp.secretKey, allFf),
        LisoErrorCode.invalidArgument,
      );

      // 2. Corrupted coefficient nibble > 8 in s1/s2 (low nibble = 9, high nibble = 9).
      final badLowNibble = Uint8List.fromList(pqKp1.secretKey)..[128] = 0x09;
      _expectLisoError(
        () => mldsa65Sign(msg, badLowNibble),
        LisoErrorCode.invalidArgument,
      );
      _expectLisoError(
        () => hybridSign(msg, edKp.secretKey, badLowNibble),
        LisoErrorCode.invalidArgument,
      );

      final badHighNibble = Uint8List.fromList(pqKp1.secretKey)..[1535] = 0x90;
      _expectLisoError(
        () => mldsa65Sign(msg, badHighNibble),
        LisoErrorCode.invalidArgument,
      );
      _expectLisoError(
        () => hybridSign(msg, edKp.secretKey, badHighNibble),
        LisoErrorCode.invalidArgument,
      );

      // 3. Valid secret key paired with a mismatched publicKey.
      _expectLisoError(
        () => mldsa65Sign(msg, pqKp1.secretKey, publicKey: pqKp2.publicKey),
        LisoErrorCode.invalidArgument,
      );
      _expectLisoError(
        () => hybridSign(
          msg,
          edKp.secretKey,
          pqKp1.secretKey,
          pqPublicKey: pqKp2.publicKey,
        ),
        LisoErrorCode.invalidArgument,
      );
    },
  );

  test('hybridVerify requires BOTH Ed25519 and ML-DSA-65 signatures', () {
    final ks = generateAccountKeyset();
    final msg = utf8Bytes('hybrid-statement');
    final sig = hybridSign(
      msg,
      ks.identitySecretKey,
      ks.pqIdentitySecretKey,
      pqPublicKey: ks.pqIdentityPublicKey,
    );
    expect(
      hybridVerify(sig, msg, ks.identityPublicKey, ks.pqIdentityPublicKey),
      isTrue,
    );

    final badEd = HybridSignature(
      ed25519: Uint8List.fromList(sig.ed25519)..[0] ^= 0xff,
      mldsa65: sig.mldsa65,
    );
    expect(
      hybridVerify(badEd, msg, ks.identityPublicKey, ks.pqIdentityPublicKey),
      isFalse,
    );

    final badPq = HybridSignature(
      ed25519: sig.ed25519,
      mldsa65: Uint8List.fromList(sig.mldsa65)..[100] ^= 0xff,
    );
    expect(
      hybridVerify(badPq, msg, ks.identityPublicKey, ks.pqIdentityPublicKey),
      isFalse,
    );
  });

  test('AccountKeyset v4 encode/decode, wipe, and legacy rejection', () {
    final ks = generateAccountKeyset();
    final enc = encodeAccountKeyset(ks);
    expect(enc.length, keysetLength);
    expect(enc[0], keysetVersion);

    final before = Uint8List.fromList(enc);
    final dec = decodeAccountKeyset(enc);
    expect(enc, before);
    expect(encodeAccountKeyset(dec), before);
    expect(dec.identityPublicKey, ks.identityPublicKey);
    expect(dec.pqSharingPublicKey, ks.pqSharingPublicKey);
    expect(dec.pqIdentityPublicKey, ks.pqIdentityPublicKey);

    // Caller seeds passed to keysetFromSecrets are copied and never wiped.
    final idSeed = Uint8List(32)..fillRange(0, 32, 1);
    final shSeed = Uint8List(32)..fillRange(0, 32, 2);
    final pqIdSeed = Uint8List(32)..fillRange(0, 32, 3);
    final custom = keysetFromSecrets(idSeed, shSeed, pqIdSeed);
    expect(custom.identitySeed, idSeed);
    expect(custom.pqSharingSeed, shSeed);
    expect(custom.pqIdentitySeed, pqIdSeed);
    wipeAccountKeyset(custom);
    expect(custom.identitySeed.every((b) => b == 0), isTrue);
    expect(custom.pqSharingSeed.every((b) => b == 0), isTrue);
    expect(custom.pqIdentitySeed.every((b) => b == 0), isTrue);
    expect(idSeed[0], 1);
    expect(shSeed[0], 2);
    expect(pqIdSeed[0], 3);

    // Legacy v1/v2/v3 keyset versions are rejected as unsupported.
    for (final legacyVer in [0x01, 0x02, 0x03]) {
      final legacy = Uint8List.fromList(enc)..[0] = legacyVer;
      _expectLisoError(
        () => decodeAccountKeyset(legacy),
        LisoErrorCode.unsupported,
      );
    }
  });

  test('PQ recovery auth derivation, Invite v3, Safety Number v2, Liso ID', () {
    final seed = Uint8List(64)..fillRange(0, 64, 0xab);
    final kp1 = derivePqRecoveryAuthKeyPair(seed);
    final kp2 = derivePqRecoveryAuthKeyPair(seed);
    expect(kp1.publicKey, kp2.publicKey);
    expect(kp1.publicKey.length, mldsa65PublicKeyBytes);

    final alice = generateAccountKeyset();
    final bob = generateAccountKeyset();
    final vaultId = randomBytes(16);
    final vaultKey = randomBytes(32);

    final ctx3 = VaultInviteV3Context(
      vaultId: vaultId,
      keyEpoch: 3,
      inviterIdentityPublicKey: alice.identityPublicKey,
      inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
      recipientIdentityPublicKey: bob.identityPublicKey,
      recipientPqSharingPublicKey: bob.pqSharingPublicKey,
    );
    final inv3 = createVaultInviteV3(
      context: ctx3,
      vaultKey: vaultKey,
      inviterIdentitySecretKey: alice.identitySecretKey,
      inviterPqIdentitySecretKey: alice.pqIdentitySecretKey,
    );
    expect(inv3.sealed.length, 1219);
    expect(inv3.signature.length, 64);
    expect(inv3.pqSignature.length, 3309);
    expect(
      openVaultInviteV3(
        context: ctx3,
        sealed: inv3.sealed,
        signature: inv3.signature,
        pqSignature: inv3.pqSignature,
        recipientPqSharingSecretKey: bob.pqSharingSecretKey,
      ),
      vaultKey,
    );

    final sn1 = safetyNumberV2(
      alice.identityPublicKey,
      alice.pqIdentityPublicKey,
      bob.identityPublicKey,
      bob.pqIdentityPublicKey,
    );
    final sn2 = safetyNumberV2(
      bob.identityPublicKey,
      bob.pqIdentityPublicKey,
      alice.identityPublicKey,
      alice.pqIdentityPublicKey,
    );
    expect(sn1, sn2);
    expect(RegExp(r'^(\d{5} ){7}\d{5}$').hasMatch(sn1), isTrue);

    final id = lisoId(alice.identityPublicKey, alice.pqIdentityPublicKey);
    expect(RegExp(r'^[A-Z2-7]{4}(-[A-Z2-7]{4}){3}$').hasMatch(id), isTrue);
  });

  group('Argon2id KDF parameter bounds (Audit C4a & C4c)', () {
    test('Audit C4a: writers reject weak KDF params unless allowWeakForTesting', () {
      expect(() => assertWriterKdfParams(KdfParams.generate()), returnsNormally);

      final weakMem = KdfParams.generate(memKib: 8192, iterations: 3);
      final weakIter = KdfParams.generate(memKib: 65536, iterations: 1);
      final accountId = randomBytes(16);
      final amk = generateKey();
      final exportId = randomBytes(16);
      final fileId = randomBytes(16);
      final pt = utf8Bytes('audit-c4a');

      for (final weak in [weakMem, weakIter]) {
        _expectLisoError(
          () => assertWriterKdfParams(weak),
          LisoErrorCode.invalidArgument,
        );
        _expectLisoError(
          () => createPasswordSlot(
            password: 'pw',
            amk: amk,
            accountId: accountId,
            params: weak,
          ),
          LisoErrorCode.invalidArgument,
        );
        _expectLisoError(
          () => encryptExport(
            passphrase: 'pw',
            params: weak,
            exportId: exportId,
            plaintext: pt,
          ),
          LisoErrorCode.invalidArgument,
        );
        _expectLisoError(
          () => cipherToolEncryptText(
            key: CipherToolPassphraseKey('pw', weak),
            text: 'hello',
          ),
          LisoErrorCode.invalidArgument,
        );
        _expectLisoError(
          () => cipherToolEncryptFile(
            key: CipherToolPassphraseKey('pw', weak),
            fileId: fileId,
            plaintext: pt,
          ),
          LisoErrorCode.invalidArgument,
        );
      }

      // allowWeakForTesting: true permits small params in tests.
      final tiny = KdfParams.generate(memKib: 256, iterations: 1);
      final slot = createPasswordSlot(
        password: 'pw',
        amk: amk,
        accountId: accountId,
        params: tiny,
        allowWeakForTesting: true,
      );
      expect(
        openPasswordSlot(password: 'pw', slot: slot, accountId: accountId),
        amk,
      );

      final exp = encryptExport(
        passphrase: 'pw',
        params: tiny,
        exportId: exportId,
        plaintext: pt,
        allowWeakForTesting: true,
      );
      expect(decryptExport(passphrase: 'pw', data: exp).plaintext, pt);

      final armored = cipherToolEncryptText(
        key: CipherToolPassphraseKey('pw', tiny),
        text: 'hello',
        allowWeakForTesting: true,
      );
      expect(cipherToolDecryptText(armored: armored, passphrase: 'pw'), 'hello');

      final encFile = cipherToolEncryptFile(
        key: CipherToolPassphraseKey('pw', tiny),
        fileId: fileId,
        plaintext: pt,
        allowWeakForTesting: true,
      );
      expect(
        cipherToolDecryptFile(data: encFile, passphrase: 'pw').plaintext,
        pt,
      );
    });

    test('Audit C4c: readers reject KDF params above client DoS cap', () {
      final tooMuchMem = KdfParams.generate(
        memKib: argon2ClientMaxMemKib + 1,
        iterations: 2,
      );
      final tooManyIter = KdfParams.generate(
        memKib: 65536,
        iterations: argon2ClientMaxIterations + 1,
      );
      final accountId = randomBytes(16);
      final exportId = randomBytes(16);
      final dummyBody = Uint8List(64);

      for (final excessive in [tooMuchMem, tooManyIter]) {
        _expectLisoError(
          () => assertClientKdfParams(excessive),
          LisoErrorCode.unsupported,
        );

        // Crafted password slot: version(1) || KdfParams(26) || dummy wrapped bytes.
        final fakeSlot = concatBytes([
          Uint8List.fromList([passwordSlotVersion]),
          encodeKdfParams(excessive),
          dummyBody,
        ]);
        _expectLisoError(
          () => openPasswordSlot(
            password: 'pw',
            slot: fakeSlot,
            accountId: accountId,
          ),
          LisoErrorCode.unsupported,
        );

        // Crafted export: ExportHeader(54) || dummy chunk bytes.
        final fakeExport = concatBytes([
          encodeExportHeader(excessive, exportId),
          dummyBody,
        ]);
        _expectLisoError(
          () => decryptExport(passphrase: 'pw', data: fakeExport),
          LisoErrorCode.unsupported,
        );

        // Crafted LISO2T armored text: "LISO2T:" || base64url(v || mode=0x02 || KdfParams || dummy).
        final fakeArmored =
            cipherTextPrefix +
            toBase64Url(
              concatBytes([
                Uint8List.fromList([cipherVersion, cipherModePassphrase]),
                encodeKdfParams(excessive),
                dummyBody,
              ]),
            );
        _expectLisoError(
          () => cipherToolDecryptText(armored: fakeArmored, passphrase: 'pw'),
          LisoErrorCode.unsupported,
        );

        // Crafted LISO2C file: "LISO2C" || 0x00 || v || mode=0x02 || KdfParams || dummy.
        final fakeFile = concatBytes([
          cipherFileMagic,
          Uint8List.fromList([0x00, cipherVersion, cipherModePassphrase]),
          encodeKdfParams(excessive),
          dummyBody,
        ]);
        _expectLisoError(
          () => cipherToolDecryptFile(data: fakeFile, passphrase: 'pw'),
          LisoErrorCode.unsupported,
        );
      }
    });
  });
}
