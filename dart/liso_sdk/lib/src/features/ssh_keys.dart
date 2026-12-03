// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

/// OpenSSH Ed25519 key generation, PEM encoding, public key formatting and SHA-256 fingerprints.
/// Uses libsodium Ed25519 via `liso_crypto` (no custom crypto primitives).
abstract final class SshKeys {
  static const String ed25519KeyType = 'ssh-ed25519';
  static const String contractKeyType = 'ed25519';
  static const String _beginMarker = '-----BEGIN OPENSSH PRIVATE KEY-----';
  static const String _endMarker = '-----END OPENSSH PRIVATE KEY-----';
  static final Uint8List _authMagic = Uint8List.fromList([
    ...utf8.encode('openssh-key-v1'),
    0,
  ]);

  static String _sanitizeComment(String raw) =>
      raw.replaceAll(RegExp(r'[\r\n]+'), ' ').trim();

  /// Generates a fresh Ed25519 SSH keypair formatted as an OpenSSH PEM + `authorized_keys` line
  /// + `SHA256:...` fingerprint, ready to store in an `ItemFieldSshKey`.
  static SshKeyValue generateEd25519({String comment = ''}) {
    final kp = cr.generateSigningKeyPair();
    try {
      final cleanComment = _sanitizeComment(comment);
      final pubBlob = _encodeEd25519PublicBlob(kp.publicKey);
      final privPem = _encodeOpenSshEd25519Pem(
        publicKey: kp.publicKey,
        secretKey: kp.secretKey,
        comment: cleanComment,
      );
      return SshKeyValue(
        privateKey: privPem,
        publicKey: formatPublicKey(pubBlob, comment: cleanComment),
        fingerprint: sha256Fingerprint(pubBlob),
        keyType: contractKeyType,
        comment: cleanComment.isEmpty ? null : cleanComment,
      );
    } finally {
      cr.wipe(kp.seed);
      cr.wipe(kp.secretKey);
    }
  }

  /// Parses an unencrypted OpenSSH Ed25519 private key PEM and derives its public key and
  /// SHA-256 fingerprint. Throws [FormatException] for malformed, encrypted or non-Ed25519 keys.
  static SshKeyValue parseOpenSshEd25519(String pem, {String? comment}) {
    final beginIdx = pem.indexOf(_beginMarker);
    final endIdx = pem.indexOf(_endMarker);
    if (beginIdx < 0 || endIdx < 0 || endIdx <= beginIdx) {
      throw const FormatException('missing OPENSSH PRIVATE KEY markers');
    }
    final cleanPem = '${pem.substring(beginIdx, endIdx + _endMarker.length).trim()}\n';
    final b64 = pem
        .substring(beginIdx + _beginMarker.length, endIdx)
        .replaceAll(RegExp(r'\s+'), '');
    final decoded = base64.decode(b64);
    try {
      if (decoded.length < _authMagic.length ||
          !cr.bytesEqual(decoded.sublist(0, _authMagic.length), _authMagic)) {
        throw const FormatException('invalid OpenSSH key header');
      }
      final r = _WireReader(Uint8List.sublistView(decoded, _authMagic.length));
      final cipher = r.readString();
      final kdf = r.readString();
      final kdfOpts = r.readBytes();
      if (cipher != 'none' || kdf != 'none' || kdfOpts.isNotEmpty) {
        throw FormatException('encrypted OpenSSH keys are not supported ($cipher/$kdf)');
      }
      final numKeys = r.readUint32();
      if (numKeys != 1) {
        throw FormatException('OpenSSH key must contain exactly 1 key (got $numKeys)');
      }
      final pubBlobs = [for (var i = 0; i < numKeys; i++) r.readBytes()];
      final privBlock = r.readBytes();
      try {
        if (privBlock.isEmpty || privBlock.length % 8 != 0) {
          throw const FormatException('invalid OpenSSH private block alignment');
        }
        final pr = _WireReader(privBlock);
        final c1 = pr.readUint32();
        final c2 = pr.readUint32();
        if (c1 != c2) throw const FormatException('checkint mismatch');
        final keyType = pr.readString();
        if (keyType != ed25519KeyType) {
          throw FormatException('unsupported key type: $keyType');
        }
        final pub = pr.readBytes();
        final priv = pr.readBytes();
        try {
          if (pub.length != 32 || priv.length != 64) {
            throw const FormatException('invalid Ed25519 key length');
          }
          if (!cr.bytesEqual(priv.sublist(32, 64), pub)) {
            throw const FormatException('Ed25519 public/private mismatch');
          }
          // Derive public key from the 32-byte seed to reject corrupted/mismatched keypairs.
          final seed = Uint8List.fromList(priv.sublist(0, 32));
          final derived = cr.signingKeyPairFromSeed(seed);
          try {
            if (!cr.bytesEqual(derived.publicKey, pub)) {
              throw const FormatException('Ed25519 seed does not match public key');
            }
          } finally {
            cr.wipe(seed);
            cr.wipe(derived.seed);
            cr.wipe(derived.secretKey);
          }
          final embeddedComment = pr.readString();
          // Verify deterministic OpenSSH 1, 2, 3... block padding.
          var pad = 1;
          while (pr.remaining > 0) {
            if (pr.readByte() != (pad & 0xff)) {
              throw const FormatException('invalid OpenSSH private key padding');
            }
            pad++;
          }
          final pubBlob = _encodeEd25519PublicBlob(pub);
          if (pubBlobs.isNotEmpty && !cr.bytesEqual(pubBlobs.first, pubBlob)) {
            throw const FormatException('public key blob mismatch');
          }
          final effectiveComment = (comment != null && _sanitizeComment(comment).isNotEmpty)
              ? _sanitizeComment(comment)
              : _sanitizeComment(embeddedComment);
          return SshKeyValue(
            privateKey: cleanPem,
            publicKey: formatPublicKey(pubBlob, comment: effectiveComment),
            fingerprint: sha256Fingerprint(pubBlob),
            keyType: contractKeyType,
            comment: effectiveComment.isEmpty ? null : effectiveComment,
          );
        } finally {
          cr.wipe(priv);
        }
      } finally {
        cr.wipe(privBlock);
      }
    } finally {
      cr.wipe(decoded);
    }
  }

