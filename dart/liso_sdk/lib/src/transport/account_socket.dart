// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../core/errors.dart';
import 'api_client.dart';
import 'session.dart';

/// Opens a WebSocket. Tests and platforms with special needs pass their own.
typedef WebSocketConnector = WebSocketChannel Function(Uri uri);

WebSocketChannel defaultWebSocketConnector(Uri uri) =>
    WebSocketChannel.connect(uri);

enum AccountSocketStatus {
  disconnected,
  connecting,
  connected,

  /// Closed for good: stopped, device revoked (4001), account deleted (4004) or replaced (4409).
  closed,
}

/// The device's single account socket (PLAN §6.1, §6.3): authenticates with the first message,
/// pings, and reconnects with exponential backoff and jitter. Emits server events.
class AccountSocket {
  AccountSocket({
    required this.api,
    required this.session,
    WebSocketConnector? connector,
    this.pingInterval = const Duration(seconds: 25),
    this.minBackoff = const Duration(milliseconds: 500),
    this.maxBackoff = const Duration(seconds: 60),
    this.authTimeout = const Duration(seconds: 10),
    Random? random,
  }) : _connect = connector ?? defaultWebSocketConnector,
       _random = random ?? Random();

  final ApiClient api;
  final SessionManager session;
  final Duration pingInterval;
  final Duration minBackoff;
  final Duration maxBackoff;
  final Duration authTimeout;
  final WebSocketConnector _connect;
  final Random _random;

  final _events = StreamController<WsServerMessage>.broadcast();
  final _status = StreamController<AccountSocketStatus>.broadcast();

  AccountSocketStatus _current = AccountSocketStatus.disconnected;
  WebSocketChannel? _channel;
  StreamSubscription<Object?>? _sub;
  Timer? _ping;
  Timer? _retry;
  int _attempt = 0;
  bool _running = false;
  bool _forceToken = false;

  /// Completes on [stop] so pending connect/auth waits end at once (and their timeout timers
  /// are cancelled) instead of keeping the process alive until [authTimeout].
  Completer<void> _stopped = Completer<void>();

  /// Close code of the last socket, if any.
  int? lastCloseCode;

  Stream<WsServerMessage> get events => _events.stream;
  Stream<AccountSocketStatus> get statusChanges => _status.stream;
  AccountSocketStatus get status => _current;

  void _set(AccountSocketStatus s) {
    if (_current == s) return;
    _current = s;
    if (!_status.isClosed) _status.add(s);
  }

  void start() {
    if (_running) return;
    _running = true;
    _attempt = 0;
    if (_stopped.isCompleted) _stopped = Completer<void>();
    unawaited(_open());
  }

  Future<void> _open() async {
    if (!_running) return;
    _set(AccountSocketStatus.connecting);
    final authed = Completer<void>();
    try {
      final token = await session.token(forceRefresh: _forceToken);
      _forceToken = false;
      if (!_running) return; // stopped while fetching the token
      final ch = _connect(
        api.accountSocketUri(session.accountId, session.deviceId),
      );
      _channel = ch;
      await Future.any([ch.ready, _stopped.future]).timeout(authTimeout);
      if (await _abandoned(ch)) return;
      _sub = ch.stream.listen(
        (raw) => _onMessage(raw, authed),
        onDone: () => _onDone(ch, authed),
        onError: (Object _) {},
        cancelOnError: false,
      );
      ch.sink.add(jsonEncode(WsAuth(token: token).toJson()));
      await Future.any([authed.future, _stopped.future]).timeout(authTimeout);
      if (await _abandoned(ch)) return;
      _attempt = 0;
      _set(AccountSocketStatus.connected);
      _ping?.cancel();
      _ping = Timer.periodic(pingInterval, (_) {
        try {
          ch.sink.add(jsonEncode(const WsPing().toJson()));
        } on Object {
          // closing
        }
      });
    } on LisoDeviceRevokedException {
      _closeForGood(LisoWsClose.deviceRevoked);
      _events.add(DeviceRevokedEvent(deviceId: session.deviceId, revokedAt: 0));
    } on Object {
      if (!_running) return; // stop() already tore down
      await _teardown();
      _scheduleRetry();
    }
  }

