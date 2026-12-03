// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:liso_contracts/liso_contracts.dart';

import '../core/errors.dart';
import '../liso.dart';

/// Supported masked-email alias providers.
enum EmailAliasProvider {
  simpleLogin('simplelogin', 'SimpleLogin', 'https://app.simplelogin.io'),
  addyIo('addy', 'addy.io', 'https://app.addy.io'),
  fastmail('fastmail', 'Fastmail', 'https://api.fastmail.com');

  const EmailAliasProvider(this.wire, this.label, this.defaultBaseUrl);

  final String wire;
  final String label;
  final String defaultBaseUrl;

  static EmailAliasProvider? fromWire(String? w) => switch (w) {
    'simplelogin' => simpleLogin,
    'addy' => addyIo,
    'fastmail' => fastmail,
    _ => null,
  };
}

/// Encrypted email-alias provider configuration stored inside `SettingsRecord.prefs`.
class EmailAliasConfig {
  const EmailAliasConfig({
    required this.provider,
    required this.apiKey,
    this.baseUrl,
    this.domain,
  });

  final EmailAliasProvider provider;
  final String apiKey;
  final String? baseUrl;
  final String? domain;

  String get effectiveBaseUrl =>
      (baseUrl?.trim().isNotEmpty ?? false)
          ? baseUrl!.trim().replaceAll(RegExp(r'/$'), '')
          : provider.defaultBaseUrl;

  Map<String, Object?> toJson() => {
    'provider': provider.wire,
    'api_key': apiKey,
    if (baseUrl != null && baseUrl!.trim().isNotEmpty) 'base_url': baseUrl!.trim(),
    if (domain != null && domain!.trim().isNotEmpty) 'domain': domain!.trim(),
  };

  static EmailAliasConfig? fromPref(Object? raw) {
    if (raw is! Map) return null;
    final provider = EmailAliasProvider.fromWire(raw['provider'] as String?);
    final apiKey = raw['api_key'];
    if (provider == null || apiKey is! String || apiKey.trim().isEmpty) {
      return null;
    }
    return EmailAliasConfig(
      provider: provider,
      apiKey: apiKey.trim(),
      baseUrl: raw['base_url'] as String?,
      domain: raw['domain'] as String?,
    );
  }
}

/// Generates one-click masked email aliases via SimpleLogin, addy.io, or Fastmail.
/// API keys are stored end-to-end encrypted inside the personal vault's `SettingsRecord.prefs`.
class EmailAliasService {
  EmailAliasService(this.liso, {this.httpClient});

  final Liso liso;
  final http.Client Function()? httpClient;

  static const String _prefKey = 'email_alias';

  SettingsRecord? _settings() {
    final p = liso.engine
        .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
        ?.payload;
    return p is SettingsRecord ? p : null;
  }

  EmailAliasConfig? getConfig() => EmailAliasConfig.fromPref(_settings()?.prefs[_prefKey]);

  bool get isConfigured => getConfig() != null;

  Future<void> saveConfig(EmailAliasConfig? config) async {
    final now = liso.clock.nowMs();
    final cur = _settings();
    final prefs = Map<String, Object?>.from(cur?.prefs ?? const {});
    if (config == null) {
      prefs.remove(_prefKey);
    } else {
      prefs[_prefKey] = config.toJson();
    }
    final next = SettingsRecord(
      schema: LisoRecordSchemas.settings,
      generator: cur?.generator ??
          const GeneratorSettings(
            mode: GeneratorMode.password,
            length: 20,
            uppercase: true,
            lowercase: true,
            digits: true,
            symbols: true,
            avoidAmbiguous: true,
            words: 5,
            separator: '-',
          ),
      autolockSeconds: cur?.autolockSeconds ?? 300,
      clipboardClearSeconds: cur?.clipboardClearSeconds ?? 30,
      prefs: prefs,
      updatedAt: now,
    );
    await liso.engine.put(liso.personalVaultId, next);
  }

  /// Creates a fresh masked email alias for [forSite] / [note] using the configured provider.
  Future<String> generate({
    String? forSite,
    String? note,
    EmailAliasConfig? overrideConfig,
  }) async {
    final cfg = overrideConfig ?? getConfig();
    if (cfg == null) {
      throw const LisoSdkException('no email alias provider configured');
    }
    final client = httpClient?.call() ?? http.Client();
    try {
      return switch (cfg.provider) {
        EmailAliasProvider.simpleLogin => await _simpleLogin(client, cfg, forSite, note),
        EmailAliasProvider.addyIo => await _addyIo(client, cfg, forSite, note),
        EmailAliasProvider.fastmail => await _fastmail(client, cfg, forSite, note),
      };
    } finally {
      client.close();
    }
  }

