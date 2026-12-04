import 'package:liso_crypto/liso_crypto.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(ready);

  test('creates and opens every slot of a new account', () {
    final accountId = randomBytes(16);
    final phrase = generateMnemonic();
    final seed = mnemonicToSeed(phrase);
    final amk = generateKey();
    final recovery = createRecoverySlot(
      recoveryKek: deriveRecoveryKek(seed),
      amk: amk,
      accountId: accountId,
    );
    expect(
      openRecoverySlot(
        recoveryKek: deriveRecoveryKek(seed),
        slot: recovery,
        accountId: accountId,
      ),
      amk,
    );

    final params = KdfParams.generate(memKib: 1024, iterations: 2);
    final pw = createPasswordSlot(
      password: 'pw',
      amk: amk,
      accountId: accountId,
      params: params,
      allowWeakForTesting: true,
    );
    expect(
      openPasswordSlot(password: 'pw', slot: pw, accountId: accountId),
      amk,
    );

    final ks = generateAccountKeyset();
    final wrapped = wrapKey(
      wrappingKey: amk,
      key: encodeAccountKeyset(ks),
      kid: 'amk',
      slotType: slotKeyset,
      scopeId: accountId,
    );
    final ks2 = decodeAccountKeyset(
      unwrapKey(
        wrappingKey: amk,
        wrapped: wrapped,
        slotType: slotKeyset,
        scopeId: accountId,
      ),
    );
    expect(ks2.identityPublicKey, ks.identityPublicKey);
    expect(ks2.pqSharingPublicKey, ks.pqSharingPublicKey);
    expect(ks2.pqIdentityPublicKey, ks.pqIdentityPublicKey);

    final stmt = EnrollmentStatement(
      accountId: accountId,
      deviceId: randomBytes(16),
      devicePublicKey: generateSigningKeyPair().publicKey,
      platform: 'android',
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    expect(
      verifyEnrollment(
        stmt,
        signEnrollment(stmt, ks.identitySecretKey),
        ks.identityPublicKey,
      ),
      isTrue,
    );

    final kit = decodeEmergencyKit(
      encodeEmergencyKit(
        EmergencyKit(
          accountId: accountId,
          entropy: mnemonicToEntropy(phrase),
          serverUrl: '',
        ),
      ),
    );
    expect(kit.mnemonic, phrase);
  });

  test('cipher tool text round trip in both modes', () {
    final amk = generateKey();
    final a = cipherToolEncryptText(key: CipherToolAmkKey(amk), text: 'hi');
    expect(cipherToolDecryptText(armored: a, amk: amk), 'hi');
    final params = KdfParams.generate(memKib: 256, iterations: 1);
    final b = cipherToolEncryptText(
      key: CipherToolPassphraseKey('p', params),
      text: 'yo',
      allowWeakForTesting: true,
    );
    expect(cipherToolDecryptText(armored: b, passphrase: 'p'), 'yo');
    expect(detectFormatText(b), DetectedFormat.liso2t);
  });

  test('rejects wrong argument sizes', () {
    expect(
      () => deriveRecordKey(randomBytes(31)),
      throwsA(isA<LisoCryptoException>()),
    );
    expect(
      () => generateMnemonic(words: 15),
      throwsA(isA<LisoCryptoException>()),
    );
  });
}
