// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';

/// Input behavior for a form field: keyboard type, capitalization, autocorrect,
/// IME privacy, action button, and optional monospace styling.
class FieldInputConfig {
  const FieldInputConfig({
    this.keyboardType = TextInputType.text,
    this.textCapitalization = TextCapitalization.none,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.enableIMEPersonalizedLearning = true,
    this.textInputAction = TextInputAction.next,
    this.inputFormatters,
    this.monospace = false,
  });

  final TextInputType keyboardType;
  final TextCapitalization textCapitalization;
  final bool autocorrect;
  final bool enableSuggestions;
  final bool enableIMEPersonalizedLearning;
  final TextInputAction textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final bool monospace;

  /// Resolves the best keyboard and capitalization settings for a vault item field.
  static FieldInputConfig forItemField({
    required String type,
    String? key,
    String? label,
    bool sensitive = false,
  }) {
    final normalizedKey = _normalize(key ?? '');
    final normalizedLabel = _normalize(label ?? '');

    if (sensitive &&
        type != 'textArea' &&
        type != 'richText' &&
        type != 'mnemonicSeed') {
      return switch (type) {
        'pin' || 'number' || 'cardNumber' => const FieldInputConfig(
          keyboardType: TextInputType.number,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
        ),
        'passport' => const FieldInputConfig(
          textCapitalization: TextCapitalization.characters,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          monospace: true,
        ),
        _ => const FieldInputConfig(
          keyboardType: TextInputType.visiblePassword,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
        ),
      };
    }

    return switch (type) {
      'email' => const FieldInputConfig(
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        enableSuggestions: false,
      ),
      'url' => const FieldInputConfig(
        keyboardType: TextInputType.url,
        autocorrect: false,
        enableSuggestions: false,
      ),
      'phone' => const FieldInputConfig(
        keyboardType: TextInputType.phone,
        autocorrect: false,
      ),
      'number' || 'cardNumber' || 'pin' => FieldInputConfig(
        keyboardType: TextInputType.number,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: !sensitive,
      ),
      'passport' => FieldInputConfig(
        textCapitalization: TextCapitalization.characters,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: !sensitive,
        monospace: true,
      ),
      'mnemonicSeed' => const FieldInputConfig(
        keyboardType: TextInputType.multiline,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        textInputAction: TextInputAction.newline,
        monospace: true,
      ),
      'secretText' => const FieldInputConfig(
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        monospace: true,
      ),
      'textArea' || 'richText' => FieldInputConfig(
        keyboardType: TextInputType.multiline,
        textCapitalization: TextCapitalization.sentences,
        enableIMEPersonalizedLearning: !sensitive,
        textInputAction: TextInputAction.newline,
      ),
      'tags' => const FieldInputConfig(
        autocorrect: false,
      ),
      'textField' => _forTextField(normalizedKey, normalizedLabel),
      _ => const FieldInputConfig(),
    };
  }

  /// Resolves keyboard and capitalization settings for an address subfield.
  static FieldInputConfig forAddressPart(String part) => switch (part) {
    'street1' || 'street2' => const FieldInputConfig(
      keyboardType: TextInputType.streetAddress,
      textCapitalization: TextCapitalization.words,
    ),
    'city' || 'state' || 'country' => const FieldInputConfig(
      textCapitalization: TextCapitalization.words,
    ),
    'zip' => const FieldInputConfig(
      textCapitalization: TextCapitalization.characters,
      autocorrect: false,
      enableSuggestions: false,
    ),
    _ => const FieldInputConfig(),
  };

