// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';

import '../liso.dart';

const String _contactPrefPrefix = 'contact.';

/// An end-to-end encrypted human nickname for another Liso account (shared vaults, Family,
/// Emergency Access). Stored in the personal vault's singleton `settings` record (`prefs`), so it
/// syncs across all the user's devices without ever exposing names to the server.
class ContactAlias {
  const ContactAlias({
    required this.accountId,
    required this.name,
    this.lisoId,
    this.note,
    required this.updatedAt,
  });

  final String accountId;
  final String name;
  final String? lisoId;
  final String? note;
  final int updatedAt;

  Map<String, Object?> toJson() => {
    'name': name,
    if (lisoId != null && lisoId!.isNotEmpty) 'liso_id': lisoId,
    if (note != null && note!.isNotEmpty) 'note': note,
    'updated_at': updatedAt,
  };

  static ContactAlias? fromPref(String accountId, Object? raw) {
    if (raw is String && raw.trim().isNotEmpty) {
      return ContactAlias(
        accountId: accountId,
        name: raw.trim(),
        updatedAt: 0,
      );
    }
    if (raw is! Map) return null;
    final name = raw['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final lisoId = raw['liso_id'];
    final note = raw['note'];
    final updatedAt = raw['updated_at'];
    return ContactAlias(
      accountId: accountId,
      name: name.trim(),
      lisoId: lisoId is String && lisoId.trim().isNotEmpty ? lisoId.trim() : null,
      note: note is String && note.trim().isNotEmpty ? note.trim() : null,
      updatedAt: updatedAt is num ? updatedAt.toInt() : 0,
    );
  }
}

/// Encrypted petnames for Liso accounts, stored inside `SettingsRecord.prefs`.
class ContactsService {
  ContactsService(this.liso);

  final Liso liso;

  SettingsRecord? _settings() {
    final p = liso.engine
        .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
        ?.payload;
    return p is SettingsRecord ? p : null;
  }

  SettingsRecord _defaultSettings(int now) => SettingsRecord(
    schema: LisoRecordSchemas.settings,
    generator: const GeneratorSettings(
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
    autolockSeconds: 300,
    clipboardClearSeconds: 30,
    prefs: const {},
    updatedAt: now,
  );

  /// All saved contacts, sorted alphabetically by name.
  List<ContactAlias> list() {
    final s = _settings();
    if (s == null) return const [];
    final out = <ContactAlias>[];
    for (final e in s.prefs.entries) {
      if (!e.key.startsWith(_contactPrefPrefix)) continue;
      final id = e.key.substring(_contactPrefPrefix.length);
      if (id.isEmpty) continue;
      final alias = ContactAlias.fromPref(id, e.value);
      if (alias != null) out.add(alias);
    }
    out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return out;
  }

  ContactAlias? get(String accountId) {
    final s = _settings();
    if (s == null) return null;
    return ContactAlias.fromPref(accountId, s.prefs['$_contactPrefPrefix$accountId']);
  }

  /// Human nickname for [accountId], or null when unnamed.
  String? nameFor(String accountId) => get(accountId)?.name;

  /// Sets or clears the nickname for [accountId]. Passing a blank [name] removes the contact.
  Future<void> set(
    String accountId, {
    required String name,
    String? lisoId,
    String? note,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      await remove(accountId);
      return;
    }
    final now = liso.clock.nowMs();
    final cur = _settings() ?? _defaultSettings(now);
    final prefs = Map<String, Object?>.from(cur.prefs);
    final existing = ContactAlias.fromPref(
      accountId,
      prefs['$_contactPrefPrefix$accountId'],
    );
    prefs['$_contactPrefPrefix$accountId'] = ContactAlias(
      accountId: accountId,
      name: trimmed,
      lisoId: lisoId ?? existing?.lisoId,
      note: note ?? existing?.note,
      updatedAt: now,
    ).toJson();
    await _save(cur, prefs, now);
  }

  Future<void> remove(String accountId) async {
    final cur = _settings();
    if (cur == null) return;
    final key = '$_contactPrefPrefix$accountId';
    if (!cur.prefs.containsKey(key)) return;
    final prefs = Map<String, Object?>.from(cur.prefs)..remove(key);
    await _save(cur, prefs, liso.clock.nowMs());
  }

  Future<void> _save(
    SettingsRecord cur,
    Map<String, Object?> prefs,
    int now,
  ) => liso.engine.put(
    liso.personalVaultId,
    SettingsRecord(
      schema: LisoRecordSchemas.settings,
      generator: cur.generator,
      autolockSeconds: cur.autolockSeconds,
      clipboardClearSeconds: cur.clipboardClearSeconds,
      prefs: prefs,
      updatedAt: now,
      conflicts: cur.conflicts,
    ),
  );
}
