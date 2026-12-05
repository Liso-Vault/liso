// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_packs/liso_packs.dart';

import 'account/identity_directory.dart';
import 'account/pairing.dart';
import 'account/passkey_unlock.dart';
import 'account/quick_unlock.dart';
import 'account/stored_account.dart';
import 'core/crypto_jobs.dart';
import 'core/errors.dart';
import 'core/ids.dart';
import 'core/mutex.dart';
import 'core/wire_formats.dart';
import 'features/cipher_tool.dart';
import 'features/account_move.dart';
import 'features/aliases.dart';
import 'features/approvals.dart';
import 'features/contacts.dart';
import 'features/exchange.dart';
import 'features/sends.dart';
import 'features/signing.dart';
import 'features/travel_mode.dart';
import 'features/web3.dart';
import 'features/devices.dart';
import 'features/emergency.dart';
import 'features/exports.dart';
import 'features/files.dart';
import 'features/folders.dart';
import 'features/generator.dart';
import 'features/health.dart';
import 'features/importers.dart';
import 'features/items.dart';
import 'features/legacy_migration.dart';
import 'features/sharing.dart';
import 'keystore/secure_key_store.dart';
import 'store/local_store.dart';
import 'sync/sync_engine.dart';
import 'transport/account_socket.dart';
import 'transport/api_client.dart';
import 'transport/session.dart';
import 'vault/keyring.dart';
import 'vault/vault_engine.dart';

/// Argon2id cost for new password slots (PLAN §5.5). Contracts require `memKib >= 8192`.
class LisoKdfConfig {
  const LisoKdfConfig({
    this.memKib = cr.defaultArgon2MemKib,
    this.iterations = cr.defaultArgon2Iterations,
    this.parallelism = 1,
    this.allowWeakForTesting = false,
  });

  /// Cheap parameters for tests only.
  static const LisoKdfConfig testing = LisoKdfConfig(
    memKib: 8192,
    iterations: 1,
    allowWeakForTesting: true,
  );

  final int memKib;
  final int iterations;
  final int parallelism;

  /// Only set true in tests that intentionally use fast KDF parameters below the SPEC §3.1 floor.
  final bool allowWeakForTesting;

  cr.KdfParams newParams() => cr.KdfParams(
    memKib: memKib,
    iterations: iterations,
    parallelism: parallelism,
    salt: cr.randomBytes(16),
  );
}

/// Everything the app or CLI supplies to the engine.
class LisoConfig {
  LisoConfig({
    required this.store,
    required this.keyStore,
    this.serverUrl,
    this.platform = DevicePlatform.cli,
    this.deviceName,
    this.clock = const SystemClock(),
    this.httpClient,
    this.webSocketConnector,
    this.kdf = const LisoKdfConfig(),
    this.clientVersion = lisoSdkVersion,
    this.connectSocket = true,
    this.kdfInIsolate = true,
    this.passkeyAuthenticator,
    PackRegistry? packs,
  }) : packs = packs ?? PackRegistry();

  final LocalStore store;
  final SecureKeyStore keyStore;

  /// Sync server; null means local-only mode (same engine, no transport). An existing account
  /// keeps the server it was created or enrolled with.
  final Uri? serverUrl;
  final DevicePlatform platform;
  final String? deviceName;
  final Clock clock;
  final http.Client? httpClient;
  final WebSocketConnector? webSocketConnector;
  final LisoKdfConfig kdf;
  final String clientVersion;

  /// Keep the realtime account socket open while unlocked (the CLI may turn it off).
  final bool connectSocket;

  /// Run Argon2id and BIP-39 seed derivations on a worker isolate so the calling isolate (the
  /// Flutter UI, the CLI event loop) keeps running. Set false to derive inline, for example in
  /// widget tests under a fake clock, where a real isolate's result never arrives.
  final bool kdfInIsolate;

  /// Loaded content packs (templates, generator policies, wordlists, importers, audits).
  final PackRegistry packs;

  /// The platform WebAuthn API for passkey unlock (SPEC §4.6); null where there is none.
  final PasskeyAuthenticator? passkeyAuthenticator;
}

enum LisoState { noAccount, locked, unlocked }

/// The shared Liso engine used by the Flutter app and the `liso` CLI: account flows, unlock and
/// lock, the vault engine, sync and feature services.
class Liso {
  Liso._(this.config);

  /// Opens the local store and reads the saved account, if any.
  ///
  /// If leftover Liso 2.0 (pre-post-quantum) account data is found, clears the local store and
  /// device keys and throws [LisoLegacyDataClearedException].
  static Future<Liso> open(LisoConfig config) async {
    await cr.ready();
    await config.store.open();
    try {
      return await _openWith(config);
    } on Object {
      // Close what we opened: callers retry with a fresh store (a second connection to the
      // same SQLite file, which on web has no cross-connection locking).
      try {
        await config.store.close();
      } on Object {
        // Keep the original error.
      }
      rethrow;
    }
  }

  static Future<Liso> _openWith(LisoConfig config) async {
    final l = Liso._(config);
    try {
      l._account = await StoredAccount.load(config.store);
    } on Object {
      // Check if this is leftover Liso 2.0 StoredAccount data (missing PQ fields).
      final raw = await config.store.getMeta(StoredAccount.metaKey);
      if (raw != null) {
        String? legacyAccountId;
        try {
          final parsed = jsonDecode(raw);
          if (parsed is Map<String, Object?> &&
              parsed['account_id'] is String) {
            legacyAccountId = parsed['account_id']! as String;
          }
        } on Object {
          // ignore
        }
        await _clearLegacyDeviceData(config, legacyAccountId);
        throw const LisoLegacyDataClearedException();
      }
      rethrow;
    }
    if (l._account != null) {
      await (l._quick = QuickUnlockStore(
        config.keyStore,
        l._account!.accountId,
      )).load();
    }
    l._setState(l._account == null ? LisoState.noAccount : LisoState.locked);
    return l;
  }

  static Future<void> _clearLegacyDeviceData(
    LisoConfig config,
    String? accountId,
  ) async {
    if (accountId != null) {
      try {
        await config.keyStore.delete(_deviceKeyName(accountId));
      } on Object {
        // ignore
      }
      try {
        await config.keyStore.deleteBiometric(
          _bkekName(accountId),
          allowDeviceCredential: false,
        );
      } on Object {
        // ignore
      }
      try {
        await config.keyStore.deleteBiometric(
          _bkekName(accountId),
          allowDeviceCredential: true,
        );
      } on Object {
        // ignore
      }
      try {
        await QuickUnlockStore(config.keyStore, accountId).wipe();
      } on Object {
        // ignore
      }
    }
    await config.store.wipe();
  }

  final LisoConfig config;
  LocalStore get store => config.store;
  Clock get clock => config.clock;
  PackRegistry get packs => config.packs;

  StoredAccount? _account;
  QuickUnlockStore? _quick;
  final Mutex _pinLock = Mutex();
  LisoState _state = LisoState.noAccount;
  final _stateCtl = StreamController<LisoState>.broadcast();
  final _syncCtl = StreamController<SyncEvent>.broadcast();
  final _changeCtl = StreamController<VaultChange>.broadcast();

  ApiClient? _api;
  SessionManager? _session;
  AccountSocket? _socket;
  SyncEngine? _sync;
  KeyRing? _keyring;
  VaultEngine? _engine;
  IdentityDirectory? _identities;
  final List<StreamSubscription<Object?>> _subs = [];

  /// Listeners that live as long as the account socket (approval events, status).
  final List<StreamSubscription<Object?>> _socketSubs = [];

  /// Listeners that run only while locked with the socket kept open.
  final List<StreamSubscription<Object?>> _lockedSubs = [];
  final _socketStatusCtl = StreamController<AccountSocketStatus>.broadcast();
  bool _keepSocketWhenLocked = false;
  bool _changedWhileLocked = false;
  bool _accountUpdatedWhileLocked = false;

  // ------------------------------------------------------------------ state

  LisoState get state => _state;
  Stream<LisoState> get stateChanges => _stateCtl.stream;

  /// Sync and account events (merges, rejections, rollback warnings, revocation, invites).
  Stream<SyncEvent> get syncEvents => _syncCtl.stream;

  /// Record and vault changes from local writes and sync.
  Stream<VaultChange> get changes => _changeCtl.stream;

  void _setState(LisoState s) {
    if (_state == s) return;
    _state = s;
    if (!_stateCtl.isClosed) _stateCtl.add(s);
  }

  StoredAccount? get account => _account;
  bool get hasAccount => _account != null;
  bool get isUnlocked => _state == LisoState.unlocked;
  bool get isLocalOnly => _account?.localOnly ?? config.serverUrl == null;

  /// Whether this account's bundle includes a master password slot (SPEC §15.3).
  /// Passwordless fast-start accounts have only a recovery slot until a password is added.
  bool get hasPassword =>
      _account != null &&
      findSlot(_account!.info.bundle, SlotType.password) != null;

  /// Whether at least one device-local unlock slot (biometric/screen-lock, PIN, or passkey)
  /// is configured on this device.
  bool get hasLocalUnlockMethod =>
      biometricEnabled || pinEnabled || passkeyEnabled;

  StoredAccount get _acc =>
      _account ?? (throw const LisoStateException('no account on this device'));

  String get accountId => _acc.accountId;
  String get deviceId => _acc.deviceId;
  String get personalVaultId => _acc.personalVaultId;

  /// Liso ID for sharing, formatted `XXXX-XXXX-XXXX-XXXX`.
  String get lisoId => displayLisoId(_acc.info.lisoId);

  /// The API client, or null in local-only mode.
  ApiClient? get api => _api ?? _makeApi();

  ApiClient get requireApi =>
      api ?? (throw const LisoStateException('this account is local-only'));

  ApiClient? _makeApi() {
    final url = _account != null
        ? (_account!.serverUrl == null ? null : Uri.parse(_account!.serverUrl!))
        : config.serverUrl;
    if (url == null) return null;
    return _api = ApiClient(
      serverUrl: url,
      httpClient: config.httpClient,
      clientVersion: config.clientVersion,
    );
  }

