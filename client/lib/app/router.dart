// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import '../features/agents/agents_screen.dart' deferred as agents;
import '../features/autofill/autofill_screen.dart';
import '../features/cipher/cipher_tool_screen.dart' deferred as cipher;
import '../features/cloud/cloud_screens.dart' deferred as cloud;
import '../features/devices/devices_screen.dart';
import '../features/emergency/emergency_screen.dart';
import '../features/files/files_screen.dart';
import '../features/generator/generator_screen.dart';
import '../features/health/health_screen.dart';
import '../features/import_export/export_screen.dart' deferred as export_screen;
import '../features/import_export/import_screen.dart' deferred as import_screen;
import '../features/migration/migration_screen.dart' deferred as migration;
import '../features/migration/onboarding_migrate_screen.dart'
    deferred as onboarding_migrate;
import '../features/onboarding/create_account_screens.dart';
import '../features/onboarding/pair_screen.dart';
import '../features/onboarding/restore_screen.dart';
import '../features/onboarding/server_mode_screen.dart';
import '../features/onboarding/welcome_screen.dart';
import '../features/otp/otp_screen.dart';
import '../features/packs/pack_directory_screen.dart' deferred as packs;
import '../features/sends/sends_screen.dart';
import '../features/web3/watch_only_screen.dart';
import '../features/settings/account_screen.dart';
import '../features/settings/aliases_screen.dart';
import '../features/settings/appearance_screen.dart';
import '../features/settings/diagnostics_screen.dart';
import '../features/settings/security_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/shell/adaptive_shell.dart';
import '../features/unlock/unlock_screen.dart';
import '../features/vault/folders_screen.dart';
import '../features/vault/item_detail_screen.dart';
import '../features/vault/item_edit_screen.dart';
import '../features/vault/template_builder_screen.dart';
import '../features/vault/trash_screen.dart';
import '../features/vault/vault_screen.dart';
import '../features/vault/vaults_screen.dart';
import '../state/providers.dart';
import '../ui/widgets.dart';
import 'deferred_screen.dart';

/// Routes guarded by the engine state: no account → onboarding, locked → unlock, unlocked →
/// the shell (the create-account flow stays on its screens until it finishes).
String? guard(LisoState? st, bool onboarding, String loc) {
  final isOnboarding = loc == '/welcome' || loc.startsWith('/onboarding');
  if (st == null) return loc == '/' ? null : '/';
  return switch (st) {
    LisoState.noAccount => isOnboarding ? null : '/welcome',
    LisoState.locked => loc == '/unlock' ? null : '/unlock',
    LisoState.unlocked when onboarding && isOnboarding => null,
    LisoState.unlocked =>
      isOnboarding || loc == '/unlock' || loc == '/' ? '/vault' : null,
  };
}

/// Settings screens that are sidebar pages on tablets and desktops (Settings lists them only
/// on phones, where there is no sidebar).
const _sidebarPages = {'generator', 'cipher', 'account', 'health'};

