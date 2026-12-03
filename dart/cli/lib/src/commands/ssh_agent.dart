// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path/path.dart' as p;

import '../command.dart';
import '../config.dart';
import '../items_view.dart';
import '../output.dart';
import 'mcp.dart';
import 'mcp_setup.dart' show shellQuote;

// ---------------------------------------------------------------- protocol constants

/// OpenSSH `ssh-agent` protocol message types (draft-miller-ssh-agent).
const int sshAgentFailure = 5;
const int sshAgentSuccess = 6;
const int sshAgentcRequestIdentities = 11;
const int sshAgentIdentitiesAnswer = 12;
const int sshAgentcSignRequest = 13;
const int sshAgentSignResponse = 14;

/// Maximum accepted ssh-agent frame size (256 KiB, matching OpenSSH).
const int sshAgentMaxMessageLength = 256 * 1024;

const String _ed25519KeyType = 'ssh-ed25519';
const String _openSshBeginMarker = '-----BEGIN OPENSSH PRIVATE KEY-----';
const String _openSshEndMarker = '-----END OPENSSH PRIVATE KEY-----';
final Uint8List _openSshAuthMagic = Uint8List.fromList([...utf8.encode('openssh-key-v1'), 0]);

// ---------------------------------------------------------------- wire codec

/// Big-endian SSH wire format writer (RFC 4251 §5).
class SshWireWriter {
  final BytesBuilder _buf = BytesBuilder(copy: false);

  void writeByte(int value) {
    _buf.addByte(value & 0xff);
  }

  void writeUint32(int value) {
    final b = Uint8List(4);
    ByteData.sublistView(b).setUint32(0, value, Endian.big);
    _buf.add(b);
  }

  void writeBytes(Uint8List data) {
    writeUint32(data.length);
    _buf.add(data);
  }

  void writeString(String value) {
    writeBytes(Uint8List.fromList(utf8.encode(value)));
  }

  Uint8List toBytes() => _buf.toBytes();
}

/// Big-endian SSH wire format reader (RFC 4251 §5).
class SshWireReader {
  SshWireReader(this._data);

  final Uint8List _data;
  int _offset = 0;

  int get remaining => _data.length - _offset;

  int readByte() {
    if (remaining < 1) throw const FormatException('unexpected end of SSH wire data');
    return _data[_offset++];
  }

  int readUint32() {
    if (remaining < 4) throw const FormatException('unexpected end of SSH wire data');
    final v = ByteData.sublistView(_data, _offset, _offset + 4).getUint32(0, Endian.big);
    _offset += 4;
    return v;
  }

  Uint8List readBytes() {
    final len = readUint32();
    if (len > remaining) throw const FormatException('SSH string length exceeds remaining bytes');
    final out = Uint8List.fromList(_data.sublist(_offset, _offset + len));
    _offset += len;
    return out;
  }

  String readString() => utf8.decode(readBytes());
}

/// Encodes a framed ssh-agent message: `uint32(1 + payload.length) || byte(type) || payload`.
Uint8List encodeSshAgentFrame(int messageType, [Uint8List? payload]) {
  final bodyLen = 1 + (payload?.length ?? 0);
  final out = Uint8List(4 + bodyLen);
  ByteData.sublistView(out, 0, 4).setUint32(0, bodyLen, Endian.big);
  out[4] = messageType & 0xff;
  if (payload != null && payload.isNotEmpty) {
    out.setRange(5, 5 + payload.length, payload);
  }
  return out;
}

/// Encodes an `ssh-ed25519` public key wire blob: `string "ssh-ed25519" || string pubkey32`.
Uint8List encodeSshEd25519PublicKey(Uint8List publicKey) {
  if (publicKey.length != 32) {
    throw ArgumentError.value(publicKey.length, 'publicKey.length', 'expected 32-byte Ed25519 public key');
  }
  final w = SshWireWriter()
    ..writeString(_ed25519KeyType)
    ..writeBytes(publicKey);
  return w.toBytes();
}

/// Encodes an `ssh-ed25519` signature wire blob: `string "ssh-ed25519" || string sig64`.
Uint8List encodeSshEd25519Signature(Uint8List signature) {
  if (signature.length != 64) {
    throw ArgumentError.value(signature.length, 'signature.length', 'expected 64-byte Ed25519 signature');
  }
  final w = SshWireWriter()
    ..writeString(_ed25519KeyType)
    ..writeBytes(signature);
  return w.toBytes();
}

// ---------------------------------------------------------------- key model & parsing