  VaultEngine get engine => _engine ?? (throw const LisoLockedException());
  AccountKeys get keys =>
      _keyring?.account ?? (throw const LisoLockedException());
  KeyRing get keyring => _keyring ?? (throw const LisoLockedException());
  SyncEngine? get sync => _sync;
  SessionManager? get session => _session;
  IdentityDirectory get identities =>
      _identities ??= IdentityDirectory(store: store, api: api);

  // ------------------------------------------------------------------ services

  late final ItemService items = ItemService(this);
  late final FolderService folders = FolderService(this);
  late final GeneratorService generator = GeneratorService(this);
  late final HealthService health = HealthService(this);
  late final SharingService sharing = SharingService(this);
  late final ContactsService contacts = ContactsService(this);
  late final SendService sends = SendService(this);
  late final EmailAliasService aliases = EmailAliasService(this);
  late final WatchOnlyService web3 = WatchOnlyService(
    store: config.store,
    httpClient: config.httpClient,
    clock: config.clock,
  );
  late final TravelModeService travelMode = TravelModeService(this);
  late final ExchangeService exchange = ExchangeService(this);
  late final SigningService signing = SigningService(this);
  late final EmergencyAccessService emergency = EmergencyAccessService(this);
  late final DeviceService devices = DeviceService(this);
  late final FileService files = FileService(this);
  late final CipherToolService cipherTool = CipherToolService(this);
  late final ExportService exports = ExportService(this);
  late final ImportService importers = ImportService(this);
  late final LegacyMigrationService legacy = LegacyMigrationService(this);
  late final MoveService moves = MoveService(this);
  late final AgentApprovalService approvals = AgentApprovalService(this);

  // ------------------------------------------------------------------ server info

  /// `GET /v1/meta` (capabilities, registration mode, minimum client version).
  Future<MetaResponse> serverMeta() => requireApi.meta();

  /// Entitlements are not part of the open protocol: the open server reports capabilities only.
  /// Hosted services expose plans through their own endpoints.
  Future<LisoEntitlements> entitlements() async {
    if (api == null) return LisoEntitlements.localOnly;
    final m = await requireApi.meta();
    return LisoEntitlements(
      files: m.capabilities.files,
      pairing: m.capabilities.pairing,
      maxRecordBytes: m.capabilities.maxRecordBytes,
      serverVersion: m.serverVersion,
    );
  }

  // ------------------------------------------------------------------ recovery phrase

  static String generateRecoveryPhrase({int words = 24}) =>
      cr.generateMnemonic(words: words);

  static bool validateRecoveryPhrase(String phrase) =>
      cr.validateMnemonic(phrase);

  // ------------------------------------------------------------------ create account

  /// Creates a new account (PLAN §5.1): a fresh 24-word recovery phrase by default, random AMK
  /// and v4 post-quantum keyset, cross-signed v2 key binding, both recovery auth keys,
  /// registration (with [setupCode] or [inviteCode] on self-hosted servers), this device's
  /// dual-seed enrollment and the personal vault. Local-only when [LisoConfig.serverUrl] is null.
  /// [password] may be omitted for passwordless fast-start accounts (SPEC §15.3); callers must
  /// enroll a local unlock slot (biometric/screen-lock or passkey) before locking.
  /// Returns the recovery phrase to show once.
  Future<String> createAccount({
    String? password,
    int words = 24,
    String? setupCode,
    String? inviteCode,
    String vaultName = 'Personal',
  }) async {
    if (_account != null) {
      throw const LisoStateException(
        'an account already exists on this device',
      );
    }
    final phrase = cr.generateMnemonic(words: words);
    final amk = cr.generateKey();
    final accountId = newUuidV7(clock: clock);
    final scope = uuidBytes(accountId);
    final Uint8List? passwordSlot;
    final Uint8List seed;
    try {
      passwordSlot = password == null
          ? null
          : await createPasswordSlotOffloaded(
              password: password,
              amk: amk,
              accountId: scope,
              params: config.kdf.newParams(),
              isolate: config.kdfInIsolate,
              allowWeakForTesting: config.kdf.allowWeakForTesting,
            );
      seed = await mnemonicToSeedOffloaded(
        phrase,
        isolate: config.kdfInIsolate,
      );
    } on Object {
      cr.wipe(amk);
      rethrow;
    }
    final rkek = cr.deriveRecoveryKek(seed);
    final rauth = cr.deriveRecoveryAuthKeyPair(seed);
    final pqRauth = cr.derivePqRecoveryAuthKeyPair(seed);
    cr.wipe(seed);
    final ks = cr.generateAccountKeyset();
    final ksBytes = cr.encodeAccountKeyset(ks);
    final bundle = buildBundle(
      recoverySlot: cr.createRecoverySlot(
        recoveryKek: rkek,
        amk: amk,
        accountId: scope,
      ),
      passwordSlot: passwordSlot,
      wrappedKeyset: cr.wrapKey(
        wrappingKey: amk,
        key: ksBytes,
        kid: 'amk',
        slotType: cr.slotKeyset,
        scopeId: scope,
      ),
    );
    cr.wipe(ksBytes);
    cr.wipe(rkek);
    final deviceId = newUuidV7(clock: clock);
    final deviceSeed = generateDeviceSeedV2();
    final lisoIdWire = wireLisoId(ks.identityPublicKey, ks.pqIdentityPublicKey);
    final binding = signKeyBinding(accountId: accountId, keyset: ks);
    final a = api;
    try {
      SessionResponse? sessionResp;
      AccountInfo info;
      if (a == null) {
        info = AccountInfo(
          accountId: accountId,
          lisoId: lisoIdWire,
          identityPubkey: b64(ks.identityPublicKey),
          recoveryAuthPubkey: b64(rauth.publicKey),
          pqSharingPubkey: b64(ks.pqSharingPublicKey),
          pqIdentityPubkey: b64(ks.pqIdentityPublicKey),
          pqRecoveryAuthPubkey: b64(pqRauth.publicKey),
          keyBindingSig: binding.keyBindingSig,
          pqKeyBindingSig: binding.pqKeyBindingSig,
          bundle: bundle,
          bundleVersion: 0,
          isAdmin: false,
          createdAt: clock.nowMs(),
        );
      } else {
        final ch = await a.challenge();
        final stmt = RegisterStatement(
          challenge: ch.challenge,
          accountId: accountId,
          lisoId: lisoIdWire,
          identityPubkey: b64(ks.identityPublicKey),
          recoveryAuthPubkey: b64(rauth.publicKey),
          pqSharingPubkey: b64(ks.pqSharingPublicKey),
          pqIdentityPubkey: b64(ks.pqIdentityPublicKey),
          pqRecoveryAuthPubkey: b64(pqRauth.publicKey),
          keyBindingSig: binding.keyBindingSig,
          pqKeyBindingSig: binding.pqKeyBindingSig,
        );
        final regMsg = signingBytes(SignaturePurpose.register, stmt.toJson());
        final res = await a.register(
          RegisterRequest(
            accountId: accountId,
            lisoId: lisoIdWire,
            identityPubkey: stmt.identityPubkey,
            recoveryAuthPubkey: stmt.recoveryAuthPubkey,
            pqSharingPubkey: stmt.pqSharingPubkey,
            pqIdentityPubkey: stmt.pqIdentityPubkey,
            pqRecoveryAuthPubkey: stmt.pqRecoveryAuthPubkey,
            keyBindingSig: stmt.keyBindingSig,
            pqKeyBindingSig: stmt.pqKeyBindingSig,
            bundle: bundle,
            challenge: ch.challenge,
            recoverySignature: b64(cr.signDetached(regMsg, rauth.secretKey)),
            pqRecoverySignature: b64(
              cr.mldsa65Sign(
                regMsg,
                pqRauth.secretKey,
                publicKey: pqRauth.publicKey,
              ),
            ),
            device: _enrollRequest(accountId, deviceId, deviceSeed, ks),
            setupCode: setupCode,
            inviteCode: inviteCode,
          ),
        );
        info = res.account;
        sessionResp = res.session;
      }
      await config.keyStore.write(_deviceKeyName(accountId), deviceSeed);
      final vaultId = newUuidV7(clock: clock);
      _account = StoredAccount(
        accountId: accountId,
        deviceId: deviceId,
        info: info,
        platform: config.platform,
        personalVaultId: vaultId,
        serverUrl: a?.serverUrl.toString(),
        deviceName: config.deviceName,
      );
      await _account!.save(store);
      await store.putMeta(
        DeviceService.addedViaMetaKey,
        DeviceAddedVia.created.wire,
      );
      await _resetQuickUnlock(accountId, passwordUsed: password != null);
      await _startUnlocked(
        AccountKeys(accountId: accountId, amk: amk, keyset: ks),
        session: sessionResp,
        startSync: false,
      );
      await _createPersonalVault(vaultId, vaultName);
      await _startSync();
      return phrase;
    } on Object {
      if (_keyring == null) {
        cr.wipe(amk);
        cr.wipeAccountKeyset(ks);
      }
      rethrow;
    } finally {
      cr.wipe(rauth.secretKey);
      cr.wipe(rauth.seed);
      cr.wipe(pqRauth.secretKey);
      cr.wipe(pqRauth.seed);
      cr.wipe(deviceSeed);
    }
  }

  Future<void> _createPersonalVault(String vaultId, String name) async {
    final vk = cr.generateKey();
    final entry = personalVaultKeyEntry(
      amk: keys.amk,
      vaultId: vaultId,
      vaultKey: vk,
    );
    cr.wipe(vk);
    final a = api;
    StoredVault v;
    if (a == null) {
      v = StoredVault(
        vaultId: vaultId,
        kind: VaultKind.personal.wire,
        role: VaultRole.owner.wire,
        ownerAccountId: accountId,
        currentEpoch: 1,
        sealedKeys: {'1': entry},
        createdAt: clock.nowMs(),
        localOnly: true,
      );
    } else {
      v = storedVaultFromDetail(
        await a.createVault(
          VaultCreateRequest(
            vaultId: vaultId,
            kind: VaultKind.personal,
            sealedVaultKeys: {'1': entry},
          ),
        ),
      );
    }
    await engine.upsertVault(v);
    await engine.put(
      vaultId,
      VaultMetaRecord(
        schema: LisoRecordSchemas.vaultMeta,
        nameValue: name,
        icon: null,
        color: null,
        description: '',
        updatedAt: clock.nowMs(),
      ),
    );
  }