  /// Resolves input config for a generic `textField` based on its template key/label.
  static FieldInputConfig _forTextField(String key, String label) {
    // Numeric-only textFields (e.g. Port).
    if (key == 'port' || label == 'port') {
      return const FieldInputConfig(
        keyboardType: TextInputType.number,
        autocorrect: false,
        enableSuggestions: false,
      );
    }

    // Uppercase codes / identifiers (IBAN, SWIFT, Airport ID, License/National IDs).
    if (_uppercaseKeys.contains(key)) {
      return const FieldInputConfig(
        textCapitalization: TextCapitalization.characters,
        autocorrect: false,
        enableSuggestions: false,
        monospace: true,
      );
    }

    // Technical identifiers, usernames, handles, hosts, paths: never capitalize or autocorrect.
    if (_technicalKeys.contains(key) ||
        (key == 'address' && label.contains('public')) ||
        (key == 'name' && label.contains('variable')) ||
        _technicalSubstrings.any(
          (s) => key.contains(s) || label.contains(s),
        )) {
      return const FieldInputConfig(
        autocorrect: false,
        enableSuggestions: false,
      );
    }

    // Person names: title case with autocorrect off so surnames aren't mangled.
    if (_personNameKeys.contains(key)) {
      return const FieldInputConfig(
        keyboardType: TextInputType.name,
        textCapitalization: TextCapitalization.words,
        autocorrect: false,
      );
    }

    // Sentence-style short prose fields.
    if (_sentenceKeys.contains(key)) {
      return const FieldInputConfig(
        textCapitalization: TextCapitalization.sentences,
      );
    }

    // Proper nouns, organizations, titles, places, and general names: title case.
    if (_titleCaseKeys.contains(key) || label.endsWith(' name')) {
      return const FieldInputConfig(
        textCapitalization: TextCapitalization.words,
      );
    }

    // Default for unknown / custom textField: keep exact case and disable autocorrect
    // so arbitrary identifiers/usernames aren't altered unexpectedly.
    return const FieldInputConfig(autocorrect: false);
  }

  static String _normalize(String s) => s.trim().toLowerCase();

  static const Set<String> _uppercaseKeys = {
    'iban',
    'swift',
    'airport_id',
    'license_class',
    'license_number',
    'national_id',
  };

  static const Set<String> _technicalKeys = {
    'username',
    'admin_username',
    'router_username',
    'smtp_username',
    'user_handle',
    'user_id',
    'account',
    'account_id',
    'access_key_id',
    'credential_id',
    'group_id',
    'key_id',
    'member_id',
    'project_id',
    'zone_id',
    'sid',
    'alias',
    'host',
    'host_name',
    'hostname',
    'server',
    'ip_address',
    'rp_id',
    'registry',
    'repository',
    'database',
    'namespace',
    'region',
    'scope',
    'ssid',
    'network_name',
    'network',
    'cluster',
    'derivation_path',
    'fingerprint',
    'file_name',
    'license_key',
    'order_number',
    'policy_number',
    'number',
    'version',
    'iam_user',
    'connection_options',
    'twitter',
    'instagram',
    'tiktok',
    'facebook',
  };

  static const List<String> _technicalSubstrings = [
    'username',
    'handle',
    'hostname',
    'ip address',
    'ssid',
    'token',
    'key id',
    'client id',
    'derivation',
    'fingerprint',
  ];

  static const Set<String> _personNameKeys = {
    'first_name',
    'middle_name',
    'last_name',
    'full_name',
    'cardholder',
    'holder_name',
    'member_name',
    'member',
    'agent_name',
    'doctor_name',
    'physician_name',
    'lawyer_name',
    'healthcare_professional',
    'patient',
    'person',
    'executor',
    'insured',
    'licensed_to',
  };

  static const Set<String> _sentenceKeys = {
    'visit_reason',
    'medical_notes',
    'insurance',
    'conditions',
  };

  static const Set<String> _titleCaseKeys = {
    'name',
    'address',
    'account_name',
    'agent',
    'approved_wildlife',
    'bank_name',
    'base_station_name',
    'company',
    'company_name',
    'department',
    'group',
    'hospital',
    'hosting_name',
    'insurer',
    'issued_by',
    'issuer',
    'issuing_authority',
    'issuing_bank',
    'job_title',
    'location',
    'medication',
    'nationality',
    'occupation',
    'policy_type',
    'product',
    'provider',
    'publisher',
    'relationship',
    'service',
    'state',
    'type',
    'wallet_app',
  };
}
