// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:liso_contracts/liso_contracts.dart';

import '../core/errors.dart';

/// Version sent in `X-Liso-Client-Version` unless the app passes its own.
const String lisoSdkVersion = '2.1.0';

/// Supplies a bearer token; [forceRefresh] asks for a new one (after a 401).
typedef TokenProvider = Future<String> Function({bool forceRefresh});

/// HTTP client for every endpoint of protocol v1 (`packages/contracts` `LisoEndpoints`).
///
/// Every request carries `X-Liso-Client-Version`. Errors become [LisoApiException] (typed by
/// `ErrorCode`), [LisoClientOutdatedException] (426) or [LisoNetworkException]. Bearer calls
/// get their token from [tokenProvider] and retry once with a fresh token on 401.
class ApiClient {
  ApiClient({
    required Uri serverUrl,
    http.Client? httpClient,
    this.clientVersion = lisoSdkVersion,
    this.timeout = const Duration(seconds: 30),
    this.tokenProvider,
  }) : serverUrl = _normalize(serverUrl),
       _http = httpClient ?? http.Client(),
       _ownsHttp = httpClient == null;

  final Uri serverUrl;
  final String clientVersion;
  final Duration timeout;
  final http.Client _http;
  final bool _ownsHttp;
  TokenProvider? tokenProvider;

  /// The last `X-Liso-Min-Client-Version` the server sent.
  String? minClientVersion;

  static Uri _normalize(Uri u) {
    var s = u.toString();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return Uri.parse(s);
  }

  /// Lowercase origin with no trailing slash (crypto-spec §10.2 `server_origin`).
  String get serverOrigin => serverUrl.origin.toLowerCase();

  void close() {
    if (_ownsHttp) _http.close();
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final base = serverUrl.toString();
    final u = Uri.parse('$base$path');
    return query == null || query.isEmpty
        ? u
        : u.replace(queryParameters: query);
  }

  Uri socketUri(String path, [Map<String, String>? query]) {
    final u = _uri(path, query);
    return u.replace(scheme: u.scheme == 'https' ? 'wss' : 'ws');
  }

  Uri accountSocketUri(String accountId, String deviceId) => socketUri(
    LisoEndpoints.accountSocket,
    {'account_id': accountId, 'device_id': deviceId},
  );

  Uri pairingSocketUri(String pairingId) =>
      socketUri(LisoEndpoints.pairingSocket(pairingId));