  DeviceEnrollRequest _enrollRequest(
    String accountId,
    String deviceId,
    Uint8List deviceSeedV2,
    cr.AccountKeyset ks,
  ) {
    final decoded = decodeDeviceSeedV2(deviceSeedV2);
    final kp = cr.signingKeyPairFromSeed(decoded.ed25519Seed);
    final pqKp = cr.mldsa65KeyPairFromSeed(decoded.mldsa65Seed);
    cr.wipe(decoded.ed25519Seed);
    cr.wipe(decoded.mldsa65Seed);
    try {
      final st = DeviceStatement(
        accountId: accountId,
        deviceId: deviceId,
        devicePubkey: b64(kp.publicKey),
        pqDevicePubkey: b64(pqKp.publicKey),
        platform: config.platform,
        createdAt: clock.nowMs(),
        nameValue: config.deviceName,
      );
      final stJson = st.toJson();
      final enrollMsg = signingBytes(SignaturePurpose.deviceEnroll, stJson);
      final possMsg = signingBytes(SignaturePurpose.devicePossession, stJson);
      return DeviceEnrollRequest(
        statement: st,
        identitySignature: b64(
          cr.signDetached(enrollMsg, ks.identitySecretKey),
        ),
        pqIdentitySignature: b64(
          cr.mldsa65Sign(
            enrollMsg,
            ks.pqIdentitySecretKey,
            publicKey: ks.pqIdentityPublicKey,
          ),
        ),
        deviceSignature: b64(cr.signDetached(possMsg, kp.secretKey)),
        pqDeviceSignature: b64(
          cr.mldsa65Sign(possMsg, pqKp.secretKey, publicKey: pqKp.publicKey),
        ),
      );
    } finally {
      cr.wipe(kp.secretKey);
      cr.wipe(kp.seed);
      cr.wipe(pqKp.secretKey);
      cr.wipe(pqKp.seed);
    }
  }

  static String _deviceKeyName(String accountId) =>
      'liso.device_key.$accountId';

  // ------------------------------------------------------------------ moving servers (MoveService)

  Future<Uint8List> _deviceSeed() async {
    final seed = await config.keyStore.read(_deviceKeyName(accountId));
    if (seed == null) {
      throw const LisoStateException('device key missing; sign in again');
    }
    return seed;
  }

  /// Internal, for [MoveService]: a fresh enrollment of this device (same id and key) for
  /// another server. Needs the account unlocked.
  Future<DeviceEnrollRequest> moveEnrollRequest() async {
    final seed = await _deviceSeed();
    try {
      return _enrollRequest(accountId, deviceId, seed, keys.keyset);
    } finally {
      cr.wipe(seed);
    }
  }

  /// Internal, for [MoveService]: a session on [server] signed with this device's key. The
  /// caller disposes it.
  Future<SessionManager> moveSession(ApiClient server) async {
    final seed = await _deviceSeed();
    final ({Uint8List ed25519Seed, Uint8List mldsa65Seed}) decoded;
    try {
      decoded = decodeDeviceSeedV2(seed);
    } finally {
      cr.wipe(seed);
    }
    final kp = cr.signingKeyPairFromSeed(decoded.ed25519Seed);
    final pqKp = cr.mldsa65KeyPairFromSeed(decoded.mldsa65Seed);
    cr.wipe(decoded.ed25519Seed);
    cr.wipe(decoded.mldsa65Seed);
    cr.wipe(kp.seed);
    cr.wipe(pqKp.seed);
    return SessionManager(
      api: server,
      accountId: accountId,
      deviceId: deviceId,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: pqKp.secretKey,
      pqDevicePublicKey: pqKp.publicKey,
      clock: clock,
    );
  }

  /// Internal, for [MoveService]: points this unlocked account at [serverUrl] with [info] from
  /// that server and restarts the engine and sync there, staying unlocked. [prepare] runs on
  /// the store while nothing else touches it (the engine is stopped).
  Future<void> moveRehome({
    required String serverUrl,
    required AccountInfo info,
    String? personalVaultId,
    required Future<void> Function(LocalStore store) prepare,
  }) async {
    final acc = _acc;
    _checkSameIdentity(acc, info);
    final amk = Uint8List.fromList(keys.amk);
    await _teardown();
    AccountKeys k;
    try {
      await store.transaction(() async {
        await prepare(store);
        acc.serverUrl = serverUrl;
        acc.info = info;
        if (personalVaultId != null) acc.personalVaultId = personalVaultId;
        await acc.save(store);
      });
      k = AccountKeys.open(
        accountId: acc.accountId,
        amk: amk,
        wrappedKeyset: info.bundle.wrappedKeyset,
        expectedIdentityPubkey: info.identityPubkey,
        expectedPqIdentityPubkey: info.pqIdentityPubkey,
        expectedPqSharingPubkey: info.pqSharingPubkey,
      );
    } on Object {
      cr.wipe(amk);
      _setState(LisoState.locked);
      rethrow;
    }
    _api?.close();
    _api = null;
    _identities = null;
    await _startUnlocked(k);
  }

  static String _bkekName(String accountId) => 'liso.bkek.$accountId';

  // ------------------------------------------------------------------ recovery login

  /// Signs in on a new device with the recovery phrase (PLAN §5.2) and enrolls this device.
  /// [newPassword] optionally replaces the master password (forgotten password).
  Future<void> recoveryLogin({
    required String recoveryPhrase,
    String? newPassword,
  }) async {
    if (_account != null) {
      throw const LisoStateException(
        'an account already exists on this device',
      );
    }
    if (!cr.validateMnemonic(recoveryPhrase)) {
      throw const LisoAuthException('invalid recovery phrase');
    }
    final a =
        api ??
        (throw const LisoStateException('recovery login needs a server'));
    final seed = await mnemonicToSeedOffloaded(
      recoveryPhrase,
      isolate: config.kdfInIsolate,
    );
    final rkek = cr.deriveRecoveryKek(seed);
    final rauth = cr.deriveRecoveryAuthKeyPair(seed);
    final pqRauth = cr.derivePqRecoveryAuthKeyPair(seed);
    cr.wipe(seed);
    final deviceSeed = generateDeviceSeedV2();
    try {
      final ch = await a.challenge();
      final st = RecoveryAuthStatement(
        challenge: ch.challenge,
        recoveryAuthPubkey: b64(rauth.publicKey),
      );
      final msg = signingBytes(SignaturePurpose.recoveryAuth, st.toJson());
      final AccountInfo info;
      try {
        info = (await a.recoveryLogin(
          RecoveryLoginRequest(
            recoveryAuthPubkey: st.recoveryAuthPubkey,
            pqRecoveryAuthPubkey: b64(pqRauth.publicKey),
            challenge: ch.challenge,
            signature: b64(cr.signDetached(msg, rauth.secretKey)),
            pqSignature: b64(
              cr.mldsa65Sign(
                msg,
                pqRauth.secretKey,
                publicKey: pqRauth.publicKey,
              ),
            ),
          ),
        )).account;
      } on LisoApiException catch (e) {
        if (e.code == ErrorCode.unauthorized) {
          throw const LisoAuthException('no account uses this recovery phrase');
        }
        rethrow;
      }
      final slot =
          findSlot(info.bundle, SlotType.recovery) ??
          (throw const LisoSecurityException('account has no recovery slot'));
      final Uint8List amk;
      try {
        amk = cr.openRecoverySlot(
          recoveryKek: rkek,
          slot: recoverySlotFromWire(slot),
          accountId: uuidBytes(info.accountId),
        );
      } on cr.LisoCryptoException {
        throw const LisoSecurityException(
          'recovery slot does not open with this phrase',
        );
      }
      final keys = AccountKeys.open(
        accountId: info.accountId,
        amk: amk,
        wrappedKeyset: info.bundle.wrappedKeyset,
        expectedIdentityPubkey: info.identityPubkey,
        expectedPqIdentityPubkey: info.pqIdentityPubkey,
        expectedPqSharingPubkey: info.pqSharingPubkey,
      );
      await _enrollAndStart(
        a,
        info,
        keys,
        deviceSeed,
        addedVia: DeviceAddedVia.recovery,
      );
      // The recovery phrase is at least as strong a proof as the master password.
      await _quick?.markPassword(clock.nowMs());
      if (newPassword != null) await changePassword(newPassword);
    } finally {
      cr.wipe(rkek);
      cr.wipe(rauth.secretKey);
      cr.wipe(rauth.seed);
      cr.wipe(pqRauth.secretKey);
      cr.wipe(pqRauth.seed);
      cr.wipe(deviceSeed);
    }
  }

  /// Enrolls this device for an unlocked account (recovery login or pairing) and starts.
  Future<void> _enrollAndStart(
    ApiClient a,
    AccountInfo info,
    AccountKeys keys,
    Uint8List deviceSeed, {
    required DeviceAddedVia addedVia,
  }) async {
    final deviceId = newUuidV7(clock: clock);
    final DeviceEnrollResponse res;
    try {
      res = await a.enrollDevice(
        _enrollRequest(info.accountId, deviceId, deviceSeed, keys.keyset),
      );
    } on Object {
      keys.dispose();
      rethrow;
    }
    await config.keyStore.write(_deviceKeyName(info.accountId), deviceSeed);
    _account = StoredAccount(
      accountId: info.accountId,
      deviceId: deviceId,
      info: info,
      platform: config.platform,
      personalVaultId: '',
      serverUrl: a.serverUrl.toString(),
      deviceName: config.deviceName,
    );
    await _resetQuickUnlock(info.accountId, passwordUsed: false);
    await _startUnlocked(keys, session: res.session, startSync: false);
    final personal = (await a.vaults()).where(
      (v) =>
          v.kind == VaultKind.personal &&
          v.role == VaultRole.owner &&
          v.status == MemberStatus.active,
    );
    _account!.personalVaultId = personal.isEmpty ? '' : personal.first.vaultId;
    await _account!.save(store);
    await store.putMeta(DeviceService.addedViaMetaKey, addedVia.wire);
    await _startSync();
  }

