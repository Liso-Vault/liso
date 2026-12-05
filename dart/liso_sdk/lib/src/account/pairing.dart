// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../core/wire_formats.dart';
import '../liso.dart';
import '../transport/account_socket.dart';
import '../transport/api_client.dart';
import '../transport/session.dart';

/// HMAC-SHA256(key = utf8(code), msg = signingBytes("pairing_code", transcript)), the proof
/// the new device sends for the 6-digit code (contracts `pairing.ts`).
Uint8List pairingCodeMac(String code, PairingCodeTranscript transcript) =>
    cr.hmacSha256(
      cr.utf8Bytes(code),
      signingBytes(SignaturePurpose.pairingCode, transcript.toJson()),
    );

/// HMAC-SHA256(key = joinKey, msg = signingBytes("pairing_join", transcript)), the proof
/// the new device sends in approver-initiated (`offer`) pairing (SPEC §15.7).
Uint8List pairingJoinMac(Uint8List joinKey, PairingCodeTranscript transcript) =>
    cr.hmacSha256(
      joinKey,
      signingBytes(SignaturePurpose.pairingJoin, transcript.toJson()),
    );

/// A uniformly random 6-digit code.
String newPairingCode() {
  for (;;) {
    final b = cr.randomBytes(4);
    final v = ((b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3]) & 0x7fffffff;
    if (v < 2147000000) return (v % 1000000).toString().padLeft(6, '0');
  }
}

/// Encodes the QR payload (canonical JSON of [PairingQr]).
String encodePairingQr(PairingQr qr) => canonicalJson(qr.toJson());

PairingQr decodePairingQr(String text) {
  final Object? j;
  try {
    j = jsonDecode(text);
  } on FormatException {
    throw const LisoSecurityException('not a Liso pairing code');
  }
  if (j is! Map<String, Object?>) {
    throw const LisoSecurityException('not a Liso pairing code');
  }
  final PairingQr qr;
  try {
    qr = PairingQr.fromJson(j);
  } on Object {
    throw const LisoSecurityException('unsupported or malformed pairing code');
  }
  final Uint8List hash;
  try {
    hash = unb64(qr.ephPubHash);
  } on cr.LisoCryptoException {
    throw const LisoSecurityException('malformed pairing code key hash');
  }
  if (qr.kem != KemAlgorithm.xwing || hash.length != 32) {
    throw const LisoSecurityException('unsupported or malformed pairing code');
  }
  return qr;
}

/// Encodes the approver-initiated offer QR payload (canonical JSON of [PairingOfferQr]).
String encodePairingOfferQr(PairingOfferQr qr) => canonicalJson(qr.toJson());

PairingOfferQr decodePairingOfferQr(String text) {
  final Object? j;
  try {
    j = jsonDecode(text);
  } on FormatException {
    throw const LisoSecurityException('not a Liso pairing code');
  }
  if (j is! Map<String, Object?>) {
    throw const LisoSecurityException('not a Liso pairing code');
  }
  final PairingOfferQr qr;
  try {
    qr = PairingOfferQr.fromJson(j);
  } on Object {
    throw const LisoSecurityException('unsupported or malformed pairing code');
  }
  final Uint8List key;
  try {
    key = unb64(qr.joinKey);
  } on cr.LisoCryptoException {
    throw const LisoSecurityException('malformed pairing join key');
  }
  if (key.length != 32) {
    throw const LisoSecurityException('unsupported or malformed pairing code');
  }
  return qr;
}

enum PairingStatus {
  connecting,
  waitingForApprover,
  waitingForPeer,
  approverJoined,
  waitingForCode,
  waitingForConfirmation,
  codeRejected,
  verified,
  completed,
  closed,
  failed,
}

abstract class _PairingChannel {
  _PairingChannel(this.api, WebSocketConnector? connector)
    : _connect = connector ?? defaultWebSocketConnector;

  final ApiClient api;
  final WebSocketConnector _connect;
  WebSocketChannel? _ch;
  StreamSubscription<Object?>? _sub;
  final _status = StreamController<PairingStatus>.broadcast();
  PairingStatus _current = PairingStatus.connecting;
  final Completer<void> _done = Completer<void>();

  /// Attempts left after the last rejected code.
  int attemptsLeft = LisoLimits.pairingMaxAttempts;

  /// Why the server closed the session, if it did.
  PairingCloseReason? closeReason;

  Stream<PairingStatus> get statusChanges => _status.stream;
  PairingStatus get status => _current;