  /// True (and [ch] closed) when [stop] ran or a newer socket replaced [ch] during an await, so
  /// a late connect never starts the ping timer or keeps the process alive.
  Future<bool> _abandoned(WebSocketChannel ch) async {
    if (_running && identical(ch, _channel)) return false;
    if (identical(ch, _channel)) await _teardown();
    try {
      await ch.sink.close().timeout(const Duration(seconds: 2));
    } on Object {
      // already gone
    }
    return true;
  }

  void _onMessage(Object? raw, Completer<void> authed) {
    final Object? json;
    try {
      json = jsonDecode(raw is String ? raw : utf8.decode(raw! as List<int>));
    } on Object {
      return;
    }
    if (json is! Map<String, Object?>) return;
    final WsServerMessage msg;
    try {
      msg = WsServerMessage.fromJson(json);
    } on Object {
      return; // unknown event type from a newer server
    }
    switch (msg) {
      case WsAuthOk():
        if (!authed.isCompleted) authed.complete();
      case WsPong():
        break;
      case WsError():
        if (!authed.isCompleted &&
            (msg.code == ErrorCode.unauthorized ||
                msg.code == ErrorCode.tokenExpired)) {
          _forceToken = true;
        }
      default:
        if (!_events.isClosed) _events.add(msg);
    }
  }

  void _onDone(WebSocketChannel ch, Completer<void> authed) {
    if (!identical(ch, _channel)) return;
    final code = ch.closeCode;
    lastCloseCode = code;
    if (!authed.isCompleted) {
      authed.completeError(
        const LisoNetworkException('socket closed before auth'),
      );
    }
    _ping?.cancel();
    _channel = null;
    if (code == LisoWsClose.deviceRevoked ||
        code == LisoWsClose.accountDeleted ||
        code == LisoWsClose.replaced) {
      _closeForGood(code!);
      return;
    }
    if (code == LisoWsClose.authFailed) _forceToken = true;
    if (_running && authed.isCompleted) {
      _set(AccountSocketStatus.disconnected);
      _scheduleRetry();
    }
  }

  void _closeForGood(int code) {
    lastCloseCode = code;
    _running = false;
    _retry?.cancel();
    _ping?.cancel();
    _set(AccountSocketStatus.closed);
  }

  /// Delay before attempt [n] (0-based): min * 2^n, capped, with ±50 % jitter.
  Duration backoffFor(int n) {
    final base = minBackoff.inMilliseconds * pow(2, min(n, 16));
    final capped = min(base.toDouble(), maxBackoff.inMilliseconds.toDouble());
    final jitter = 0.5 + _random.nextDouble();
    return Duration(milliseconds: (capped * jitter).round());
  }

  void _scheduleRetry() {
    if (!_running) return;
    _set(AccountSocketStatus.disconnected);
    _retry?.cancel();
    _retry = Timer(backoffFor(_attempt++), () => unawaited(_open()));
  }

  /// Reconnects now (for example when the app returns to the foreground).
  void reconnectNow() {
    if (!_running) return start();
    if (_current == AccountSocketStatus.connected ||
        _current == AccountSocketStatus.connecting) {
      return;
    }
    _retry?.cancel();
    _attempt = 0;
    unawaited(_open());
  }

  Future<void> _teardown() async {
    _ping?.cancel();
    final ch = _channel;
    _channel = null;
    await _sub?.cancel();
    _sub = null;
    if (ch != null) {
      try {
        await ch.sink.close().timeout(const Duration(seconds: 2));
      } on Object {
        // already gone
      }
    }
  }

  Future<void> stop() async {
    _running = false;
    if (!_stopped.isCompleted) _stopped.complete();
    _retry?.cancel();
    await _teardown();
    _set(AccountSocketStatus.closed);
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
    await _status.close();
  }
}