/// An Ed25519 key loaded into the SSH agent. Call [dispose] to wipe secret key material.
class SshAgentKey {
  SshAgentKey._(
    this._secretKey, {
    required this.publicKey,
    required this.comment,
  }) : publicKeyBlob = encodeSshEd25519PublicKey(publicKey);

  /// Builds an [SshAgentKey] from a 32-byte Ed25519 seed or 64-byte libsodium secret key (`seed || pubkey`).
  factory SshAgentKey.fromRawBytes(Uint8List bytes, {String comment = ''}) {
    if (bytes.length == 32) {
      final kp = cr.signingKeyPairFromSeed(bytes);
      cr.wipe(kp.seed);
      return SshAgentKey._(kp.secretKey, publicKey: kp.publicKey, comment: comment);
    }
    if (bytes.length == 64) {
      final seed = Uint8List.fromList(bytes.sublist(0, 32));
      final expectedPub = bytes.sublist(32, 64);
      try {
        final kp = cr.signingKeyPairFromSeed(seed);
        cr.wipe(kp.seed);
        if (!_bytesEqual(kp.publicKey, expectedPub)) {
          cr.wipe(kp.secretKey);
          throw const FormatException('Ed25519 public key does not match seed');
        }
        return SshAgentKey._(kp.secretKey, publicKey: kp.publicKey, comment: comment);
      } finally {
        cr.wipe(seed);
      }
    }
    throw FormatException('expected 32-byte seed or 64-byte Ed25519 secret key, got ${bytes.length} bytes');
  }

  /// 32-byte Ed25519 public key.
  final Uint8List publicKey;

  /// Standard `ssh-ed25519` wire-encoded public key blob.
  final Uint8List publicKeyBlob;

  /// Human-readable comment (vault item title).
  final String comment;

  final Uint8List _secretKey;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// Produces a 64-byte detached Ed25519 signature over [data] using libsodium.
  Uint8List sign(Uint8List data) {
    if (_disposed) throw StateError('SshAgentKey has been disposed');
    return cr.signDetached(data, _secretKey);
  }

  /// Zeroes the in-memory private key buffer.
  void dispose() {
    if (_disposed) return;
    cr.wipe(_secretKey);
    _disposed = true;
  }

  @override
  String toString() => 'SshAgentKey(comment: $comment)';
}

/// Parses an unencrypted OpenSSH private key PEM (`openssh-key-v1\0`) containing an Ed25519 key.
///
/// Throws [FormatException] if the PEM is malformed, encrypted, or not an `ssh-ed25519` key.
SshAgentKey parseOpenSshEd25519PrivateKey(String pem, {String comment = ''}) {
  final beginIdx = pem.indexOf(_openSshBeginMarker);
  final endIdx = pem.indexOf(_openSshEndMarker);
  if (beginIdx < 0 || endIdx < 0 || endIdx <= beginIdx) {
    throw const FormatException('missing OPENSSH PRIVATE KEY PEM markers');
  }
  final b64 = pem
      .substring(beginIdx + _openSshBeginMarker.length, endIdx)
      .replaceAll(RegExp(r'\s+'), '');
  final decoded = base64.decode(b64);
  try {
    if (decoded.length < _openSshAuthMagic.length ||
        !_bytesEqual(decoded.sublist(0, _openSshAuthMagic.length), _openSshAuthMagic)) {
      throw const FormatException('invalid OpenSSH key magic (expected openssh-key-v1)');
    }
    final r = SshWireReader(Uint8List.sublistView(decoded, _openSshAuthMagic.length));
    final cipherName = r.readString();
    final kdfName = r.readString();
    final kdfOptions = r.readBytes();
    if (cipherName != 'none' || kdfName != 'none' || kdfOptions.isNotEmpty) {
      throw FormatException('encrypted OpenSSH private keys are not supported (cipher=$cipherName, kdf=$kdfName)');
    }
    final numKeys = r.readUint32();
    if (numKeys < 1) throw const FormatException('OpenSSH key file contains no keys');
    final pubBlobs = <Uint8List>[];
    for (var i = 0; i < numKeys; i++) {
      pubBlobs.add(r.readBytes());
    }
    final privateBlock = r.readBytes();
    try {
      final pr = SshWireReader(privateBlock);
      final check1 = pr.readUint32();
      final check2 = pr.readUint32();
      if (check1 != check2) {
        throw const FormatException('OpenSSH private key checkint mismatch');
      }
      final keyType = pr.readString();
      if (keyType != _ed25519KeyType) {
        throw FormatException('unsupported OpenSSH key type: $keyType');
      }
      final pub = pr.readBytes();
      final priv = pr.readBytes();
      try {
        if (pub.length != 32 || priv.length != 64) {
          throw const FormatException('invalid Ed25519 key length in OpenSSH private key');
        }
        if (!_bytesEqual(priv.sublist(32, 64), pub)) {
          throw const FormatException('OpenSSH Ed25519 public/private key mismatch');
        }
        final seed = Uint8List.fromList(priv.sublist(0, 32));
        final derived = cr.signingKeyPairFromSeed(seed);
        try {
          if (!_bytesEqual(derived.publicKey, pub)) {
            throw const FormatException('OpenSSH Ed25519 seed does not match public key');
          }
        } finally {
          cr.wipe(seed);
          cr.wipe(derived.seed);
          cr.wipe(derived.secretKey);
        }
        final keyComment = pr.readString();
        // Verify deterministic 1..N padding.
        var pad = 1;
        while (pr.remaining > 0) {
          if (pr.readByte() != (pad & 0xff)) {
            throw const FormatException('invalid OpenSSH private key padding');
          }
          pad++;
        }
        final key = SshAgentKey.fromRawBytes(priv, comment: comment.isNotEmpty ? comment : keyComment);
        if (pubBlobs.isNotEmpty && !_bytesEqual(pubBlobs.first, key.publicKeyBlob)) {
          key.dispose();
          throw const FormatException('OpenSSH public key blob mismatch');
        }
        return key;
      } finally {
        cr.wipe(priv);
      }
    } finally {
      cr.wipe(privateBlock);
    }
  } finally {
    cr.wipe(decoded);
  }
}

