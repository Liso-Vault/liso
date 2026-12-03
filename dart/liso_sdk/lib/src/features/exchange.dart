// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:liso_contracts/liso_contracts.dart';

import '../core/errors.dart';
import '../liso.dart';
import 'items.dart';
import 'otp.dart';

/// Preview counts from parsing an exchange file before writing anything to the vault.
class ExchangePreview {
  const ExchangePreview({
    required this.format,
    required this.itemCount,
    required this.folderCount,
    required this.passkeyCount,
  });

  final String format;
  final int itemCount;
  final int folderCount;
  final int passkeyCount;
}

/// Result of importing credentials from an open exchange format (FIDO CXF v1 or KeePass 2.x XML).
class ExchangeImportResult {
  const ExchangeImportResult({
    required this.imported,
    required this.skipped,
    required this.foldersCreated,
  });

  final int imported;
  final int skipped;
  final int foldersCreated;
}

/// Interoperable credential exchange:
/// - **FIDO Credential Exchange Format (CXF v1 JSON)** — open standard for logins, passkeys,
///   TOTP, SSH keys, and notes (import & export).
/// - **KeePass 2.x / KeePassXC XML** — full nested-group XML importer with TOTP & custom fields.
class ExchangeService {
  ExchangeService(this.liso);

  final Liso liso;

  /// Returns true if [jsonText] parses as a FIDO CXF JSON document with an `accounts` list.
  static bool isCxfJson(String jsonText) {
    try {
      final decoded = jsonDecode(jsonText);
      if (decoded is! Map<String, Object?>) return false;
      final accounts = decoded['accounts'];
      if (accounts is! List) return false;
      return decoded.containsKey('version') ||
          accounts.any((a) => a is Map && a['items'] is List);
    } on Object {
      return false;
    }
  }

