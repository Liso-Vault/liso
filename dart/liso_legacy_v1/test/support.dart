import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

/// `test/fixtures` of this package, independent of the working directory
/// (`dart test` may run from the package or the workspace root).
final Directory fixturesDir = () {
  final lib = Isolate.resolvePackageUriSync(
      Uri.parse('package:liso_legacy_v1/liso_legacy_v1.dart'))!;
  return Directory.fromUri(lib.resolve('../test/fixtures/'));
}();

File fixture(String rel) => File('${fixturesDir.path}$rel');

Uint8List fixtureBytes(String rel) => fixture(rel).readAsBytesSync();

final Map<String, dynamic> vectors =
    jsonDecode(fixture('vectors.json').readAsStringSync())
        as Map<String, dynamic>;

List<Map<String, dynamic>> get walletVectors =>
    (vectors['wallets'] as List).cast<Map<String, dynamic>>();

Map<String, dynamic> get w0 => walletVectors.first;

Uint8List hex(String h) {
  final s = h.startsWith('0x') ? h.substring(2) : h;
  return Uint8List.fromList([
    for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)
  ]);
}

String toHex(List<int> b) =>
    b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

String sha256Hex(List<int> b) => crypto.sha256.convert(b).toString();

Uint8List get cipherKey0 => hex(w0['cipher_key_hex'] as String);

Uint8List get fakeStaticKey => base64Decode(
    (vectors['hive'] as Map<String, dynamic>)['fake_static_key_base64'] as String);

String get address0 => w0['address_eip55'] as String;

String get exportBase => '$address0-Jul-01-2024_08-00_AM';

/// The plaintext vault JSON the generator encrypted.
Map<String, dynamic> get vaultJson =>
    jsonDecode(fixture('vault.plain.json').readAsStringSync())
        as Map<String, dynamic>;

/// Copies the fixture vault Hive directory to a fresh temp dir so tests
/// never depend on (or touch) the committed fixtures.
Directory copyFixtureDir(String rel) {
  final src = Directory('${fixturesDir.path}$rel');
  final dst = Directory.systemTemp.createTempSync('liso_legacy_test_');
  for (final f in src.listSync().whereType<File>()) {
    f.copySync('${dst.path}/${f.uri.pathSegments.last}');
  }
  return dst;
}

/// sha256 of every file in [dir], by name.
Map<String, String> hashDir(Directory dir) => {
      for (final f in dir.listSync().whereType<File>())
        f.uri.pathSegments.last: sha256Hex(f.readAsBytesSync()),
    };