  /// Completes pairing on the new device with the decrypted grant (called by
  /// [PairingNewDeviceSession]).
  Future<void> completePairing(PairingGrantPayload grant) async {
    if (_account != null) {
      throw const LisoStateException(
        'an account already exists on this device',
      );
    }
    final a = api ?? (throw const LisoStateException('pairing needs a server'));
    final keys = AccountKeys.open(
      accountId: grant.accountId,
      amk: Uint8List.fromList(grant.amk),
      wrappedKeyset: grant.account.bundle.wrappedKeyset,
      expectedIdentityPubkey: grant.account.identityPubkey,
      expectedPqIdentityPubkey: grant.account.pqIdentityPubkey,
      expectedPqSharingPubkey: grant.account.pqSharingPubkey,
    );
    final deviceSeed = generateDeviceSeedV2();
    try {
      await _enrollAndStart(
        a,
        grant.account,
        keys,
        deviceSeed,
        addedVia: DeviceAddedVia.pairing,
      );
    } finally {
      cr.wipe(deviceSeed);
    }
  }

  /// New device: opens a pairing session and shows its QR (PLAN §5.3).
  Future<PairingNewDeviceSession> startPairing() async {
    if (_account != null) {
      throw const LisoStateException(
        'an account already exists on this device',
      );
    }
    final a = api ?? (throw const LisoStateException('pairing needs a server'));
    return PairingNewDeviceSession.start(
      liso: this,
      api: a,
      platform: config.platform,
      deviceName: config.deviceName,
      connector: config.webSocketConnector,
    );
  }

  /// Existing unlocked device: joins the pairing session from a scanned QR. The caller must have
  /// re-authenticated the user (biometric or password, see [verifyPassword]) first.
  Future<PairingApproverSession> approvePairing(PairingQr qr) async {
    final s = _session ?? (throw const LisoStateException('not online'));
    if (_api!.serverUrl.toString() != Uri.parse(qr.serverUrl).toString() &&
        _api!.serverOrigin != Uri.parse(qr.serverUrl).origin.toLowerCase()) {
      throw const LisoSecurityException('the QR code is for another server');
    }
    return PairingApproverSession.join(
      liso: this,
      api: _api!,
      session: s,
      qr: qr,
      connector: config.webSocketConnector,
    );
  }

  /// Existing unlocked device: opens an offer pairing session and shows a QR code for a new
  /// device to scan (SPEC §15.7, reverse pairing). The caller must have re-authenticated first.
  Future<PairingOfferSession> offerPairing() async {
    final s = _session ?? (throw const LisoStateException('not online'));
    return PairingOfferSession.start(
      liso: this,
      api: _api!,
      session: s,
      connector: config.webSocketConnector,
    );
  }

  /// New device: joins an approver-initiated offer pairing session from a scanned QR.
  Future<PairingJoinOfferSession> joinPairingOffer(PairingOfferQr qr) async {
    if (_account != null) {
      throw const LisoStateException(
        'an account already exists on this device',
      );
    }
    final a = api ?? (throw const LisoStateException('pairing needs a server'));
    if (a.serverUrl.toString() != Uri.parse(qr.serverUrl).toString() &&
        a.serverOrigin != Uri.parse(qr.serverUrl).origin.toLowerCase()) {
      throw const LisoSecurityException('the QR code is for another server');
    }
    return PairingJoinOfferSession.join(
      liso: this,
      api: a,
      qr: qr,
      platform: config.platform,
      deviceName: config.deviceName,
      connector: config.webSocketConnector,
    );
  }

  // ------------------------------------------------------------------ unlock

  /// Unlocks with the master password using the cached password slot.
  Future<void> unlockWithPassword(String password) async {
    final acc = _acc;
    if (isUnlocked) return;
    final amk = await _openPasswordSlot(acc.info, password);
    await _markPasswordUsed();
    if (isUnlocked) {
      cr.wipe(amk); // a concurrent unlock finished first
      return;
    }
    await _startUnlocked(await _openKeysOrClearLegacy(acc.info, amk));
  }

  /// Argon2id runs on a worker isolate unless [LisoConfig.kdfInIsolate] is false.
  Future<Uint8List> _openPasswordSlot(AccountInfo info, String password) async {
    final slot =
        findSlot(info.bundle, SlotType.password) ??
        (throw const LisoSecurityException('account has no password slot'));
    try {
      return await openPasswordSlotOffloaded(
        password: password,
        slot: passwordSlotFromWire(slot),
        accountId: uuidBytes(info.accountId),
        isolate: config.kdfInIsolate,
      );
    } on cr.LisoCryptoException catch (e) {
      if (e.code == cr.LisoErrorCode.unsupported) {
        throw LisoUnsupportedException(
          e.message ?? 'unsupported KDF parameters',
        );
      }
      throw const LisoAuthException('wrong password');
    }
  }

  /// Re-authentication check for protected items and pairing approval. Does not change state.
  Future<bool> verifyPassword(String password) async {
    try {
      final amk = await _openPasswordSlot(_acc.info, password);
      cr.wipe(amk);
      await _markPasswordUsed();
      return true;
    } on LisoAuthException {
      return false;
    }
  }

  Future<AccountKeys> _openKeysOrClearLegacy(
    AccountInfo info,
    Uint8List amk,
  ) async {
    try {
      return AccountKeys.open(
        accountId: info.accountId,
        amk: amk,
        wrappedKeyset: info.bundle.wrappedKeyset,
        expectedIdentityPubkey: info.identityPubkey,
        expectedPqIdentityPubkey: info.pqIdentityPubkey,
        expectedPqSharingPubkey: info.pqSharingPubkey,
      );
    } on cr.LisoCryptoException catch (e) {
      cr.wipe(amk);
      if (e.code == cr.LisoErrorCode.unsupported) {
        await signOut();
        throw const LisoLegacyDataClearedException();
      }
      rethrow;
    } on Object {
      cr.wipe(amk);
      rethrow;
    }
  }

  Future<bool> get biometricAvailable => config.keyStore.supportsBiometric;
  bool get biometricEnabled => _account?.biometricWrappedAmk != null;

  /// Whether this device can open the biometric slot with the device passcode too.
  Future<bool> get deviceCredentialAvailable =>
      config.keyStore.supportsDeviceCredential;

  /// The biometric slot also accepts the device passcode ("screen lock", opt-in).
  bool get biometricAllowsDeviceCredential =>
      biometricEnabled && (_account?.biometricDeviceCredential ?? false);

  /// Whether [unlockWithBiometric] can work now: a slot exists and, when it accepts the device
  /// passcode, the master password was used within [PinPolicy.freshness].
  bool get biometricUsable =>
      biometricEnabled &&
      !(biometricAllowsDeviceCredential && quickUnlockNeedsPassword);

  /// Adds (or re-creates) the device-local biometric slot: a random KEK in hardware-bound
  /// storage wraps the AMK (slot `biometric`, kid `bkek:<device_id>`). With
  /// [allowDeviceCredential] the hardware item also opens with the device passcode; the option
  /// is fixed when the item is created, so changing it re-creates the slot. Must be unlocked.
  Future<void> enableBiometric({bool allowDeviceCredential = false}) async {
    if (allowDeviceCredential
        ? !await config.keyStore.supportsDeviceCredential
        : !await config.keyStore.supportsBiometric) {
      throw const LisoUnsupportedException(
        'biometric storage is not available',
      );
    }
    final acc = _acc;
    final amk = keys.amk;
    final bkek = cr.generateKey();
    try {
      if (acc.biometricWrappedAmk != null) {
        await _deleteBiometricItem(acc, acc.biometricDeviceCredential);
      }
      await config.keyStore.writeBiometric(
        _bkekName(acc.accountId),
        bkek,
        allowDeviceCredential: allowDeviceCredential,
      );
      acc.biometricWrappedAmk = b64(
        cr.wrapKey(
          wrappingKey: bkek,
          key: amk,
          kid: 'bkek:${acc.deviceId}',
          slotType: cr.slotBiometric,
          scopeId: uuidBytes(acc.accountId),
        ),
      );
      acc.biometricDeviceCredential = allowDeviceCredential;
      await acc.save(store);
    } finally {
      cr.wipe(bkek);
    }
  }

  /// Re-creates the biometric slot with or without the device passcode. Must be unlocked; the
  /// caller re-authenticates with the master password first.
  Future<void> setBiometricDeviceCredential(bool allow) =>
      enableBiometric(allowDeviceCredential: allow);

  Future<void> _deleteBiometricItem(
    StoredAccount acc,
    bool deviceCredential,
  ) async {
    try {
      await config.keyStore.deleteBiometric(
        _bkekName(acc.accountId),
        allowDeviceCredential: deviceCredential,
      );
    } on Object {
      // nothing stored
    }
  }

  /// Opens the biometric slot; null when unavailable, cancelled, stale or invalidated.
  Future<Uint8List?> _openBiometricSlot(String? reason) async {
    final acc = _acc;
    final wrapped = acc.biometricWrappedAmk;
    if (wrapped == null || !biometricUsable) return null;
    final bkek = await config.keyStore.readBiometric(
      _bkekName(acc.accountId),
      reason: reason,
      allowDeviceCredential: acc.biometricDeviceCredential,
    );
    if (bkek == null) return null;
    try {
      return cr.unwrapKey(
        wrappingKey: bkek,
        wrapped: unb64(wrapped),
        slotType: cr.slotBiometric,
        scopeId: uuidBytes(acc.accountId),
      );
    } on cr.LisoCryptoException {
      return null;
    } finally {
      cr.wipe(bkek);
    }
  }

  /// Returns false when the user cancelled, the biometric key is gone, or (device passcode
  /// mode) the master password is due ([quickUnlockNeedsPassword]); then use the password.
  Future<bool> unlockWithBiometric({String? reason}) async {
    final acc = _acc;
    if (isUnlocked) return true;
    final amk = await _openBiometricSlot(reason);
    if (amk == null) return false;
    if (isUnlocked) {
      cr.wipe(amk);
      return true;
    }
    await _startUnlocked(await _openKeysOrClearLegacy(acc.info, amk));
    return true;
  }

