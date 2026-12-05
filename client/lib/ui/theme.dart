// SPDX-License-Identifier: AGPL-3.0-only
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:liso_packs/liso_packs.dart';
import 'package:material_ui/material_ui.dart';

/// Liso Emerald (PLAN §3): `#02F297` / `#00A465`, gradient `#00AB69 → #00FFD5` on `#141414`.
abstract final class Brand {
  static const Color emerald = Color(0xFF02F297);
  static const Color emeraldDark = Color(0xFF00A465);
  static const Color gradientStart = Color(0xFF00AB69);
  static const Color gradientEnd = Color(0xFF00FFD5);
  static const Color ink = Color(0xFF141414);

  static const LinearGradient gradient = LinearGradient(
    colors: [gradientStart, gradientEnd],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

/// The bundled UI font (assets/fonts/google_sans, SIL OFL 1.1).
const String uiFontFamily = 'Google Sans';

/// The signature gradient for primary actions: the theme's primary drifting toward cyan (the
/// Liso Emerald gradient on the default theme, a matching hue shift on pack themes).
LinearGradient brandGradient(ColorScheme s) {
  final hsl = HSLColor.fromColor(s.primary);
  final end = hsl
      .withHue((hsl.hue + 28) % 360)
      .withLightness((hsl.lightness + 0.05).clamp(0.0, 1.0))
      .toColor();
  return LinearGradient(
    colors: [s.primary, end],
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
  );
}

/// Translucent fill for borderless inputs, chips and skeletons; works on any surface.
Color softFill(ColorScheme s) => s.onSurface.withValues(
  alpha: s.brightness == Brightness.dark ? 0.07 : 0.05,
);

/// Theme from a pack theme (`packs/themes-collection`), or the Emerald fallback.
///
/// Look: Google Sans everywhere, pill-shaped buttons with semibold labels, the brand gradient
/// on filled buttons, borderless filled inputs with a focus ring, soft 20px cards, floating
/// rounded toasts and no hard dividers.
ThemeData buildTheme(ThemeTokens? tokens, {required Brightness brightness}) {
  Color? c(String token) {
    final v = tokens?.argb(token);
    return v == null ? null : Color(v);
  }

  final dark = tokens?.dark ?? brightness == Brightness.dark;
  final b = dark ? Brightness.dark : Brightness.light;
  final primary = c('primary') ?? (dark ? Brand.emerald : Brand.emeraldDark);
  final scheme = ColorScheme.fromSeed(seedColor: primary, brightness: b)
      .copyWith(
        primary: primary,
        onPrimary: c('onPrimary') ?? (dark ? Brand.ink : Colors.white),
        secondary: c('secondary'),
        surface: c('background') ?? (dark ? Brand.ink : null),
        surfaceContainer: c('surface'),
        surfaceContainerHighest: c('surfaceVariant'),
        onSurface: c('text'),
        onSurfaceVariant: c('textMuted'),
        outline: c('border'),
        outlineVariant: c('border'),
        error: c('danger'),
      );
  final r = (tokens?.radius ?? 16).toDouble().clamp(12.0, 24.0);
  final radius = BorderRadius.circular(r);
  final cardRadius = BorderRadius.circular(r + 4);
  final fill = softFill(scheme);
  const pill = StadiumBorder();

  final base = ThemeData(
    useMaterial3: true,
    brightness: b,
    fontFamily: uiFontFamily,
  );
  final text = base.textTheme
      .copyWith(
        displaySmall: base.textTheme.displaySmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
        headlineLarge: base.textTheme.headlineLarge?.copyWith(
          fontWeight: FontWeight.w700,
        ),
        headlineMedium: base.textTheme.headlineMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
        headlineSmall: base.textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: -0.2,
        ),
        titleLarge: base.textTheme.titleLarge?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        titleMedium: base.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        titleSmall: base.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        labelLarge: base.textTheme.labelLarge?.copyWith(
          fontWeight: FontWeight.w600,
        ),
        labelMedium: base.textTheme.labelMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      )
      .apply(bodyColor: scheme.onSurface, displayColor: scheme.onSurface);
  const buttonText = TextStyle(
    fontFamily: uiFontFamily,
    fontSize: 15,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.1,
  );
  const buttonPadding = EdgeInsets.symmetric(horizontal: 24, vertical: 14);
  const buttonSize = Size(64, 52);

  OutlineInputBorder inputBorder([BorderSide side = BorderSide.none]) =>
      OutlineInputBorder(borderRadius: radius, borderSide: side);

  return base.copyWith(
    colorScheme: scheme,
    textTheme: text,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    // InkSparkle draws with a fragment shader; on the web that shader compiles on the first tap
    // and runs every frame of every ripple, which phones feel. The plain ripple is cheap.
    splashFactory: kIsWeb ? InkRipple.splashFactory : InkSparkle.splashFactory,
    // Native transitions on phones (also in a mobile browser); none on web and desktop,
    // where pages are clicked open and a slide or zoom looks out of place.
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: kIsWeb
            ? _NoPageTransitionsBuilder()
            : FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: kIsWeb
            ? _NoPageTransitionsBuilder()
            : CupertinoPageTransitionsBuilder(),
        TargetPlatform.fuchsia: _NoPageTransitionsBuilder(),
        TargetPlatform.linux: _NoPageTransitionsBuilder(),
        TargetPlatform.windows: _NoPageTransitionsBuilder(),
        TargetPlatform.macOS: _NoPageTransitionsBuilder(),
      },
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: scheme.primary,
      selectionColor: scheme.primary.withValues(alpha: 0.28),
      selectionHandleColor: scheme.primary,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
        fontSize: 22,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: cardRadius),
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: fill,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      border: inputBorder(),
      enabledBorder: inputBorder(),
      disabledBorder: inputBorder(),
      focusedBorder: inputBorder(BorderSide(color: scheme.primary, width: 1.6)),
      errorBorder: inputBorder(BorderSide(color: scheme.error, width: 1.2)),
      focusedErrorBorder: inputBorder(
        BorderSide(color: scheme.error, width: 1.6),
      ),
      labelStyle: TextStyle(color: scheme.onSurfaceVariant),
      floatingLabelStyle: WidgetStateTextStyle.resolveWith(
        (s) => TextStyle(
          color: s.contains(WidgetState.error)
              ? scheme.error
              : s.contains(WidgetState.focused)
              ? scheme.primary
              : scheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
      hintStyle: TextStyle(
        color: scheme.onSurfaceVariant.withValues(alpha: 0.7),
      ),
      prefixIconColor: scheme.onSurfaceVariant,
      suffixIconColor: scheme.onSurfaceVariant,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        minimumSize: const WidgetStatePropertyAll(buttonSize),
        padding: const WidgetStatePropertyAll(buttonPadding),
        shape: const WidgetStatePropertyAll(pill),
        textStyle: const WidgetStatePropertyAll(buttonText),
        elevation: const WidgetStatePropertyAll(0),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? scheme.onSurface.withValues(alpha: 0.38)
              : scheme.onPrimary,
        ),
        // Enabled filled buttons paint the brand gradient (backgroundBuilder below).
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled)
              ? scheme.onSurface.withValues(alpha: 0.10)
              : Colors.transparent,
        ),
        backgroundBuilder: (context, states, child) =>
            states.contains(WidgetState.disabled)
            ? child!
            : DecoratedBox(
                decoration: ShapeDecoration(
                  shape: pill,
                  gradient: brandGradient(scheme),
                ),
                child: child,
              ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: buttonSize,
        padding: buttonPadding,
        shape: pill,
        textStyle: buttonText,
        foregroundColor: scheme.onSurface,
        backgroundColor: fill,
        side: BorderSide.none,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: pill, textStyle: buttonText),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        minimumSize: buttonSize,
        padding: buttonPadding,
        shape: pill,
        textStyle: buttonText,
        elevation: 0,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: scheme.onSurfaceVariant),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      extendedTextStyle: buttonText,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(pill),
        minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
        textStyle: const WidgetStatePropertyAll(buttonText),
        side: WidgetStatePropertyAll(BorderSide(color: fill, width: 0)),
        backgroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected) ? scheme.primary : fill,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? scheme.onPrimary
              : scheme.onSurface,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      shape: pill,
      side: BorderSide.none,
      backgroundColor: fill,
      selectedColor: scheme.primary.withValues(alpha: 0.18),
      checkmarkColor: scheme.primary,
      labelStyle: TextStyle(
        fontFamily: uiFontFamily,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
    ),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: radius),
      iconColor: scheme.onSurfaceVariant,
      titleTextStyle: text.bodyLarge?.copyWith(fontWeight: FontWeight.w500),
      subtitleTextStyle: text.bodyMedium?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 70,
      elevation: 0,
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      indicatorColor: scheme.primary.withValues(alpha: 0.18),
      indicatorShape: pill,
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          color: s.contains(WidgetState.selected)
              ? scheme.primary
              : scheme.onSurfaceVariant,
          fill: s.contains(WidgetState.selected) ? 1 : 0,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontFamily: uiFontFamily,
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
          color: s.contains(WidgetState.selected)
              ? scheme.onSurface
              : scheme.onSurfaceVariant,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: scheme.surfaceContainer,
      indicatorColor: scheme.primary.withValues(alpha: 0.18),
      indicatorShape: pill,
      selectedIconTheme: IconThemeData(color: scheme.primary, fill: 1),
      unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
      selectedLabelTextStyle: TextStyle(
        fontFamily: uiFontFamily,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      unselectedLabelTextStyle: TextStyle(
        fontFamily: uiFontFamily,
        fontWeight: FontWeight.w500,
        color: scheme.onSurfaceVariant,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      backgroundColor: dark
          ? scheme.surfaceContainerHighest
          : scheme.inverseSurface,
      contentTextStyle: TextStyle(
        fontFamily: uiFontFamily,
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: dark ? scheme.onSurface : scheme.onInverseSurface,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      constraints: const BoxConstraints(minWidth: 280, maxWidth: 520),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainer,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: radius),
      elevation: 2,
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: radius),
        ),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: scheme.inverseSurface,
        borderRadius: BorderRadius.circular(10),
      ),
      textStyle: TextStyle(
        fontFamily: uiFontFamily,
        color: scheme.onInverseSurface,
      ),
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.35),
      thickness: 0.6,
      space: 1,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: scheme.primary,
      linearTrackColor: fill,
      borderRadius: BorderRadius.circular(8),
    ),
    switchTheme: SwitchThemeData(
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
  );
}

/// Picks the pack theme for the user's choice and the platform brightness.
ThemeTokens? pickTheme(
  PackRegistry packs, {
  required String themeId,
  required Brightness brightness,
}) {
  final themes = packs.themes;
  if (themes.isEmpty) return null;
  ThemeTokens? byId(String? id) => themes.where((t) => t.id == id).firstOrNull;
  var t =
      byId(themeId) ??
      packs.defaultTheme ??
      byId('liso.theme.obsidian-mint') ??
      themes.first;
  final wantDark = brightness == Brightness.dark;
  if (t.dark != wantDark && t.pair != null) t = byId(t.pair) ?? t;
  return t;
}

/// Pages switch instantly on web and desktop.
class _NoPageTransitionsBuilder extends PageTransitionsBuilder {
  const _NoPageTransitionsBuilder();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
