// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import 'api_client.dart';

/// Holds the 5-minute access token and renews it by hybrid-signing a fresh challenge with the
/// device's Ed25519 + ML-DSA-65 keys (SPEC §10.3, PLAN §5.2: no refresh tokens). Concurrent
/// callers share one renewal.
class SessionManager {
  SessionManager({
    required this.api,
    required this.accountId,
    required this.deviceId,
    required this._deviceSecretKey,
    required this._pqDeviceSecretKey,
    this._pqDevicePublicKey,
    this.clock = const SystemClock(),
    this.renewMargin = const Duration(seconds: 30),
  }) {
    api.tokenProvider = token;
  }

  final ApiClient api;
  final String accountId;
  final String deviceId;
  final Clock clock;
  final Duration renewMargin;
  final Uint8List _deviceSecretKey;
  final Uint8List _pqDeviceSecretKey;
  final Uint8List? _pqDevicePublicKey;

  String? _token;
  int _expiresAt = 0;
  Future<String>? _inFlight;
  bool _disposed = false;

  /// Called when the server says this device was revoked.
  void Function()? onRevoked;

  /// Seeds the cache with a token from registration or enrollment.
  void adopt(SessionResponse s) {
    _token = s.accessToken;
    _expiresAt = s.expiresAt;
  }

  int get expiresAt => _expiresAt;

  Future<String> token({bool forceRefresh = false}) {
    if (_disposed) throw const LisoLockedException('session closed');
    final t = _token;
    if (!forceRefresh &&
        t != null &&
        _expiresAt - renewMargin.inMilliseconds > clock.nowMs()) {
      return Future.value(t);
    }
    return _inFlight ??= _renew().whenComplete(() => _inFlight = null);
  }

  Future<String> _renew() async {
    final ch = await api.challenge();
    final statement = AuthStatement(
      challenge: ch.challenge,
      accountId: accountId,
      deviceId: deviceId,
    );
    final msg = signingBytes(SignaturePurpose.auth, statement.toJson());
    final sig = cr.signDetached(msg, _deviceSecretKey);
    final pqSig = cr.mldsa65Sign(
      msg,
      _pqDeviceSecretKey,
      publicKey: _pqDevicePublicKey,
    );
    try {
      final s = await api.session(
        SessionRequest(
          accountId: accountId,
          deviceId: deviceId,
          challenge: ch.challenge,
          signature: b64(sig),
          pqSignature: b64(pqSig),
        ),
      );
      adopt(s);
      return s.accessToken;
    } on LisoApiException catch (e) {
      if (e.code == ErrorCode.deviceRevoked) {
        onRevoked?.call();
        throw const LisoDeviceRevokedException();
      }
      rethrow;
    }
  }

  /// Hybrid-signs an agent approval answer (SPEC §15.11, purpose `agent_approval`) with this
  /// device's keys. Throws `invalid_argument` for a statement that breaks a rule.
  cr.HybridSignature signAgentApprovalAnswer(
    cr.AgentApprovalAnswerStatement statement,
  ) {
    if (_disposed) throw const LisoLockedException('session closed');
    return cr.signAgentApprovalAnswer(
      statement,
      _deviceSecretKey,
      _pqDeviceSecretKey,
      pqPublicKey: _pqDevicePublicKey,
    );
  }

  void dispose() {
    _disposed = true;
    _token = null;
    cr.wipe(_deviceSecretKey);
    cr.wipe(_pqDeviceSecretKey);
    if (api.tokenProvider == token) api.tokenProvider = null;
  }
}
