// SPDX-License-Identifier: AGPL-3.0-only
import 'package:shared_preferences/shared_preferences.dart';

/// Where this device syncs (PLAN §3: three first-class modes).
enum ServerMode {
  cloud,
  selfHosted,
  localOnly;

  static ServerMode parse(String? s) =>
      values.firstWhere((m) => m.name == s, orElse: () => ServerMode.cloud);
}

/// Non-secret device preferences (never vault data, keys or plaintext).
class AppPrefs {
  AppPrefs(this._p);

  final SharedPreferences _p;

  static Future<AppPrefs> load() async =>
      AppPrefs(await SharedPreferences.getInstance());

  ServerMode get serverMode => ServerMode.parse(_p.getString('server_mode'));
  set serverMode(ServerMode m) => _p.setString('server_mode', m.name);

  String get selfHostedUrl => _p.getString('self_hosted_url') ?? '';
  set selfHostedUrl(String v) => _p.setString('self_hosted_url', v);

  /// Pack theme id (`liso.theme.obsidian-mint`, ...); empty = follow the default pair.
  String get themeId => _p.getString('theme_id') ?? '';
  set themeId(String v) => _p.setString('theme_id', v);

  /// `system`, `light` or `dark`.
  String get brightness => _p.getString('brightness') ?? 'system';
  set brightness(String v) => _p.setString('brightness', v);

  /// Auto-lock after this many seconds without interaction (0 = never).
  int get autoLockSeconds => _p.getInt('auto_lock_seconds') ?? 300;
  set autoLockSeconds(int v) => _p.setInt('auto_lock_seconds', v);

  bool get lockOnBackground => _p.getBool('lock_on_background') ?? false;
  set lockOnBackground(bool v) => _p.setBool('lock_on_background', v);

  /// Clipboard auto-clear in seconds (0 = off). PLAN §5.7: 15/30/60/off.
  int get clipboardClearSeconds => _p.getInt('clipboard_clear_seconds') ?? 30;
  set clipboardClearSeconds(int v) => _p.setInt('clipboard_clear_seconds', v);

  /// Android FLAG_SECURE (blocks screenshots and the recents preview).
  bool get secureScreen => _p.getBool('secure_screen') ?? true;
  set secureScreen(bool v) => _p.setBool('secure_screen', v);

  /// Desktop: closing the window keeps Liso running in the menu bar / system tray.
  bool get keepInTray => _p.getBool('keep_in_tray') ?? true;
  set keepInTray(bool v) => _p.setBool('keep_in_tray', v);

  /// Desktop: the user asked to start Liso at sign-in (the OS registration is the truth).
  bool get openAtLogin => _p.getBool('open_at_login') ?? false;
  set openAtLogin(bool v) => _p.setBool('open_at_login', v);

  /// Desktop: global shortcut of the quick panel, as an accelerator (`CmdOrCtrl+Shift+Space`);
  /// empty = none.
  String get quickPanelShortcut =>
      _p.getString('quick_panel_shortcut') ?? 'CmdOrCtrl+Shift+Space';
  set quickPanelShortcut(String v) => _p.setString('quick_panel_shortcut', v);

  /// Desktop: Touch ID / Windows Hello before the quick panel copies a password.
  bool get quickPanelPasswordAuth =>
      _p.getBool('quick_panel_password_auth') ?? false;
  set quickPanelPasswordAuth(bool v) =>
      _p.setBool('quick_panel_password_auth', v);

  /// Optional packs the user turned off.
  Set<String> get disabledPacks =>
      (_p.getStringList('disabled_packs') ?? const []).toSet();
  set disabledPacks(Set<String> v) =>
      _p.setStringList('disabled_packs', v.toList()..sort());

  /// The user confirmed v1 data is all there; the v1 files may be wiped.
  bool get legacyMigrationDone => _p.getBool('legacy_migration_done') ?? false;
  set legacyMigrationDone(bool v) => _p.setBool('legacy_migration_done', v);

  bool get legacyPromptDismissed =>
      _p.getBool('legacy_prompt_dismissed') ?? false;
  set legacyPromptDismissed(bool v) => _p.setBool('legacy_prompt_dismissed', v);

  /// List view choices (sort order, list or grid), per screen: `view.<key>`.
  String viewPref(String key, String fallback) =>
      _p.getString('view.$key') ?? fallback;
  void setViewPref(String key, String value) =>
      _p.setString('view.$key', value);
}