  /// Re-authentication with the hardware-bound biometric slot (K1b): reads the biometric KEK
  /// (which needs a biometric check bound to the current biometric set, or the device passcode
  /// when the user opted in), unwraps the AMK and, when unlocked, checks it equals the AMK in
  /// memory. Does not change state. False when cancelled, the key is gone or invalidated, no
  /// biometric slot exists, or the device-passcode slot is stale.
  Future<bool> verifyBiometric({String? reason}) async {
    final amk = await _openBiometricSlot(reason);
    if (amk == null) return false;
    try {
      final k = _keyring?.account;
      return k == null || cr.bytesEqual(amk, k.amk);
    } finally {
      cr.wipe(amk);
    }
  }

  Future<void> disableBiometric() async {
    final acc = _acc;
    await _deleteBiometricItem(acc, acc.biometricDeviceCredential);
    acc.biometricWrappedAmk = null;
    acc.biometricDeviceCredential = false;
    await acc.save(store);
  }

  // ------------------------------------------------------------------ PIN (SPEC §4.5)

  /// A device-local PIN slot exists (kept in the [SecureKeyStore], never synced). Only offer
  /// PINs where the key store is the OS secure store (not on the web).
  bool get pinEnabled => _quick?.pinPresent ?? false;

  /// Wrong PINs left before the slot is deleted, or null without a PIN.
  int? get pinAttemptsLeft =>
      pinEnabled ? PinPolicy.maxAttempts - (_quick?.failures ?? 0) : null;

  /// The master password (or recovery phrase) has not been used on this device within
  /// [quickUnlockFreshness]: PIN, passkey and device-passcode unlock refuse until it is.
  /// Always false while the account has no master password slot (passwordless fast-start).
  bool get quickUnlockNeedsPassword =>
      hasPassword && (_quick?.needsPassword(clock.nowMs()) ?? true);

  /// Whether [unlockWithPin] can work now.
  bool get pinUsable => pinEnabled && !quickUnlockNeedsPassword;

  /// How long PIN, passkey and device-passcode unlock work on this device without the master
  /// password: one of [PinPolicy.freshnessChoices].
  Duration get quickUnlockFreshness => _quick?.freshness ?? PinPolicy.freshness;

  /// Sets [quickUnlockFreshness] for this device (device-local, never synced). Must be
  /// unlocked; the caller re-authenticates with the master password before making it longer.
  /// Throws [ArgumentError] for a value outside [PinPolicy.freshnessChoices].
  Future<void> setQuickUnlockFreshness(Duration value) async {
    final acc = _acc;
    final q = _quick ??= QuickUnlockStore(config.keyStore, acc.accountId);
    await q.setFreshness(value);
  }

  /// Whether this device's secure store is not hardware-bound (Windows, Linux, the CLI): the
  /// PIN then needs [PinPolicy.minLengthSoftwareStore] digits.
  bool get pinStoreIsSoftware => switch (config.platform) {
    DevicePlatform.windows ||
    DevicePlatform.linux ||
    DevicePlatform.cli => true,
    _ => false,
  };

  /// The shortest PIN [enablePin] accepts on this device.
  int get pinMinLength => pinStoreIsSoftware
      ? PinPolicy.minLengthSoftwareStore
      : PinPolicy.minLength;

  /// Any quick-unlock method is set up on this device (biometric or passcode, PIN, passkey).
  bool get quickUnlockConfigured =>
      biometricEnabled || pinEnabled || passkeyEnabled;

  /// Removes every quick-unlock slot on this device: the biometric and device-passcode items,
  /// the PIN slot and its counter, and every passkey slot. Runs after a master-password change
  /// and a recovery-phrase rotation; the user then sets quick unlock up again.
  Future<void> wipeQuickUnlockSlots() async {
    final acc = _account;
    if (acc == null) return;
    await _deleteBiometricItem(acc, false);
    await _deleteBiometricItem(acc, true);
    if (acc.biometricWrappedAmk != null || acc.biometricDeviceCredential) {
      acc.biometricWrappedAmk = null;
      acc.biometricDeviceCredential = false;
      await acc.save(store);
    }
    final q = _quick ??= QuickUnlockStore(config.keyStore, acc.accountId);
    await _pinLock.run(q.deletePin);
    await q.deletePasskeys();
  }

  /// Adds or replaces the PIN slot. Must be unlocked; the caller re-authenticates with the
  /// master password first. Throws [LisoInvalidPinException] when [pin] breaks [PinPolicy].
  Future<void> enablePin(String pin) async {
    final problem = PinPolicy.check(pin, min: pinMinLength);
    if (problem != null) throw LisoInvalidPinException(problem);
    final acc = _acc;
    final q = _quick ??= QuickUnlockStore(config.keyStore, acc.accountId);
    final slot = await createPinSlotOffloaded(
      pin: pin,
      amk: keys.amk,
      accountId: uuidBytes(acc.accountId),
      params: config.kdf.newParams(),
      isolate: config.kdfInIsolate,
    );
    await _pinLock.run(() => q.writePinSlot(slot));
  }

  /// Deletes the PIN slot and its failure counter.
  Future<void> disablePin() async {
    final q = _quick;
    if (q == null) return;
    await _pinLock.run(q.deletePin);
  }

  /// Unlocks with the PIN. False when no PIN slot exists or the master password is due
  /// ([quickUnlockNeedsPassword]). Throws [LisoPinException] on a wrong PIN; after
  /// [PinPolicy.maxAttempts] wrong PINs in a row the slot is deleted (`attemptsLeft == 0`).
  Future<bool> unlockWithPin(String pin) async {
    final acc = _acc;
    if (isUnlocked) return true;
    final amk = await _openPinSlotCounted(pin);
    if (amk == null) return false;
    if (isUnlocked) {
      cr.wipe(amk);
      return true;
    }
    await _startUnlocked(await _openKeysOrClearLegacy(acc.info, amk));
    return true;
  }

  /// Re-authentication with the PIN: opens the PIN slot (counting attempts like
  /// [unlockWithPin]) and, when unlocked, checks the AMK equals the one in memory. False when
  /// no usable PIN slot exists; throws [LisoPinException] on a wrong PIN.
  Future<bool> verifyPin(String pin) async {
    final amk = await _openPinSlotCounted(pin);
    if (amk == null) return false;
    try {
      final k = _keyring?.account;
      return k == null || cr.bytesEqual(amk, k.amk);
    } finally {
      cr.wipe(amk);
    }
  }

  /// The failure counter goes up before Argon2id runs, so ending the process mid-attempt still
  /// counts; it resets on success.
  Future<Uint8List?> _openPinSlotCounted(String pin) => _pinLock.run(() async {
    final acc = _acc;
    final q = _quick;
    if (q == null || !q.pinPresent || quickUnlockNeedsPassword) return null;
    if (!RegExp(r'^[0-9]{6,64}$').hasMatch(pin)) {
      throw LisoInvalidPinException(
        RegExp(r'^[0-9]*$').hasMatch(pin)
            ? PinProblem.tooShort
            : PinProblem.notDigits,
      );
    }
    final slot = await q.readPinSlot();
    if (slot == null) return null;
    if (await q.readFailures() >= PinPolicy.maxAttempts) {
      await q.deletePin(); // a previous run ended between the last failure and the delete
      throw const LisoPinException(attemptsLeft: 0);
    }
    final n = await q.bumpFailures();
    final Uint8List amk;
    try {
      amk = await openPinSlotOffloaded(
        pin: pin,
        slot: slot,
        accountId: uuidBytes(acc.accountId),
        isolate: config.kdfInIsolate,
      );
    } on cr.LisoCryptoException catch (e) {
      if (n >= PinPolicy.maxAttempts || e.code != cr.LisoErrorCode.authFailed) {
        await q.deletePin();
        throw const LisoPinException(attemptsLeft: 0);
      }
      throw LisoPinException(attemptsLeft: PinPolicy.maxAttempts - n);
    }
    await q.resetFailures();
    return amk;
  });

  // ------------------------------------------------------------------ passkey (SPEC §4.6)

  /// Whether this device can create passkeys (feature detection; PRF support is only known
  /// after [addPasskey]).
  Future<bool> get passkeyAvailable async {
    final a = config.passkeyAuthenticator;
    if (a == null) return false;
    try {
      return await a.isAvailable;
    } on Object {
      return false;
    }
  }

  /// Passkeys enrolled for unlock on this device (device-local, never synced).
  List<PasskeyInfo> get passkeys => [
    for (final e in _quick?.passkeys ?? const <PasskeySlotEntry>[]) e.info,
  ];

  bool get passkeyEnabled => _quick?.passkeys.isNotEmpty ?? false;

  /// Whether [unlockWithPasskey] can work now: a slot exists, the master password was used
  /// within [PinPolicy.freshness], and an authenticator is configured.
  bool get passkeyUsable =>
      passkeyEnabled &&
      !quickUnlockNeedsPassword &&
      config.passkeyAuthenticator != null;