  /// Completes when the pairing finished; errors when it failed, expired or was cancelled.
  Future<void> get done => _done.future;

  void _set(PairingStatus s) {
    _current = s;
    if (!_status.isClosed) _status.add(s);
  }

  Future<void> _open(String pairingId, PairingClientMessage hello) async {
    final ch = _ch = _connect(api.pairingSocketUri(pairingId));
    try {
      await ch.ready;
    } on Object catch (e) {
      _fail(LisoNetworkException('pairing socket failed', e));
      return;
    }
    _sub = ch.stream.listen(
      (raw) {
        final Object? j;
        try {
          j = jsonDecode(raw is String ? raw : utf8.decode(raw! as List<int>));
        } on Object {
          return;
        }
        if (j is! Map<String, Object?>) return;
        final PairingServerMessage m;
        try {
          m = PairingServerMessage.fromJson(j);
        } on Object {
          return;
        }
        unawaited(_handle(m).catchError((Object e) => _fail(e)));
      },
      onDone: () {
        // after `closed: completed` the grant handler (new device) finishes on its own
        if (closeReason == PairingCloseReason.completed) return;
        if (!_done.isCompleted) {
          _fail(
            LisoStateException(
              'pairing closed${closeReason == null ? '' : ' (${closeReason!.wire})'}',
            ),
          );
        }
      },
      onError: (Object _) {},
    );
    _send(hello);
  }

  void _send(PairingClientMessage m) {
    try {
      _ch?.sink.add(jsonEncode(m.toJson()));
    } on Object {
      // socket closing
    }
  }

  Future<void> _handle(PairingServerMessage m);

  void _complete() {
    if (_done.isCompleted) return;
    _set(PairingStatus.completed);
    _done.complete();
    unawaited(_close());
  }

  void _fail(Object error) {
    if (_done.isCompleted) return;
    _set(PairingStatus.failed);
    _done.completeError(error);
    unawaited(_close());
  }

  Future<void> _close() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _ch?.sink.close();
    } on Object {
      // already closed
    }
    _ch = null;
    await _status.close();
  }

  /// Cancels the session for both sides.
  Future<void> cancel() async {
    _send(const PairingCancel());
    _fail(const LisoStateException('pairing cancelled'));
  }

  void _onClosed(PairingClosed m) {
    closeReason = m.reason;
    if (m.reason == PairingCloseReason.completed) return;
    _set(PairingStatus.closed);
    _fail(LisoStateException('pairing closed (${m.reason.wire})'));
  }
}

/// The new device's side of QR pairing v2 (SPEC §15.7, X-Wing): show [qr], ask the user for
/// the 6-digit code from the approving device, then [submitCode]. On success the device enrolls
/// itself with a dual-seed device key and the [Liso] instance is unlocked.
class PairingNewDeviceSession extends _PairingChannel {
  PairingNewDeviceSession._(
    super.api,
    super.connector, {
    required this.liso,
    required this.qr,
    required this.platform,
    required this.expiresAt,
    required this._ephPublic,
    required this._ephSecret,
  });

  static Future<PairingNewDeviceSession> start({
    required Liso liso,
    required ApiClient api,
    required DevicePlatform platform,
    String? deviceName,
    WebSocketConnector? connector,
  }) async {
    final eph = cr.generateXWingKeyPair();
    cr.wipe(eph.seed);
    final ephPubHash = b64(cr.sha256(eph.publicKey));
    final PairingCreateResponse res;
    try {
      res = await api.createPairing(
        PairingCreateRequest(
          kem: KemAlgorithm.xwing,
          ephPub: b64(eph.publicKey),
          platform: platform,
          deviceName: deviceName,
        ),
      );
    } on Object {
      cr.wipe(eph.secretKey);
      rethrow;
    }
    final s = PairingNewDeviceSession._(
      api,
      connector,
      liso: liso,
      qr: PairingQr(
        pairingId: res.pairingId,
        kem: KemAlgorithm.xwing,
        ephPubHash: ephPubHash,
        serverUrl: api.serverUrl.toString(),
      ),
      platform: platform,
      expiresAt: res.expiresAt,
      ephPublic: eph.publicKey,
      ephSecret: eph.secretKey,
    );
    await s._open(res.pairingId, PairingHelloNew(secret: res.secret));
    return s;
  }

  final Liso liso;
  final PairingQr qr;
  final DevicePlatform platform;
  final int expiresAt;
  final Uint8List _ephPublic;
  final Uint8List _ephSecret;
  Completer<bool>? _verdict;

