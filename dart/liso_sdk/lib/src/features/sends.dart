// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../liso.dart';

/// Metadata for an active zero-knowledge ephemeral Send on the sync server.
class SendSummary {
  const SendSummary({
    required this.id,
    required this.hasPassword,
    required this.views,
    this.maxViews,
    required this.expiresAt,
    required this.createdAt,
  });

  factory SendSummary.fromJson(Map<String, Object?> j) => SendSummary(
    id: j['id']! as String,
    hasPassword: j['has_password'] == true,
    views: (j['views'] as num?)?.toInt() ?? 0,
    maxViews: (j['max_views'] as num?)?.toInt(),
    expiresAt: (j['expires_at']! as num).toInt(),
    createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
  );

  final String id;
  final bool hasPassword;
  final int views;
  final int? maxViews;
  final int expiresAt;
  final int createdAt;
}

/// Result of creating a zero-knowledge Send, including the full share URL (`#k=<key>`).
class CreatedSend {
  const CreatedSend({
    required this.summary,
    required this.keyB64Url,
    required this.shareUrl,
  });

  final SendSummary summary;
  final String keyB64Url;
  final String shareUrl;
}

/// Decrypted contents of an ephemeral Liso Send.
class SendPayload {
  const SendPayload({
    required this.title,
    required this.text,
    this.notes,
    required this.createdAt,
  });

  factory SendPayload.fromJson(Map<String, Object?> j) => SendPayload(
    title: (j['title'] as String?) ?? '',
    text: (j['text'] as String?) ?? '',
    notes: j['notes'] as String?,
    createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
  );

  final String title;
  final String text;
  final String? notes;
  final int createdAt;

  Map<String, Object?> toJson() => {
    'v': 1,
    'title': title,
    'text': text,
    if (notes != null && notes!.isNotEmpty) 'notes': notes,
    'created_at': createdAt,
  };
}

/// Zero-knowledge ephemeral encrypted links (Liso Send).
///
/// Encrypts payloads client-side with libsodium XChaCha20-Poly1305 (`liso_crypto`) using a fresh
/// 32-byte random key placed strictly in the URL fragment (`#k=...`), so the sync server never
/// sees plaintext or decryption keys. Optional recipient passphrases add an Argon2id layer
/// combined via HKDF-SHA256 with the fragment key.
class SendService {
  SendService(this.liso);

  final Liso liso;

  static final Uint8List _aad = Uint8List.fromList(utf8.encode('liso.send.v1'));
  static const int _nonceBytes = 24;
  static const int _maxOpenArgon2MemKib = 262144; // 256 MiB DoS cap on untrusted Send envelopes
  static const int _maxOpenArgon2Iterations = 10;

  /// Seals [payload] offline into `{ciphertext, keyB64Url}` using libsodium XChaCha20-Poly1305.
  static ({String ciphertext, String keyB64Url}) sealPayload(
    SendPayload payload, {
    String? password,
    int memKib = cr.defaultArgon2MemKib,
    int iterations = cr.defaultArgon2Iterations,
  }) {
    final linkKey = cr.randomBytes(32);
    final nonce = cr.randomBytes(_nonceBytes);
    Uint8List? pwKey;
    Uint8List? ikm;
    Uint8List? encKey;
    try {
      final hasPw = password != null && password.isNotEmpty;
      if (hasPw) {
        final params = cr.KdfParams.generate(memKib: memKib, iterations: iterations);
        pwKey = cr.deriveArgon2idKey(password, params);
        ikm = Uint8List.fromList([...linkKey, ...pwKey]);
        encKey = cr.hkdfSha256(ikm, 'liso.send.v1');
        final envelope = <String, Object?>{
          'v': 1,
          'pw': true,
          'salt': cr.toBase64Url(params.salt),
          'm': params.memKib,
          't': params.iterations,
          'p': params.parallelism,
          'n': cr.toBase64Url(nonce),
          'ct': cr.toBase64Url(
            cr.aeadEncrypt(
              encKey,
              nonce,
              Uint8List.fromList(utf8.encode(jsonEncode(payload.toJson()))),
              _aad,
            ),
          ),
        };
        return (
          ciphertext: cr.toBase64Url(Uint8List.fromList(utf8.encode(jsonEncode(envelope)))),
          keyB64Url: cr.toBase64Url(linkKey),
        );
      }
      final envelope = <String, Object?>{
        'v': 1,
        'pw': false,
        'n': cr.toBase64Url(nonce),
        'ct': cr.toBase64Url(
          cr.aeadEncrypt(
            linkKey,
            nonce,
            Uint8List.fromList(utf8.encode(jsonEncode(payload.toJson()))),
            _aad,
          ),
        ),
      };
      return (
        ciphertext: cr.toBase64Url(Uint8List.fromList(utf8.encode(jsonEncode(envelope)))),
        keyB64Url: cr.toBase64Url(linkKey),
      );
    } finally {
      cr.wipe(linkKey);
      if (pwKey != null) cr.wipe(pwKey);
      if (ikm != null) cr.wipe(ikm);
      if (encKey != null) cr.wipe(encKey);
    }
  }

