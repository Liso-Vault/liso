// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:crypto/crypto.dart' as h;
import 'package:http/http.dart' as http;
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';

import '../core/errors.dart';
import '../liso.dart';
import 'items.dart';

/// Scores a password 0 (very weak) to 4 (strong). The app plugs in zxcvbn (`zxcvbnm`); the
/// default is the packs' simple length-and-classes rule.
typedef PasswordStrengthEstimator = int Function(String password);

enum HealthIssueKind { reused, weak, old, missing2fa, insecureUrl, audit }

class HealthIssue {
  const HealthIssue({
    required this.kind,
    required this.vaultId,
    required this.itemId,
    required this.title,
    this.fieldId,
    this.detail,
    this.severity = 'warning',
  });

  final HealthIssueKind kind;
  final String vaultId;
  final String itemId;

  /// Item title (no secret values are ever put in a report).
  final String title;
  final String? fieldId;
  final String? detail;
  final String severity;

  @override
  String toString() => 'HealthIssue(${kind.name} $itemId ${detail ?? ''})';
}

class HealthReport {
  const HealthReport({
    required this.itemsChecked,
    required this.issues,
    required this.reuseGroups,
  });

  final int itemsChecked;
  final List<HealthIssue> issues;

  /// Groups of `(vaultId, itemId)` sharing one secret (the secret itself is not kept).
  final List<List<(String, String)>> reuseGroups;

  Iterable<HealthIssue> of(HealthIssueKind k) =>
      issues.where((i) => i.kind == k);

  /// 0–100: share of checked items without issues.
  int get score {
    if (itemsChecked == 0) return 100;
    final bad = issues.map((i) => '${i.vaultId}/${i.itemId}').toSet().length;
    return ((itemsChecked - bad) * 100 / itemsChecked).round();
  }
}

/// Vault health: reused, weak and old passwords, missing 2FA where the site supports it,
/// `http://` URLs, and the audits from loaded packs.
class HealthService {
  HealthService(this.liso);

  final Liso liso;

  HealthReport report({
    String? vaultId,
    Set<String>? vaultIds,
    PasswordStrengthEstimator? estimator,
    Duration oldAfter = const Duration(days: 365),
    int weakBelow = 3,
    bool runPackAudits = true,
  }) {
    final strength = estimator ?? PredicateEvaluator.defaultStrength;
    final now = liso.clock.nowMs();
    final items = [
      for (final vi in liso.items.list(vaultId: vaultId))
        if (vaultIds == null || vaultIds.contains(vi.vaultId)) vi,
    ];
    final issues = <HealthIssue>[];
    final bySecret = <String, List<(String, String, String, String)>>{};
    final auditItems = <AuditItem>[];
    final auditVault = <String, String>{};

    for (final vi in items) {
      final i = vi.item;
      final pwFields = i.fields.where((f) => f.type == 'password');
      final passwords = <(String, String)>[
        for (final f in pwFields)
          if (fieldValue(f) case final String v when v.isNotEmpty) (f.id, v),
      ];
      for (final (fid, pw) in passwords) {
        final digest = h.sha256.convert(utf8.encode(pw)).toString();
        (bySecret[digest] ??= []).add((vi.vaultId, i.id, i.title, fid));
        final s = strength(pw);
        if (s < weakBelow) {
          issues.add(
            HealthIssue(
              kind: HealthIssueKind.weak,
              vaultId: vi.vaultId,
              itemId: i.id,
              title: i.title,
              fieldId: fid,
              detail: 'strength $s/4',
            ),
          );
        }
      }
      if (passwords.isNotEmpty) {
        final changed = _passwordChangedAt(i);
        if (now - changed > oldAfter.inMilliseconds) {
          issues.add(
            HealthIssue(
              kind: HealthIssueKind.old,
              vaultId: vi.vaultId,
              itemId: i.id,
              title: i.title,
              detail: '${(now - changed) ~/ 86400000} days',
              severity: 'info',
            ),
          );
        }
      }
      final urls = [
        ...i.urls.map((u) => u.url),
        for (final f in i.fields)
          if (f.type == 'url')
            if (fieldValue(f) case final String v when v.isNotEmpty) v,
      ];
      for (final u in urls) {
        if (u.toLowerCase().startsWith('http://')) {
          issues.add(
            HealthIssue(
              kind: HealthIssueKind.insecureUrl,
              vaultId: vi.vaultId,
              itemId: i.id,
              title: i.title,
              detail: Uri.tryParse(u)?.host ?? 'http URL',
            ),
          );
          break;
        }
      }
      final hasOtp = i.fields.any(
        (f) => (f.type == 'totp' || f.type == 'hotp') && fieldValue(f) != null,
      );
      if (passwords.isNotEmpty && !hasOtp) {
        for (final u in urls) {
          if (liso.packs.domains.twoFactorMethods(u).isNotEmpty) {
            issues.add(
              HealthIssue(
                kind: HealthIssueKind.missing2fa,
                vaultId: vi.vaultId,
                itemId: i.id,
                title: i.title,
                detail: DomainMatcher.siteOf(u),
              ),
            );
            break;
          }
        }
      }
      if (runPackAudits) {
        auditItems.add(toAuditItem(i));
        auditVault[i.id] = vi.vaultId;
      }
    }

    final groups = <List<(String, String)>>[];
    for (final g in bySecret.values) {
      final distinct = {for (final e in g) '${e.$1}/${e.$2}': e}.values
          .toList();
      if (distinct.length < 2) continue;
      groups.add([for (final e in distinct) (e.$1, e.$2)]);
      for (final e in distinct) {
        issues.add(
          HealthIssue(
            kind: HealthIssueKind.reused,
            vaultId: e.$1,
            itemId: e.$2,
            title: e.$3,
            fieldId: e.$4,
            detail: 'used by ${distinct.length} items',
            severity: 'danger',
          ),
        );
      }
    }

    if (runPackAudits && liso.packs.audits.isNotEmpty) {
      for (final f in liso.packs.runAudits(
        auditItems,
        now: DateTime.fromMillisecondsSinceEpoch(now, isUtc: true),
        strength: strength,
      )) {
        final item = items.where((x) => x.item.id == f.itemId).firstOrNull;
        issues.add(
          HealthIssue(
            kind: HealthIssueKind.audit,
            vaultId: auditVault[f.itemId] ?? '',
            itemId: f.itemId,
            title: item?.item.title ?? '',
            detail: '${f.auditId}: ${f.title}',
            severity: f.severity,
          ),
        );
      }
    }
    return HealthReport(
      itemsChecked: items.length,
      issues: issues,
      reuseGroups: groups,
    );
  }