/// Parses an Ed25519 private key from OpenSSH PEM, 32/64-byte hex, or 32/64-byte base64.
///
/// Throws [FormatException] if [raw] is not a supported Ed25519 private key representation.
SshAgentKey parseEd25519PrivateKey(String raw, {String comment = ''}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) throw const FormatException('empty private key');
  if (trimmed.contains(_openSshBeginMarker)) {
    return parseOpenSshEd25519PrivateKey(trimmed, comment: comment);
  }
  final hexBytes = _tryDecodeHex(trimmed);
  if (hexBytes != null && (hexBytes.length == 32 || hexBytes.length == 64)) {
    try {
      return SshAgentKey.fromRawBytes(hexBytes, comment: comment);
    } finally {
      cr.wipe(hexBytes);
    }
  }
  final b64Bytes = _tryDecodeBase64(trimmed);
  if (b64Bytes != null && (b64Bytes.length == 32 || b64Bytes.length == 64)) {
    try {
      return SshAgentKey.fromRawBytes(b64Bytes, comment: comment);
    } finally {
      cr.wipe(b64Bytes);
    }
  }
  throw const FormatException('unrecognized Ed25519 private key format');
}

/// Like [parseEd25519PrivateKey], returning `null` for unsupported or invalid key formats.
SshAgentKey? tryParseEd25519PrivateKey(String raw, {String comment = ''}) {
  try {
    return parseEd25519PrivateKey(raw, comment: comment);
  } on FormatException {
    return null;
  }
}

