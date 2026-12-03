// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'support.dart';

/// Builds a standard unencrypted OpenSSH `openssh-key-v1` Ed25519 PEM string for testing.
String _buildOpenSshEd25519Pem(
  cr.SigningKeyPair kp, {
  String comment = 'test@host',
  String cipherName = 'none',
  String kdfName = 'none',
  String keyType = 'ssh-ed25519',
  int check1 = 0x11223344,
  int? check2,
}) {
  final pubBlob = encodeSshEd25519PublicKey(kp.publicKey);
  final privBuf = SshWireWriter()
    ..writeUint32(check1)
    ..writeUint32(check2 ?? check1)
    ..writeString(keyType)
    ..writeBytes(kp.publicKey)
    ..writeBytes(kp.secretKey)
    ..writeString(comment);

  final privUnpadded = privBuf.toBytes();
  final padLen = (8 - (privUnpadded.length % 8)) % 8;
  final privBlock = Uint8List(privUnpadded.length + padLen);
  privBlock.setRange(0, privUnpadded.length, privUnpadded);
  for (var i = 0; i < padLen; i++) {
    privBlock[privUnpadded.length + i] = i + 1;
  }

  final outer = SshWireWriter()
    ..writeString(cipherName)
    ..writeString(kdfName)
    ..writeBytes(Uint8List(0)) // kdfoptions
    ..writeUint32(1) // nkeys
    ..writeBytes(pubBlob)
    ..writeBytes(privBlock);

  final raw = Uint8List.fromList([
    ...utf8.encode('openssh-key-v1'),
    0,
    ...outer.toBytes(),
  ]);
  final b64 = base64Encode(raw);
  final lines = <String>[
    '-----BEGIN OPENSSH PRIVATE KEY-----',
    for (var i = 0; i < b64.length; i += 70)
      b64.substring(i, i + 70 > b64.length ? b64.length : i + 70),
    '-----END OPENSSH PRIVATE KEY-----',
  ];
  return '${lines.join('\n')}\n';
}

