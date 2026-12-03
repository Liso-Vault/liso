// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';

import '../liso.dart';

/// Travel Mode: hides vaults not explicitly marked "Safe for Travel" across the vault list,
/// search, quick panel, and AutoFill cache. Stored encrypted in `SettingsRecord.prefs`
/// (zero schema change).
class TravelModeService {
  TravelModeService(this.liso);

  final Liso liso;

  static const String _enabledKey = 'travel_mode';
  static const String _safeVaultsKey = 'travel_safe_vaults';

  SettingsRecord? _settings() {
    final p = liso.engine
        .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
        ?.payload;
    return p is SettingsRecord ? p : null;
  }

  /// Whether Travel Mode is currently active.
  bool get isEnabled => _settings()?.prefs[_enabledKey] == true;

  /// Set of vault IDs marked safe to keep visible during Travel Mode.
  Set<String> get safeVaultIds {
    final raw = _settings()?.prefs[_safeVaultsKey];
    if (raw is List) {
      return {for (final x in raw) if (x is String && x.isNotEmpty) x};
    }
    return const {};
  }

  /// Whether [vaultId] is safe for travel.
  bool isVaultSafe(String vaultId) => safeVaultIds.contains(vaultId);

  /// Vault IDs currently visible (all vaults normally; only travel-safe vaults when active).
  List<String> visibleVaultIds() {
    final all = [for (final v in liso.engine.vaults) v.vaultId];
    if (!isEnabled) return all;
    final safe = safeVaultIds;
    return [for (final id in all) if (safe.contains(id)) id];
  }

  Future<void> _updatePrefs(void Function(Map<String, Object?> prefs) mutate) async {
    final now = liso.clock.nowMs();
    final cur = _settings();
    final prefs = Map<String, Object?>.from(cur?.prefs ?? const {});
    mutate(prefs);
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

  /// Marks or unmarks [vaultId] as safe for travel.
  Future<void> setVaultSafe(String vaultId, {required bool safe}) => _updatePrefs((p) {
    final set = safeVaultIds.toSet();
    if (safe) {
      set.add(vaultId);
    } else {
      set.remove(vaultId);
    }
    p[_safeVaultsKey] = set.toList()..sort();
  });

  /// Enables Travel Mode immediately.
  Future<void> enable() => _updatePrefs((p) => p[_enabledKey] = true);

  /// Disables Travel Mode immediately (callers in UI should gate behind master password re-auth).
  Future<void> disable() => _updatePrefs((p) => p[_enabledKey] = false);
}