  /// Text to render as the QR code.
  String get qrText => encodePairingQr(qr);

  @override
  Future<void> _handle(PairingServerMessage m) async {
    switch (m) {
      case PairingHelloOk():
        _set(PairingStatus.waitingForApprover);
      case PairingApproverJoined():
        _set(PairingStatus.approverJoined);
      case PairingCodeVerdict(:final ok, attemptsLeft: final left):
        attemptsLeft = left;
        _set(ok ? PairingStatus.verified : PairingStatus.codeRejected);
        _verdict?.complete(ok);
        _verdict = null;
      case PairingGrant(:final sealedValue):
        final PairingGrantPayload grant;
        try {
          final opened = cr.openSealedBoxPq(
            unb64(sealedValue),
            _ephPublic,
            _ephSecret,
            contextAd: pairingGrantContextAd(qr.pairingId),
          );
          try {
            grant = PairingGrantPayload.decode(
              opened,
              expectedPairingId: qr.pairingId,
            );
          } finally {
            cr.wipe(opened);
          }
        } on cr.LisoCryptoException {
          cr.wipe(_ephSecret);
          throw const LisoSecurityException('pairing grant does not open');
        }
        if (grant.pairingId != qr.pairingId) {
          grant.dispose();
          cr.wipe(_ephSecret);
          throw const LisoSecurityException('pairing grant id mismatch');
        }
        try {
          await liso.completePairing(grant);
        } finally {
          grant.dispose();
          cr.wipe(_ephSecret);
        }
        _complete();
      case PairingClosed():
        _verdict?.complete(false);
        _verdict = null;
        _onClosed(m);
      case PairingError(:final code, :final message):
        final err = LisoApiException(
          status: 0,
          code: code,
          wireCode: code.wire,
          message: message,
        );
        if (code == ErrorCode.pairingExpired ||
            code == ErrorCode.unauthorized) {
          _fail(err);
        } else {
          // e.g. `conflict` (the approver is not connected): the proof was not relayed, so
          // the pending [submitCode] fails instead of waiting forever for a verdict.
          _verdict?.completeError(err);
          _verdict = null;
        }
      default:
        break;
    }
  }

  @override
  void _fail(Object error) {
    cr.wipe(_ephSecret);
    _verdict?.completeError(error);
    _verdict = null;
    super._fail(error);
  }

  /// Sends the proof for [code]; resolves true when the approver accepted it.
  Future<bool> submitCode(String code) {
    final c = code.replaceAll(RegExp(r'\s'), '');
    final v = _verdict = Completer<bool>();
    _send(
      PairingCodeProof(
        mac: b64(
          pairingCodeMac(
            c,
            PairingCodeTranscript(
              pairingId: qr.pairingId,
              kem: KemAlgorithm.xwing,
              ephPubHash: qr.ephPubHash,
              platform: platform,
            ),
          ),
        ),
      ),
    );
    return v.future;
  }
}

/// The approving (unlocked) device's side: shows the new device's [peer] info and [code];
/// when the new device proves the code, sends the X-Wing-sealed v2 grant.
class PairingApproverSession extends _PairingChannel {
  PairingApproverSession._(
    super.api,
    super.connector, {
    required this.liso,
    required this.qr,
  }) : code = newPairingCode();

  static Future<PairingApproverSession> join({
    required Liso liso,
    required ApiClient api,
    required SessionManager session,
    required PairingQr qr,
    WebSocketConnector? connector,
  }) async {
    final Uint8List hash;
    try {
      hash = unb64(qr.ephPubHash);
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('malformed pairing code key hash');
    }
    if (qr.kem != KemAlgorithm.xwing || hash.length != 32) {
      throw const LisoSecurityException('unsupported pairing code');
    }
    final s = PairingApproverSession._(
      api,
      connector,
      liso: liso,
      qr: qr,
    );
    final token = await session.token();
    await s._open(qr.pairingId, PairingHelloApprover(token: token));
    return s;
  }

  final Liso liso;
  final PairingQr qr;

  /// The 6-digit code to show; the user types it on the new device.
  final String code;
  final Completer<PairingPeerInfo> _peer = Completer<PairingPeerInfo>();
  Uint8List? _peerEphPub;

  /// Platform, name and server-observed location of the new device (show with the warning).
  Future<PairingPeerInfo> get peer => _peer.future;