/// Settings screens that live inside the Account page on tablets and desktops.
const _accountPages = {'cloud', 'paywall', 'family', 'emergency'};

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref
    ..listen(lisoStateProvider, (_, _) => refresh.value++)
    ..listen(onboardingProvider, (_, _) => refresh.value++)
    ..onDispose(refresh.dispose);

  // A screen opened from the Settings list (its own pane on wide screens, see SettingsShell).
  GoRoute settingsRoute(
    String path,
    Widget Function(GoRouterState s) b, {
    List<RouteBase> routes = const [],
  }) => GoRoute(
    path: path,
    // Tablets and desktops open these from the sidebar as full pages, not inside Settings.
    redirect: _sidebarPages.contains(path)
        ? (context, _) => isPhoneLayout(context) ? null : '/$path'
        : _accountPages.contains(path)
        ? (context, _) => isPhoneLayout(context) ? null : '/account/$path'
        : null,
    builder: (_, s) => SettingsPane(name: path, child: b(s)),
    routes: routes,
  );
  // Rarely used screens are deferred libraries (downloaded on first use on the web).
  Widget deferred(Future<void> Function() load, Widget Function() build) =>
      DeferredScreen(load: load, builder: build);

  final router = GoRouter(
    initialLocation: '/',
    observers: [if (kIsWeb) _DropFormsOnPop()],
    refreshListenable: refresh,
    redirect: (context, state) => guard(
      ref.read(lisoStateProvider),
      ref.read(onboardingProvider).inProgress,
      state.matchedLocation,
    ),
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SplashScreen()),
      GoRoute(path: '/welcome', builder: (_, _) => const WelcomeScreen()),
      GoRoute(
        path: '/onboarding/server',
        builder: (_, s) =>
            ServerModeScreen(next: s.uri.queryParameters['next'] ?? 'create'),
      ),
      GoRoute(
        path: '/onboarding/create',
        builder: (_, _) => const CreatePasswordScreen(),
      ),
      GoRoute(
        path: '/onboarding/phrase',
        builder: (_, _) => const PhraseDisplayScreen(),
      ),
      GoRoute(
        path: '/onboarding/confirm',
        builder: (_, _) => const PhraseConfirmScreen(),
      ),
      GoRoute(
        path: '/onboarding/kit',
        builder: (_, _) => const EmergencyKitScreen(),
      ),
      GoRoute(
        path: '/onboarding/migrate',
        builder: (_, _) => deferred(
          onboarding_migrate.loadLibrary,
          () => onboarding_migrate.OnboardingMigrateScreen(),
        ),
      ),
      GoRoute(
        path: '/onboarding/restore',
        builder: (_, _) => const RestoreScreen(),
      ),
      GoRoute(
        path: '/onboarding/pair',
        builder: (_, _) => const PairNewDeviceScreen(),
      ),
      GoRoute(path: '/unlock', builder: (_, _) => const UnlockScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, s, shell) =>
            AdaptiveShell(shell: shell, location: s.uri.path),
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/vault',
                builder: (_, _) => const VaultScreen(),
                routes: [
                  GoRoute(
                    path: 'item/:vaultId/:itemId',
                    builder: (_, s) => ItemDetailScreen(
                      vaultId: s.pathParameters['vaultId']!,
                      itemId: s.pathParameters['itemId']!,
                    ),
                  ),
                  GoRoute(
                    path: 'new',
                    builder: (_, s) => ItemEditScreen(
                      vaultId: s.uri.queryParameters['vault'],
                      templateId: s.uri.queryParameters['template'],
                    ),
                  ),
                  GoRoute(
                    path: 'edit/:vaultId/:itemId',
                    builder: (_, s) => ItemEditScreen(
                      vaultId: s.pathParameters['vaultId'],
                      itemId: s.pathParameters['itemId'],
                    ),
                  ),
                ],
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/otp', builder: (_, _) => const OtpScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/files', builder: (_, _) => const FilesScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/health', builder: (_, _) => const HealthScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              ShellRoute(
                builder: (_, s, child) =>
                    SettingsShell(location: s.uri.path, child: child),
                routes: [
                  GoRoute(
                    path: '/settings',
                    builder: (_, _) => const SettingsScreen(),
                    routes: [
                      settingsRoute(
                        'generator',
                        (_) => const GeneratorScreen(),
                      ),
                      settingsRoute('trash', (_) => const TrashScreen()),
                      settingsRoute(
                        'vaults',
                        (_) => const VaultsScreen(),
                        routes: [
                          GoRoute(
                            path: ':vaultId',
                            builder: (_, s) => VaultDetailScreen(
                              vaultId: s.pathParameters['vaultId']!,
                            ),
                          ),
                        ],
                      ),
                      settingsRoute('folders', (_) => const FoldersScreen()),
                      settingsRoute(
                        'templates',
                        (_) => const TemplatesScreen(),
                        routes: [
                          GoRoute(
                            path: 'edit',
                            builder: (_, s) => TemplateBuilderScreen(
                              recordId: s.uri.queryParameters['id'],
                            ),
                          ),
                        ],
                      ),
                      settingsRoute('devices', (_) => const DevicesScreen()),
                      settingsRoute(
                        'cipher',
                        (_) => deferred(
                          cipher.loadLibrary,
                          () => cipher.CipherToolScreen(),
                        ),
                      ),
                      settingsRoute(
                        'import',
                        (_) => deferred(
                          import_screen.loadLibrary,
                          () => import_screen.ImportScreen(),
                        ),
                      ),
                      settingsRoute(
                        'export',
                        (_) => deferred(
                          export_screen.loadLibrary,
                          () => export_screen.ExportScreen(),
                        ),
                      ),
                      settingsRoute(
                        'migration',
                        (_) => deferred(
                          migration.loadLibrary,
                          () => migration.MigrationScreen(),
                        ),
                      ),
                      settingsRoute(
                        'packs',
                        (_) => deferred(
                          packs.loadLibrary,
                          () => packs.PackDirectoryScreen(),
                        ),
                      ),
                      // Phones reach Password Health from Settings (no tab for it there).
                      settingsRoute('health', (_) => const HealthScreen()),
                      settingsRoute(
                        'appearance',
                        (_) => const AppearanceScreen(),
                      ),
                      settingsRoute('security', (_) => const SecurityScreen()),
                      settingsRoute('sends', (_) => const SendsScreen()),
                      settingsRoute('web3', (_) => const Web3WatchOnlyScreen()),
                      settingsRoute('aliases', (_) => const AliasesScreen()),
                      settingsRoute(
                        'diagnostics',
                        (_) => const DiagnosticsScreen(),
                      ),
                      settingsRoute('autofill', (_) => const AutofillScreen()),
                      settingsRoute('account', (_) => const AccountScreen()),
                      settingsRoute(
                        'cloud',
                        (_) => deferred(
                          cloud.loadLibrary,
                          () => cloud.CloudAccountScreen(),
                        ),
                      ),
                      settingsRoute(
                        'paywall',
                        (_) => deferred(
                          cloud.loadLibrary,
                          () => cloud.PaywallScreen(),
                        ),
                      ),
                      settingsRoute(
                        'family',
                        (_) => deferred(
                          cloud.loadLibrary,
                          () => cloud.FamilyScreen(),
                        ),
                      ),
                      settingsRoute(
                        'emergency',
                        (_) => const EmergencyAccessScreen(),
                        routes: [
                          GoRoute(
                            path: ':grantId',
                            builder: (_, s) => EmergencyVaultViewer(
                              grantId: s.pathParameters['grantId']!,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          // Tablet/desktop sidebar tools (phones open these from Settings).
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/generator',
                builder: (_, _) => const GeneratorScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/cipher',
                builder: (_, _) => deferred(
                  cipher.loadLibrary,
                  () => cipher.CipherToolScreen(),
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              ShellRoute(
                builder: (_, s, child) =>
                    AccountShell(location: s.uri.path, child: child),
                routes: [
                  GoRoute(
                    path: '/account',
                    builder: (_, _) => const AccountScreen(),
                    routes: [
                      GoRoute(
                        path: 'cloud',
                        builder: (_, _) => SettingsPane(
                          name: 'cloud',
                          child: deferred(
                            cloud.loadLibrary,
                            () => cloud.CloudAccountScreen(),
                          ),
                        ),
                      ),
                      GoRoute(
                        path: 'paywall',
                        builder: (_, _) => deferred(
                          cloud.loadLibrary,
                          () => cloud.PaywallScreen(),
                        ),
                      ),
                      GoRoute(
                        path: 'family',
                        builder: (_, _) => SettingsPane(
                          name: 'family',
                          child: deferred(
                            cloud.loadLibrary,
                            () => cloud.FamilyScreen(),
                          ),
                        ),
                      ),
                      GoRoute(
                        path: 'emergency',
                        builder: (_, _) => const SettingsPane(
                          name: 'emergency',
                          child: EmergencyAccessScreen(),
                        ),
                        routes: [
                          GoRoute(
                            path: ':grantId',
                            builder: (_, s) => EmergencyVaultViewer(
                              grantId: s.pathParameters['grantId']!,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
          // AI Agents: desktop apps only (the sidebar hides it elsewhere).
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/agents',
                builder: (_, _) =>
                    deferred(agents.loadLibrary, () => agents.AgentsScreen()),
              ),
            ],
          ),
        ],
      ),
    ],
  );
  if (kIsWeb) {
    // The web engine keeps every field of a finished autofill group in hidden DOM forms
    // (waiting for a credential save) until the autofill context is finished. Without this,
    // setup codes and the recovery words typed in onboarding stay readable in the DOM after
    // their screens close. Never ask the browser to save: the vault is the password manager.
    var last = '';
    void drop() {
      final loc = router.routerDelegate.currentConfiguration.uri.toString();
      if (loc == last) return;
      last = loc;
      TextInput.finishAutofillContext(shouldSave: false);
    }

    router.routerDelegate.addListener(drop);
    ref.onDispose(() => router.routerDelegate.removeListener(drop));
  }
  ref.onDispose(router.dispose);
  return router;
});

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: LisoLogo(size: 88)));
}

/// Dialogs and sheets (2FA paste, text prompts) live on the root navigator, not in the URL:
/// drop the engine's hidden autofill forms when one closes so what was typed there does not
/// stay in the DOM (see the route listener in [routerProvider]).
class _DropFormsOnPop extends NavigatorObserver {
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute) TextInput.finishAutofillContext(shouldSave: false);
  }
}