Uint8List? _tryDecodeHex(String s) {
  final clean = s.replaceAll(RegExp(r'\s+'), '');
  if (clean.length != 64 && clean.length != 128) return null;
  if (!RegExp(r'^[0-9a-fA-F]+$').hasMatch(clean)) return null;
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

Uint8List? _tryDecodeBase64(String s) {
  final clean = s.replaceAll(RegExp(r'\s+'), '');
  if (clean.isEmpty) return null;
  final normalized = clean.replaceAll('-', '+').replaceAll('_', '/');
  final pad = (4 - normalized.length % 4) % 4;
  try {
    return Uint8List.fromList(base64.decode(normalized + '=' * pad));
  } on FormatException {
    return null;
  }
}

bool _bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

// ---------------------------------------------------------------- vault extraction

/// Loads all Ed25519 SSH keys from non-trashed items in an unlocked [Liso] vault.
///
/// The caller owns the returned [SshAgentKey] instances and must [SshAgentKey.dispose] them.
List<SshAgentKey> loadSshAgentKeys(Liso l, {String? vault}) {
  final vaultId = vault == null ? null : resolveVault(l, vault);
  final items = l.items.list(vaultId: vaultId, trashed: false);
  final keys = <SshAgentKey>[];
  final seen = <String>{};

  void addIfNew(SshAgentKey? key) {
    if (key == null) return;
    final fp = base64Encode(key.publicKeyBlob);
    if (seen.add(fp)) {
      keys.add(key);
    } else {
      key.dispose();
    }
  }

  for (final vi in items) {
    final item = vi.item;
    final comment = item.title;
    final isSshTemplate = item.template.templateId == 'liso.ssh-key' ||
        item.template.templateId == 'liso.dev.ssh-deploy-key';

    for (final f in item.fields) {
      if (f is ItemFieldSshKey) {
        final v = f.value;
        if (v == null || v.privateKey.trim().isEmpty) continue;
        addIfNew(tryParseEd25519PrivateKey(v.privateKey, comment: comment));
      } else if (f.id == 'private_key' || f.id == 'ssh_key') {
        final v = fieldValue(f);
        if (v is String && v.trim().isNotEmpty) {
          if (v.contains(_openSshBeginMarker) || isSshTemplate) {
            addIfNew(tryParseEd25519PrivateKey(v, comment: comment));
          }
        }
      }
    }
  }
  return keys;
}

// ---------------------------------------------------------------- ssh-agent server

/// OpenSSH-compatible `ssh-agent` server listening on a Unix domain socket.
class SshAgentServer {
  SshAgentServer(List<SshAgentKey> keys) : _keys = List<SshAgentKey>.of(keys);

  final List<SshAgentKey> _keys;
  final Set<Socket> _clients = {};
  ServerSocket? _server;
  String? _socketPath;
  bool _closed = false;

  /// Bound Unix domain socket path, or `null` if not bound.
  String? get socketPath => _socketPath;

  /// Number of Ed25519 identities loaded into the agent.
  int get keyCount => _keys.length;

  /// Handles a single decoded ssh-agent request and returns the framed response bytes.
  Uint8List handleMessage(int messageType, Uint8List payload) {
    if (_closed) return encodeSshAgentFrame(sshAgentFailure);
    switch (messageType) {
      case sshAgentcRequestIdentities:
        final w = SshWireWriter()..writeUint32(_keys.length);
        for (final k in _keys) {
          w
            ..writeBytes(k.publicKeyBlob)
            ..writeString(k.comment);
        }
        return encodeSshAgentFrame(sshAgentIdentitiesAnswer, w.toBytes());

      case sshAgentcSignRequest:
        try {
          final r = SshWireReader(payload);
          final keyBlob = r.readBytes();
          final data = r.readBytes();
          r.readUint32(); // flags (Ed25519 does not use RSA SHA-2 flags)
          final key = _findKey(keyBlob);
          if (key == null) return encodeSshAgentFrame(sshAgentFailure);
          final sig = key.sign(data);
          final sigBlob = encodeSshEd25519Signature(sig);
          final w = SshWireWriter()..writeBytes(sigBlob);
          return encodeSshAgentFrame(sshAgentSignResponse, w.toBytes());
        } on FormatException {
          return encodeSshAgentFrame(sshAgentFailure);
        } on Object {
          return encodeSshAgentFrame(sshAgentFailure);
        }

      default:
        return encodeSshAgentFrame(sshAgentFailure);
    }
  }

  SshAgentKey? _findKey(Uint8List keyBlob) {
    for (final k in _keys) {
      if (_bytesEqual(k.publicKeyBlob, keyBlob)) return k;
    }
    return null;
  }

  /// Binds the server to a Unix domain socket at [path] with `0600` permissions.
  Future<void> bind(String path) async {
    if (_closed) throw StateError('SshAgentServer is closed');
    if (_server != null) throw StateError('SshAgentServer is already bound');

    final parent = Directory(p.dirname(path));
    if (!parent.existsSync()) parent.createSync(recursive: true);

    final existingType = FileSystemEntity.typeSync(path, followLinks: false);
    if (existingType == FileSystemEntityType.unixDomainSock) {
      File(path).deleteSync();
    } else if (existingType != FileSystemEntityType.notFound) {
      throw CliException(ExitCodes.error, 'socket path already exists and is not a socket: $path');
    }

    final addr = InternetAddress(path, type: InternetAddressType.unix);
    final srv = await ServerSocket.bind(addr, 0);
    _server = srv;
    _socketPath = path;
    restrictPermissions(path);
    srv.listen(_handleClient, onError: (_) {});
  }

  void _handleClient(Socket socket) {
    if (_closed) {
      socket.destroy();
      return;
    }
    _clients.add(socket);
    var buffer = Uint8List(0);

    void cleanup() {
      _clients.remove(socket);
    }

    socket.listen(
      (chunk) {
        if (_closed) {
          socket.destroy();
          return;
        }
        final combined = Uint8List(buffer.length + chunk.length);
        combined.setRange(0, buffer.length, buffer);
        combined.setRange(buffer.length, combined.length, chunk);
        buffer = combined;

        while (buffer.length >= 4) {
          final frameLen = ByteData.sublistView(buffer, 0, 4).getUint32(0, Endian.big);
          if (frameLen == 0 || frameLen > sshAgentMaxMessageLength) {
            try {
              socket.add(encodeSshAgentFrame(sshAgentFailure));
            } on Object {
              // ignore write error on closing socket
            }
            socket.destroy();
            return;
          }
          if (buffer.length < 4 + frameLen) break;
          final msgType = buffer[4];
          final payload = Uint8List.sublistView(buffer, 5, 4 + frameLen);
          final response = handleMessage(msgType, payload);
          buffer = buffer.length == 4 + frameLen
              ? Uint8List(0)
              : Uint8List.fromList(buffer.sublist(4 + frameLen));
          try {
            socket.add(response);
          } on Object {
            socket.destroy();
            return;
          }
        }
      },
      onError: (_) => cleanup(),
      onDone: cleanup,
      cancelOnError: true,
    );
  }

  /// Stops listening, disconnects clients, wipes all private key material, and removes the socket file.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;

    for (final c in _clients.toList()) {
      try {
        c.destroy();
      } on Object {
        // best effort
      }
    }
    _clients.clear();

    final srv = _server;
    _server = null;
    if (srv != null) {
      try {
        await srv.close();
      } on Object {
        // best effort
      }
    }

    for (final k in _keys) {
      k.dispose();
    }
    _keys.clear();

    final path = _socketPath;
    _socketPath = null;
    if (path != null) {
      try {
        if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound) {
          File(path).deleteSync();
        }
      } on Object {
        // best effort
      }
    }
  }
}