  /// Proofs this device itself rejected (crypto-spec §15.7 step 4). The server's
  /// `attempts_left` is not trusted: a hostile server could relay up to 10^6 guesses.
  int _localFailures = 0;

  /// This device's own result for each proof whose server verdict has not arrived yet.
  final List<bool> _expectedVerdicts = [];
  bool _granted = false;

  /// Cancels for both sides and fails the session with [error].
  void _abort(Object error) {
    _send(const PairingCancel());
    _fail(error);
  }

  @override
  Future<void> _handle(PairingServerMessage m) async {
    switch (m) {
      case PairingHelloOk():
        break;
      case PairingPeerInfo():
        Uint8List? ephPub;
        try {
          ephPub = unb64(m.ephPub);
        } on Object {
          ephPub = null;
        }
        final expectedHash = unb64(qr.ephPubHash);
        final matches =
            m.pairingId == qr.pairingId &&
            m.kem == KemAlgorithm.xwing &&
            ephPub != null &&
            ephPub.length == cr.xwingPublicKeyBytes &&
            cr.bytesEqual(cr.sha256(ephPub), expectedHash);
        if (!matches) {
          await cancel();
          throw const LisoSecurityException(
            'pairing peer does not match the QR code',
          );
        }
        _peerEphPub = ephPub;
        if (!_peer.isCompleted) _peer.complete(m);
        _set(PairingStatus.waitingForCode);
      case PairingCodeProof(:final mac):
        // One proof at a time; nothing after a grant or the local attempt limit.
        if (_granted || _expectedVerdicts.contains(true)) return;
        if (_localFailures >= LisoLimits.pairingMaxAttempts) return;
        final p = await peer;
        final expected = pairingCodeMac(
          code,
          PairingCodeTranscript(
            pairingId: qr.pairingId,
            kem: KemAlgorithm.xwing,
            ephPubHash: qr.ephPubHash,
            platform: p.platform,
          ),
        );
        Uint8List got;
        try {
          got = unb64(mac);
        } on Object {
          // not valid base64url: a failed attempt (crypto-spec §15.7 step 4)
          got = Uint8List(0);
        }
        final ok =
            got.length == expected.length && cr.bytesEqual(got, expected);
        _expectedVerdicts.add(ok);
        _send(PairingCodeResult(ok: ok));
        // On success the grant goes out only once the server confirms this proof (below).
        if (!ok) {
          _localFailures++;
          attemptsLeft = LisoLimits.pairingMaxAttempts - _localFailures;
          _set(PairingStatus.codeRejected);
          if (_localFailures >= LisoLimits.pairingMaxAttempts) {
            _abort(const LisoSecurityException('too many wrong pairing codes'));
          }
        }
      case PairingCodeVerdict(:final ok, attemptsLeft: final left):
        // Never authoritative: it only has to agree with this device's own comparison.
        final expectedOk = _expectedVerdicts.isEmpty
            ? null
            : _expectedVerdicts.removeAt(0);
        if (ok != expectedOk) {
          _abort(
            const LisoSecurityException(
              'server pairing verdict does not match this device',
            ),
          );
          return;
        }
        attemptsLeft = left < attemptsLeft ? left : attemptsLeft;
        if (ok) {
          _set(PairingStatus.verified);
          if (!_granted) {
            _granted = true;
            _sendGrant();
          }
        }
      case PairingClosed(:final reason):
        if (reason == PairingCloseReason.completed) {
          _complete();
        } else {
          _onClosed(m);
        }
      case PairingError(:final code, :final message):
        _fail(
          LisoApiException(
            status: 0,
            code: code,
            wireCode: code.wire,
            message: message,
          ),
        );
      default:
        break;
    }
  }

  void _sendGrant() {
    final acc = liso.account!;
    final ephPub = _peerEphPub!;
    final grant = PairingGrantPayload(
      pairingId: qr.pairingId,
      accountId: acc.accountId,
      amk: Uint8List.fromList(liso.keys.amk),
      account: acc.info,
    );
    final pt = grant.encode();
    try {
      _send(
        PairingGrant(
          sealedValue: b64(
            cr.sealBoxPq(
              pt,
              ephPub,
              contextAd: pairingGrantContextAd(qr.pairingId),
            ),
          ),
        ),
      );
    } finally {
      cr.wipe(pt);
      grant.dispose();
    }
  }
}

