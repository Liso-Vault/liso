// SPDX-License-Identifier: Apache-2.0
/// Cross-SDK interop helper: drives one or more Dart [Liso] instances over a line protocol so the
/// TypeScript interop test (`packages/liso-sync-ts/test/interop`) can run Dart and TS clients
/// against the same sync server.
///
///     dart run tool/interop_peer.dart <repo-root>
///
/// Requests (stdin, one JSON object per line): `{"id": 1, "cmd": "open", "name": "d1", ...}`.
/// Responses (stdout, one per request): `@@{"id": 1, "ok": true, "result": ...}` or
/// `@@{"id": 1, "ok": false, "error": "..."}`. Other stdout lines are logs. Test use only: it
/// prints recovery phrases and pairing codes it is asked for, never keys.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

final Map<String, Liso> _lisos = {};
final Map<String, PairingNewDeviceSession> _newDevice = {};
final Map<String, PairingApproverSession> _approver = {};
late PackRegistry _packs;

Future<void> main(List<String> args) async {
  final root = args.isEmpty ? Directory.current.path : args.first;
  final packDirs = Directory(
    '$root/packs',
  ).listSync().whereType<Directory>().map((d) => d.path).toList()..sort();
  _packs = PackRegistry.loadBundled(packDirs);
  final pending = <Future<void>>[];
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line.trim().isEmpty) continue;
    final req = jsonDecode(line) as Map<String, Object?>;
    pending.add(_serve(req));
    if (req['cmd'] == 'exit') break;
  }
  await Future.wait(pending);
  for (final l in _lisos.values) {
    await l.close();
  }
  exit(0);
}

Future<void> _serve(Map<String, Object?> req) async {
  final id = req['id'];
  try {
    final result = await _handle(req);
    _reply({'id': id, 'ok': true, 'result': result});
  } on Object catch (e) {
    _reply({'id': id, 'ok': false, 'error': '${e.runtimeType}: $e'});
  }
}

void _reply(Map<String, Object?> m) => stdout.writeln('@@${jsonEncode(m)}');

Liso _l(Map<String, Object?> req) =>
    _lisos[req['name']] ?? (throw StateError('no instance ${req['name']}'));

Map<String, Object?> _info(Liso l) => {
  'accountId': l.accountId,
  'deviceId': l.deviceId,
  'personalVaultId': l.personalVaultId,
  'lisoId': l.lisoId,
};

Map<String, Object?> _identity(PinnedIdentity p) => {
  ...p.toJson(),
  'trust': p.trust.name,
};