  static int _passwordChangedAt(ItemRecord i) {
    final h = i.passwordHistory;
    return h.isEmpty ? i.createdAt : h.first.changedAt;
  }

  /// Maps an item to the packs' audit model (field key → value as text).
  static AuditItem toAuditItem(ItemRecord i) {
    final fields = <String, String>{};
    final types = <String, String>{};
    for (final f in i.fields) {
      final v = fieldValue(f);
      final text = switch (v) {
        null => null,
        final String s => s,
        final bool b => '$b',
        final num n => '$n',
        final List<Object?> l => l.join(','),
        final Map<String, Object?> m =>
          (m['secret'] ?? jsonEncode(m)).toString(),
        _ => null,
      };
      if (text == null) continue;
      fields[f.id] = text;
      types[f.id] = f.type;
    }
    final changed = _passwordChangedAt(i);
    return AuditItem(
      id: i.id,
      templateId: i.template.templateId,
      title: i.title,
      fields: fields,
      fieldTypes: types,
      folder: i.folderId,
      tags: i.tags,
      urls: i.urls.map((u) => u.url).toList(),
      favorite: i.favorite,
      protected: i.protected,
      createdAt: DateTime.fromMillisecondsSinceEpoch(i.createdAt, isUtc: true),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(i.updatedAt, isUtc: true),
      passwordUpdatedAt: DateTime.fromMillisecondsSinceEpoch(
        changed,
        isUtc: true,
      ),
    );
  }
}

/// Have I Been Pwned range client (k-anonymity): only the first 5 hex chars of the SHA-1 leave
/// the device, with `Add-Padding: true` so response sizes do not leak the prefix.
class HibpClient {
  HibpClient({
    http.Client? httpClient,
    Uri? baseUrl,
    this.userAgent = 'liso-sdk',
  }) : _http = httpClient ?? http.Client(),
       baseUrl = baseUrl ?? Uri.parse('https://api.pwnedpasswords.com');

  final http.Client _http;
  final Uri baseUrl;
  final String userAgent;

  static String sha1Hex(String password) =>
      h.sha1.convert(utf8.encode(password)).toString().toUpperCase();

  static const bool _isWeb = bool.fromEnvironment('dart.library.js_interop');

  /// How often [password] appears in breaches (0 = not found).
  Future<int> pwnedCount(String password) async {
    final hash = sha1Hex(password);
    final prefix = hash.substring(0, 5);
    final suffix = hash.substring(5);
    final http.Response r;
    try {
      r = await _http.get(
        baseUrl.resolve('/range/$prefix'),
        // Browsers own the User-Agent; sending it would add a CORS preflight header that the
        // HIBP API does not allow (it allows only Add-Padding).
        headers: {'Add-Padding': 'true', if (!_isWeb) 'User-Agent': userAgent},
      );
    } on Object catch (e) {
      throw LisoNetworkException('HIBP request failed', e);
    }
    if (r.statusCode != 200) {
      throw LisoNetworkException('HIBP returned ${r.statusCode}');
    }
    for (final line in const LineSplitter().convert(r.body)) {
      final i = line.indexOf(':');
      if (i < 0) continue;
      if (line.substring(0, i).trim().toUpperCase() == suffix) {
        return int.tryParse(line.substring(i + 1).trim()) ??
            0; // padding rows have 0
      }
    }
    return 0;
  }

  void close() => _http.close();
}