  /// Creates a passkey and adds a passkey slot for it. Must be unlocked; the caller
  /// re-authenticates with the master password first. Returns null when the user cancelled.
  /// Throws [LisoPasskeyPrfUnsupportedException] when the passkey gives no PRF output (nothing
  /// is stored then) and [LisoUnsupportedException] without an authenticator.
  Future<PasskeyInfo?> addPasskey({String? label, String? userName}) async {
    final a =
        config.passkeyAuthenticator ??
        (throw const LisoUnsupportedException('passkeys are not available'));
    final acc = _acc;
    final amk = keys.amk;
    final q = _quick ??= QuickUnlockStore(config.keyStore, acc.accountId);
    final existing = await q.readPasskeys();
    final rpId = a.rpId;
    // Every passkey slot on a device shares one PRF salt (SPEC §4.6), so a single assertion
    // with `eval.first` serves any of its credentials; the outputs still differ per credential.
    final sameRp = existing.where((e) => e.parsed.rpId == rpId);
    final salt = sameRp.isEmpty
        ? cr.randomBytes(32)
        : Uint8List.fromList(sameRp.first.parsed.prfSalt);
    final name = userName ?? 'Liso ${acc.info.lisoId}';
    final created = await a.create(
      rpId: rpId,
      challenge: cr.randomBytes(32),
      // A fresh handle per credential, so a new passkey never replaces an older one in a
      // synced passkey provider (same rp id and user handle overwrite).
      userHandle: cr.randomBytes(16),
      userName: name,
      userDisplayName: name,
      prfSalt: salt,
      excludeCredentialIds: [
        for (final e in existing)
          if (e.parsed.rpId == rpId) Uint8List.fromList(e.parsed.credentialId),
      ],
    );
    if (created == null) return null;
    var prf = created.prfOutput;
    if (prf == null || prf.length != 32) {
      if (created.prfEnabled == false) {
        throw const LisoPasskeyPrfUnsupportedException();
      }
      // Most platforms only report `prf.enabled` at create; evaluate it with one assertion.
      final got = await a.assertion(
        rpId: rpId,
        challenge: cr.randomBytes(32),
        allow: [
          PasskeyCredentialRequest(
            credentialId: created.credentialId,
            prfSalt: salt,
          ),
        ],
      );
      if (got == null) return null;
      if (!cr.bytesEqual(got.credentialId, created.credentialId)) {
        throw const LisoPasskeyException('a different passkey answered');
      }
      prf = got.prfOutput;
    }
    if (prf == null || prf.length != 32) {
      throw const LisoPasskeyPrfUnsupportedException();
    }
    final Uint8List slot;
    try {
      slot = cr.createPasskeySlot(
        prfOutput: prf,
        prfSalt: salt,
        rpId: rpId,
        credentialId: created.credentialId,
        amk: amk,
        accountId: uuidBytes(acc.accountId),
      );
    } on cr.LisoCryptoException catch (e) {
      throw LisoPasskeyException('cannot store this passkey: ${e.code.name}');
    } finally {
      cr.wipe(prf);
    }
    final entry = PasskeySlotEntry(
      slot: slot,
      label: label ?? '',
      createdAtMs: clock.nowMs(),
    );
    await q.writePasskeys([
      for (final e in await q.readPasskeys())
        if (e.id != entry.id) e,
      entry,
    ]);
    return entry.info;
  }

  /// Updates the display label for the enrolled passkey with credential id [id] (base64url).
  /// Returns the updated [PasskeyInfo], or null when no passkey with [id] exists.
  Future<PasskeyInfo?> renamePasskey(String id, String label) async {
    final q = _quick;
    if (q == null) return null;
    final trimmed = label.trim();
    final entries = await q.readPasskeys();
    PasskeySlotEntry? updated;
    final next = <PasskeySlotEntry>[];
    for (final e in entries) {
      if (e.id == id) {
        updated = PasskeySlotEntry(
          slot: e.slot,
          label: trimmed,
          createdAtMs: e.createdAtMs,
        );
        next.add(updated);
      } else {
        next.add(e);
      }
    }
    if (updated == null) return null;
    await q.writePasskeys(next);
    return updated.info;
  }

  /// Removes the passkey slot with credential id [id] (base64url). The credential itself stays
  /// in the user's passkey provider; it simply no longer unlocks Liso on this device.
  Future<void> removePasskey(String id) async {
    final q = _quick;
    if (q == null) return;
    await q.writePasskeys([
      for (final e in await q.readPasskeys())
        if (e.id != id) e,
    ]);
  }

  /// Removes every passkey slot on this device.
  Future<void> removeAllPasskeys() async => _quick?.deletePasskeys();

  /// Unlocks with a passkey. False when no usable slot exists, the master password is due
  /// ([quickUnlockNeedsPassword]) or the user cancelled. Throws
  /// [LisoPasskeyPrfUnsupportedException] when the authenticator returned no PRF output and
  /// [LisoAuthException] when the PRF output does not open the slot.
  Future<bool> unlockWithPasskey() async {
    final acc = _acc;
    if (isUnlocked) return true;
    final amk = await _openPasskeySlot();
    if (amk == null) return false;
    if (isUnlocked) {
      cr.wipe(amk);
      return true;
    }
    await _startUnlocked(await _openKeysOrClearLegacy(acc.info, amk));
    return true;
  }

  /// Re-authentication with a passkey: opens a passkey slot and, when unlocked, checks the AMK
  /// equals the one in memory. False when cancelled or no usable slot exists.
  Future<bool> verifyPasskey() async {
    final amk = await _openPasskeySlot();
    if (amk == null) return false;
    try {
      final k = _keyring?.account;
      return k == null || cr.bytesEqual(amk, k.amk);
    } finally {
      cr.wipe(amk);
    }
  }

  Future<Uint8List?> _openPasskeySlot() async {
    final acc = _acc;
    final a = config.passkeyAuthenticator;
    final q = _quick;
    if (a == null || q == null || quickUnlockNeedsPassword) return null;
    final entries = await q.readPasskeys();
    if (entries.isEmpty) return null;
    // One prompt per rp id; in practice every slot on a device has the same one.
    final rpId = entries.any((e) => e.parsed.rpId == a.rpId)
        ? a.rpId
        : entries.first.parsed.rpId;
    final candidates = [
      for (final e in entries)
        if (e.parsed.rpId == rpId) e,
    ];
    final got = await a.assertion(
      rpId: rpId,
      challenge: cr.randomBytes(32),
      allow: [
        for (final e in candidates)
          PasskeyCredentialRequest(
            credentialId: Uint8List.fromList(e.parsed.credentialId),
            prfSalt: Uint8List.fromList(e.parsed.prfSalt),
          ),
      ],
    );
    if (got == null) return null;
    final prf = got.prfOutput;
    if (prf == null || prf.length != 32) {
      throw const LisoPasskeyPrfUnsupportedException();
    }
    try {
      final match = candidates.where(
        (e) => cr.bytesEqual(e.parsed.credentialId, got.credentialId),
      );
      if (match.isEmpty) {
        throw const LisoAuthException(
          'this passkey is not set up on this device',
        );
      }
      try {
        return cr.openPasskeySlot(
          prfOutput: prf,
          slot: match.first.slot,
          accountId: uuidBytes(acc.accountId),
        );
      } on cr.LisoCryptoException {
        throw const LisoAuthException('the passkey did not open the vault');
      }
    } finally {
      cr.wipe(prf);
    }
  }

  Future<void> _markPasswordUsed() async {
    final acc = _account;
    if (acc == null) return;
    final q = _quick ??= QuickUnlockStore(config.keyStore, acc.accountId);
    await q.markPassword(clock.nowMs());
  }

  /// A new account on this device: drops quick-unlock keys a previous session may have left.
  Future<void> _resetQuickUnlock(
    String accountId, {
    required bool passwordUsed,
  }) async {
    final q = _quick = QuickUnlockStore(config.keyStore, accountId);
    await q.wipe();
    if (passwordUsed) await q.markPassword(clock.nowMs());
  }

  Future<void> _startUnlocked(
    AccountKeys k, {
    SessionResponse? session,
    bool startSync = true,
  }) async {
    final acc = _acc;
    _keyring = KeyRing(k);
    final engine = _engine = VaultEngine(
      store: store,
      keys: _keyring!,
      deviceId: acc.deviceId,
      clock: clock,
    );
    engine.sharedGrantOpener = identities.opener(
      k,
      onUnverifiedSigner: (vaultId, epoch, signer) {
        if (!_syncCtl.isClosed) {
          _syncCtl.add(
            SyncUnverifiedEpochSigner(
              vaultId: vaultId,
              epoch: epoch,
              signerAccountId: signer.accountId,
            ),
          );
        }
      },
    );
    _subs.add(engine.changes.listen(_changeCtl.add));
    final a = api;
    if (a != null) {
      // A socket kept open while locked (keepAccountSocketWhenLocked) carries on: same
      // device-key session, no reconnect. Anything else that was announced while locked is
      // caught up by the first full sync below.
      final kept = _keptSocketFor(acc);
      _cancelLockedWatch();
      final SessionManager s;
      if (kept != null) {
        s = kept;
      } else {
        final seed = await config.keyStore.read(_deviceKeyName(acc.accountId));
        if (seed == null) {
          await _teardown();
          throw const LisoStateException('device key missing; sign in again');
        }
        final SessionManager fresh;
        try {
          fresh = _sessionFromSeed(acc, a, seed);
        } on cr.LisoCryptoException catch (e) {
          if (e.code == cr.LisoErrorCode.unsupported) {
            await signOut();
            throw const LisoLegacyDataClearedException();
          }
          await _teardown();
          throw const LisoSecurityException(
            'malformed device key; sign in again',
          );
        } finally {
          cr.wipe(seed);
        }
        // A locked-mode socket may have opened while the key was read.
        final raced = _keptSocketFor(acc);
        _cancelLockedWatch();
        if (raced != null) {
          fresh.dispose();
          s = raced;
        } else {
          await _closeSocket();
          s = _session = fresh;
          _attachSocket(a, s);
        }
      }
      if (session != null) s.adopt(session);
      _sync = SyncEngine(
        api: a,
        engine: engine,
        store: store,
        accountId: acc.accountId,
        deviceId: acc.deviceId,
        socket: _socket,
        clock: clock,
      );
      _subs.add(_sync!.events.listen(_onSyncEvent));
    }
    try {
      await engine.loadAll();
    } on Object {
      await _teardown(
        keepSocket: _keepSocketWhenLocked && config.connectSocket,
      );
      rethrow;
    }
    _setState(LisoState.unlocked);
    final accountUpdated = _accountUpdatedWhileLocked;
    _changedWhileLocked = false;
    _accountUpdatedWhileLocked = false;
    if (startSync) await _startSync();
    if (accountUpdated) unawaited(refreshAccount().catchError((Object _) {}));
  }

  // ------------------------------------------------------------------ account socket

  /// Builds the session from the stored device key (Ed25519 + ML-DSA-65; no AMK). Throws
  /// [cr.LisoCryptoException] for a malformed key. The caller wipes [seed].
  SessionManager _sessionFromSeed(
    StoredAccount acc,
    ApiClient a,
    Uint8List seed,
  ) {
    final decoded = decodeDeviceSeedV2(seed);
    final kp = cr.signingKeyPairFromSeed(decoded.ed25519Seed);
    final pqKp = cr.mldsa65KeyPairFromSeed(decoded.mldsa65Seed);
    cr.wipe(decoded.ed25519Seed);
    cr.wipe(decoded.mldsa65Seed);
    cr.wipe(kp.seed);
    cr.wipe(pqKp.seed);
    return SessionManager(
      api: a,
      accountId: acc.accountId,
      deviceId: acc.deviceId,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: pqKp.secretKey,
      pqDevicePublicKey: pqKp.publicKey,
      clock: clock,
    );
  }