/// Approver-initiated (`offer`) pairing, approver side (SPEC §15.7): shows [qr] for a new
/// device to scan, verifies the joining device's `join_mac` against `join_key`, waits for the
/// user to call [approve], and sends the X-Wing-sealed v2 grant.
class PairingOfferSession extends _PairingChannel {
  PairingOfferSession._(
    super.api,
    super.connector, {
    required this.liso,
    required this.qr,
    required this.expiresAt,
    required Uint8List joinKey,
    // A private field can't be a named initializing formal.
    // ignore: prefer_initializing_formals
  }) : _joinKey = joinKey;

  static Future<PairingOfferSession> start({
    required Liso liso,
    required ApiClient api,
    required SessionManager session,
    WebSocketConnector? connector,
  }) async {
    final joinKey = cr.randomBytes(32);
    final PairingOfferResponse res;
    try {
      res = await api.offerPairing();
    } on Object {
      cr.wipe(joinKey);
      rethrow;
    }
    final qr = PairingOfferQr(
      pairingId: res.pairingId,
      joinKey: b64(joinKey),
      serverUrl: api.serverUrl.toString(),
    );
    final s = PairingOfferSession._(
      api,
      connector,
      liso: liso,
      qr: qr,
      expiresAt: res.expiresAt,
      joinKey: joinKey,
    );
    try {
      final token = await session.token();
      await s._open(res.pairingId, PairingHelloApprover(token: token));
    } on Object {
      cr.wipe(joinKey);
      rethrow;
    }
    return s;
  }

  final Liso liso;
  final PairingOfferQr qr;
  final int expiresAt;
  final Uint8List _joinKey;
  final Completer<PairingPeerInfo> _peer = Completer<PairingPeerInfo>();
  Uint8List? _peerEphPub;
  bool _approved = false;
  bool _granted = false;

  /// Text to render as the QR code.
  String get qrText => encodePairingOfferQr(qr);

  /// Platform, name and server-observed location of the joining device.
  Future<PairingPeerInfo> get peer => _peer.future;

  void _abort(Object error) {
    _send(const PairingCancel());
    _fail(error);
  }

  /// Explicitly approves the joining device after verifying its details.
  void approve() {
    if (_peerEphPub == null || _approved || _granted) return;
    _approved = true;
    _send(const PairingCodeResult(ok: true));
  }

  @override
  Future<void> _handle(PairingServerMessage m) async {
    switch (m) {
      case PairingHelloOk():
        if (_peerEphPub == null) _set(PairingStatus.waitingForPeer);
      case PairingPeerInfo():
        if (_peerEphPub != null) return;
        Uint8List? ephPub;
        Uint8List? gotMac;
        try {
          ephPub = unb64(m.ephPub);
          if (m.joinMac != null) gotMac = unb64(m.joinMac!);
        } on Object {
          ephPub = null;
          gotMac = null;
        }
        var matches = false;
        if (m.pairingId == qr.pairingId &&
            m.kem == KemAlgorithm.xwing &&
            ephPub != null &&
            ephPub.length == cr.xwingPublicKeyBytes &&
            gotMac != null &&
            gotMac.length == 32) {
          final expected = pairingJoinMac(
            _joinKey,
            PairingCodeTranscript(
              pairingId: qr.pairingId,
              kem: KemAlgorithm.xwing,
              ephPubHash: b64(cr.sha256(ephPub)),
              platform: m.platform,
            ),
          );
          matches = cr.bytesEqual(gotMac, expected);
        }
        if (!matches) {
          _abort(
            const LisoSecurityException(
              'pairing peer does not match the QR code',
            ),
          );
          return;
        }
        _peerEphPub = ephPub;
        if (!_peer.isCompleted) _peer.complete(m);
        _set(PairingStatus.waitingForConfirmation);
      case PairingCodeVerdict(:final ok):
        if (!ok || !_approved) {
          _abort(
            const LisoSecurityException(
              'server pairing verdict does not match this device',
            ),
          );
          return;
        }
        _set(PairingStatus.verified);
        if (!_granted) {
          _granted = true;
          _sendGrant();
        }
      case PairingClosed(:final reason):
        if (reason == PairingCloseReason.completed) {
          cr.wipe(_joinKey);
          _complete();
        } else {
          _onClosed(m);
        }
      case PairingError(:final code, :final message):
        _fail(
          LisoApiException(
            status: 0,
            code: code,
            wireCode: code.wire,
            message: message,
          ),
        );
      default:
        break;
    }
  }

  @override
  void _fail(Object error) {
    cr.wipe(_joinKey);
    super._fail(error);
  }