  /// Decrypts [ciphertext] using [keyB64Url] (from `#k=...`) and optional recipient [password].
  static SendPayload openPayload(
    String ciphertext,
    String keyB64Url, {
    String? password,
  }) {
    final Uint8List linkKey;
    try {
      linkKey = cr.fromBase64Url(keyB64Url.trim());
    } on Object {
      throw const LisoSdkException('invalid send key');
    }
    Uint8List? pwKey;
    Uint8List? ikm;
    Uint8List? encKey;
    try {
      if (linkKey.length != 32) {
        throw const LisoSdkException('invalid send key');
      }
      final Map<String, Object?> env;
      try {
        final raw = utf8.decode(base64Url.decode(base64Url.normalize(ciphertext.trim())));
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, Object?>) {
          throw const LisoSdkException('malformed send envelope');
        }
        env = decoded;
      } on LisoSdkException {
        rethrow;
      } on Object {
        throw const LisoSdkException('malformed send envelope');
      }
      if (env['v'] != 1) {
        throw const LisoSdkException('unsupported send version');
      }
      final nStr = env['n'];
      final ctStr = env['ct'];
      if (nStr is! String || ctStr is! String) {
        throw const LisoSdkException('malformed send envelope');
      }
      final Uint8List nonce;
      final Uint8List ct;
      try {
        nonce = cr.fromBase64Url(nStr);
        ct = cr.fromBase64Url(ctStr);
      } on Object {
        throw const LisoSdkException('malformed send envelope');
      }
      if (nonce.length != 24) {
        throw const LisoSdkException('malformed send envelope');
      }
      final hasPw = env['pw'] == true;
      Uint8List keyToUse = linkKey;
      if (hasPw) {
        if (password == null || password.isEmpty) {
          throw const LisoSdkException('password required to open this send');
        }
        final saltStr = env['salt'];
        final mVal = env['m'];
        final tVal = env['t'];
        final pVal = env['p'];
        if (saltStr is! String || mVal is! num || tVal is! num) {
          throw const LisoSdkException('malformed send KDF parameters');
        }
        final memKib = mVal.toInt();
        final iterations = tVal.toInt();
        final parallelism = pVal is num ? pVal.toInt() : 1;
        if (memKib < 8 ||
            memKib > _maxOpenArgon2MemKib ||
            iterations < 1 ||
            iterations > _maxOpenArgon2Iterations ||
            parallelism != 1) {
          // SPEC §16.3: p == 1.
          throw const LisoSdkException('unsupported send KDF parameters');
        }
        final Uint8List salt;
        try {
          salt = cr.fromBase64Url(saltStr);
        } on Object {
          throw const LisoSdkException('malformed send KDF parameters');
        }
        if (salt.length != 16) {
          throw const LisoSdkException('malformed send KDF parameters');
        }
        final params = cr.KdfParams(
          memKib: memKib,
          iterations: iterations,
          parallelism: parallelism,
          salt: salt,
        );
        pwKey = cr.deriveArgon2idKey(password, params);
        ikm = Uint8List.fromList([...linkKey, ...pwKey]);
        encKey = cr.hkdfSha256(ikm, 'liso.send.v1');
        keyToUse = encKey;
      }
      final pt = cr.aeadDecrypt(keyToUse, nonce, ct, _aad);
      final decoded = jsonDecode(utf8.decode(pt));
      if (decoded is! Map<String, Object?>) {
        throw const LisoSdkException('malformed send payload');
      }
      return SendPayload.fromJson(decoded);
    } on LisoSdkException {
      rethrow;
    } on cr.LisoCryptoException {
      throw const LisoSdkException('could not decrypt send (wrong key or password)');
    } on Object {
      throw const LisoSdkException('could not decrypt send (malformed payload)');
    } finally {
      cr.wipe(linkKey);
      if (pwKey != null) cr.wipe(pwKey);
      if (ikm != null) cr.wipe(ikm);
      if (encKey != null) cr.wipe(encKey);
    }
  }

  /// Extracts `(endpoint, claimEndpoint, metaEndpoint, id, keyB64Url)` from a share URL like
  /// `https://host/send/<id>#k=<key>` or legacy `https://host/v1/sends/<id>#k=<key>`.
  static ({
    Uri endpoint,
    Uri claimEndpoint,
    Uri metaEndpoint,
    String id,
    String keyB64Url,
  })
  parseShareUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || uri.host.isEmpty) {
      throw const LisoSdkException('invalid send URL');
    }
    final nonEmptySegments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (nonEmptySegments.isEmpty) {
      throw const LisoSdkException('invalid send URL');
    }
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final isLocal = host == 'localhost' || host == '127.0.0.1' || host == '::1';
    if (scheme != 'https' && !(scheme == 'http' && isLocal)) {
      throw const LisoSdkException('send URL must use https://');
    }
    final id = nonEmptySegments.last;
    final frag = Uri.splitQueryString(uri.fragment);
    final key = frag['k'];
    if (id.isEmpty || key == null || key.isEmpty) {
      throw const LisoSdkException('send URL is missing id or #k= key');
    }
    final apiSegments =
        nonEmptySegments.length >= 2 && nonEmptySegments[nonEmptySegments.length - 2] == 'send'
        ? [...nonEmptySegments.sublist(0, nonEmptySegments.length - 2), 'v1', 'sends', id]
        : nonEmptySegments;
    final endpoint = uri.replace(pathSegments: apiSegments).removeFragment();
    final claimEndpoint = uri
        .replace(pathSegments: [...apiSegments, 'claim'])
        .removeFragment();
    final metaEndpoint = uri
        .replace(pathSegments: [...apiSegments, 'meta'])
        .removeFragment();
    return (
      endpoint: endpoint,
      claimEndpoint: claimEndpoint,
      metaEndpoint: metaEndpoint,
      id: id,
      keyB64Url: key,
    );
  }

  /// Fetches Send metadata (`GET /v1/sends/<id>/meta`) WITHOUT consuming a view.
  static Future<SendSummary> fetchMeta(
    String shareUrl, {
    http.Client? client,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final parsed = parseShareUrl(shareUrl);
    final c = client ?? http.Client();
    try {
      final res = await c.get(parsed.metaEndpoint).timeout(timeout);
      if (res.statusCode == 404) {
        throw const LisoSdkException('send not found or expired');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw LisoSdkException('could not fetch send metadata (HTTP ${res.statusCode})');
      }
      final body = jsonDecode(res.body);
      if (body is! Map<String, Object?>) {
        throw const LisoSdkException('invalid send metadata response');
      }
      return SendSummary.fromJson(body);
    } on LisoSdkException {
      rethrow;
    } on FormatException {
      throw const LisoSdkException('invalid send metadata response');
    } finally {
      if (client == null) c.close();
    }
  }

  /// Fetches and decrypts a Send directly from its share URL (`<url>#k=<key>`), without needing
  /// an unlocked account and supporting cross-server links. The `#k=` fragment is stripped before
  /// the HTTP request is sent. Uses `POST /v1/sends/<id>/claim` with fallback to `GET /v1/sends/<id>`.
  static Future<SendPayload> fetchShareUrl(
    String shareUrl, {
    String? password,
    http.Client? client,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    await cr.ready();
    final parsed = parseShareUrl(shareUrl);
    final c = client ?? http.Client();
    try {
      var res = await c.post(parsed.claimEndpoint).timeout(timeout);
      if (res.statusCode == 404 || res.statusCode == 405) {
        res = await c.get(parsed.endpoint).timeout(timeout);
      }
      if (res.statusCode == 404) {
        throw const LisoSdkException('send not found or expired');
      }
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw LisoSdkException('could not fetch send (HTTP ${res.statusCode})');
      }
      final body = jsonDecode(res.body);
      if (body is! Map<String, Object?>) {
        throw const LisoSdkException('invalid send response');
      }
      final ct = body['ciphertext'] as String?;
      if (ct == null || ct.isEmpty) {
        throw const LisoSdkException('invalid send response');
      }
      return openPayload(ct, parsed.keyB64Url, password: password);
    } on LisoSdkException {
      rethrow;
    } on FormatException {
      throw const LisoSdkException('invalid send response');
    } finally {
      if (client == null) c.close();
    }
  }

  /// Encrypts and uploads a new Send to the sync server.
  Future<CreatedSend> create({
    required String title,
    required String text,
    String? notes,
    String? password,
    int? maxViews = 1,
    Duration ttl = const Duration(hours: 24),
  }) async {
    final sealed = sealPayload(
      SendPayload(
        title: title,
        text: text,
        notes: notes,
        createdAt: liso.clock.nowMs(),
      ),
      password: password,
      memKib: liso.config.kdf.memKib,
      iterations: liso.config.kdf.iterations,
    );
    final res = await liso.requireApi.createSend(
      ciphertext: sealed.ciphertext,
      hasPassword: password != null && password.isNotEmpty,
      maxViews: maxViews,
      ttlSeconds: ttl.inSeconds.clamp(60, 30 * 86400),
    );
    final summary = SendSummary.fromJson(res);
    final base =
        liso.config.serverUrl?.toString().replaceAll(RegExp(r'/$'), '') ??
        'https://api.lisovault.com';
    return CreatedSend(
      summary: summary,
      keyB64Url: sealed.keyB64Url,
      shareUrl: '$base/send/${summary.id}#k=${sealed.keyB64Url}',
    );
  }

  /// Lists active sends owned by this account.
  Future<List<SendSummary>> list() async {
    final raw = await liso.requireApi.listSends();
    return [for (final m in raw) SendSummary.fromJson(m)];
  }

  /// Fetches and decrypts a Send by [shareUrl] (or [id] + [keyB64Url]).
  Future<SendPayload> fetch({
    required String id,
    required String keyB64Url,
    String? password,
  }) async {
    final res = await liso.requireApi.getSend(id);
    return openPayload(
      res['ciphertext']! as String,
      keyB64Url,
      password: password,
    );
  }

  /// Revokes and deletes an active Send immediately.
  Future<void> delete(String id) => liso.requireApi.deleteSend(id);
}