  /// The session of a socket kept open while locked for [acc], or null.
  SessionManager? _keptSocketFor(StoredAccount acc) {
    final s = _session;
    if (_socket == null || s == null) return null;
    if (s.accountId == acc.accountId && s.deviceId == acc.deviceId) return s;
    return null;
  }

  /// Creates the account socket for [s] (not started) and wires the listeners that live as
  /// long as the socket: approval events and the status stream.
  AccountSocket _attachSocket(ApiClient a, SessionManager s) {
    final sock = _socket = AccountSocket(
      api: a,
      session: s,
      connector: config.webSocketConnector,
    );
    _socketSubs
      ..add(sock.events.listen(approvals.handleSocketEvent))
      ..add(
        sock.statusChanges.listen((st) {
          if (!_socketStatusCtl.isClosed) _socketStatusCtl.add(st);
        }),
      );
    return sock;
  }

  /// Closes the account socket and its session (they always go together).
  Future<void> _closeSocket() async {
    _cancelLockedWatch();
    final subs = [..._socketSubs];
    _socketSubs.clear();
    for (final s in subs) {
      await s.cancel();
    }
    final sock = _socket;
    _socket = null;
    if (sock != null) await sock.dispose();
    _session?.dispose();
    _session = null;
  }

  void _cancelLockedWatch() {
    final subs = [..._lockedSubs];
    _lockedSubs.clear();
    for (final s in subs) {
      unawaited(s.cancel());
    }
  }

  /// While locked, only revocation and account deletion act at once (they wipe this device);
  /// approval events flow through [approvals]. Everything else needs vault keys and waits for
  /// the full sync at unlock.
  void _watchWhileLocked(AccountSocket sock) {
    _cancelLockedWatch();
    _lockedSubs
      ..add(sock.events.listen(_onLockedSocketEvent))
      ..add(
        sock.statusChanges.listen((st) {
          if (st != AccountSocketStatus.closed) return;
          if (sock.lastCloseCode == LisoWsClose.deviceRevoked) {
            _onSyncEvent(const SyncDeviceRevoked());
          } else if (sock.lastCloseCode == LisoWsClose.accountDeleted) {
            _onSyncEvent(const SyncAccountDeleted());
          }
        }),
      );
  }

  void _onLockedSocketEvent(WsServerMessage e) {
    switch (e) {
      case DeviceRevokedEvent(:final deviceId):
        _onSyncEvent(
          deviceId == _account?.deviceId
              ? const SyncDeviceRevoked()
              : SyncOtherDeviceRevoked(deviceId),
        );
      case ApprovalRequestedEvent() || ApprovalClosedEvent():
        break; // forwarded to [approvals] by the socket listener
      case AccountUpdatedEvent():
        _accountUpdatedWhileLocked = true;
        _changedWhileLocked = true;
      default:
        // vault_changed, membership_changed, invites: they need the vault keys, so the full
        // sync at unlock picks them up. Nothing here touches vault data while locked.
        _changedWhileLocked = true;
    }
  }

  /// Opt-in for approver devices (approvals plan §6.5.3): when true, [lock] keeps the account
  /// socket open (and [openAccountSocketWhileLocked] opens it on a locked cold start). The
  /// socket authenticates with the device key, never the AMK (PLAN §5.2). While locked it only
  /// delivers approval events ([AgentApprovalService.events]) and acts on revocation and
  /// account deletion; vault changes are deferred to the full sync at unlock. Setting it to
  /// false while locked closes the socket; setting it to true while locked opens it.
  bool get keepAccountSocketWhenLocked => _keepSocketWhenLocked;
  set keepAccountSocketWhenLocked(bool keep) {
    if (_keepSocketWhenLocked == keep) return;
    _keepSocketWhenLocked = keep;
    if (isUnlocked) return;
    if (keep) {
      unawaited(openAccountSocketWhileLocked().catchError((Object _) => false));
    } else {
      unawaited(_closeSocket());
    }
  }

  /// Whether the account socket is open while the vault is locked.
  bool get hasAccountSocketWhileLocked => !isUnlocked && _socket != null;

  /// Whether a vault or account change was announced while locked (caught up at unlock).
  bool get changedWhileLocked => _changedWhileLocked;

  /// Status changes of the account socket, locked or unlocked (for example to list pending
  /// approvals again after a reconnect).
  Stream<AccountSocketStatus> get accountSocketStatus =>
      _socketStatusCtl.stream;

  /// The account socket's current status.
  AccountSocketStatus get accountSocketStatusNow =>
      _socket?.status ?? AccountSocketStatus.disconnected;

  /// Reconnects the account socket now if it is down (for example on app resume).
  void reconnectAccountSocket() => _socket?.reconnectNow();

  /// Opens the account socket while locked, for an approver device that starts locked. Returns
  /// whether a socket is open (or opening). Does nothing unless [keepAccountSocketWhenLocked],
  /// a synced account and the locked state. Never reads vault data.
  Future<bool> openAccountSocketWhileLocked() async {
    final acc = _account;
    if (!_keepSocketWhenLocked ||
        acc == null ||
        acc.localOnly ||
        isUnlocked ||
        !config.connectSocket) {
      return false;
    }
    if (_socket != null) {
      _socket!.reconnectNow();
      return true;
    }
    final a = api;
    if (a == null) return false;
    final seed = await config.keyStore.read(_deviceKeyName(acc.accountId));
    if (seed == null) return false;
    final SessionManager s;
    try {
      s = _sessionFromSeed(acc, a, seed);
    } on Object {
      return false;
    } finally {
      cr.wipe(seed);
    }
    if (isUnlocked ||
        _socket != null ||
        !_keepSocketWhenLocked ||
        !identical(_account, acc)) {
      s.dispose();
      return _socket != null;
    }
    _session = s;
    final sock = _attachSocket(a, s);
    _watchWhileLocked(sock);
    sock.start();
    return true;
  }

  Future<void> _startSync() async {
    final s = _sync;
    if (s == null) return;
    await s.start(connectSocket: config.connectSocket);
    if (!config.connectSocket) return;
    // with a socket, the first full sync runs when it connects
  }

  void _onSyncEvent(SyncEvent e) {
    if (!_syncCtl.isClosed) _syncCtl.add(e);
    switch (e) {
      case SyncDeviceRevoked():
        unawaited(_wipeUnlessMoved());
      case SyncAccountDeleted():
        unawaited(_wipeUnlessMoved());
      case SyncError(:final error):
        unawaited(moves.noticeFromError(error).catchError((Object _) => null));
      case SyncAccountUpdated():
        unawaited(refreshAccount().catchError((Object _) {}));
      default:
        break;
    }
  }

  /// A device that knows its account moved follows it instead of wiping itself when the old
  /// server ends the account (move plan §5.4, invariant 8).
  Future<void> _wipeUnlessMoved() async {
    try {
      if (await moves.knownNotice() != null) return;
    } on Object {
      // fall through: no readable notice
    }
    await _wipeAfterRemoteEnd();
  }

  Future<void> _wipeAfterRemoteEnd() async {
    if (_account == null) return;
    await signOut();
  }

  /// Runs a full sync now (refresh vaults, flush, catch up). Throws on failure.
  Future<void> syncNow() async {
    final s = _sync;
    if (s == null) return;
    await s.syncAll();
  }

  /// Re-reads the account (bundle after a password change elsewhere, admin flag).
  Future<void> refreshAccount() async {
    final a = api;
    final acc = _account;
    if (a == null || acc == null || _session == null) return;
    final info = await a.account();
    _checkSameIdentity(acc, info);
    acc.info = info;
    await acc.save(store);
  }

  /// C11b: the identity and PQ sharing keys never change for an account; a different one means
  /// a hostile or broken server, and caching it would let it swap keys on the next unlock.
  /// Applies to every server response that replaces the cached [AccountInfo].
  static void _checkSameIdentity(StoredAccount acc, AccountInfo info) {
    if (info.accountId != acc.accountId ||
        info.identityPubkey != acc.info.identityPubkey ||
        info.pqIdentityPubkey != acc.info.pqIdentityPubkey ||
        info.pqSharingPubkey != acc.info.pqSharingPubkey) {
      throw const LisoSecurityException(
        'server returned a different identity key',
      );
    }
  }

  // ------------------------------------------------------------------ account changes

  /// Sets or replaces the master password by wrapping the AMK under [newPassword] and pushing
  /// the new bundle (PLAN §5.2). Devices with a cached old slot keep unlocking with the old
  /// password until they sync. When *changing* an existing password, every quick-unlock slot on
  /// this device is removed ([wipeQuickUnlockSlots]); when *adding* a password for the first
  /// time on a passwordless account, existing quick-unlock slots are preserved.
  Future<void> changePassword(String newPassword) async {
    final acc = _acc;
    final hadPassword = hasPassword;
    final slot = await createPasswordSlotOffloaded(
      password: newPassword,
      amk: keys.amk,
      accountId: uuidBytes(acc.accountId),
      params: config.kdf.newParams(),
      isolate: config.kdfInIsolate,
      allowWeakForTesting: config.kdf.allowWeakForTesting,
    );
    await _updateBundle(
      (b) => AccountBundle(
        slots: [
          for (final s in b.slots)
            if (s.type != SlotType.password) s,
          passwordSlotToWire(slot),
        ],
        wrappedKeyset: b.wrappedKeyset,
      ),
    );
    if (hadPassword) await wipeQuickUnlockSlots();
    await _markPasswordUsed();
  }