  void _sendGrant() {
    final acc = liso.account!;
    final ephPub = _peerEphPub!;
    final grant = PairingGrantPayload(
      pairingId: qr.pairingId,
      accountId: acc.accountId,
      amk: Uint8List.fromList(liso.keys.amk),
      account: acc.info,
    );
    final pt = grant.encode();
    try {
      _send(
        PairingGrant(
          sealedValue: b64(
            cr.sealBoxPq(
              pt,
              ephPub,
              contextAd: pairingGrantContextAd(qr.pairingId),
            ),
          ),
        ),
      );
    } finally {
      cr.wipe(pt);
      grant.dispose();
    }
  }
}

/// Approver-initiated (`offer`) pairing, new-device side (SPEC §15.7): scans the approver's
/// [PairingOfferQr], sends `hello_join` with its X-Wing ephemeral public key authenticated by
/// `join_mac`, and completes enrollment once the approver taps Approve.
class PairingJoinOfferSession extends _PairingChannel {
  PairingJoinOfferSession._(
    super.api,
    super.connector, {
    required this.liso,
    required this.qr,
    required this._ephPublic,
    required this._ephSecret,
  });

  static Future<PairingJoinOfferSession> join({
    required Liso liso,
    required ApiClient api,
    required PairingOfferQr qr,
    required DevicePlatform platform,
    String? deviceName,
    WebSocketConnector? connector,
  }) async {
    final Uint8List joinKey;
    try {
      joinKey = unb64(qr.joinKey);
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('malformed pairing join key');
    }
    if (joinKey.length != 32) {
      cr.wipe(joinKey);
      throw const LisoSecurityException('malformed pairing join key');
    }
    final eph = cr.generateXWingKeyPair();
    cr.wipe(eph.seed);
    final String joinMac;
    try {
      joinMac = b64(
        pairingJoinMac(
          joinKey,
          PairingCodeTranscript(
            pairingId: qr.pairingId,
            kem: KemAlgorithm.xwing,
            ephPubHash: b64(cr.sha256(eph.publicKey)),
            platform: platform,
          ),
        ),
      );
    } finally {
      cr.wipe(joinKey);
    }
    final s = PairingJoinOfferSession._(
      api,
      connector,
      liso: liso,
      qr: qr,
      ephPublic: eph.publicKey,
      ephSecret: eph.secretKey,
    );
    await s._open(
      qr.pairingId,
      PairingHelloJoin(
        kem: KemAlgorithm.xwing,
        ephPub: b64(eph.publicKey),
        platform: platform,
        deviceName: deviceName,
        joinMac: joinMac,
      ),
    );
    return s;
  }

  final Liso liso;
  final PairingOfferQr qr;
  final Uint8List _ephPublic;
  final Uint8List _ephSecret;

  @override
  Future<void> _handle(PairingServerMessage m) async {
    switch (m) {
      case PairingHelloOk():
        _set(PairingStatus.waitingForApprover);
      case PairingApproverJoined():
        _set(PairingStatus.waitingForConfirmation);
      case PairingCodeVerdict(:final ok):
        if (ok) _set(PairingStatus.verified);
      case PairingGrant(:final sealedValue):
        final PairingGrantPayload grant;
        try {
          final opened = cr.openSealedBoxPq(
            unb64(sealedValue),
            _ephPublic,
            _ephSecret,
            contextAd: pairingGrantContextAd(qr.pairingId),
          );
          try {
            grant = PairingGrantPayload.decode(
              opened,
              expectedPairingId: qr.pairingId,
            );
          } finally {
            cr.wipe(opened);
          }
        } on cr.LisoCryptoException {
          cr.wipe(_ephSecret);
          throw const LisoSecurityException('pairing grant does not open');
        }
        if (grant.pairingId != qr.pairingId) {
          grant.dispose();
          cr.wipe(_ephSecret);
          throw const LisoSecurityException('pairing grant id mismatch');
        }
        try {
          await liso.completePairing(grant);
        } finally {
          grant.dispose();
          cr.wipe(_ephSecret);
        }
        _complete();
      case PairingClosed():
        _onClosed(m);
      case PairingError(:final code, :final message):
        _fail(
          LisoApiException(
            status: 0,
            code: code,
            wireCode: code.wire,
            message: message,
          ),
        );
      default:
        break;
    }
  }

  @override
  void _fail(Object error) {
    cr.wipe(_ephSecret);
    super._fail(error);
  }
}
