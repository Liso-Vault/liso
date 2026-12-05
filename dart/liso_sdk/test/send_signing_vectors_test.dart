// SPDX-License-Identifier: Apache-2.0
// Shared vectors for Liso Send v1 (SPEC §16) and Armored Ed25519 Signed Messages (SPEC §17).
// The TS implementation (packages/liso-crypto-ts/test/send-signing.test.ts) runs the same file.
import 'dart:convert';
import 'dart:io';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

void main() {
  final v = jsonDecode(
    File('../../packages/crypto-spec/vectors/send-and-signing.json')
        .readAsStringSync(),
  ) as Map<String, Object?>;

  setUpAll(() async {
    await cr.ready();
  });

  group('Liso Send v1 shared vectors', () {
    final send = v['send']! as Map<String, Object?>;

    test('opens all valid TS-generated Send v1 vectors identically', () {
      for (final c in (send['valid']! as List).cast<Map<String, Object?>>()) {
        final expected = c['payload']! as Map<String, Object?>;
        final opened = SendService.openPayload(
          c['ciphertext']! as String,
          c['key_b64url']! as String,
          password: c['password'] as String?,
        );
        expect(opened.title, expected['title'], reason: c['name'] as String?);
        expect(opened.text, expected['text'], reason: c['name'] as String?);
        expect(opened.notes, expected['notes'], reason: c['name'] as String?);
        expect(
          opened.createdAt,
          expected['created_at'],
          reason: c['name'] as String?,
        );
      }
    });

    test('rejects all invalid Send v1 vectors', () {
      for (final c in (send['invalid']! as List).cast<Map<String, Object?>>()) {
        expect(
          () => SendService.openPayload(
            c['ciphertext']! as String,
            c['key_b64url']! as String,
            password: c['password'] as String?,
          ),
          throwsA(isA<LisoSdkException>()),
          reason: c['name'] as String?,
        );
      }
    });
  });

  group('Armored Hybrid Signed Message v2 shared vectors', () {
    final signing = v['armored_signing']! as Map<String, Object?>;
    final expectedPub = signing['public_key_b64url']! as String;
    final expectedPqPub = signing['pq_public_key_b64url']! as String;
    final expectedSigner = signing['signer']! as String;

    test(
      'verifies all valid TS-generated armored v2 signatures identically',
      () {
        for (final c
            in (signing['valid']! as List).cast<Map<String, Object?>>()) {
          final verified = SigningService.verifyText(
            c['armored']! as String,
            expectedPublicKey: expectedPub,
            expectedPqPublicKey: expectedPqPub,
          );
          expect(
            verified.message,
            c['expected_message'],
            reason: c['name'] as String?,
          );
          expect(verified.signer, expectedSigner, reason: c['name'] as String?);
          expect(verified.publicKey, expectedPub, reason: c['name'] as String?);
          expect(
            verified.pqPublicKey,
            expectedPqPub,
            reason: c['name'] as String?,
          );
          expect(verified.alg, 'ed25519+ml-dsa-65');
          expect(verified.quantumSafe, isTrue);
        }
      },
    );

    test(
      'rejects all invalid armored v2 signatures with matching error category',
      () {
        String category(String message) {
          if (message.contains('unsupported')) return 'unsupported';
          if (message.contains('malformed') || message.contains('missing')) {
            return 'malformed';
          }
          if (message.contains('invalid') ||
              message.contains('does not match') ||
              message.contains('rejected')) {
            return 'auth_failed';
          }
          return 'unknown: $message';
        }

        for (final c
            in (signing['invalid']! as List).cast<Map<String, Object?>>()) {
          try {
            SigningService.verifyText(
              c['armored']! as String,
              expectedPublicKey: c['expected_public_key'] as String?,
              expectedPqPublicKey: c['expected_pq_public_key'] as String?,
            );
            fail('accepted invalid vector: ${c['name']}');
          } on LisoSdkException catch (e) {
            expect(
              category(e.message),
              c['error'],
              reason: c['name'] as String?,
            );
          }
        }
      },
    );
  });
}
