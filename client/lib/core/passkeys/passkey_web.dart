// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:web/web.dart' as web;

import 'passkey_rp_id.dart';

/// Passkey unlock in the browser: `navigator.credentials` with the WebAuthn PRF extension. On
/// the official domain ([nativeRpId], `lisovault.com`) or any subdomain of it (the web app on
/// `app.lisovault.com`), the rp id is that domain, so the same passkey also works in the native
/// apps. On any other origin (self-hosted) it is the page's own host.
PasskeyAuthenticator? createPlatformPasskeyAuthenticator({
  required String nativeRpId,
}) => WebPasskeyAuthenticator(sharedRpId: nativeRpId);

class WebPasskeyAuthenticator implements PasskeyAuthenticator {
  WebPasskeyAuthenticator({required this.sharedRpId});

  /// The registrable domain shared with the native apps.
  final String sharedRpId;

  @override
  String get rpId =>
      webRpIdFor(web.window.location.hostname, sharedRpId: sharedRpId);

  static final _ipLike = RegExp(r'^[0-9.]+$|:');

  @override
  Future<bool> get isAvailable async {
    try {
      if (!web.window.isSecureContext) return false;
      if (_ipLike.hasMatch(rpId) || rpId.isEmpty) return false; // no IP rp ids
      final pkc = globalContext['PublicKeyCredential'];
      if (pkc == null || pkc.isUndefinedOrNull) return false;
      final ctor = pkc as JSObject;
      // getClientCapabilities (WebAuthn L3) says so outright where it exists.
      if (ctor.has('getClientCapabilities')) {
        final caps = await ctor
            .callMethod<JSPromise<JSObject>>('getClientCapabilities'.toJS)
            .toDart;
        final prf = caps['extension:prf'];
        if (prf != null && prf.isA<JSBoolean>()) {
          return (prf as JSBoolean).toDart;
        }
      }
      return true;
    } on Object {
      return false;
    }
  }

  static JSObject _obj(Map<String, JSAny?> m) {
    final o = JSObject();
    m.forEach((k, v) {
      if (v != null) o[k] = v;
    });
    return o;
  }

  static JSUint8Array _buf(Uint8List b) => Uint8List.fromList(b).toJS;

  static Uint8List? _bytes(JSAny? v) {
    if (v == null || v.isUndefinedOrNull) return null;
    if (v.isA<JSArrayBuffer>()) {
      return (v as JSArrayBuffer).toDart.asUint8List();
    }
    if (v.isA<JSUint8Array>()) return (v as JSUint8Array).toDart;
    if (v.isA<JSObject>() && (v as JSObject).has('buffer')) {
      // another ArrayBufferView
      final view = v;
      final buf = (view['buffer'] as JSArrayBuffer).toDart;
      final off = (view['byteOffset'] as JSNumber).toDartInt;
      final len = (view['byteLength'] as JSNumber).toDartInt;
      return buf.asUint8List(off, len);
    }
    return null;
  }

  static JSObject? _prfResults(JSObject cred) {
    final ext = cred.callMethod<JSObject?>('getClientExtensionResults'.toJS);
    final prf = ext?['prf'];
    return prf == null || prf.isUndefinedOrNull ? null : prf as JSObject;
  }

  static Uint8List? _first(JSObject? prf) {
    final r = prf?['results'];
    if (r == null || r.isUndefinedOrNull) return null;
    return _bytes((r as JSObject)['first']);
  }

  /// Null when the user cancelled, the prompt timed out or the browser wants a user gesture
  /// first (all `NotAllowedError`).
  Future<JSObject?> _call(String method, JSObject publicKey) async {
    try {
      final c = await web.window.navigator.credentials
          .callMethod<JSPromise<JSObject?>>(
            method.toJS,
            _obj({'publicKey': publicKey}),
          )
          .toDart;
      return c;
    } on Object catch (e) {
      final name = _domErrorName(e);
      if (name == 'NotAllowedError' || name == 'AbortError') return null;
      throw LisoPasskeyException('passkey error: ${name ?? 'unknown'}');
    }
  }

  static String? _domErrorName(Object e) {
    try {
      final js = (e as JSAny?);
      if (js != null && js.isA<JSObject>()) {
        final n = (js as JSObject)['name'];
        if (n != null && n.isA<JSString>()) return (n as JSString).toDart;
      }
    } on Object {
      // not a JS error
    }
    final s = e.toString();
    for (final n in const [
      'NotAllowedError',
      'AbortError',
      'InvalidStateError',
      'SecurityError',
      'NotSupportedError',
    ]) {
      if (s.contains(n)) return n;
    }
    return null;
  }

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
    final cred = await _call(
      'create',
      _obj({
        'rp': _obj({'id': rpId.toJS, 'name': 'Liso'.toJS}),
        'user': _obj({
          'id': _buf(userHandle),
          'name': userName.toJS,
          'displayName': userDisplayName.toJS,
        }),
        'challenge': _buf(challenge),
        'pubKeyCredParams': [
          _obj({'type': 'public-key'.toJS, 'alg': (-7).toJS}),
          _obj({'type': 'public-key'.toJS, 'alg': (-257).toJS}),
        ].toJS,
        'timeout': 120000.toJS,
        'attestation': 'none'.toJS,
        'excludeCredentials': [
          for (final id in excludeCredentialIds)
            _obj({'type': 'public-key'.toJS, 'id': _buf(id)}),
        ].toJS,
        'authenticatorSelection': _obj({
          'residentKey': 'preferred'.toJS,
          'requireResidentKey': false.toJS,
          'userVerification': 'required'.toJS,
        }),
        'extensions': _obj({
          'prf': _obj({
            'eval': _obj({'first': _buf(prfSalt)}),
          }),
        }),
      }),
    );
    if (cred == null) return null;
    final id = _bytes(cred['rawId']);
    if (id == null) throw const LisoPasskeyException('no credential id');
    final prf = _prfResults(cred);
    final enabled = prf?['enabled'];
    return PasskeyCreation(
      credentialId: id,
      prfOutput: _first(prf),
      prfEnabled: enabled != null && enabled.isA<JSBoolean>()
          ? (enabled as JSBoolean).toDart
          : null,
    );
  }

  @override
  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  }) async {
    if (allow.isEmpty) return null;
    final byCred = JSObject();
    for (final a in allow) {
      byCred[cr.toBase64Url(a.credentialId)] = _obj({'first': _buf(a.prfSalt)});
    }
    final cred = await _call(
      'get',
      _obj({
        'rpId': rpId.toJS,
        'challenge': _buf(challenge),
        'timeout': 120000.toJS,
        'userVerification': 'required'.toJS,
        'allowCredentials': [
          for (final a in allow)
            _obj({'type': 'public-key'.toJS, 'id': _buf(a.credentialId)}),
        ].toJS,
        'extensions': _obj({
          'prf': _obj({'evalByCredential': byCred}),
        }),
      }),
    );
    if (cred == null) return null;
    final id = _bytes(cred['rawId']);
    if (id == null) throw const LisoPasskeyException('no credential id');
    return PasskeyAssertion(
      credentialId: id,
      prfOutput: _first(_prfResults(cred)),
    );
  }
}
