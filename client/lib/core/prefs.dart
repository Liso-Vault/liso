// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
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

  bool get organizerEnabled => _p.getBool('organizer_enabled') ?? false;
  set organizerEnabled(bool value) => _p.setBool('organizer_enabled', value);

  /// Opt-in Tier 3 website icons for sites not in the offline brand catalog (OFF by default).
  bool get showWebsiteIcons => _p.getBool('show_website_icons') ?? false;
  set showWebsiteIcons(bool v) => _p.setBool('show_website_icons', v);

  /// Auto-lock after this many seconds without interaction (0 = never).
  int get autoLockSeconds => _p.getInt('auto_lock_seconds') ?? 300;
  set autoLockSeconds(int v) => _p.setInt('auto_lock_seconds', v);

  /// Default for [lockOnBackground] (L2b): on by default on mobile (iOS/Android), off on
  /// desktop/web where switching windows is frequent and OS screen-lock/sleep locks instead.
  static bool get defaultLockOnBackground =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid);

  bool get lockOnBackground =>
      _p.getBool('lock_on_background') ?? defaultLockOnBackground;
  set lockOnBackground(bool v) => _p.setBool('lock_on_background', v);

  /// Vaults (by Liso ID) created on this device whose recovery phrase was never confirmed in
  /// onboarding, e.g. because the user deferred backup or the app closed before confirming.
  bool phraseUnconfirmedFor(String lisoId) =>
      (_p.getStringList('phrase_unconfirmed_ids') ?? const []).contains(lisoId);
  void setPhraseUnconfirmed(String lisoId, bool pending) {
    final ids = {...?_p.getStringList('phrase_unconfirmed_ids')};
    if (pending ? !ids.add(lisoId) : !ids.remove(lisoId)) return;
    _p.setStringList('phrase_unconfirmed_ids', ids.toList());
  }

  /// Vaults (by Liso ID) where the user dismissed the optional "Add a Master Password" banner.
  bool masterPasswordPromptDismissedFor(String lisoId) =>
      (_p.getStringList('mp_prompt_dismissed_ids') ?? const []).contains(
        lisoId,
      );
  void setMasterPasswordPromptDismissed(String lisoId, bool dismissed) {
    final ids = {...?_p.getStringList('mp_prompt_dismissed_ids')};
    if (dismissed ? !ids.add(lisoId) : !ids.remove(lisoId)) return;
    _p.setStringList('mp_prompt_dismissed_ids', ids.toList());
  }

  /// Accounts (by ID) for which this device approves agent requests. A cache for the locked
  /// state only: the approver set in the encrypted settings record is the truth.
  bool agentApproverFor(String accountId) =>
      (_p.getStringList('agent_approver_ids') ?? const []).contains(accountId);
  void setAgentApprover(String accountId, bool on) {
    final ids = {...?_p.getStringList('agent_approver_ids')};
    if (on ? !ids.add(accountId) : !ids.remove(accountId)) return;
    _p.setStringList('agent_approver_ids', ids.toList());
  }

  /// Accounts (by ID) where the user dismissed the phone's "Approve agent requests on this
  /// phone?" card (plan O3: asked once).
  bool agentApproverPromptDismissedFor(String accountId) =>
      (_p.getStringList('agent_approver_prompt_dismissed_ids') ?? const [])
          .contains(accountId);
  void dismissAgentApproverPrompt(String accountId) {
    final ids = {...?_p.getStringList('agent_approver_prompt_dismissed_ids')};
    if (!ids.add(accountId)) return;
    _p.setStringList('agent_approver_prompt_dismissed_ids', ids.toList());
  }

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

  /// Audit C6d: shared-vault key epochs opened with an owner/admin identity the user has not
  /// verified, as `<vaultId> <signerAccountId>` (ids only, no keys or vault data).
  List<String> get unverifiedEpochSigners =>
      _p.getStringList('unverified_epoch_signers') ?? const [];
  set unverifiedEpochSigners(List<String> v) =>
      _p.setStringList('unverified_epoch_signers', v);

  /// The user confirmed v1 data is all there; the v1 files may be wiped.
  bool get legacyMigrationDone => _p.getBool('legacy_migration_done') ?? false;
  set legacyMigrationDone(bool v) => _p.setBool('legacy_migration_done', v);

  /// Account ID that imported this device's local v1 vault (scoped per account so signing out
  /// and creating a different vault does not inherit a stale "already imported" state).
  String get legacyImportedAccountId =>
      _p.getString('legacy_imported_account_id') ?? '';
  bool legacyInPlaceImportedFor(String? accountId) =>
      accountId != null &&
      accountId.isNotEmpty &&
      legacyImportedAccountId == accountId;
  void markLegacyInPlaceImported(String accountId) {
    _p.setString('legacy_imported_account_id', accountId);
    _p.setString('legacy_prompt_dismissed_account_id', '');
  }

  /// Account ID that dismissed the vault screen's v1 migration/cleanup banner.
  String get legacyPromptDismissedAccountId =>
      _p.getString('legacy_prompt_dismissed_account_id') ?? '';
  bool legacyPromptDismissedFor(String? accountId) =>
      accountId != null &&
      accountId.isNotEmpty &&
      legacyPromptDismissedAccountId == accountId;
  void dismissLegacyPrompt(String accountId) =>
      _p.setString('legacy_prompt_dismissed_account_id', accountId);

  /// Last good copy of the intro film's `film.json` (public URLs only) and when it was fetched
  /// (ms since epoch; 0 = never).
  String get filmConfigCache => _p.getString('film_config') ?? '';
  set filmConfigCache(String v) => _p.setString('film_config', v);
  int get filmConfigFetchedAt => _p.getInt('film_config_fetched_at') ?? 0;
  set filmConfigFetchedAt(int v) => _p.setInt('film_config_fetched_at', v);

  /// The empty vault's "Watch the tour" card was closed with ✕.
  bool get filmTourDone => _p.getBool('film_tour_done') ?? false;
  set filmTourDone(bool v) => _p.setBool('film_tour_done', v);

  /// The vault list's one-time swipe hint (favorite / trash) has played or was skipped.
  bool get swipeHintShown => _p.getBool('swipe_hint_shown') ?? false;
  set swipeHintShown(bool v) => _p.setBool('swipe_hint_shown', v);

  /// List view choices (sort order, list or grid), per screen: `view.<key>`.
  String viewPref(String key, String fallback) =>
      _p.getString('view.$key') ?? fallback;
  void setViewPref(String key, String value) =>
      _p.setString('view.$key', value);

  /// The app version whose "What's new" list was last shown (or skipped on a fresh install);
  /// null until the first unlock on this device.
  String? get lastSeenWhatsNewVersion => _p.getString('whats_new_seen');
  set lastSeenWhatsNewVersion(String? v) => v == null
      ? _p.remove('whats_new_seen')
      : _p.setString('whats_new_seen', v);
}