  /// Standard OpenSSH `SHA256:<unpadded-base64>` fingerprint over the wire public key blob.
  static String sha256Fingerprint(Uint8List publicKeyBlob) {
    final digest = cr.sha256(publicKeyBlob);
    final b64 = base64Encode(digest).replaceAll('=', '');
    return 'SHA256:$b64';
  }

  /// Standard `ssh-ed25519 <base64>[ <comment>]` authorized_keys line.
  static String formatPublicKey(Uint8List publicKeyBlob, {String comment = ''}) {
    final b64 = base64Encode(publicKeyBlob);
    final safeComment = _sanitizeComment(comment);
    return safeComment.isEmpty ? '$ed25519KeyType $b64' : '$ed25519KeyType $b64 $safeComment';
  }

  static Uint8List _encodeEd25519PublicBlob(Uint8List publicKey) {
    final w = _WireWriter()
      ..writeString(ed25519KeyType)
      ..writeBytes(publicKey);
    return w.toBytes();
  }

  static String _encodeOpenSshEd25519Pem({
    required Uint8List publicKey,
    required Uint8List secretKey,
    required String comment,
  }) {
    final checkBytes = cr.randomBytes(4);
    final checkInt = ByteData.sublistView(checkBytes).getUint32(0, Endian.big);
    final pubBlob = _encodeEd25519PublicBlob(publicKey);

    final priv = _WireWriter()
      ..writeUint32(checkInt)
      ..writeUint32(checkInt)
      ..writeString(ed25519KeyType)
      ..writeBytes(publicKey)
      ..writeBytes(secretKey)
      ..writeString(comment);
    // Pad to 8-byte block boundary (cipher=none block size is 8) with 1, 2, 3...
    var pad = 1;
    while (priv.length % 8 != 0) {
      priv.writeByte(pad++);
    }
    final privBytes = priv.toBytes();

    final outer = _WireWriter()
      ..writeRaw(_authMagic)
      ..writeString('none') // ciphername
      ..writeString('none') // kdfname
      ..writeBytes(Uint8List(0)) // kdfoptions
      ..writeUint32(1) // number of keys
      ..writeBytes(pubBlob)
      ..writeBytes(privBytes);
    final raw = outer.toBytes();
    try {
      final b64 = base64Encode(raw);
      final lines = <String>[_beginMarker];
      for (var i = 0; i < b64.length; i += 70) {
        lines.add(b64.substring(i, i + 70 > b64.length ? b64.length : i + 70));
      }
      lines.add(_endMarker);
      return '${lines.join('\n')}\n';
    } finally {
      cr.wipe(privBytes);
      cr.wipe(raw);
    }
  }
}

class _WireWriter {
  final BytesBuilder _buf = BytesBuilder(copy: false);
  int get length => _buf.length;

  void writeByte(int v) => _buf.addByte(v & 0xff);
  void writeRaw(Uint8List b) => _buf.add(b);

  void writeUint32(int v) {
    final b = Uint8List(4);
    ByteData.sublistView(b).setUint32(0, v, Endian.big);
    _buf.add(b);
  }

  void writeBytes(Uint8List b) {
    writeUint32(b.length);
    _buf.add(b);
  }

  void writeString(String s) => writeBytes(Uint8List.fromList(utf8.encode(s)));
  Uint8List toBytes() => _buf.toBytes();
}

class _WireReader {
  _WireReader(this._data);
  final Uint8List _data;
  int _off = 0;
  int get remaining => _data.length - _off;

  int readByte() {
    if (remaining < 1) throw const FormatException('unexpected EOF');
    return _data[_off++];
  }

  int readUint32() {
    if (remaining < 4) throw const FormatException('unexpected EOF');
    final v = ByteData.sublistView(_data, _off, _off + 4).getUint32(0, Endian.big);
    _off += 4;
    return v;
  }

  Uint8List readBytes() {
    final len = readUint32();
    if (len > remaining) throw const FormatException('length past EOF');
    final out = Uint8List.fromList(_data.sublist(_off, _off + len));
    _off += len;
    return out;
  }

  String readString() => utf8.decode(readBytes());
}
