// SPDX-License-Identifier: AGPL-3.0-only
// Web smoke test: libsodium.js (Sumo) against the shared vectors, a password slot through the
// web crypto-job path, SqliteLocalStore on WASM sqlite3 + IndexedDB, and the web key vault.
// Run with `bash tool/web_test.sh` (copies the web assets and vectors into test/web/_assets).
@TestOn('browser')
library;

import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:liso/core/web/web_key_vault.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
// ignore: implementation_imports, the web worker fallback is what this test checks
import 'package:liso_sdk/src/core/crypto_jobs.dart';
import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

typedef J = Map<String, dynamic>;

Uri _asset(String name) => Uri.base.resolve('/web/_assets/$name');

Future<bool> _assetsPresent() async {
  try {
    return (await http.head(_asset('sodium.js'))).statusCode == 200;
  } on Object {
    return false;
  }
}

Future<void> _loadSodiumScript() async {
  final script = web.HTMLScriptElement()..src = _asset('sodium.js').toString();
  web.document.head!.append(script);
  await cr.ready();
}

Future<J> _vectors(String name) async =>
    jsonDecode((await http.get(_asset(name))).body) as J;

Uint8List _h(Object? s) => cr.fromHex(s! as String);

void main() {
  late bool present;

  setUpAll(() async {
    present = await _assetsPresent();
    if (present) await _loadSodiumScript();
  });

  void webTest(String name, Future<void> Function() body) =>
      test(name, () async {
        if (!present) {
          markTestSkipped('run tool/web_test.sh to copy the web assets');
          return;
        }
        await body();
      });

  webTest('Argon2id vectors (argon2id.json)', () async {
    final v = await _vectors('argon2id.json');
    for (final c in (v['cases'] as List).cast<J>()) {
      final p = cr.KdfParams(
        memKib: c['mem_kib'] as int,
        iterations: c['iterations'] as int,
        parallelism: c['parallelism'] as int,
        salt: _h(c['salt']),
      );
      expect(
        cr.toHex(cr.encodeKdfParams(p)),
        c['encoded_params'],
        reason: c['name'] as String,
      );
      expect(
        cr.toHex(cr.deriveArgon2idKey(c['password'] as String, p)),
        c['key'],
        reason: c['name'] as String,
      );
    }
  });

  webTest('BIP-39 seeds (bip39.json)', () async {
    final v = await _vectors('bip39.json');
    for (final c in [
      ...(v['official'] as List),
      ...(v['liso'] as List),
    ].cast<J>()) {
      final pass = (c['passphrase'] ?? v['official_passphrase']) as String;
      final m = c['mnemonic'] as String;
      expect(cr.entropyToMnemonic(_h(c['entropy'])), m);
      expect(cr.toHex(cr.mnemonicToSeed(m, passphrase: pass)), c['seed']);
    }
  });

  webTest('password slot round trip through the web crypto-job path', () async {
    final amk = cr.randomBytes(32);
    final accountId = cr.randomBytes(16);
    final params = cr.KdfParams(
      memKib: 1024,
      iterations: 2,
      parallelism: 1,
      salt: cr.randomBytes(16),
    );
    final slot = await createPasswordSlotOffloaded(
      password: 'pw',
      amk: amk,
      accountId: accountId,
      params: params,
      isolate: true,
    );
    final back = await openPasswordSlotOffloaded(
      password: 'pw',
      slot: slot,
      accountId: accountId,
      isolate: true,
    );
    expect(back, amk);
  });

  webTest(
    'SqliteLocalStore on WASM sqlite3 + IndexedDB persists across reopen',
    () async {
      final sqlite = await WasmSqlite3.loadFromUrl(_asset('sqlite3.wasm'));
      final fs = await IndexedDbFileSystem.open(
        dbName: 'liso-web-test-${DateTime.now().microsecondsSinceEpoch}',
      );
      sqlite.registerVirtualFileSystem(fs, makeDefault: true);
      LocalStore open() => SqliteLocalStore.withOpener(
        '/t.db',
        () => sqlite.open('/t.db'),
        onClose: fs.flush,
      );

      var s = open();
      await s.open();
      await s.transaction(() async => s.putMeta('k', 'v'));
      await s.putFileBlob('vault', 'file', Uint8List.fromList([1, 2, 3]));
      await s.close();

      s = open();
      await s.open();
      expect(await s.getMeta('k'), 'v');
      expect(await s.fileBlob('vault', 'file'), [1, 2, 3]);
      await expectLater(
        s.transaction(() async {
          await s.putMeta('k', 'changed');
          throw StateError('rollback');
        }),
        throwsStateError,
      );
      expect(await s.getMeta('k'), 'v');
      await s.close();
    },
  );

  webTest('WebKeyVault encrypts under a non-extractable key', () async {
    final vault = WebKeyVault.instance;
    await vault.write('device-seed', Uint8List.fromList([9, 8, 7]));
    expect(await vault.read('device-seed'), [9, 8, 7]);
    await vault.delete('device-seed');
    expect(await vault.read('device-seed'), isNull);
    expect(await vault.read('missing'), isNull);
    // Sanity: WebCrypto is present (secure context) for the vault.
    expect(web.window.isSecureContext.toJS.toDart, isTrue);
  });
}