  Future<String> _simpleLogin(
    http.Client client,
    EmailAliasConfig cfg,
    String? forSite,
    String? note,
  ) async {
    final uri = Uri.parse('${cfg.effectiveBaseUrl}/api/alias/random/new').replace(
      queryParameters: {
        if (forSite != null && forSite.trim().isNotEmpty) 'hostname': forSite.trim(),
      },
    );
    final res = await client.post(
      uri,
      headers: {
        'Authentication': cfg.apiKey,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw LisoSdkException('SimpleLogin error (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, Object?>;
    final email = data['email'] as String?;
    if (email == null || email.isEmpty) {
      throw const LisoSdkException('SimpleLogin did not return an email');
    }
    return email;
  }

  Future<String> _addyIo(
    http.Client client,
    EmailAliasConfig cfg,
    String? forSite,
    String? note,
  ) async {
    final uri = Uri.parse('${cfg.effectiveBaseUrl}/api/v1/aliases');
    final desc = [
      if (forSite != null && forSite.trim().isNotEmpty) forSite.trim(),
      if (note != null && note.trim().isNotEmpty) note.trim(),
    ].join(' — ');
    final res = await client.post(
      uri,
      headers: {
        'Authorization': 'Bearer ${cfg.apiKey}',
        'Content-Type': 'application/json',
        'X-Requested-With': 'XMLHttpRequest',
      },
      body: jsonEncode({
        'domain': (cfg.domain?.trim().isNotEmpty ?? false) ? cfg.domain!.trim() : 'anonaddy.me',
        if (desc.isNotEmpty) 'description': desc,
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw LisoSdkException('addy.io error (${res.statusCode})');
    }
    final data = jsonDecode(res.body) as Map<String, Object?>;
    final inner = data['data'] as Map<String, Object?>?;
    final email = (inner?['email'] ?? data['email']) as String?;
    if (email == null || email.isEmpty) {
      throw const LisoSdkException('addy.io did not return an email');
    }
    return email;
  }

  Future<String> _fastmail(
    http.Client client,
    EmailAliasConfig cfg,
    String? forSite,
    String? note,
  ) async {
    final headers = {
      'Authorization': 'Bearer ${cfg.apiKey}',
      'Content-Type': 'application/json',
    };
    final sessionRes = await client.get(
      Uri.parse('${cfg.effectiveBaseUrl}/jmap/session'),
      headers: headers,
    );
    if (sessionRes.statusCode < 200 || sessionRes.statusCode >= 300) {
      throw LisoSdkException('Fastmail session error (${sessionRes.statusCode})');
    }
    final session = jsonDecode(sessionRes.body) as Map<String, Object?>;
    final apiUrl = (session['apiUrl'] as String?) ?? '${cfg.effectiveBaseUrl}/jmap/api/';
    final primary = session['primaryAccounts'] as Map<String, Object?>?;
    final accountId = (primary?['https://www.fastmail.com/dev/maskedemail'] ??
            primary?['urn:ietf:params:jmap:mail']) as String?;
    if (accountId == null || accountId.isEmpty) {
      throw const LisoSdkException('Fastmail account id not found');
    }
    final res = await client.post(
      Uri.parse(apiUrl),
      headers: headers,
      body: jsonEncode({
        'using': [
          'urn:ietf:params:jmap:core',
          'https://www.fastmail.com/dev/maskedemail',
        ],
        'methodCalls': [
          [
            'MaskedEmail/set',
            {
              'accountId': accountId,
              'create': {
                'liso': {
                  if (forSite != null && forSite.trim().isNotEmpty) 'forDomain': forSite.trim(),
                  if (note != null && note.trim().isNotEmpty) 'description': note.trim(),
                  'state': 'enabled',
                },
              },
            },
            '0',
          ],
        ],
      }),
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw LisoSdkException('Fastmail API error (${res.statusCode})');
    }
    final body = jsonDecode(res.body) as Map<String, Object?>;
    final responses = body['methodResponses'] as List<Object?>?;
    final first = responses?.firstOrNull as List<Object?>?;
    final payload = first != null && first.length >= 2 ? first[1] as Map<String, Object?>? : null;
    final created = (payload?['created'] as Map<String, Object?>?)?['liso'] as Map<String, Object?>?;
    final email = created?['email'] as String?;
    if (email == null || email.isEmpty) {
      throw const LisoSdkException('Fastmail did not return a masked email');
    }
    return email;
  }
}