// ---------------------------------------------------------------- CLI command

/// `liso ssh-agent`: serves Ed25519 SSH keys from the unlocked vault over a Unix domain socket.
class SshAgentCommand extends LisoCommand {
  SshAgentCommand() {
    argParser
      ..addOption(
        'socket',
        abbr: 's',
        help: 'Unix domain socket path (default: <config-dir>/run/ssh-agent.sock).',
        valueHelp: 'PATH',
      )
      ..addOption(
        'vault',
        help: 'Only serve SSH keys from this vault (id or name).',
      );
  }

  @override
  String get name => 'ssh-agent';

  @override
  String get description =>
      'Run an OpenSSH-compatible ssh-agent serving Ed25519 keys from the unlocked vault.';

  @override
  String get invocation => 'liso ssh-agent [--socket <path>] [--vault <id|name>]';

  String _defaultSocketPath() {
    final candidate = p.join(ctx.paths.runDir, 'ssh-agent.sock');
    // POSIX sun_path is 104 bytes on macOS and 108 on Linux; fall back to temp dir if too long.
    if (utf8.encode(candidate).length <= 100) {
      final runDir = Directory(ctx.paths.runDir);
      if (!runDir.existsSync()) runDir.createSync(recursive: true);
      restrictPermissions(ctx.paths.runDir, directory: true);
      return candidate;
    }
    return p.join(Directory.systemTemp.path, 'liso-ssh-agent-$pid.sock');
  }

  @override
  Future<int> run() async {
    if (Platform.isWindows) {
      throw const CliException(
        ExitCodes.error,
        'liso ssh-agent is only supported on POSIX systems with Unix domain sockets',
      );
    }

    final l = await ctx.unlocked();
    final keys = loadSshAgentKeys(l, vault: opt('vault'));
    final socketPath = opt('socket') ?? _defaultSocketPath();
    final server = SshAgentServer(keys);

    try {
      try {
        await server.bind(socketPath);
      } on SocketException catch (e) {
        throw CliException(
          ExitCodes.error,
          'could not bind ssh-agent socket at $socketPath (${e.osError?.message ?? e.message})',
        );
      }

      out.result(
        {
          'socket': socketPath,
          'keys': server.keyCount,
          'env': {'SSH_AUTH_SOCK': socketPath},
        },
        () {
          final formatted = _needsShellQuoting(socketPath) ? shellQuote(socketPath) : socketPath;
          ctx.io.out.writeln('SSH_AUTH_SOCK=$formatted; export SSH_AUTH_SOCK;');
        },
        rawValue: socketPath,
      );
      out.note(
        'liso ssh-agent: serving ${server.keyCount} Ed25519 key(s) on $socketPath. Ctrl+C stops it.',
      );

      await McpCommand.untilStopped(ctx.overrides.serveUntil);
      return 0;
    } finally {
      await server.close();
    }
  }
}

bool _needsShellQuoting(String path) => !RegExp(r'^[A-Za-z0-9_./:@+-]+$').hasMatch(path);