  /// Parses [jsonText] without modifying the vault and returns item/folder/passkey counts.
  ExchangePreview previewCxf(String jsonText) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on Object {
      throw const LisoSdkException('invalid CXF JSON');
    }
    if (decoded is! Map<String, Object?>) {
      throw const LisoSdkException('CXF root must be an object');
    }
    final accounts = decoded['accounts'];
    if (accounts is! List) {
      throw const LisoSdkException('CXF document missing accounts list');
    }
    var itemsCount = 0;
    var passkeyCount = 0;
    final folders = <String>{};
    for (final acc in accounts) {
      if (acc is! Map) continue;
      final items = acc['items'];
      if (items is! List) continue;
      for (final rawItem in items) {
        if (rawItem is! Map) continue;
        final creds = rawItem['credentials'];
        if (creds is! List) continue;
        itemsCount++;
        final col = (rawItem['collection'] as String?)?.trim();
        if (col != null && col.isNotEmpty) folders.add(col.toLowerCase());
        for (final c in creds) {
          if (c is Map && c['type'] == 'passkey') passkeyCount++;
        }
      }
    }
    return ExchangePreview(
      format: 'cxf',
      itemCount: itemsCount,
      folderCount: folders.length,
      passkeyCount: passkeyCount,
    );
  }

  /// Parses KeePass 2.x XML without modifying the vault and returns item/folder counts.
  ExchangePreview previewKeePassXml(String xml) {
    if (!xml.contains('<KeePassFile')) {
      throw const LisoSdkException('not a KeePass 2.x XML export');
    }
    final entries = _parseKeePassEntries(xml);
    var itemsCount = 0;
    final folders = <String>{};
    for (final e in entries) {
      final title = (e.fields['Title'] ?? '').trim();
      final username = e.fields['UserName'] ?? '';
      final password = e.fields['Password'] ?? '';
      final notes = e.fields['Notes'] ?? '';
      if (title.isEmpty && username.isEmpty && password.isEmpty && notes.isEmpty) {
        continue;
      }
      itemsCount++;
      final grp = e.groupName?.trim();
      if (grp != null && grp.isNotEmpty && grp.toLowerCase() != 'root') {
        folders.add(grp.toLowerCase());
      }
    }
    return ExchangePreview(
      format: 'keepass_xml',
      itemCount: itemsCount,
      folderCount: folders.length,
      passkeyCount: 0,
    );
  }

  /// Exports all non-trashed items in [vaultIds] (or [vaultId], defaulting to the personal vault)
  /// as a FIDO CXF v1 JSON document (`version: {major: 1, minor: 0}`).
  Map<String, Object?> exportCxf({String? vaultId, Set<String>? vaultIds}) {
    final targetVaultIds = vaultIds != null
        ? vaultIds.toList()
        : [vaultId ?? liso.personalVaultId];
    final items = <VaultItem>[
      for (final vid in targetVaultIds) ...liso.items.list(vaultId: vid),
    ];
    final folderNames = <String, String>{
      for (final vid in targetVaultIds)
        for (final f in liso.folders.list(vid)) f.id: f.nameValue,
    };

    final cxfItems = <Map<String, Object?>>[];
    for (final vi in items) {
      final item = vi.item;
      final credentials = <Map<String, Object?>>[];
      String? username;
      String? password;
      String? noteField;
      for (final f in item.fields) {
        final v = fieldValue(f);
        if (f.id == 'username' && v is String && v.isNotEmpty) {
          username = v;
        } else if (f.id == 'password' && v is String && v.isNotEmpty) {
          password = v;
        } else if (f.id == 'note' && v is String && v.isNotEmpty) {
          noteField = v;
        } else if (f is ItemFieldTotp && f.value != null) {
          credentials.add({
            'type': 'totp',
            'secret': f.value!.secret,
            'period': f.value!.period,
            'digits': f.value!.digits,
            'algorithm': f.value!.algorithm.wire,
            if (f.value!.issuer != null) 'issuer': f.value!.issuer,
            if (f.value!.label != null) 'username': f.value!.label,
          });
        } else if (f is ItemFieldPasskey && f.value != null) {
          credentials.add({
            'type': 'passkey',
            'credentialId': f.value!.credentialId,
            'rpId': f.value!.rpId,
            if (f.value!.rpName != null) 'rpName': f.value!.rpName,
            'userName': f.value!.userName,
            if (f.value!.userDisplayName != null) 'userDisplayName': f.value!.userDisplayName,
            'userHandle': f.value!.userHandle,
            'key': f.value!.privateKey,
            'algorithm': f.value!.algorithm,
            'discoverable': f.value!.discoverable,
            'signCount': f.value!.signCount,
          });
        } else if (f is ItemFieldSshKey && f.value != null) {
          credentials.add({
            'type': 'ssh-key',
            'privateKey': f.value!.privateKey,
            'publicKey': f.value!.publicKey,
            'keyType': f.value!.keyType,
            'fingerprint': f.value!.fingerprint,
          });
        }
      }
      if (username != null || password != null) {
        credentials.insert(0, {
          'type': 'basic-auth',
          if (username != null) 'userName': {'fieldType': 'string', 'value': username},
          if (password != null) 'password': {'fieldType': 'concealed-string', 'value': password},
          if (item.urls.isNotEmpty) 'urls': [for (final u in item.urls) u.url],
        });
      }
      final combinedNote = [
        if (noteField != null && noteField.isNotEmpty) noteField,
        if (item.notes.isNotEmpty && item.notes != noteField) item.notes,
      ].join('\n');
      if (combinedNote.isNotEmpty) {
        credentials.add({
          'type': 'note',
          'content': {'fieldType': 'string', 'value': combinedNote},
        });
      }
      cxfItems.add({
        'id': item.id,
        'creationAt': item.createdAt ~/ 1000,
        'modifiedAt': item.updatedAt ~/ 1000,
        'title': item.title,
        'favorite': item.favorite,
        if (item.tags.isNotEmpty) 'tags': item.tags,
        if (item.folderId != null && folderNames.containsKey(item.folderId))
          'collection': folderNames[item.folderId],
        'credentials': credentials,
      });
    }

    return {
      'version': {'major': 1, 'minor': 0},
      'exporterName': 'Liso',
      'timestamp': liso.clock.nowMs() ~/ 1000,
      'accounts': [
        {
          'id': liso.accountId,
          'userName': liso.lisoId,
          'items': cxfItems,
        },
      ],
    };
  }

  /// Imports a FIDO CXF v1 JSON string into [vaultId] (default: personal vault).
  Future<ExchangeImportResult> importCxf(String jsonText, {String? vaultId}) async {
    final vid = vaultId ?? liso.personalVaultId;
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on Object {
      throw const LisoSdkException('invalid CXF JSON');
    }
    if (decoded is! Map<String, Object?>) {
      throw const LisoSdkException('CXF root must be an object');
    }
    final accounts = decoded['accounts'];
    if (accounts is! List) {
      throw const LisoSdkException('CXF document missing accounts list');
    }

    var imported = 0;
    var skipped = 0;
    var foldersCreated = 0;
    final folderByName = <String, String>{
      for (final f in liso.folders.list(vid)) f.nameValue.toLowerCase(): f.id,
    };

    Future<String?> ensureFolder(String? name) async {
      final clean = name?.trim();
      if (clean == null || clean.isEmpty) return null;
      final existing = folderByName[clean.toLowerCase()];
      if (existing != null) return existing;
      final created = await liso.folders.create(vid, clean);
      folderByName[clean.toLowerCase()] = created.id;
      foldersCreated++;
      return created.id;
    }

    for (final acc in accounts) {
      if (acc is! Map) continue;
      final items = acc['items'];
      if (items is! List) continue;
      for (final rawItem in items) {
        if (rawItem is! Map) {
          skipped++;
          continue;
        }
        final title = (rawItem['title'] as String?)?.trim();
        final creds = rawItem['credentials'];
        if (creds is! List) {
          skipped++;
          continue;
        }
        String? username;
        String? password;
        TotpValue? totp;
        PasskeyValue? passkey;
        SshKeyValue? sshKey;
        final urls = <ItemUrl>[];
        final notesBuf = StringBuffer();

        for (final c in creds) {
          if (c is! Map) continue;
          final type = (c['type'] as String?) ?? '';
          switch (type) {
            case 'basic-auth':
              username ??= _cxfVal(c['userName']);
              password ??= _cxfVal(c['password']);
              if (c['urls'] case final List<Object?> uList) {
                for (final u in uList) {
                  if (u is String && u.trim().isNotEmpty) {
                    urls.add(ItemUrl(url: u.trim(), match: UrlMatch.domain));
                  }
                }
              }
            case 'totp':
              final secret = c['secret'] as String?;
              if (secret != null && secret.isNotEmpty) {
                try {
                  totp = TotpValue(
                    secret: Otp.normalizeSecret(secret),
                    algorithm: switch ((c['algorithm'] as String?)?.toLowerCase()) {
                      'sha256' => OtpAlgorithm.sha256,
                      'sha512' => OtpAlgorithm.sha512,
                      _ => OtpAlgorithm.sha1,
                    },
                    digits: (c['digits'] as num?)?.toInt() ?? 6,
                    period: (c['period'] as num?)?.toInt() ?? 30,
                    issuer: c['issuer'] as String?,
                    label: c['username'] as String?,
                  );
                } on Object {
                  // Skip malformed TOTP secret without aborting the rest of the item.
                }
              }
            case 'passkey':
              final credId = c['credentialId'] as String?;
              final rpId = c['rpId'] as String?;
              final priv = c['key'] as String?;
              if (credId != null && rpId != null && priv != null) {
                passkey = PasskeyValue(
                  credentialId: credId,
                  rpId: rpId,
                  rpName: c['rpName'] as String?,
                  userHandle: (c['userHandle'] as String?) ?? '',
                  userName: (c['userName'] as String?) ?? '',
                  userDisplayName: c['userDisplayName'] as String?,
                  privateKey: priv,
                  algorithm: (c['algorithm'] as num?)?.toInt() ?? -7,
                  discoverable: c['discoverable'] is bool ? c['discoverable']! as bool : true,
                  signCount: (c['signCount'] as num?)?.toInt() ?? 0,
                  createdAt: liso.clock.nowMs(),
                );
              }
            case 'ssh-key':
              final priv = c['privateKey'] as String?;
              final pub = c['publicKey'] as String?;
              if (priv != null && pub != null) {
                sshKey = SshKeyValue(
                  privateKey: priv,
                  publicKey: pub,
                  keyType: (c['keyType'] as String?) ?? 'ssh-ed25519',
                  fingerprint: (c['fingerprint'] as String?) ?? '',
                );
              }
            case 'note':
              final content = _cxfVal(c['content']);
              if (content != null && content.isNotEmpty) {
                if (notesBuf.isNotEmpty) notesBuf.writeln();
                notesBuf.write(content);
              }
          }
        }

        final folderId = await ensureFolder(rawItem['collection'] as String?);
        final tags = [
          if (rawItem['tags'] case final List<Object?> tl)
            for (final t in tl)
              if (t is String && t.trim().isNotEmpty) t.trim(),
        ];

        final isPasskeyOnly =
            passkey != null && username == null && password == null && sshKey == null;
        final isNoteOnly =
            username == null &&
            password == null &&
            totp == null &&
            passkey == null &&
            sshKey == null;
        final templateId = sshKey != null && username == null && password == null
            ? 'liso.ssh-key'
            : isPasskeyOnly
            ? 'liso.passkey'
            : isNoteOnly
            ? 'liso.secure-note'
            : 'liso.login';

        final values = <String, Object?>{
          if (isPasskeyOnly) ...{
            'rp_id': passkey.rpId,
            if (passkey.userName.isNotEmpty) 'username': passkey.userName,
            if (passkey.userHandle.isNotEmpty) 'user_handle': passkey.userHandle,
            'credential_id': passkey.credentialId,
            'passkey': passkey.toJson(),
          } else ...{
            'username': ?username,
            'password': ?password,
            if (totp != null) 'totp': totp.toJson(),
            if (sshKey != null) 'private_key': sshKey.toJson(),
            if (urls.isNotEmpty) 'website': urls.first.url,
          },
          if (templateId == 'liso.secure-note' && notesBuf.isNotEmpty)
            'note': notesBuf.toString(),
        };

        final item = liso.items.newItem(
          templateId: templateId,
          title: (title != null && title.isNotEmpty) ? title : 'Imported Item',
          values: values,
          folderId: folderId,
          tags: tags,
          favorite: rawItem['favorite'] == true,
          urls: urls,
          notes: templateId == 'liso.secure-note' ? '' : notesBuf.toString(),
        );
        // When a login item also carries a passkey (liso.login has no passkey template field),
        // attach an explicit ItemFieldPasskey so the private key is never dropped.
        final finalItem = (passkey != null && !isPasskeyOnly)
            ? patchItem(item, {
                'fields': [
                  for (final f in item.fields) f.toJson(),
                  makeField(
                    type: 'passkey',
                    id: 'passkey',
                    sensitive: true,
                    value: passkey.toJson(),
                  ).toJson(),
                ],
              })
            : item;
        await liso.engine.put(vid, finalItem);
        imported++;
      }
    }

    return ExchangeImportResult(
      imported: imported,
      skipped: skipped,
      foldersCreated: foldersCreated,
    );
  }

  static String? _cxfVal(Object? field) {
    if (field is String) return field;
    if (field is Map && field['value'] is String) return field['value']! as String;
    return null;
  }

  /// Imports a KeePass 2.x / KeePassXC XML export (`<KeePassFile>`) into [vaultId].
  Future<ExchangeImportResult> importKeePassXml(String xml, {String? vaultId}) async {
    final vid = vaultId ?? liso.personalVaultId;
    if (!xml.contains('<KeePassFile')) {
      throw const LisoSdkException('not a KeePass 2.x XML export');
    }

    var imported = 0;
    var skipped = 0;
    var foldersCreated = 0;
    final folderByName = <String, String>{
      for (final f in liso.folders.list(vid)) f.nameValue.toLowerCase(): f.id,
    };

    Future<String?> ensureFolder(String? name) async {
      final clean = name?.trim();
      if (clean == null || clean.isEmpty || clean.toLowerCase() == 'root') return null;
      final existing = folderByName[clean.toLowerCase()];
      if (existing != null) return existing;
      final created = await liso.folders.create(vid, clean);
      folderByName[clean.toLowerCase()] = created.id;
      foldersCreated++;
      return created.id;
    }

    // Parse entries while tracking enclosing <Group><Name>...</Name>
    final entries = _parseKeePassEntries(xml);
    for (final e in entries) {
      final title = (e.fields['Title'] ?? '').trim();
      final username = e.fields['UserName'] ?? '';
      final password = e.fields['Password'] ?? '';
      final url = (e.fields['URL'] ?? '').trim();
      final notes = e.fields['Notes'] ?? '';
      final otpRaw = e.fields['otp'] ?? e.fields['TOTP'] ?? '';

      if (title.isEmpty && username.isEmpty && password.isEmpty && notes.isEmpty) {
        skipped++;
        continue;
      }

      TotpValue? totp;
      if (otpRaw.trim().isNotEmpty) {
        try {
          final parsed = Otp.parseUri(otpRaw.trim());
          totp = parsed.totp;
        } on Object {
          // Ignore malformed OTP string; keep rest of entry.
        }
      }

      final folderId = await ensureFolder(e.groupName);
      final urls = [
        if (url.isNotEmpty) ItemUrl(url: url, match: UrlMatch.domain),
      ];
      await liso.items.create(
        vaultId: vid,
        templateId: 'liso.login',
        title: title.isEmpty ? (url.isNotEmpty ? url : 'KeePass Entry') : title,
        values: {
          if (username.isNotEmpty) 'username': username,
          if (password.isNotEmpty) 'password': password,
          if (url.isNotEmpty) 'website': url,
          if (totp != null) 'totp': totp.toJson(),
        },
        folderId: folderId,
        tags: e.tags,
        urls: urls,
        notes: notes,
      );
      imported++;
    }

    return ExchangeImportResult(
      imported: imported,
      skipped: skipped,
      foldersCreated: foldersCreated,
    );
  }

  static final RegExp _stringPairRe = RegExp(
    r'<String>\s*<Key>(.*?)</Key>\s*<Value(?:\s+[^>]*?)?(?:\s*/>|>(.*?)</Value>)\s*</String>',
    dotAll: true,
  );
  static final RegExp _tagsRe = RegExp(r'<Tags>(.*?)</Tags>', dotAll: true);
  static final RegExp _historyRe = RegExp(r'<History>.*?</History>', dotAll: true);
  static final RegExp _numEntityRe = RegExp(r'&#(x[0-9a-fA-F]+|\d+);');

  static List<({String? groupName, Map<String, String> fields, List<String> tags})>
  _parseKeePassEntries(String xml) {
    final cleaned = xml.replaceAll(_historyRe, '');
    final out = <({String? groupName, Map<String, String> fields, List<String> tags})>[];
    final tokenRe = RegExp(
      r'<Group\b[^>]*>|</Group>|<Name>(.*?)</Name>|<Entry\b[^>]*>(.*?)</Entry>',
      dotAll: true,
    );
    final groupStack = <String?>[];
    for (final m in tokenRe.allMatches(cleaned)) {
      final full = m.group(0)!;
      if (full.startsWith('<Group')) {
        if (!full.endsWith('/>')) {
          groupStack.add(null);
        }
      } else if (full == '</Group>') {
        if (groupStack.isNotEmpty) groupStack.removeLast();
      } else if (full.startsWith('<Name>')) {
        if (groupStack.isNotEmpty && groupStack.last == null) {
          groupStack[groupStack.length - 1] = _xmlUnescape(m.group(1)!.trim());
        }
      } else if (full.startsWith('<Entry')) {
        final body = m.group(2)!;
        final fields = <String, String>{};
        for (final sm in _stringPairRe.allMatches(body)) {
          final k = _xmlUnescape(sm.group(1)!.trim());
          final v = _xmlUnescape(sm.group(2) ?? '');
          fields[k] = v;
        }
        final tagsMatch = _tagsRe.firstMatch(body);
        final tags = tagsMatch == null
            ? const <String>[]
            : _xmlUnescape(tagsMatch.group(1)!)
                .split(RegExp(r'[;,]'))
                .map((t) => t.trim())
                .where((t) => t.isNotEmpty)
                .toList();
        final currentGroup = groupStack.reversed.whereType<String>().firstOrNull;
        out.add((groupName: currentGroup, fields: fields, tags: tags));
      }
    }
    return out;
  }

  static String _xmlUnescape(String s) {
    final decodedNum = s.replaceAllMapped(_numEntityRe, (m) {
      final raw = m.group(1)!;
      final cp = raw.startsWith('x') || raw.startsWith('X')
          ? int.tryParse(raw.substring(1), radix: 16)
          : int.tryParse(raw);
      if (cp == null || cp <= 0 || cp > 0x10FFFF) return m.group(0)!;
      return String.fromCharCode(cp);
    });
    return decodedNum
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&amp;', '&');
  }
}
