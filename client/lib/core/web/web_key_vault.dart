// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:web/web.dart' as web;

/// Web stand-in for the platform keystore (the device key seed and the other plain
/// [SecureKeyStore] items).
///
/// Items live in the IndexedDB database `liso-keys`, each encrypted with AES-256-GCM under a
/// **non-extractable** WebCrypto key that is generated in the browser and stored in the same
/// database as a `CryptoKey` object (structured clone keeps it non-extractable). The item name
/// is the additional data, so items cannot be swapped.
///
/// This is the browser's equivalent of the Keychain or Android Keystore, not a vault format: it
/// never touches the SPEC formats or their keys beyond storing the device seed. Threat-model
/// limits (README "Web"): script running in this origin (XSS, a malicious extension, or the
/// server that serves the JavaScript) can still ask WebCrypto to decrypt; the key only stops
/// the raw bytes from being copied out of the profile or read without running code in the
/// origin. Clearing site data deletes the items, after which the device has to sign in again
/// with the recovery phrase or a pairing.
class WebKeyVault {
  WebKeyVault._();

  static final WebKeyVault instance = WebKeyVault._();

  static const String _dbName = 'liso-keys';
  static const String _store = 'kv';
  static const String _wrapKeyId = '\u0000wrap-key';

  Future<web.IDBDatabase>? _db;
  Future<web.CryptoKey>? _key;

  Future<void> write(String name, Uint8List value) async {
    final key = await _wrapKey();
    final iv = cr.randomBytes(12);
    final ct = await web.window.crypto.subtle
        .encrypt(_params(iv, name), key, value.toJS)
        .toDart;
    final buf = (ct! as JSArrayBuffer).toDart.asUint8List();
    final blob = Uint8List(iv.length + buf.length)
      ..setAll(0, iv)
      ..setAll(iv.length, buf);
    await _put(name, blob.toJS);
  }

  Future<Uint8List?> read(String name) async {
    final raw = await _get(name);
    if (raw == null || !raw.isA<JSUint8Array>()) return null;
    final blob = (raw as JSUint8Array).toDart;
    if (blob.length < 12 + 16) return null;
    final key = await _wrapKey();
    final iv = Uint8List.sublistView(blob, 0, 12);
    final pt = await web.window.crypto.subtle
        .decrypt(_params(iv, name), key, Uint8List.sublistView(blob, 12).toJS)
        .toDart;
    return Uint8List.fromList((pt! as JSArrayBuffer).toDart.asUint8List());
  }

  Future<void> delete(String name) async {
    final db = await _open();
    final tx = db.transaction(_store.toJS, 'readwrite');
    await _request<JSAny?>(tx.objectStore(_store).delete(name.toJS));
  }

  _AesGcmParams _params(Uint8List iv, String name) => _AesGcmParams(
    name: 'AES-GCM',
    iv: iv.toJS,
    additionalData: Uint8List.fromList(utf8.encode('liso-web-keystore:$name'))
        .toJS,
  );

  Future<web.CryptoKey> _wrapKey() =>
      _key ??= _loadOrCreateKey().catchError((Object e) {
        _key = null;
        throw e;
      });

  Future<web.CryptoKey> _loadOrCreateKey() async {
    final existing = await _get(_wrapKeyId);
    if (existing != null && existing.isA<web.CryptoKey>()) {
      return existing as web.CryptoKey;
    }
    final created = await web.window.crypto.subtle
        .generateKey(
          _AesKeyGenParams(name: 'AES-GCM', length: 256),
          false, // non-extractable
          ['encrypt'.toJS, 'decrypt'.toJS].toJS,
        )
        .toDart;
    try {
      final db = await _open();
      final tx = db.transaction(_store.toJS, 'readwrite');
      // add() fails when another tab stored a key first; then use that one.
      await _request<JSAny?>(
        tx.objectStore(_store).add(created, _wrapKeyId.toJS),
      );
      return created! as web.CryptoKey;
    } on Object {
      final again = await _get(_wrapKeyId);
      if (again != null && again.isA<web.CryptoKey>()) {
        return again as web.CryptoKey;
      }
      rethrow;
    }
  }

  Future<JSAny?> _get(String name) async {
    final db = await _open();
    final tx = db.transaction(_store.toJS, 'readonly');
    return _request<JSAny?>(tx.objectStore(_store).get(name.toJS));
  }

  Future<void> _put(String name, JSAny value) async {
    final db = await _open();
    final tx = db.transaction(_store.toJS, 'readwrite');
    await _request<JSAny?>(tx.objectStore(_store).put(value, name.toJS));
  }

  Future<web.IDBDatabase> _open() => _db ??=
      () {
        final req = web.window.indexedDB.open(_dbName, 1);
        req.onupgradeneeded = ((web.Event _) {
          final db = req.result! as web.IDBDatabase;
          if (!db.objectStoreNames.contains(_store)) {
            db.createObjectStore(_store);
          }
        }).toJS;
        return _request<web.IDBDatabase>(req);
      }().catchError((Object e) {
        _db = null;
        throw e;
      });

  static Future<T> _request<T extends JSAny?>(web.IDBRequest req) {
    final c = Completer<T>();
    req.onsuccess = ((web.Event _) => c.complete(req.result as T)).toJS;
    req.onerror = ((web.Event e) {
      e.preventDefault();
      c.completeError(
        StateError('IndexedDB: ${req.error?.message ?? 'request failed'}'),
      );
    }).toJS;
    return c.future;
  }
}

extension type _AesGcmParams._(JSObject _) implements JSObject {
  external factory _AesGcmParams({
    String name,
    JSUint8Array iv,
    JSUint8Array additionalData,
  });
}

extension type _AesKeyGenParams._(JSObject _) implements JSObject {
  external factory _AesKeyGenParams({String name, int length});
}
