// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import '../core/file_io.dart';
import '../core/secure_platform.dart';
import '../features/autofill/autofill_controller.dart';
import '../features/files/preview/preview_media_source.dart';
import '../features/tray/quick_panel_host.dart';
import '../l10n/l10n.dart';
import '../state/providers.dart';
import '../ui/humane_time.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'router.dart';

class LisoApp extends ConsumerWidget {
  const LisoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final ui = ref.watch(uiSettingsProvider);
    final packs = ref.watch(packsProvider);
    final mode = switch (ui.brightness) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
    setDateLocale(context.l10nLocale.toLanguageTag());
    return MaterialApp.router(
      onGenerateTitle: (_) => t('app_name'),
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      localizationsDelegates: context.l10nDelegates,
      supportedLocales: supportedLocales,
      locale: context.l10nLocale,
      themeMode: mode,
      theme: buildTheme(
        pickTheme(packs, themeId: ui.themeId, brightness: Brightness.light),
        brightness: Brightness.light,
      ),
      darkTheme: buildTheme(
        pickTheme(packs, themeId: ui.themeId, brightness: Brightness.dark),
        brightness: Brightness.dark,
      ),
      builder: (context, child) =>
          // Desktop: the tray / menu bar quick panel shares this tree (and the lock state).
          SecurityLayer(
            child: QuickPanelHost(child: child ?? const SizedBox()),
          ),
    );
  }
}

/// Auto-lock on inactivity and on leaving the app, the app-switcher privacy shield and
/// FLAG_SECURE (PLAN §5.7).
class SecurityLayer extends ConsumerStatefulWidget {
  const SecurityLayer({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<SecurityLayer> createState() => _SecurityLayerState();
}

class _SecurityLayerState extends ConsumerState<SecurityLayer>
    with WidgetsBindingObserver {
  Timer? _idle;
  bool _shield = false;
  DateTime? _backgroundedAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_onKey);
    SecurePlatform.setOsLockHandler(_lock);
    unawaited(
      SecurePlatform.setSecureScreen(ref.read(prefsProvider).secureScreen),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKey);
    SecurePlatform.setOsLockHandler(null);
    _idle?.cancel();
    super.dispose();
  }

  bool _onKey(KeyEvent _) {
    _resetIdle();
    return false;
  }

  bool get _unlocked => ref.read(lisoStateProvider) == LisoState.unlocked;

  void _resetIdle() {
    _idle?.cancel();
    final s = ref.read(prefsProvider).autoLockSeconds;
    if (s <= 0 || !_unlocked) return;
    _idle = Timer(Duration(seconds: s), _lock);
  }

  void _lock() {
    final liso = ref.read(lisoOrNullProvider);
    if (liso != null && liso.isUnlocked) unawaited(liso.lock());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final prefs = ref.read(prefsProvider);
    switch (state) {
      case AppLifecycleState.inactive || AppLifecycleState.hidden:
        if (_unlocked) setState(() => _shield = true);
      case AppLifecycleState.paused:
        _backgroundedAt ??= DateTime.now();
        if (prefs.lockOnBackground) _lock();
        if (_unlocked) setState(() => _shield = true);
      case AppLifecycleState.resumed:
        final away = _backgroundedAt;
        _backgroundedAt = null;
        final limit = prefs.autoLockSeconds;
        if (away != null &&
            limit > 0 &&
            DateTime.now().difference(away).inSeconds >= limit) {
          _lock();
        }
        setState(() => _shield = false);
        unawaited(ref.read(clipboardProvider).onResume());
        _resetIdle();
      case AppLifecycleState.detached:
        _lock();
    }
  }

  @override
  Widget build(BuildContext context) {
    // Keep native AutoFill credential store synced whenever the vault unlocks or changes.
    ref.watch(autofillControllerProvider);
    // C6d: subscribe to unverified-signer reports before the vault unlocks (no rebuild here).
    ref.listen(unverifiedSignersProvider, (_, _) {});
    ref.listen(lisoStateProvider, (prev, next) {
      _resetIdle();
      if (prev == LisoState.unlocked && next != LisoState.unlocked) {
        // L3 / K3b: nothing copied or picked should outlive the session.
        unawaited(ref.read(clipboardProvider).onLock());
        unawaited(clearPickerTemporaryFiles());
        // Decrypted media handed to the audio/video player (preview_media_source.dart).
        unawaited(purgePreviewMedia());
      }
    });
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetIdle(),
      child: Stack(
        children: [
          widget.child,
          if (_shield && _unlocked)
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
                child: ColoredBox(
                  color: Theme.of(context).colorScheme.surface
                      .withValues(alpha: 0.85),
                  child: const Center(child: LisoLogo(size: 96)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