Future<Object?> _handle(Map<String, Object?> req) async {
  switch (req['cmd']) {
    case 'exit':
      return null;
    case 'open':
      final l = await Liso.open(
        LisoConfig(
          store: MemoryLocalStore(),
          keyStore: InMemorySecureKeyStore(),
          serverUrl: Uri.parse(req['serverUrl']! as String),
          platform: DevicePlatform.fromJson(
            (req['platform'] as String?) ?? 'cli',
          ),
          deviceName: req['deviceName'] as String?,
          kdf: LisoKdfConfig.testing,
          connectSocket: false,
          packs: _packs,
        ),
      );
      _lisos[req['name']! as String] = l;
      return null;
    case 'create':
      final phrase = await _l(req).createAccount(
        password: req['password']! as String,
        setupCode: req['setupCode'] as String?,
      );
      return {'phrase': phrase, ..._info(_l(req))};
    case 'recover':
      await _l(req).recoveryLogin(recoveryPhrase: req['phrase']! as String);
      await _l(req).syncNow();
      return _info(_l(req));
    case 'info':
      return _info(_l(req));
    case 'unlock':
      final l = _l(req);
      await l.lock();
      await l.unlockWithPassword(req['password']! as String);
      return null;
    case 'sync':
      await _l(req).syncNow();
      return null;
    case 'createFolder':
      final l = _l(req);
      final f = await l.folders.create(
        (req['vaultId'] as String?) ?? l.personalVaultId,
        req['folderName']! as String,
      );
      return f.id;
    case 'createItem':
      final l = _l(req);
      final item = await l.items.create(
        vaultId: req['vaultId'] as String?,
        templateId: req['templateId']! as String,
        title: req['title']! as String,
        values: (req['values'] as Map<String, Object?>?) ?? const {},
        folderId: req['folderId'] as String?,
        urls: [
          for (final u in (req['urls'] as List<Object?>?) ?? const [])
            ItemUrl.fromJson({'url': u, 'match': 'domain'}),
        ],
      );
      return item.id;
    case 'editItem':
      final l = _l(req);
      final vaultId = (req['vaultId'] as String?) ?? l.personalVaultId;
      final id = req['itemId']! as String;
      for (final e
          in ((req['fields'] as Map<String, Object?>?) ?? const {}).entries) {
        await l.items.setField(vaultId, id, e.key, e.value);
      }
      final title = req['title'] as String?;
      if (title != null) {
        final cur = l.items.get(vaultId, id)!;
        await l.items.save(vaultId, patchItem(cur, {'title': title}));
      }
      return null;
    case 'records':
      final l = _l(req);
      return [
        for (final v in l.engine.vaults)
          for (final r in l.engine.records(v.vaultId))
            if (r.payload != null)
              {
                'vault_id': r.vaultId,
                'record_id': r.recordId,
                'record_type': r.recordType,
                'dirty': r.dirty,
                'payload': r.payload!.toJson(),
              },
      ];
    case 'totp':
      final l = _l(req);
      final item = l.items.get(
        (req['vaultId'] as String?) ?? l.personalVaultId,
        req['itemId']! as String,
      )!;
      final f = item.fields.firstWhere((f) => f.id == req['fieldId']);
      final v = TotpValue.fromJson(fieldValue(f)! as Map<String, Object?>);
      return Otp.totp(v, atMs: req['atMs']! as int);
    case 'uploadFile':
      final l = _l(req);
      final size = req['size']! as int;
      final data = Uint8List(size);
      for (var i = 0; i < size; i++) {
        data[i] = (i * 31 + 7) & 0xff;
      }
      final m = await l.files.upload(
        (req['vaultId'] as String?) ?? l.personalVaultId,
        data,
        name: req['fileName']! as String,
        mime: 'application/octet-stream',
      );
      return m.fileId;
    case 'downloadFile':
      final l = _l(req);
      final vaultId = (req['vaultId'] as String?) ?? l.personalVaultId;
      final fileId = req['fileId']! as String;
      final bytes = await l.files.download(vaultId, fileId);
      final range = await l.files.downloadRange(vaultId, fileId, 70000, 100);
      return {
        'size': bytes.length,
        'sha256': cr.toHex(cr.sha256(bytes)),
        'range': cr.toHex(range),
      };
    case 'createSharedVault':
      return _l(req).sharing.createSharedVault(req['vaultName']! as String);
    case 'invite':
      await _l(req).sharing.invite(
        req['vaultId']! as String,
        req['lisoId']! as String,
        role: VaultRole.fromJson((req['role'] as String?) ?? 'editor'),
      );
      return null;
    case 'acceptInvites':
      final l = _l(req);
      final invites = await l.sharing.pendingInvites();
      for (final i in invites) {
        await l.sharing.acceptInvite(i);
      }
      await l.syncNow();
      return [for (final i in invites) i.invite.vaultId];
    case 'removeMember':
      await _l(req).sharing
          .removeMember(req['vaultId']! as String, req['accountId']! as String);
      await _l(req).syncNow();
      return null;
    case 'rotateKey':
      final l = _l(req);
      await l.sharing.rotateKey(req['vaultId']! as String);
      await l.sharing.reencryptInBackground(req['vaultId']! as String);
      await l.syncNow();
      return null;
    case 'vaultEpoch':
      return _l(req).engine.vault(req['vaultId']! as String).currentEpoch;
    case 'startPairing':
      final s = await _l(req).startPairing();
      _newDevice[req['name']! as String] = s;
      return s.qrText;
    case 'submitCode':
      return _newDevice[req['name']]!.submitCode(req['code']! as String);
    case 'pairingDone':
      final s = _newDevice[req['name']]!;
      await s.done.timeout(const Duration(seconds: 60));
      await _l(req).syncNow();
      return _info(_l(req));
    case 'approvePairing':
      final l = _l(req);
      final s = await l.approvePairing(
        decodePairingQr(req['qrText']! as String),
      );
      _approver[req['name']! as String] = s;
      final peer = await s.peer.timeout(const Duration(seconds: 20));
      return {'code': s.code, 'platform': peer.platform.wire};
    case 'approveDone':
      await _approver[req['name']]!.done.timeout(const Duration(seconds: 60));
      return null;
    // ---------------------------------------------------------------- identity and sharing
    case 'keys':
      final k = _l(req).keys;
      return {
        'identityPubkey': cr.toBase64Url(k.identityPublicKey),
        'pqIdentityPubkey': cr.toBase64Url(k.pqIdentityPublicKey),
        'pqSharingPubkey': cr.toBase64Url(k.pqSharingPublicKey),
        'lisoId': wireLisoId(k.identityPublicKey, k.pqIdentityPublicKey),
      };
    case 'safetyNumber':
      return _l(req).sharing.safetyNumber(req['accountId']! as String);
    case 'identity':
      final p = await _l(req).identities.pinned(req['accountId']! as String);
      return p == null ? null : _identity(p);
    case 'refreshIdentity':
      return _identity(
        await _l(req).identities.refresh(req['accountId']! as String),
      );
    case 'lookupLisoId':
      return _identity(
        await _l(req).identities.lookupLisoId(req['lisoId']! as String),
      );
    case 'pendingInvites':
      return [
        for (final v in await _l(req).sharing.pendingInvites())
          {
            'vaultId': v.invite.vaultId,
            'inviterAccountId': v.invite.inviterAccountId,
            'inviterLisoId': v.inviter.lisoId,
            'safetyNumber': v.safetyNumber,
            'entries': v.invite.sealedVaultKeys,
          },
      ];
    case 'signText':
      return _l(req).signing.signText(req['message']! as String);
    case 'verifyText':
      final r = SigningService.verifyText(
        req['armored']! as String,
        expectedPublicKey: req['expectedPublicKey'] as String?,
        expectedPqPublicKey: req['expectedPqPublicKey'] as String?,
      );
      return {
        'message': r.message,
        'signer': r.signer,
        'publicKey': r.publicKey,
        'pqPublicKey': r.pqPublicKey,
        'alg': r.alg,
      };
    // ---------------------------------------------------------------- recovery
    case 'rotateRecovery':
      return _l(req).rotateRecoveryPhrase(words: (req['words'] as int?) ?? 24);
    case 'verifyRecovery':
      return _l(req).verifyRecoveryPhrase(req['phrase']! as String);
    case 'refreshAccount':
      await _l(req).refreshAccount();
      return {
        'recoveryAuthPubkey': _l(req).account!.info.recoveryAuthPubkey,
        'pqRecoveryAuthPubkey': _l(req).account!.info.pqRecoveryAuthPubkey,
      };
    // ---------------------------------------------------------------- emergency access
    case 'emInvite':
      return (await _l(req).emergency.invite(
        req['lisoId']! as String,
        waitDays: (req['waitDays'] as int?) ?? EmergencyLimits.defaultWaitDays,
      )).toJson();
    case 'emContacts':
      return [for (final g in await _l(req).emergency.contacts()) g.toJson()];
    case 'emGranted':
      return [for (final g in await _l(req).emergency.granted()) g.toJson()];
    case 'emConfirm':
      final l = _l(req);
      final g = (await l.emergency.contacts()).firstWhere(
        (g) => g.grantId == req['grantId'],
      );
      return (await l.emergency.confirm(g)).toJson();
    case 'emOwnedVaults':
      return _l(req).emergency.ownedVaultIds();
    case 'emSyncKeys':
      return _l(req).emergency.syncKeys();
    case 'emAccept':
      return (await _l(req).emergency.accept(req['grantId']! as String))
          .toJson();
    case 'emRequest':
      return (await _l(req).emergency.request(req['grantId']! as String))
          .toJson();
    case 'emApprove':
      return (await _l(req).emergency.approve(req['grantId']! as String))
          .toJson();
    case 'emSafetyNumber':
      return _l(req).emergency.safetyNumber(req['accountId']! as String);
    case 'emOpen':
      final l = _l(req);
      final g = (await l.emergency.granted()).firstWhere(
        (g) => g.grantId == req['grantId'],
      );
      final snap = await l.emergency.open(g);
      return {
        'grantorLisoId': snap.grantor.lisoId,
        'vaults': [
          for (final v in snap.vaults)
            {
              'vault_id': v.vaultId,
              'kind': v.kind,
              'name': v.name,
              'unreadable': v.unreadable,
              'records': [
                for (final r in v.records)
                  {'record_id': r.$1, 'payload': r.$2.toJson()},
              ],
            },
        ],
      };
    case 'close':
      final l = _lisos.remove(req['name']);
      await l?.close();
      return null;
  }
  throw ArgumentError('unknown command ${req['cmd']}');
}