  Future<void> _updateBundle(
    AccountBundle Function(AccountBundle current) change, {
    Future<RecoveryRotation> Function()? rotation,
    String? newRecoveryAuthPubkey,
    String? newPqRecoveryAuthPubkey,
  }) async {
    final acc = _acc;
    final a = api;
    if (a == null) {
      final b = change(acc.info.bundle);
      acc.info = AccountInfo(
        accountId: acc.info.accountId,
        lisoId: acc.info.lisoId,
        identityPubkey: acc.info.identityPubkey,
        recoveryAuthPubkey:
            newRecoveryAuthPubkey ?? acc.info.recoveryAuthPubkey,
        pqSharingPubkey: acc.info.pqSharingPubkey,
        pqIdentityPubkey: acc.info.pqIdentityPubkey,
        pqRecoveryAuthPubkey:
            newPqRecoveryAuthPubkey ?? acc.info.pqRecoveryAuthPubkey,
        keyBindingSig: acc.info.keyBindingSig,
        pqKeyBindingSig: acc.info.pqKeyBindingSig,
        bundle: b,
        bundleVersion: acc.info.bundleVersion + 1,
        isAdmin: acc.info.isAdmin,
        createdAt: acc.info.createdAt,
      );
      await acc.save(store);
      return;
    }
    for (var attempt = 0; ; attempt++) {
      try {
        final updated = await a.updateBundle(
          BundleUpdateRequest(
            expectedVersion: acc.info.bundleVersion,
            bundle: change(acc.info.bundle),
            recoveryRotation: rotation == null ? null : await rotation(),
          ),
        );
        _checkSameIdentity(acc, updated);
        acc.info = updated;
        await acc.save(store);
        return;
      } on LisoApiException catch (e) {
        if (e.code != ErrorCode.conflict || attempt > 0) rethrow;
        final latest = await a.account();
        _checkSameIdentity(acc, latest);
        acc.info = latest;
      }
    }
  }

  /// Verifies that [phrase] matches this account's current recovery slot without storing the
  /// phrase. Supports recovery-phrase drills and re-generating an Emergency Kit PDF.
  Future<bool> verifyRecoveryPhrase(String phrase) async {
    final acc = _acc;
    Uint8List? seed;
    Uint8List? rkek;
    Uint8List? unwrapped;
    try {
      seed = await mnemonicToSeedOffloaded(
        phrase,
        isolate: config.kdfInIsolate,
      );
      rkek = cr.deriveRecoveryKek(seed);
      final recSlot = acc.info.bundle.slots
          .where((s) => s.type == SlotType.recovery)
          .firstOrNull;
      if (recSlot == null) return false;
      unwrapped = cr.openRecoverySlot(
        slot: recoverySlotFromWire(recSlot),
        recoveryKek: rkek,
        accountId: uuidBytes(acc.accountId),
      );
      return cr.bytesEqual(unwrapped, keys.amk);
    } on Object {
      return false;
    } finally {
      if (seed != null) cr.wipe(seed);
      if (rkek != null) cr.wipe(rkek);
      if (unwrapped != null) cr.wipe(unwrapped);
    }
  }

  /// Replaces an exposed recovery phrase without changing identity or memberships (PLAN §5.1).
  /// Defaults to 24 words. Returns the new phrase to show once.
  ///
  /// When [preserveQuickUnlock] is true (used when minting an initial backup phrase that was
  /// never shown to the user during deferred onboarding), existing quick-unlock slots are kept
  /// intact so passwordless accounts do not lose their only local unlock method.
  Future<String> rotateRecoveryPhrase({
    int words = 24,
    bool preserveQuickUnlock = false,
  }) async {
    final acc = _acc;
    final phrase = cr.generateMnemonic(words: words);
    final seed = await mnemonicToSeedOffloaded(
      phrase,
      isolate: config.kdfInIsolate,
    );
    final rkek = cr.deriveRecoveryKek(seed);
    final rauth = cr.deriveRecoveryAuthKeyPair(seed);
    final pqRauth = cr.derivePqRecoveryAuthKeyPair(seed);
    cr.wipe(seed);
    try {
      final slot = cr.createRecoverySlot(
        recoveryKek: rkek,
        amk: keys.amk,
        accountId: uuidBytes(acc.accountId),
      );
      final newPub = b64(rauth.publicKey);
      final newPqPub = b64(pqRauth.publicKey);
      await _updateBundle(
        (b) => AccountBundle(
          slots: [
            recoverySlotToWire(slot),
            for (final s in b.slots)
              if (s.type != SlotType.recovery) s,
          ],
          wrappedKeyset: b.wrappedKeyset,
        ),
        newRecoveryAuthPubkey: newPub,
        newPqRecoveryAuthPubkey: newPqPub,
        rotation: () async {
          final ch = await requireApi.challenge();
          final st = RecoveryRotateStatement(
            challenge: ch.challenge,
            accountId: acc.accountId,
            newRecoveryAuthPubkey: newPub,
            newPqRecoveryAuthPubkey: newPqPub,
          );
          final msg = signingBytes(
            SignaturePurpose.recoveryRotate,
            st.toJson(),
          );
          return RecoveryRotation(
            newRecoveryAuthPubkey: newPub,
            newPqRecoveryAuthPubkey: newPqPub,
            challenge: ch.challenge,
            signature: b64(cr.signDetached(msg, rauth.secretKey)),
            pqSignature: b64(
              cr.mldsa65Sign(
                msg,
                pqRauth.secretKey,
                publicKey: pqRauth.publicKey,
              ),
            ),
          );
        },
      );
      if (!preserveQuickUnlock) await wipeQuickUnlockSlots();
      return phrase;
    } finally {
      cr.wipe(rkek);
      cr.wipe(rauth.secretKey);
      cr.wipe(rauth.seed);
      cr.wipe(pqRauth.secretKey);
      cr.wipe(pqRauth.seed);
    }
  }

  /// Deletes the account on the server (owned vaults, files, devices) and wipes this device.
  /// The server answers `owner_transfer_required` when the account owns shared vaults with other
  /// members and [deleteOwnedSharedVaults] is false.
  Future<AccountDeleteResponse?> deleteAccount({
    bool deleteOwnedSharedVaults = false,
  }) async {
    final acc = _acc;
    final k = keys;
    AccountDeleteResponse? res;
    final a = api;
    if (a != null) {
      // Close the account socket first: the server closes it (4004) while answering, and some
      // proxies then drop the HTTP response.
      await _sync?.stop();
      final ch = await a.challenge();
      final st = AccountDeleteStatement(
        challenge: ch.challenge,
        accountId: acc.accountId,
      );
      final delMsg = signingBytes(SignaturePurpose.accountDelete, st.toJson());
      try {
        res = await a.deleteAccount(
          AccountDeleteRequest(
            challenge: ch.challenge,
            signature: b64(cr.signDetached(delMsg, k.keyset.identitySecretKey)),
            pqSignature: b64(
              cr.mldsa65Sign(
                delMsg,
                k.keyset.pqIdentitySecretKey,
                publicKey: k.pqIdentityPublicKey,
              ),
            ),
            deleteOwnedSharedVaults: deleteOwnedSharedVaults ? true : null,
          ),
        );
      } on LisoNetworkException {
        // The response was lost: the account is gone if the server no longer knows it.
        try {
          await a.account();
          rethrow;
        } on LisoApiException catch (e) {
          if (e.status != 401 && e.status != 404) rethrow;
        }
      } on LisoApiException {
        await _startSync();
        rethrow;
      }
    }
    await signOut();
    return res;
  }

  /// Admin only: a one-time registration invite code for this self-hosted server.
  Future<RegistrationInviteResponse> createRegistrationInvite({
    int? expiresInSeconds,
  }) => requireApi.createRegistrationInvite(expiresInSeconds: expiresInSeconds);

  // ------------------------------------------------------------------ lock / sign out

  /// Locks: stops sync, overwrites the AMK, keyset, vault keys and the plaintext index.
  Future<void>? _locking;

  /// Re-entrant: a second call while the first is tearing down (app pause then detach, idle
  /// timer plus OS lock) joins it instead of iterating the same subscriptions again.
  Future<void> lock() {
    final pending = _locking;
    if (pending != null) return pending;
    if (!isUnlocked) return Future.value();
    final run = () async {
      try {
        await _teardown(
          keepSocket: _keepSocketWhenLocked && config.connectSocket,
        );
        _setState(_account == null ? LisoState.noAccount : LisoState.locked);
      } finally {
        _locking = null;
      }
    }();
    return _locking = run;
  }

  /// Stops sync and drops the vault keys. With [keepSocket] (and a socket to keep) the account
  /// socket and its device-key session stay open in locked mode; otherwise they close too.
  Future<void> _teardown({bool keepSocket = false}) async {
    // Detach the list before awaiting so a concurrent teardown cannot hit a list that is being
    // cleared under its iterator.
    final subs = [..._subs];
    _subs.clear();
    for (final s in subs) {
      await s.cancel();
    }
    final keep = keepSocket && _socket != null && _session != null;
    if (!keep) _cancelLockedWatch();
    final sync = _sync;
    _sync = null;
    if (sync != null) await sync.dispose(keepSocket: keep);
    if (keep) {
      _watchWhileLocked(_socket!);
    } else {
      await _closeSocket();
    }
    final e = _engine;
    _engine = null;
    if (e != null) await e.close();
    _keyring?.dispose();
    _keyring = null;
    // Decrypted agent-approval requests go with the keys.
    approvals.forgetFetched();
  }

  /// Removes the account from this device: wipes the local store and the device keys. Used for
  /// sign-out, revocation and account deletion.
  Future<void> signOut() async {
    final acc = _account;
    await _teardown();
    if (acc != null) {
      await config.keyStore.delete(_deviceKeyName(acc.accountId));
      await _deleteBiometricItem(acc, false);
      await _deleteBiometricItem(acc, true);
      try {
        await (_quick ?? QuickUnlockStore(config.keyStore, acc.accountId))
            .wipe();
      } on Object {
        // nothing stored
      }
    }
    await store.wipe();
    _account = null;
    _quick = null;
    _identities = null;
    _api?.close();
    _api = null;
    _setState(LisoState.noAccount);
  }

  /// Locks and closes the store.
  Future<void> close() async {
    await _teardown();
    await store.close();
    _api?.close();
    await _stateCtl.close();
    await _syncCtl.close();
    await _changeCtl.close();
    await _socketStatusCtl.close();
    await approvals.dispose();
  }
}

/// What this account may use. The open server has no plans: everything it supports is allowed.
class LisoEntitlements {
  const LisoEntitlements({
    required this.files,
    required this.pairing,
    required this.maxRecordBytes,
    this.serverVersion,
  });

  static const LisoEntitlements localOnly = LisoEntitlements(
    files: true,
    pairing: false,
    maxRecordBytes: LisoLimits.maxRecordCiphertextBytes,
  );

  final bool files;
  final bool pairing;
  final int maxRecordBytes;
  final String? serverVersion;
}
