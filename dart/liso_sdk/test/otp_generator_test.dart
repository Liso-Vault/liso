// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(cr.ready);

  group('base32', () {
    test('RFC 4648 vectors', () {
      const v = {
        '': '',
        'f': 'MY',
        'fo': 'MZXQ',
        'foo': 'MZXW6',
        'foob': 'MZXW6YQ',
        'fooba': 'MZXW6YTB',
        'foobar': 'MZXW6YTBOI',
      };
      v.forEach((plain, enc) {
        expect(base32Encode(utf8.encode(plain)), enc);
        expect(utf8.decode(base32Decode(enc)), plain);
        expect(utf8.decode(base32Decode('${enc.toLowerCase()}====')), plain);
      });
      expect(() => base32Decode('M1'), throwsFormatException);
    });
  });

  group('HOTP (RFC 4226 appendix D)', () {
    final secret = Uint8List.fromList(utf8.encode('12345678901234567890'));
    const expected = [
      '755224', '287082', '359152', '969429', '338314', //
      '254676', '287922', '162583', '399871', '520489',
    ];
    for (var i = 0; i < expected.length; i++) {
      test('counter $i', () => expect(Otp.hotpCode(secret, i), expected[i]));
    }
    test('HotpValue and next counter', () {
      final v = HotpValue(
        secret: base32Encode(secret),
        algorithm: OtpAlgorithm.sha1,
        digits: 6,
        counter: 1,
      );
      expect(Otp.hotp(v), '287082');
      expect(Otp.hotp(Otp.nextHotp(v)), '359152');
    });
  });

  group('TOTP (RFC 6238 appendix B)', () {
    final seeds = {
      OtpAlgorithm.sha1: '12345678901234567890',
      OtpAlgorithm.sha256: '12345678901234567890123456789012',
      OtpAlgorithm.sha512:
          '1234567890123456789012345678901234567890123456789012345678901234',
    };
    const table = <int, Map<OtpAlgorithm, String>>{
      59: {
        OtpAlgorithm.sha1: '94287082',
        OtpAlgorithm.sha256: '46119246',
        OtpAlgorithm.sha512: '90693936',
      },
      1111111109: {
        OtpAlgorithm.sha1: '07081804',
        OtpAlgorithm.sha256: '68084774',
        OtpAlgorithm.sha512: '25091201',
      },
      1234567890: {
        OtpAlgorithm.sha1: '89005924',
        OtpAlgorithm.sha256: '91819424',
        OtpAlgorithm.sha512: '93441116',
      },
      20000000000: {
        OtpAlgorithm.sha1: '65353130',
        OtpAlgorithm.sha256: '77737706',
        OtpAlgorithm.sha512: '47863826',
      },
    };
    table.forEach((t, row) {
      row.forEach((alg, code) {
        test('t=$t ${alg.wire}', () {
          final v = TotpValue(
            secret: base32Encode(utf8.encode(seeds[alg]!)),
            algorithm: alg,
            digits: 8,
            period: 30,
          );
          expect(Otp.totp(v, atMs: t * 1000), code);
        });
      });
    });
    test('seconds remaining', () {
      final v = TotpValue(
        secret: 'GEZDGNBV',
        algorithm: OtpAlgorithm.sha1,
        digits: 6,
        period: 30,
      );
      expect(Otp.secondsRemaining(v, atMs: 59000), 1);
      expect(Otp.secondsRemaining(v, atMs: 60000), 30);
    });
  });

  group('otpauth URIs', () {
    test('parse TOTP with issuer prefix and params', () {
      final p = Otp.parseUri(
        'otpauth://totp/ACME%20Co:john.doe@email.com?secret=hxdmvjecjjwsrb3hwizr4ifugftmxboz'
        '&issuer=ACME%20Co&algorithm=SHA256&digits=8&period=60',
      );
      expect(p.isTotp, isTrue);
      final t = p.totp!;
      expect(t.secret, 'HXDMVJECJJWSRB3HWIZR4IFUGFTMXBOZ');
      expect(t.issuer, 'ACME Co');
      expect(t.label, 'john.doe@email.com');
      expect(p.issuer, 'ACME Co'); // the item title comes from these
      expect(p.label, 'john.doe@email.com');
      expect(t.algorithm, OtpAlgorithm.sha256);
      expect(t.digits, 8);
      expect(t.period, 60);
      final again = Otp.parseUri(Otp.formatTotpUri(t)).totp!;
      expect(again.toJson(), t.toJson());
    });

    test('parse HOTP and defaults', () {
      final p = Otp.parseUri(
        'otpauth://hotp/Bob?secret=JBSWY3DPEHPK3PXP&counter=5',
      );
      expect(p.hotp!.counter, 5);
      expect(p.hotp!.digits, 6);
      expect(p.label, 'Bob');
      final f = Otp.formatHotpUri(p.hotp!, label: 'Bob');
      expect(Otp.parseUri(f).hotp!.counter, 5);
    });

    test('parses real-world QR edge cases', () {
      // Uppercase query keys, hyphenated algorithm, BOM prefix.
      final a = Otp.parseUri(
        '\uFEFFOTPAUTH://TOTP/GitHub:octo?SECRET=jbswy3dpehpk3pxp&ISSUER=GitHub&ALGORITHM=SHA-256&DIGITS=8&PERIOD=60',
      );
      expect(a.totp!.secret, 'JBSWY3DPEHPK3PXP');
      expect(a.totp!.algorithm, OtpAlgorithm.sha256);
      expect(a.totp!.digits, 8);
      expect(a.totp!.period, 60);
      expect(a.issuer, 'GitHub');
      expect(a.label, 'octo');

      // Empty algorithm param defaults to SHA1; HMAC-SHA512 is accepted.
      expect(
        Otp.parseUri(
          'otpauth://totp/Example:a?secret=JBSWY3DPEHPK3PXP&algorithm=&digits=&period=',
        ).totp!.algorithm,
        OtpAlgorithm.sha1,
      );
      expect(
        Otp.parseUri(
          'otpauth://totp/Example:a?secret=JBSWY3DPEHPK3PXP&algorithm=HMAC-SHA512',
        ).totp!.algorithm,
        OtpAlgorithm.sha512,
      );

      // Raw `#` and unescaped `%` in label do not drop query parameters or throw.
      final hashLabel = Otp.parseUri(
        'otpauth://totp/Discord:user#1234?secret=JBSWY3DPEHPK3PXP&issuer=Discord',
      );
      expect(hashLabel.totp!.secret, 'JBSWY3DPEHPK3PXP');
      expect(hashLabel.label, 'user#1234');

      final pctLabel = Otp.parseUri(
        'otpauth://totp/100%Safe:alice?secret=JBSWY3DPEHPK3PXP',
      );
      expect(pctLabel.totp!.secret, 'JBSWY3DPEHPK3PXP');
      expect(pctLabel.issuer, '100%Safe');
      expect(pctLabel.label, 'alice');
    });

    test('rejects bad input', () {
      expect(() => Otp.parseUri('https://x'), throwsA(isA<LisoSdkException>()));
      expect(
        () => Otp.parseUri('otpauth://totp/x'),
        throwsA(isA<LisoSdkException>()),
      );
      expect(
        () => Otp.parseUri('otpauth://totp/x?secret====='),
        throwsFormatException,
      );
      expect(
        () => Otp.parseUri('otpauth://totp/x?secret=AAAA&algorithm=MD5'),
        throwsA(isA<LisoSdkException>()),
      );
      expect(
        () => Otp.parseUri('otpauth://totp/x?secret=AAAA&digits=4'),
        throwsA(isA<LisoSdkException>()),
      );
    });
  });

  group('generator', () {
    test('secureRandomInt is in range and covers values', () {
      final seen = <int>{};
      for (var i = 0; i < 2000; i++) {
        final v = secureRandomInt(10);
        expect(v, inInclusiveRange(0, 9));
        seen.add(v);
      }
      expect(seen, hasLength(10));
    });

    test('password honours classes, minEach, ambiguity', () {
      for (var i = 0; i < 50; i++) {
        final s = SecretGenerator.password(
          const GeneratorOptions(length: 12, minEach: 2),
        );
        expect(s.value, hasLength(12));
        expect(
          RegExp('[a-z]').allMatches(s.value).length,
          greaterThanOrEqualTo(2),
        );
        expect(
          RegExp('[A-Z]').allMatches(s.value).length,
          greaterThanOrEqualTo(2),
        );
        expect(
          RegExp('[0-9]').allMatches(s.value).length,
          greaterThanOrEqualTo(2),
        );
        expect(s.value, isNot(matches(RegExp('[Il1O0o]'))));
      }
      final digitsOnly = SecretGenerator.password(
        const GeneratorOptions(
          length: 10,
          lower: false,
          upper: false,
          symbols: false,
          excludeAmbiguous: false,
        ),
      );
      expect(digitsOnly.value, matches(RegExp(r'^\d{10}$')));
      expect(digitsOnly.entropyBits, closeTo(33.2, 0.1));
      expect(
        () => SecretGenerator.password(
          const GeneratorOptions(
            lower: false,
            upper: false,
            digits: false,
            symbols: false,
          ),
        ),
        throwsA(isA<LisoSdkException>()),
      );
    });

    test('passphrase entropy and options', () {
      final words = List.generate(1024, (i) => 'w$i');
      final p = SecretGenerator.passphrase(
        const GeneratorOptions(
          mode: GeneratorMode.passphrase,
          words: 5,
          separator: ' ',
          capitalize: true,
          includeNumber: true,
        ),
        words,
      );
      expect(p.value.split(' '), hasLength(5));
      expect(p.value.split(' ').every((w) => w.startsWith('W')), isTrue);
      expect(
        RegExp(r'\d$').hasMatch(
          p.value
              .split(' ')
              .firstWhere(
                (w) => RegExp(r'^W\d+\d$').hasMatch(w),
                orElse: () => p.value,
              ),
        ),
        isTrue,
      );
      expect(p.entropyBits, greaterThan(50));
      final bip = SecretGenerator.generate(
        const GeneratorOptions(mode: GeneratorMode.passphrase),
      );
      expect(bip.entropyBits, closeTo(66, 0.01)); // 6 × 11 bits
    });

    test('pin and policy parsing', () {
      expect(SecretGenerator.pin(8).value, matches(RegExp(r'^\d{8}$')));
      final o = GeneratorOptions.fromPolicy({
        'kind': 'password',
        'length': {'default': 30},
        'symbols': false,
      });
      expect(o.length, 30);
      expect(o.symbols, isFalse);
      expect(SecretGenerator.generate(o).value, hasLength(30));
    });
  });
}