String _toHex(Uint8List bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Minimal async framed reader for a connected ssh-agent [Socket].
class _AgentClient {
  _AgentClient(this._socket) {
    _sub = _socket.listen(
      (chunk) {
        final next = Uint8List(_buf.length + chunk.length);
        next.setRange(0, _buf.length, _buf);
        next.setRange(_buf.length, next.length, chunk);
        _buf = next;
        _drain();
      },
      onError: (Object e, StackTrace st) {
        for (final w in _waiters) {
          if (!w.isCompleted) w.completeError(e, st);
        }
        _waiters.clear();
      },
      onDone: () {
        for (final w in _waiters) {
          if (!w.isCompleted) w.completeError(StateError('socket closed early'));
        }
        _waiters.clear();
      },
    );
  }

  final Socket _socket;
  late final StreamSubscription<Uint8List> _sub;
  Uint8List _buf = Uint8List(0);
  final List<Completer<({int type, Uint8List payload})>> _waiters = [];

  void _drain() {
    while (_waiters.isNotEmpty && _buf.length >= 4) {
      final len = ByteData.sublistView(_buf, 0, 4).getUint32(0, Endian.big);
      if (_buf.length < 4 + len) return;
      final type = _buf[4];
      final payload = Uint8List.fromList(_buf.sublist(5, 4 + len));
      _buf = _buf.length == 4 + len
          ? Uint8List(0)
          : Uint8List.fromList(_buf.sublist(4 + len));
      _waiters.removeAt(0).complete((type: type, payload: payload));
    }
  }

  Future<({int type, Uint8List payload})> send(int type, [Uint8List? payload]) {
    final c = Completer<({int type, Uint8List payload})>();
    _waiters.add(c);
    _socket.add(encodeSshAgentFrame(type, payload));
    return c.future.timeout(const Duration(seconds: 5));
  }

  Future<void> close() async {
    await _sub.cancel();
    _socket.destroy();
  }
}

Future<void> _waitForSocket(String path) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (DateTime.now().isBefore(deadline)) {
    if (FileSystemEntity.typeSync(path, followLinks: false) ==
        FileSystemEntityType.unixDomainSock) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw TimeoutException('socket never appeared at $path');
}

void main() {
  setUpAll(() async {
    await cr.ready();
  });

  group('OpenSSH Ed25519 parsing & wire encoding', () {
    test('parses unencrypted openssh-key-v1 Ed25519 PEM and encodes wire blobs', () {
      final kp = cr.generateSigningKeyPair();
      final pem = _buildOpenSshEd25519Pem(kp, comment: 'embedded@comment');

      final keyWithOverride = parseOpenSshEd25519PrivateKey(pem, comment: 'Prod Server');
      addTearDown(keyWithOverride.dispose);

      expect(keyWithOverride.comment, 'Prod Server');
      expect(keyWithOverride.publicKey, kp.publicKey);
      expect(keyWithOverride.publicKeyBlob, encodeSshEd25519PublicKey(kp.publicKey));

      // Verify wire format of ssh-ed25519 public key blob.
      final r = SshWireReader(keyWithOverride.publicKeyBlob);
      expect(r.readString(), 'ssh-ed25519');
      expect(r.readBytes(), kp.publicKey);
      expect(r.remaining, 0);

      // Verify fallback to embedded comment when no override given.
      final keyWithEmbedded = parseOpenSshEd25519PrivateKey(pem);
      addTearDown(keyWithEmbedded.dispose);
      expect(keyWithEmbedded.comment, 'embedded@comment');

      // Verify signing & signature wire encoding.
      final msg = Uint8List.fromList(utf8.encode('ssh-auth-challenge-payload'));
      final sig = keyWithOverride.sign(msg);
      expect(sig.length, 64);
      expect(cr.verifyDetached(sig, msg, kp.publicKey), isTrue);

      final sigBlob = encodeSshEd25519Signature(sig);
      final sr = SshWireReader(sigBlob);
      expect(sr.readString(), 'ssh-ed25519');
      expect(sr.readBytes(), sig);
      expect(sr.remaining, 0);
    });

    test('parses raw 32-byte and 64-byte hex and base64 Ed25519 seeds', () {
      final kp = cr.generateSigningKeyPair();
      final inputs = [
        _toHex(kp.seed),
        _toHex(kp.secretKey).toUpperCase(),
        base64Encode(kp.seed),
        base64Encode(kp.secretKey),
        base64UrlEncode(kp.seed).replaceAll('=', ''),
      ];
      for (final raw in inputs) {
        final key = parseEd25519PrivateKey(raw, comment: 'Raw Key');
        expect(key.publicKey, kp.publicKey);
        expect(key.comment, 'Raw Key');
        final data = Uint8List.fromList([1, 2, 3, 4]);
        expect(cr.verifyDetached(key.sign(data), data, kp.publicKey), isTrue);
        key.dispose();
        expect(key.isDisposed, isTrue);
        expect(() => key.sign(data), throwsStateError);
      }
    });

    test('rejects encrypted, non-Ed25519, or corrupted OpenSSH PEM keys', () {
      final kp = cr.generateSigningKeyPair();
      expect(
        () => parseOpenSshEd25519PrivateKey(
          _buildOpenSshEd25519Pem(kp, cipherName: 'aes256-ctr', kdfName: 'bcrypt'),
        ),
        throwsFormatException,
      );
      expect(
        () => parseOpenSshEd25519PrivateKey(
          _buildOpenSshEd25519Pem(kp, keyType: 'ssh-rsa'),
        ),
        throwsFormatException,
      );
      expect(
        () => parseOpenSshEd25519PrivateKey(
          _buildOpenSshEd25519Pem(kp, check1: 1, check2: 2),
        ),
        throwsFormatException,
      );
      expect(tryParseEd25519PrivateKey('not a valid key'), isNull);
    });
  });

  group('SshAgentServer over Unix domain socket', () {
    late Directory tmpDir;
    late String sockPath;
    late cr.SigningKeyPair kp1;
    late cr.SigningKeyPair kp2;
    late SshAgentServer server;

    setUp(() async {
      tmpDir = await Directory.systemTemp.createTemp('liso-ssh-agent-');
      sockPath = p.join(tmpDir.path, 'agent.sock');
      kp1 = cr.generateSigningKeyPair();
      kp2 = cr.generateSigningKeyPair();
      final k1 = parseOpenSshEd25519PrivateKey(_buildOpenSshEd25519Pem(kp1), comment: 'GitHub Deploy');
      final k2 = parseEd25519PrivateKey(_toHex(kp2.seed), comment: 'Prod Bastion');
      server = SshAgentServer([k1, k2]);
      await server.bind(sockPath);
    });

    tearDown(() async {
      await server.close();
      if (tmpDir.existsSync()) {
        await tmpDir.delete(recursive: true);
      }
    });

    test('sets 0600 permissions, lists identities, signs and verifies with libsodium', () async {
      // Verify 0600 permissions on POSIX.
      final stat = FileStat.statSync(sockPath);
      expect(stat.mode & 0x1ff, 0x180);

      final socket = await Socket.connect(
        InternetAddress(sockPath, type: InternetAddressType.unix),
        0,
      );
      final client = _AgentClient(socket);
      addTearDown(client.close);

      // 1. SSH_AGENTC_REQUEST_IDENTITIES (11) -> SSH_AGENT_IDENTITIES_ANSWER (12)
      final idResp = await client.send(sshAgentcRequestIdentities);
      expect(idResp.type, sshAgentIdentitiesAnswer);

      final ir = SshWireReader(idResp.payload);
      expect(ir.readUint32(), 2);
      final blob1 = ir.readBytes();
      final comment1 = ir.readString();
      final blob2 = ir.readBytes();
      final comment2 = ir.readString();
      expect(ir.remaining, 0);

      expect(blob1, encodeSshEd25519PublicKey(kp1.publicKey));
      expect(comment1, 'GitHub Deploy');
      expect(blob2, encodeSshEd25519PublicKey(kp2.publicKey));
      expect(comment2, 'Prod Bastion');

      // 2. SSH_AGENTC_SIGN_REQUEST (13) -> SSH_AGENT_SIGN_RESPONSE (14)
      final dataToSign = Uint8List.fromList(utf8.encode('session-id-and-ssh-userauth-request'));
      final signReq = SshWireWriter()
        ..writeBytes(blob1)
        ..writeBytes(dataToSign)
        ..writeUint32(0); // flags

      final signResp = await client.send(sshAgentcSignRequest, signReq.toBytes());
      expect(signResp.type, sshAgentSignResponse);

      final sr = SshWireReader(signResp.payload);
      final sigBlob = sr.readBytes();
      expect(sr.remaining, 0);

      final inner = SshWireReader(sigBlob);
      expect(inner.readString(), 'ssh-ed25519');
      final sig64 = inner.readBytes();
      expect(inner.remaining, 0);
      expect(sig64.length, 64);

      // Verify Ed25519 signature with libsodium!
      expect(cr.verifyDetached(sig64, dataToSign, kp1.publicKey), isTrue);
      expect(cr.verifyDetached(sig64, dataToSign, kp2.publicKey), isFalse);

      // 3. Unknown key returns SSH_AGENT_FAILURE (5)
      final unknownKp = cr.generateSigningKeyPair();
      final badSignReq = SshWireWriter()
        ..writeBytes(encodeSshEd25519PublicKey(unknownKp.publicKey))
        ..writeBytes(dataToSign)
        ..writeUint32(0);
      final badKeyResp = await client.send(sshAgentcSignRequest, badSignReq.toBytes());
      expect(badKeyResp.type, sshAgentFailure);
      expect(badKeyResp.payload, isEmpty);

      // 4. Unknown message type returns SSH_AGENT_FAILURE (5)
      final unknownMsgResp = await client.send(99, Uint8List.fromList([1, 2, 3]));
      expect(unknownMsgResp.type, sshAgentFailure);
      expect(unknownMsgResp.payload, isEmpty);
    });

    test('handles fragmented frames and cleans up socket on close', () async {
      final socket = await Socket.connect(
        InternetAddress(sockPath, type: InternetAddressType.unix),
        0,
      );
      final client = _AgentClient(socket);

      // Send SSH_AGENTC_REQUEST_IDENTITIES 1 byte at a time.
      final frame = encodeSshAgentFrame(sshAgentcRequestIdentities);
      final replyFuture = Completer<({int type, Uint8List payload})>();
      client._waiters.add(replyFuture);
      for (final b in frame) {
        socket.add([b]);
        await socket.flush();
      }
      final resp = await replyFuture.future.timeout(const Duration(seconds: 5));
      expect(resp.type, sshAgentIdentitiesAnswer);
      await client.close();

      await server.close();
      expect(
        FileSystemEntity.typeSync(sockPath, followLinks: false),
        FileSystemEntityType.notFound,
      );
    });
  }, skip: Platform.isWindows ? 'Unix domain sockets require POSIX' : false);

  group('liso ssh-agent CLI command', () {
    test('loads ssh_key items from unlocked vault, prints SSH_AUTH_SOCK, signs, and cleans up', () async {
      final home = await CliHome.create();
      final tmpSockDir = await Directory.systemTemp.createTemp('liso-cli-ssh-');
      addTearDown(() async {
        await home.dispose();
        if (tmpSockDir.existsSync()) await tmpSockDir.delete(recursive: true);
      });

      await home.init();
      final kp = cr.generateSigningKeyPair();
      final pem = _buildOpenSshEd25519Pem(kp, comment: 'ignored-in-favor-of-title');

      // Seed an ItemFieldSshKey item directly into the vault via Liso SDK.
      final paths = CliPaths(home.dir);
      final keyStore = CliKeyStore(paths.deviceKeys, sessionKey: decodeSessionKey(home.session));
      final liso = await Liso.open(LisoConfig(
        store: SqliteLocalStore(paths.database),
        keyStore: keyStore,
        platform: DevicePlatform.cli,
        deviceName: 'test',
        kdf: LisoKdfConfig.testing,
        connectSocket: false,
      ));
      await liso.unlockWithBiometric();
      final now = DateTime.now().millisecondsSinceEpoch;
      await liso.engine.put(
        liso.personalVaultId,
        ItemRecord(
          schema: LisoRecordSchemas.item,
          id: newUuidV7(),
          template: const ItemTemplateRef(
            packId: 'dev.liso.core-vault',
            templateId: 'liso.ssh-key',
            templateVersion: 1,
          ),
          title: 'Work Laptop Ed25519',
          fields: [
            ItemFieldSshKey(
              id: 'private_key',
              label: 'Private key',
              sensitive: true,
              value: SshKeyValue(
                privateKey: pem,
                publicKey: 'ssh-ed25519 ${base64Encode(encodeSshEd25519PublicKey(kp.publicKey))}',
                fingerprint: 'SHA256:test',
                keyType: 'ed25519',
                comment: 'work@laptop',
              ),
            ),
          ],
          urls: const [],
          appIds: const [],
          tags: const [],
          folderId: null,
          favorite: false,
          protected: false,
          trashedAt: null,
          notes: '',
          attachments: const [],
          passwordHistory: const [],
          createdAt: now,
          updatedAt: now,
        ),
      );
      await liso.close();

      final sockPath = p.join(tmpSockDir.path, 'liso.sock');
      final stop = Completer<void>();
      final runFuture = home.run(
        ['ssh-agent', '--socket', sockPath],
        overrides: CliOverrides(kdf: LisoKdfConfig.testing, serveUntil: stop.future),
      );

      await _waitForSocket(sockPath);

      final socket = await Socket.connect(
        InternetAddress(sockPath, type: InternetAddressType.unix),
        0,
      );
      final client = _AgentClient(socket);
      try {
        final idResp = await client.send(sshAgentcRequestIdentities);
        expect(idResp.type, sshAgentIdentitiesAnswer);
        final ir = SshWireReader(idResp.payload);
        expect(ir.readUint32(), 1);
        final keyBlob = ir.readBytes();
        final comment = ir.readString();
        expect(keyBlob, encodeSshEd25519PublicKey(kp.publicKey));
        expect(comment, 'Work Laptop Ed25519');

        final payload = Uint8List.fromList(utf8.encode('git-commit-or-ssh-handshake'));
        final signReq = SshWireWriter()
          ..writeBytes(keyBlob)
          ..writeBytes(payload)
          ..writeUint32(0);
        final signResp = await client.send(sshAgentcSignRequest, signReq.toBytes());
        expect(signResp.type, sshAgentSignResponse);
        final sr = SshWireReader(signResp.payload);
        final inner = SshWireReader(sr.readBytes());
        expect(inner.readString(), 'ssh-ed25519');
        final sig64 = inner.readBytes();
        expect(cr.verifyDetached(sig64, payload, kp.publicKey), isTrue);
      } finally {
        await client.close();
        stop.complete();
      }

      final res = await runFuture;
      expect(res.code, 0, reason: res.toString());
      expect(res.out.trim(), 'SSH_AUTH_SOCK=$sockPath; export SSH_AUTH_SOCK;');
      expect(
        FileSystemEntity.typeSync(sockPath, followLinks: false),
        FileSystemEntityType.notFound,
      );
    });

    test('supports --json output', () async {
      final home = await CliHome.create();
      final tmpSockDir = await Directory.systemTemp.createTemp('liso-cli-ssh-json-');
      addTearDown(() async {
        await home.dispose();
        if (tmpSockDir.existsSync()) await tmpSockDir.delete(recursive: true);
      });

      await home.init();
      final sockPath = p.join(tmpSockDir.path, 'agent.sock');
      final stop = Completer<void>();
      final runFuture = home.run(
        ['--json', 'ssh-agent', '--socket', sockPath],
        overrides: CliOverrides(kdf: LisoKdfConfig.testing, serveUntil: stop.future),
      );

      await _waitForSocket(sockPath);
      stop.complete();

      final res = await runFuture;
      expect(res.code, 0, reason: res.toString());
      expect(res.map['socket'], sockPath);
      expect(res.map['keys'], 0);
      expect((res.map['env']! as Map)['SSH_AUTH_SOCK'], sockPath);
    });
  }, skip: Platform.isWindows ? 'Unix domain sockets require POSIX' : false);
}
