// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import '../core/file_io.dart';
import '../core/secure_platform.dart';
import '../features/agents/approval_presenter.dart';
import '../features/autofill/autofill_controller.dart';
import '../features/autofill/autofill_notice_host.dart';
import '../features/devices/device_details_publisher.dart';
import '../features/files/preview/preview_media_source.dart';
import '../features/tray/quick_panel_host.dart';
import '../features/whats_new/whats_new_changelog.dart';
import '../l10n/l10n.dart';
import '../state/providers.dart';
import '../state/vault_repository.dart';
import '../ui/app_scroll_behavior.dart';
import '../ui/humane_time.dart';
import '../ui/precache.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'config.dart' as config;
import 'route_title.dart';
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
      scrollBehavior: const AppScrollBehavior(),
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
      builder: (context, child) {
        // Honor the system text size up to 2x; past that, fixed-height rows and sheets break.
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            textScaler: media.textScaler.clamp(maxScaleFactor: 2),
          ),
          // Web: the browser tab names the open section.
          child: RouteTitle(
            router: router,
            // Desktop: the tray / menu bar quick panel shares this tree (and the lock
            // state). Agent approval requests open over any route, locked or not.
            child: SecurityLayer(
              child: QuickPanelHost(
                child: AgentApprovalPresenter(
                  child: AutofillNoticeHost(child: child ?? const SizedBox()),
                ),
              ),
            ),
          ),
        );
      },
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
    FocusManager.instance.addListener(_onFocusChange);
    SecurePlatform.setOsLockHandler(_lock);
    // A fresh launch can start without focus (an OS biometric / passkey prompt is already up,
    // or the window opened behind another): start covered.
    final initial = WidgetsBinding.instance.lifecycleState;
    _shield = initial != null && initial != AppLifecycleState.resumed;
    unawaited(
      SecurePlatform.setSecureScreen(ref.read(prefsProvider).secureScreen),
    );
  }

  bool _precached = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_precached) return;
    _precached = true;
    unawaited(precacheAppImages(context));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    HardwareKeyboard.instance.removeHandler(_onKey);
    FocusManager.instance.removeListener(_onFocusChange);
    _detachTyping();
    SecurePlatform.setOsLockHandler(null);
    _idle?.cancel();
    super.dispose();
  }

  bool _onKey(KeyEvent _) {
    _resetIdle();
    return false;
  }

  /// Typing on a phone's on-screen keyboard arrives through the text input channel, not as
  /// key events or pointer taps. Follow the focused text field's controller instead: every
  /// edit or caret move counts as activity (a blinking cursor does not notify it).
  TextEditingController? _typing;

  void _onFocusChange() {
    final controller = FocusManager.instance.primaryFocus?.context
        ?.findAncestorStateOfType<EditableTextState>()
        ?.widget
        .controller;
    if (identical(controller, _typing)) return;
    _detachTyping();
    _typing = controller?..addListener(_resetIdle);
  }

  void _detachTyping() {
    try {
      _typing?.removeListener(_resetIdle);
    } on Object {
      // The field (and its controller) may already be disposed.
    }
    _typing = null;
  }

  bool get _unlocked => ref.read(lisoStateProvider) == LisoState.unlocked;

  void _resetIdle() {
    _idle?.cancel();
    final s = ref.read(prefsProvider).autoLockSeconds;
    if (s <= 0 || !_unlocked) return;
    _idle = Timer(Duration(seconds: s), _onIdle);
  }

  /// Idle timeout: hold off while an in-app OS sheet or a must-not-lose screen (a freshly
  /// rotated recovery phrase) is up, and check again after another period.
  void _onIdle() {
    if (BackgroundLockSuppressor.isSuppressed) {
      _resetIdle();
    } else {
      _lock();
    }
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
        // Cover the app whenever it loses focus, locked or not: the unlock screen and any
        // approval sheet over it stay hidden behind an OS prompt or in the app switcher.
        setState(() => _shield = true);
      case AppLifecycleState.paused:
        // Time spent in an OS sheet we opened (picker, store purchase, passkey prompt) is not
        // time away from the app; the idle timer restarts on resume either way.
        if (!BackgroundLockSuppressor.isSuppressed) {
          _backgroundedAt ??= DateTime.now();
          if (prefs.lockOnBackground) _lock();
        }
        setState(() => _shield = true);
      case AppLifecycleState.resumed:
        final away = _backgroundedAt;
        _backgroundedAt = null;
        final limit = prefs.autoLockSeconds;
        final expired =
            away != null &&
            limit > 0 &&
            DateTime.now().difference(away).inSeconds >= limit;
        if (expired) {
          _lock();
        } else {
          // A login saved through Android AutoFill while Liso was in the background (its
          // "Save" opens Liso): import it now, without waiting for the next vault change.
          // When locked, unlocking imports it.
          unawaited(
            ref.read(autofillControllerProvider.notifier).importPending(),
          );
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
    // Report this device's model, OS and app version (encrypted) to the account's devices.
    ref.listen(deviceDetailsPublisherProvider, (_, _) {});
    // C6d: subscribe to unverified-signer reports before the vault unlocks (no rebuild here).
    ref.listen(unverifiedSignersProvider, (_, _) {});
    ref.listen(lockPrefsRevisionProvider, (_, _) => _resetIdle());
    ref.listen(lisoStateProvider, (prev, next) {
      _resetIdle();
      if (prev == LisoState.noAccount && next == LisoState.unlocked) {
        // A vault just created, restored or paired here: no "What's new" to catch up on.
        markWhatsNewFreshAccount(ref.read(prefsProvider), config.appBuildName);
      }
      if (prev == LisoState.unlocked && next != LisoState.unlocked) {
        // L3 / K3b: nothing copied or picked should outlive the session.
        unawaited(ref.read(clipboardProvider).onLock());
        unawaited(clearPickerTemporaryFiles());
        // Decrypted media handed to the audio/video player (preview_media_source.dart).
        unawaited(purgePreviewMedia());
        // Cached decrypted lists (items, 2FA secrets, tags, folders) must not survive the lock.
        ref
          ..invalidate(itemsProvider)
          ..invalidate(itemProvider)
          ..invalidate(otpEntriesProvider)
          ..invalidate(tagsProvider)
          ..invalidate(foldersProvider);
      }
    });
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _resetIdle(),
      onPointerSignal: (_) => _resetIdle(),
      onPointerPanZoomStart: (_) => _resetIdle(),
      child: Stack(
        children: [
          widget.child,
          if (_shield)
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