  // ------------------------------------------------------------------ transport

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, String>? query,
    Object? json,
    Uint8List? bytes,
    Map<String, String>? headers,
    bool auth = false,
    Set<int> accept = const {},
    bool retried = false,
    Duration? requestTimeout,
  }) async {
    final t = requestTimeout ?? timeout;
    final h = <String, String>{
      LisoHeaders.clientVersion: clientVersion,
      ...?headers,
    };
    if (auth) {
      final tp = tokenProvider;
      if (tp == null) throw const LisoLockedException('not signed in');
      h['Authorization'] = 'Bearer ${await tp(forceRefresh: retried)}';
    }
    final req = http.Request(method, _uri(path, query))..headers.addAll(h);
    if (json != null) {
      req.headers['Content-Type'] = 'application/json';
      req.bodyBytes = utf8.encode(jsonEncode(json));
    } else if (bytes != null) {
      req.headers['Content-Type'] = 'application/octet-stream';
      req.bodyBytes = bytes;
    }
    http.Response res;
    try {
      res = await http.Response.fromStream(await _http.send(req).timeout(t))
          .timeout(t);
    } on TimeoutException catch (e) {
      throw LisoNetworkException('request timed out', e);
    } on http.ClientException catch (e) {
      throw LisoNetworkException('network error: ${e.message}', e);
    } on Exception catch (e) {
      throw LisoNetworkException('network error', e);
    }
    final min = res.headers[LisoHeaders.minClientVersion.toLowerCase()];
    if (min != null) minClientVersion = min;
    if (res.statusCode >= 200 && res.statusCode < 300) return res;
    // An accepted status (409 mutation results) still fails when the body is an error, such as
    // `account_moved` from a server that froze the account.
    if (accept.contains(res.statusCode) && !_isErrorBody(res)) return res;
    final err = _error(res);
    if (auth &&
        !retried &&
        res.statusCode == 401 &&
        (err.code == ErrorCode.tokenExpired ||
            err.code == ErrorCode.unauthorized)) {
      return _send(
        method,
        path,
        query: query,
        json: json,
        bytes: bytes,
        headers: headers,
        auth: auth,
        accept: accept,
        retried: true,
        requestTimeout: requestTimeout,
      );
    }
    throw err;
  }

  static bool _isErrorBody(http.Response res) {
    try {
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      return body is Map<String, Object?> && body['error'] is Map;
    } on Object {
      return false;
    }
  }

  LisoApiException _error(http.Response res) {
    var wire = 'internal';
    var message = 'HTTP ${res.statusCode}';
    Object? details;
    try {
      final body = jsonDecode(utf8.decode(res.bodyBytes));
      if (body is Map<String, Object?> && body['error'] is Map) {
        final e = body['error']! as Map<String, Object?>;
        wire = e['code'] as String? ?? wire;
        message = e['message'] as String? ?? message;
        details = e['details'];
      }
    } on Object {
      // not JSON
    }
    if (res.statusCode == 426 || wire == 'client_outdated') {
      return LisoClientOutdatedException(
        message: message,
        minClientVersion: minClientVersion,
      );
    }
    ErrorCode? code;
    try {
      code = ErrorCode.fromJson(wire);
    } on FormatException {
      code = null;
    }
    return LisoApiException(
      status: res.statusCode,
      code: code,
      wireCode: wire,
      message: message,
      details: details,
    );
  }

  static Map<String, Object?> _json(http.Response r) {
    final v = jsonDecode(utf8.decode(r.bodyBytes));
    if (v is! Map<String, Object?>) {
      throw const LisoSdkException('server sent a non-object JSON body');
    }
    return v;
  }

  Future<Map<String, Object?>> _getJson(
    String path, {
    Map<String, String>? query,
    bool auth = true,
  }) async => _json(await _send('GET', path, query: query, auth: auth));

  Future<Map<String, Object?>> _postJson(
    String path,
    Object body, {
    bool auth = true,
    String method = 'POST',
    Set<int> accept = const {},
  }) async =>
      _json(await _send(method, path, json: body, auth: auth, accept: accept));

  // ------------------------------------------------------------------ deployment extensions

  /// Authenticated JSON request to a deployment-specific endpoint outside the open protocol
  /// (for example a hosted service's own billing routes). [path] must be absolute (`/...`)
  /// and is resolved against [serverUrl]; errors map like any other call.
  Future<Map<String, Object?>> extensionJson(
    String method,
    String path, {
    Object? body,
  }) async {
    if (!path.startsWith('/') || path.startsWith('//') || path.contains('..')) {
      throw ArgumentError.value(
        path,
        'path',
        'must be an absolute path on this server',
      );
    }
    final m = method.toUpperCase();
    if (m == 'GET') return _getJson(path);
    return _postJson(path, body ?? const <String, Object?>{}, method: m);
  }

  // ------------------------------------------------------------------ meta + auth

  Future<MetaResponse> meta() async =>
      MetaResponse.fromJson(await _getJson(LisoEndpoints.meta, auth: false));

  Future<AuthChallengeResponse> challenge() async =>
      AuthChallengeResponse.fromJson(
        await _postJson(
          LisoEndpoints.authChallenge,
          const <String, Object?>{},
          auth: false,
        ),
      );

  Future<SessionResponse> session(SessionRequest req) async =>
      SessionResponse.fromJson(
        await _postJson(LisoEndpoints.authSession, req.toJson(), auth: false),
      );

  Future<RecoveryLoginResponse> recoveryLogin(RecoveryLoginRequest req) async =>
      RecoveryLoginResponse.fromJson(
        await _postJson(LisoEndpoints.authRecovery, req.toJson(), auth: false),
      );

  Future<RegisterResponse> register(RegisterRequest req) async =>
      RegisterResponse.fromJson(
        await _postJson(LisoEndpoints.register, req.toJson(), auth: false),
      );

  Future<DeviceEnrollResponse> enrollDevice(DeviceEnrollRequest req) async =>
      DeviceEnrollResponse.fromJson(
        await _postJson(LisoEndpoints.deviceEnroll, req.toJson(), auth: false),
      );

  // ------------------------------------------------------------------ account

  Future<AccountInfo> account() async =>
      AccountInfo.fromJson(await _getJson(LisoEndpoints.account));

  Future<AccountInfo> updateBundle(BundleUpdateRequest req) async =>
      AccountInfo.fromJson(
        await _postJson(
          LisoEndpoints.accountBundleUpdate,
          req.toJson(),
          method: 'PUT',
        ),
      );

  Future<AccountDeleteResponse> deleteAccount(AccountDeleteRequest req) async =>
      AccountDeleteResponse.fromJson(
        await _postJson(
          LisoEndpoints.accountDelete,
          req.toJson(),
          method: 'DELETE',
        ),
      );

  /// Records that this account moved to another server (crypto-spec §15.10). The server
  /// then refuses new writes and keeps the notice after the account is deleted.
  Future<AccountMovedResponse> accountMoved(AccountMovedRequest req) async =>
      AccountMovedResponse.fromJson(
        await _postJson(LisoEndpoints.accountMoved, req.toJson()),
      );

  /// The moved notice this server holds for the account, if any.
  Future<AccountMovedResponse> getAccountMoved() async =>
      AccountMovedResponse.fromJson(
        await _getJson(LisoEndpoints.accountMovedGet),
      );

  Future<List<VaultInvite>> invites() async =>
      InviteListResponse.fromJson(await _getJson(LisoEndpoints.accountInvites))
          .invites;

  Future<AccountLookupResponse> lookup({
    String? lisoId,
    String? accountId,
  }) async => AccountLookupResponse.fromJson(
    await _getJson(
      LisoEndpoints.accountLookup,
      query: {'liso_id': ?lisoId, 'account_id': ?accountId},
    ),
  );

  Future<RegistrationInviteResponse> createRegistrationInvite({
    int? expiresInSeconds,
  }) async => RegistrationInviteResponse.fromJson(
    await _postJson(
      LisoEndpoints.registrationInviteCreate,
      RegistrationInviteCreateRequest(expiresInSeconds: expiresInSeconds)
          .toJson(),
    ),
  );

  // ------------------------------------------------------------------ devices

  Future<List<DeviceInfo>> devices() async =>
      DeviceListResponse.fromJson(await _getJson(LisoEndpoints.deviceList))
          .devices;

  Future<DeviceInfo> revokeDevice(String deviceId) async =>
      DeviceResponse.fromJson(
        await _postJson(
          LisoEndpoints.deviceRevoke(deviceId),
          const <String, Object?>{},
        ),
      ).device;

  // ------------------------------------------------------------------ vaults

  Future<VaultDetail> createVault(VaultCreateRequest req) async =>
      VaultDetail.fromJson(
        await _postJson(LisoEndpoints.vaultCreate, req.toJson()),
      );

  Future<List<VaultSummary>> vaults() async =>
      VaultListResponse.fromJson(await _getJson(LisoEndpoints.vaultList))
          .vaults;

  Future<VaultDetail> vault(String vaultId) async =>
      VaultDetail.fromJson(await _getJson(LisoEndpoints.vaultGet(vaultId)));

  Future<void> deleteVault(String vaultId) async =>
      _send('DELETE', LisoEndpoints.vaultDelete(vaultId), auth: true);

  Future<VaultMembersResponse> members(String vaultId) async =>
      VaultMembersResponse.fromJson(
        await _getJson(LisoEndpoints.vaultMembers(vaultId)),
      );

  Future<VaultMembersResponse> invite(
    String vaultId,
    VaultInviteRequest req,
  ) async => VaultMembersResponse.fromJson(
    await _postJson(LisoEndpoints.vaultInvite(vaultId), req.toJson()),
  );

  Future<VaultDetail> acceptInvite(String vaultId) async =>
      VaultDetail.fromJson(
        await _postJson(
          LisoEndpoints.vaultInviteAccept(vaultId),
          const <String, Object?>{},
        ),
      );

  Future<void> declineInvite(String vaultId) async => _postJson(
    LisoEndpoints.vaultInviteDecline(vaultId),
    const <String, Object?>{},
  );

  Future<VaultMembersResponse> removeMember(
    String vaultId,
    String accountId,
    KeyRotation rotation,
  ) async => VaultMembersResponse.fromJson(
    await _postJson(
      LisoEndpoints.vaultMemberRemove(vaultId, accountId),
      MemberRemoveRequest(rotation: rotation).toJson(),
    ),
  );

  Future<VaultMembersResponse> setRole(
    String vaultId,
    String accountId,
    VaultRole role,
  ) async => VaultMembersResponse.fromJson(
    await _postJson(
      LisoEndpoints.vaultMemberRole(vaultId, accountId),
      MemberRoleRequest(role: role).toJson(),
    ),
  );

  Future<void> leaveVault(String vaultId) async =>
      _postJson(LisoEndpoints.vaultLeave(vaultId), const <String, Object?>{});

  Future<VaultMembersResponse> rotateVault(
    String vaultId,
    KeyRotation rotation,
  ) async => VaultMembersResponse.fromJson(
    await _postJson(
      LisoEndpoints.vaultRotate(vaultId),
      VaultRotateRequest(rotation: rotation).toJson(),
    ),
  );

  /// Returns the batch result for HTTP 200 (all applied) and 409 (some conflicted or rejected).
  Future<MutationBatchResponse> mutate(
    String vaultId,
    List<Mutation> mutations,
  ) async => MutationBatchResponse.fromJson(
    await _postJson(
      LisoEndpoints.vaultMutations(vaultId),
      MutationBatchRequest(mutations: mutations).toJson(),
      accept: const {409},
    ),
  );

  Future<ChangesResponse> changes(
    String vaultId, {
    required int since,
    int limit = LisoLimits.changesPageSize,
  }) async => ChangesResponse.fromJson(
    await _getJson(
      LisoEndpoints.vaultChanges(vaultId),
      query: {'since': '$since', 'limit': '$limit'},
    ),
  );

  Future<VaultRecord> record(String vaultId, String recordId) async =>
      RecordResponse.fromJson(
        await _getJson(LisoEndpoints.recordGet(vaultId, recordId)),
      ).record;

  Future<List<RecordRevision>> revisions(
    String vaultId,
    String recordId,
  ) async => RevisionListResponse.fromJson(
    await _getJson(LisoEndpoints.recordRevisions(vaultId, recordId)),
  ).revisions;

  // ------------------------------------------------------------------ emergency access

  /// Grants where this account is the grantor (with the stored key refs).
  Future<List<EmergencyGrant>> emergencyContacts() async =>
      EmergencyGrantListResponse.fromJson(
        await _getJson(LisoEndpoints.emergencyContacts),
      ).grants;

  Future<EmergencyGrant> emergencyInvite(EmergencyInviteRequest req) async =>
      EmergencyGrantResponse.fromJson(
        await _postJson(LisoEndpoints.emergencyInvite, req.toJson()),
      ).grant;

  Future<EmergencyGrant> emergencyConfirm(
    String grantId,
    List<EmergencyKeyEntry> keys,
  ) async => EmergencyGrantResponse.fromJson(
    await _postJson(
      LisoEndpoints.emergencyConfirm(grantId),
      EmergencyKeysRequest(keys: keys).toJson(),
    ),
  ).grant;

  Future<EmergencyGrant> emergencyKeys(
    String grantId,
    List<EmergencyKeyEntry> keys,
  ) async => EmergencyGrantResponse.fromJson(
    await _postJson(
      LisoEndpoints.emergencyKeys(grantId),
      EmergencyKeysRequest(keys: keys).toJson(),
    ),
  ).grant;

  Future<EmergencyGrant> emergencyWait(String grantId, int waitDays) async =>
      EmergencyGrantResponse.fromJson(
        await _postJson(
          LisoEndpoints.emergencyWait(grantId),
          EmergencyWaitRequest(waitDays: waitDays).toJson(),
        ),
      ).grant;

  Future<EmergencyGrant> emergencyApprove(String grantId) async =>
      EmergencyGrantResponse.fromJson(
        await _postJson(
          LisoEndpoints.emergencyApprove(grantId),
          const <String, Object?>{},
        ),
      ).grant;

  Future<EmergencyGrant> emergencyReject(String grantId) async =>
      EmergencyGrantResponse.fromJson(
        await _postJson(
          LisoEndpoints.emergencyReject(grantId),
          const <String, Object?>{},
        ),
      ).grant;

  Future<void> emergencyRevoke(String grantId) async =>
      _send('DELETE', LisoEndpoints.emergencyRevoke(grantId), auth: true);

  /// Grants where this account is the trusted contact.
  Future<List<EmergencyGrant>> emergencyGranted() async =>
      EmergencyGrantListResponse.fromJson(
        await _getJson(LisoEndpoints.emergencyGranted),
      ).grants;

  Future<EmergencyGrant> emergencyAccept(String grantId) async =>
      EmergencyGrantResponse.fromJson(
        await _postJson(
          LisoEndpoints.emergencyAccept(grantId),
          const <String, Object?>{},
        ),
      ).grant;

  Future<EmergencyGrant> emergencyRequest(String grantId) async =>
      EmergencyGrantResponse.fromJson(
        await _postJson(
          LisoEndpoints.emergencyRequest(grantId),
          const <String, Object?>{},
        ),
      ).grant;

  Future<void> emergencyLeave(String grantId) async =>
      _send('DELETE', LisoEndpoints.emergencyLeave(grantId), auth: true);

  /// The grantor's vaults with released key entries; `forbidden` until access is granted.
  Future<EmergencyVaultListResponse> emergencyVaults(String grantId) async =>
      EmergencyVaultListResponse.fromJson(
        await _getJson(LisoEndpoints.emergencyVaults(grantId)),
      );

  Future<ChangesResponse> emergencyChanges(
    String grantId,
    String vaultId, {
    required int since,
    int limit = LisoLimits.changesPageSize,
  }) async => ChangesResponse.fromJson(
    await _getJson(
      LisoEndpoints.emergencyChanges(grantId, vaultId),
      query: {'since': '$since', 'limit': '$limit'},
    ),
  );

  // ------------------------------------------------------------------ files

  Future<FileInfo> createFile(String vaultId, String fileId, int size) async =>
      FileResponse.fromJson(
        await _postJson(
          LisoEndpoints.fileCreate(vaultId),
          FileCreateRequest(fileId: fileId, size: size).toJson(),
        ),
      ).file;

  Future<FilePartResponse> uploadPart(
    String vaultId,
    String fileId,
    int partNumber,
    Uint8List bytes,
  ) async => FilePartResponse.fromJson(
    _json(
      await _send(
        'PUT',
        LisoEndpoints.filePartUpload(vaultId, fileId, '$partNumber'),
        bytes: bytes,
        auth: true,
      ),
    ),
  );

  Future<FileInfo> completeFile(String vaultId, String fileId) async =>
      FileResponse.fromJson(
        await _postJson(
          LisoEndpoints.fileComplete(vaultId, fileId),
          const <String, Object?>{},
        ),
      ).file;

  Future<FileInfo> fileInfo(String vaultId, String fileId) async =>
      FileResponse.fromJson(
        await _getJson(LisoEndpoints.fileInfo(vaultId, fileId)),
      ).file;

  /// Downloads the stored (encrypted) bytes, optionally a byte range `[start, endInclusive]`.
  Future<Uint8List> downloadFile(
    String vaultId,
    String fileId, {
    int? start,
    int? endInclusive,
  }) async {
    final headers = <String, String>{};
    if (start != null) {
      headers['Range'] = 'bytes=$start-${endInclusive ?? ''}';
    }
    final r = await _send(
      'GET',
      LisoEndpoints.fileDownload(vaultId, fileId),
      headers: headers,
      auth: true,
    );
    return r.bodyBytes;
  }

  Future<void> deleteFile(String vaultId, String fileId) async =>
      _send('DELETE', LisoEndpoints.fileDelete(vaultId, fileId), auth: true);

  // ------------------------------------------------------------------ sends

  Future<Map<String, Object?>> createSend({
    required String ciphertext,
    bool hasPassword = false,
    int? maxViews,
    int ttlSeconds = 86400,
  }) => _postJson('/v1/sends', {
    'ciphertext': ciphertext,
    'has_password': hasPassword,
    'max_views': ?maxViews,
    'ttl_seconds': ttlSeconds,
  });

  Future<List<Map<String, Object?>>> listSends() async {
    final res = await _getJson('/v1/sends');
    final list = res['sends'] as List<Object?>? ?? const [];
    return [for (final x in list) Map<String, Object?>.from(x! as Map)];
  }

  Future<Map<String, Object?>> getSend(String id) =>
      _getJson('/v1/sends/${Uri.encodeComponent(id)}', auth: false);

  Future<void> deleteSend(String id) async =>
      _send('DELETE', '/v1/sends/${Uri.encodeComponent(id)}', auth: true);

  // ------------------------------------------------------------------ pairing

  Future<PairingCreateResponse> createPairing(PairingCreateRequest req) async =>
      PairingCreateResponse.fromJson(
        await _postJson(LisoEndpoints.pairingCreate, req.toJson(), auth: false),
      );

  Future<PairingOfferResponse> offerPairing() async =>
      PairingOfferResponse.fromJson(
        await _postJson(LisoEndpoints.pairingOffer, const <String, Object?>{}),
      );

  // ------------------------------------------------------------------ agent approvals (SPEC §15.11)

  /// `POST /v1/approvals`: relays an encrypted approval request to the account's devices.
  Future<ApprovalInfo> createApproval(ApprovalCreateRequest req) async =>
      ApprovalResponse.fromJson(
        await _postJson(LisoEndpoints.approvalCreate, req.toJson()),
      ).approval;

  /// `GET /v1/approvals?state=pending`: the account's pending, unexpired requests (approver
  /// devices only; CLI devices get 403).
  Future<List<ApprovalInfo>> pendingApprovals() async =>
      ApprovalListResponse.fromJson(
        await _getJson(LisoEndpoints.approvalList, query: {'state': 'pending'}),
      ).approvals;

  /// `GET /v1/approvals/:id`: the ciphertext (while pending) and the state.
  Future<ApprovalInfo> approval(String approvalId) async =>
      ApprovalResponse.fromJson(
        await _getJson(LisoEndpoints.approvalGet(approvalId)),
      ).approval;

  /// `POST /v1/approvals/:id/answer`: a signed answer from an approver device. The first valid
  /// answer wins; later ones get 409 `conflict`.
  Future<ApprovalInfo> answerApproval(
    String approvalId,
    ApprovalAnswerRequest req,
  ) async => ApprovalResponse.fromJson(
    await _postJson(LisoEndpoints.approvalAnswer(approvalId), req.toJson()),
  ).approval;

  /// `GET /v1/approvals/:id/wait?timeout=N`: long-polls until the request is answered, closed,
  /// or [timeoutSeconds] pass (then the state is still `pending`).
  Future<ApprovalWaitResponse> waitApproval(
    String approvalId, {
    int timeoutSeconds = LisoLimits.approvalWaitSeconds,
  }) async {
    final secs = timeoutSeconds.clamp(1, LisoLimits.approvalWaitSeconds);
    return ApprovalWaitResponse.fromJson(
      _json(
        await _send(
          'GET',
          LisoEndpoints.approvalWait(approvalId),
          query: {'timeout': '$secs'},
          auth: true,
          requestTimeout: Duration(seconds: secs + 10),
        ),
      ),
    );
  }

  /// `DELETE /v1/approvals/:id`: the requester withdraws the request.
  Future<void> cancelApproval(String approvalId) async =>
      _send('DELETE', LisoEndpoints.approvalCancel(approvalId), auth: true);

  /// `PUT /v1/devices/:id/push`: where the server wakes this device for approvals.
  Future<void> putDevicePush(
    String deviceId,
    PushRegistrationRequest req,
  ) async => _postJson(
    LisoEndpoints.devicePushPut(deviceId),
    req.toJson(),
    method: 'PUT',
  );

  /// `DELETE /v1/devices/:id/push`.
  Future<void> deleteDevicePush(String deviceId) async =>
      _send('DELETE', LisoEndpoints.devicePushDelete(deviceId), auth: true);
}
