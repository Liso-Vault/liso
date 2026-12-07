// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../core/strength.dart';
import '../l10n/l10n.dart';
import '../state/providers.dart';
import 'snack.dart';
import 'floating_tab_bar.dart';
import 'humane_time.dart' show formatCount, formatDecimal;
import 'theme.dart';

/// Search and filter fields use a pill shape, like the sidebar's SearchPill on large screens.
extension PillInputDecoration on InputDecoration {
  InputDecoration pill(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    OutlineInputBorder b([BorderSide side = BorderSide.none]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(999),
          borderSide: side,
        );
    return copyWith(
      border: b(),
      enabledBorder: b(),
      disabledBorder: b(),
      focusedBorder: b(BorderSide(color: scheme.primary, width: 1.6)),
    );
  }
}

class LisoLogo extends StatelessWidget {
  const LisoLogo({super.key, this.size = 72});
  final double size;

  @override
  Widget build(BuildContext context) {
    // Decode at the drawn size, not the asset's 1024 px: a full-size decode costs memory and a
    // slow first frame, most of all on phones and the web.
    final px = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    return ClipRRect(
      borderRadius: BorderRadius.circular(size * 0.22),
      child: Image.asset(
        'assets/brand/1024.png',
        width: size,
        height: size,
        cacheWidth: px,
        cacheHeight: px,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    this.action,
  });

  final IconData icon;
  final String title;
  final String? message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        primary: false,
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: LinearGradient(
                    colors: [
                      scheme.primary.withValues(alpha: 0.22),
                      scheme.primary.withValues(alpha: 0.06),
                    ],
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                  ),
                ),
                child: Icon(icon, size: 40, color: scheme.primary, fill: 1),
              ),
              const SizedBox(height: 20),
              Text(
                title,
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              if (message != null) ...[
                const SizedBox(height: 8),
                Text(
                  message!,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
              if (action != null) ...[const SizedBox(height: 24), action!],
            ],
          ),
        ),
      ),
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
      ),
    ),
  );
}

/// Primary floating action: the brand gradient in a rounded square (icon only) or a pill
/// (with [label]). Flat: no shadow or glow.
class GradientFab extends StatelessWidget {
  const GradientFab({
    super.key,
    required this.onPressed,
    this.icon,
    this.label,
    this.child,
    this.tooltip,
  });

  final VoidCallback? onPressed;
  final Widget? icon;
  final Widget? label;
  final Widget? child;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    // Beside the phone's floating tab bar the FAB is a circle the bar's height, icon only.
    final besideBar = FloatingTabScope.visibleOf(context);
    final extended = label != null && !besideBar;
    final ShapeBorder shape = besideBar
        ? const CircleBorder()
        : extended
        ? const StadiumBorder()
        : RoundedRectangleBorder(borderRadius: BorderRadius.circular(20));
    final content = extended
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?icon,
              if (icon != null) const SizedBox(width: 10),
              label!,
            ],
          )
        : (child ?? icon ?? const SizedBox.shrink());
    Widget fab = Material(
      type: MaterialType.transparency,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: Ink(
        decoration: ShapeDecoration(
          shape: shape,
          gradient: brandGradient(scheme),
        ),
        child: InkWell(
          onTap: onPressed,
          customBorder: shape,
          child: ConstrainedBox(
            constraints: besideBar
                ? const BoxConstraints.tightFor(
                    width: FloatingTabBarMetrics.height,
                    height: FloatingTabBarMetrics.height,
                  )
                : const BoxConstraints(minWidth: 58, minHeight: 58),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: extended ? 22 : 0),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: IconTheme.merge(
                  data: IconThemeData(
                    color: scheme.onPrimary,
                    size: 24,
                    weight: 600,
                  ),
                  child: DefaultTextStyle.merge(
                    style: TextStyle(
                      color: scheme.onPrimary,
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                    child: content,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final tip =
        tooltip ?? (besideBar && label is Text ? (label! as Text).data : null);
    if (tip != null) fab = Tooltip(message: tip, child: fab);
    return Semantics(button: true, enabled: onPressed != null, child: fab);
  }
}

/// The first letter of [name] on a soft color picked from the name, so a list of logins or 2FA
/// codes is easy to scan without fetching site icons (which would tell a server what sites the
/// user has accounts on).
class Monogram extends StatelessWidget {
  const Monogram(this.name, {super.key, this.size = 44, this.fallbackIcon});
  final String name;
  final double size;
  final IconData? fallbackIcon;

  static String letter(String name) {
    final s = name.trim();
    if (s.isEmpty) return '';
    final first = s.runes.first;
    return String.fromCharCode(first).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final l = letter(name);
    var hash = 0;
    for (final c in name.trim().toLowerCase().codeUnits) {
      hash = (hash * 31 + c) & 0x7fffffff;
    }
    final hue = (hash % 360).toDouble();
    final fg = HSLColor.fromAHSL(1, hue, 0.55, dark ? 0.72 : 0.42).toColor();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? 0.22 : 0.14),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: l.isEmpty
          ? Icon(
              fallbackIcon ?? Symbols.key_rounded,
              size: size * 0.5,
              color: fg,
            )
          : Text(
              l,
              style: TextStyle(
                color: fg,
                fontSize: size * 0.44,
                fontWeight: FontWeight.w700,
                height: 1,
              ),
            ),
    );
  }
}

/// Item type icon on a soft primary-tinted rounded square (lists and detail headers).
class ItemIcon extends StatelessWidget {
  const ItemIcon(this.icon, {super.key, this.size = 44});
  final IconData icon;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.32),
        gradient: LinearGradient(
          colors: [
            scheme.primary.withValues(alpha: 0.24),
            scheme.primary.withValues(alpha: 0.10),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Icon(icon, color: scheme.primary, size: size * 0.5),
    );
  }
}

/// A placeholder block that pulses while content loads.
class Skeleton extends StatefulWidget {
  const Skeleton({super.key, this.width, this.height = 14, this.radius = 8});
  final double? width;
  final double height;
  final double radius;

  @override
  State<Skeleton> createState() => _SkeletonState();
}

class _SkeletonState extends State<Skeleton>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = softFill(Theme.of(context).colorScheme);
    return FadeTransition(
      opacity: Tween<double>(
        begin: 0.45,
        end: 1,
      ).animate(CurvedAnimation(parent: _c, curve: Curves.easeInOut)),
      child: Container(
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: color.withValues(alpha: color.a * 2),
          borderRadius: BorderRadius.circular(widget.radius),
        ),
      ),
    );
  }
}

/// List-shaped loading placeholder (icon tile and two text lines per row).
class SkeletonList extends StatelessWidget {
  const SkeletonList({
    super.key,
    this.count = 6,
    this.padding = const EdgeInsets.all(16),
  });
  final int count;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListView.separated(
    padding: padding,
    physics: const NeverScrollableScrollPhysics(),
    itemCount: count,
    separatorBuilder: (_, _) => const SizedBox(height: 18),
    itemBuilder: (_, i) => Row(
      children: [
        const Skeleton(width: 42, height: 42, radius: 14),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FractionallySizedBox(
                widthFactor: 0.55 + (i % 3) * 0.12,
                child: const Skeleton(),
              ),
              const SizedBox(height: 8),
              FractionallySizedBox(
                widthFactor: 0.35 + (i % 2) * 0.1,
                child: const Skeleton(height: 10),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Constrains page content on wide screens.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.child, this.maxWidth = 720});
  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: child,
    ),
  );
}

class PasswordField extends StatefulWidget {
  const PasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.autofocus = false,
    this.onSubmitted,
    this.onChanged,
    this.validator,
    this.showStrength = false,
    this.fieldKey,
    this.focusNode,
    this.keyboardType = TextInputType.visiblePassword,
    this.textCapitalization = TextCapitalization.none,
    this.textInputAction,
    this.inputFormatters,
    this.monospace = false,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String label;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final FormFieldValidator<String>? validator;
  final bool showStrength;
  final Key? fieldKey;
  final TextInputType keyboardType;
  final TextCapitalization textCapitalization;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final bool monospace;

  @override
  State<PasswordField> createState() => _PasswordFieldState();
}

class _PasswordFieldState extends State<PasswordField> {
  bool _obscure = true;

  /// Strength of the last scored text. zxcvbn takes tens of milliseconds on long input, and
  /// running it on every keystroke blocked the web text-input sync long enough to drop typed
  /// characters, so the meter is scored only after typing pauses.
  int? _score;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  void _scheduleScore() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final text = widget.controller.text;
      setState(() => _score = text.isEmpty ? null : Strength.score(text));
    });
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: [
      TextFormField(
        key: widget.fieldKey,
        controller: widget.controller,
        focusNode: widget.focusNode,
        obscureText: _obscure,
        autofocus: widget.autofocus,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        keyboardType: widget.keyboardType,
        textCapitalization: widget.textCapitalization,
        textInputAction: widget.textInputAction,
        inputFormatters: widget.inputFormatters,
        onTapOutside: keyboardHasNoReturnKey(widget.keyboardType)
            ? dismissKeyboard
            : null,
        style: widget.monospace
            ? const TextStyle(fontFamily: 'monospace')
            : null,
        validator: widget.validator,
        onFieldSubmitted: widget.onSubmitted,
        onChanged: (v) {
          widget.onChanged?.call(v);
          if (widget.showStrength) _scheduleScore();
        },
        decoration: InputDecoration(
          labelText: widget.label,
          suffixIcon: IconButton(
            tooltip: _obscure ? t('show') : t('hide'),
            icon: Icon(
              _obscure
                  ? Symbols.visibility_rounded
                  : Symbols.visibility_off_rounded,
            ),
            onPressed: () => setState(() => _obscure = !_obscure),
          ),
        ),
      ),
      if (widget.showStrength &&
          widget.controller.text.isNotEmpty &&
          _score != null) ...[
        const SizedBox(height: 8),
        StrengthMeter(score: _score!),
      ],
    ],
  );
}

class StrengthMeter extends StatelessWidget {
  const StrengthMeter({super.key, required this.score});

  /// zxcvbn score 0–4 (computed by the caller, off the keystroke path).
  final int score;

  static Color colorFor(int score, ColorScheme s) => switch (score) {
    0 || 1 => s.error,
    2 => Colors.orange,
    3 => Colors.lightGreen,
    _ => Colors.green,
  };

  @override
  Widget build(BuildContext context) {
    final color = colorFor(score, Theme.of(context).colorScheme);
    return Row(
      children: [
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: (score + 1) / 5,
              minHeight: 6,
              color: color,
              backgroundColor: color.withValues(alpha: 0.15),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(t(Strength.labelKey(score)), style: TextStyle(color: color)),
      ],
    );
  }
}

/// Copies through the secure clipboard (auto-clear, sensitive flag) and confirms.
Future<void> copyValue(
  BuildContext context,
  WidgetRef ref,
  String value, {
  bool sensitive = true,
}) async {
  await ref.read(clipboardProvider).copy(value, sensitive: sensitive);
  if (context.mounted) {
    showSnack(context, t('copied_to_clipboard'), kind: SnackKind.success);
  }
}

class CopyButton extends ConsumerWidget {
  const CopyButton({super.key, required this.value, this.sensitive = true});
  final String value;
  final bool sensitive;

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    tooltip: t('copy'),
    icon: const Icon(Symbols.content_copy_rounded),
    onPressed: value.isEmpty
        ? null
        : () => copyValue(context, ref, value, sensitive: sensitive),
  );
}

/// Puts the on-screen keyboard away; pass it as `TextField.onTapOutside`. The iPhone number and
/// phone pads have no return key, so without it a tap elsewhere is the only way to close them.
void dismissKeyboard([Object? _]) =>
    FocusManager.instance.primaryFocus?.unfocus();

/// Whether [type] opens the iPhone number or phone pad, which has no return key.
bool keyboardHasNoReturnKey(TextInputType? type) =>
    type == TextInputType.number || type == TextInputType.phone;

/// A filled button that runs an async action, shows progress and reports errors.
final Set<Object> _inFlight = {};

/// Runs [action] unless an action with the same [key] is still running; a repeat tap while
/// it runs is ignored. For handlers on stateless widgets that have no busy flag to hold.
Future<void> runOnce(Object key, Future<void> Function() action) async {
  if (!_inFlight.add(key)) return;
  try {
    await action();
  } finally {
    _inFlight.remove(key);
  }
}

/// An [IconButton] that disables itself and shows progress while [onPressed] runs, so a
/// double tap cannot start the same work twice. Errors are shown with [showError].
class BusyIconButton extends StatefulWidget {
  const BusyIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final Widget icon;
  final Future<void> Function()? onPressed;
  final String? tooltip;

  @override
  State<BusyIconButton> createState() => _BusyIconButtonState();
}

class _BusyIconButtonState extends State<BusyIconButton> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed!();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: widget.tooltip,
    onPressed: widget.onPressed == null || _busy ? null : _run,
    icon: _busy
        ? const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : widget.icon,
  );
}

class BusyButton extends StatefulWidget {
  const BusyButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.outlined = false,
    this.compact = false,
    this.busy = false,
  });

  final String label;
  final bool compact;
  final Future<void> Function()? onPressed;
  final IconData? icon;
  final bool outlined;

  /// Shows progress and disables the button while work started elsewhere runs, such as a
  /// code field that submits itself once complete.
  final bool busy;

  @override
  State<BusyButton> createState() => _BusyButtonState();
}

class _BusyButtonState extends State<BusyButton> {
  bool _busy = false;

  Future<void> _run() async {
    setState(() => _busy = true);
    try {
      await widget.onPressed!();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final busy = _busy || widget.busy;
    final onPressed = widget.onPressed == null || busy ? null : _run;
    final child = busy
        ? const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : Text(widget.label);
    if (widget.outlined) {
      return widget.icon == null
          ? OutlinedButton(onPressed: onPressed, child: child)
          : OutlinedButton.icon(
              onPressed: onPressed,
              icon: Icon(widget.icon),
              label: child,
            );
    }
    // Compact: sized for an app bar.
    final style = widget.compact
        ? FilledButton.styleFrom(
            minimumSize: const Size(72, 40),
            padding: const EdgeInsets.symmetric(horizontal: 20),
          )
        : null;
    return widget.icon == null
        ? FilledButton(onPressed: onPressed, style: style, child: child)
        : FilledButton.icon(
            onPressed: onPressed,
            style: style,
            icon: Icon(widget.icon),
            label: child,
          );
  }
}

/// Rebuilds every second (live TOTP codes and countdowns).
///
/// Every [Ticker] listens to one shared clock that fires on the wall-clock second, so a screen
/// of 2FA codes rebuilds in a single frame per second instead of one timer (and one frame) per
/// row, and codes roll over together right when the period ends.
class Ticker extends StatefulWidget {
  const Ticker({super.key, required this.builder});
  final WidgetBuilder builder;

  @override
  State<Ticker> createState() => _TickerState();
}

class _TickerState extends State<Ticker> {
  @override
  void initState() {
    super.initState();
    _SecondClock.instance.addListener(_tick);
  }

  @override
  void dispose() {
    _SecondClock.instance.removeListener(_tick);
    super.dispose();
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// One timer for every [Ticker], running only while one is mounted and aligned to the next
/// whole second.
class _SecondClock extends ChangeNotifier {
  _SecondClock._();
  static final _SecondClock instance = _SecondClock._();

  Timer? _timer;
  int _listeners = 0;

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (_listeners++ == 0) _schedule();
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (--_listeners == 0) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _schedule() {
    final ms = DateTime.now().millisecondsSinceEpoch % 1000;
    _timer = Timer(Duration(milliseconds: 1000 - ms), () {
      if (_listeners == 0) return;
      _schedule();
      notifyListeners();
    });
  }
}

/// A file size with the app language's decimal separator ("1.5 MB", "1,5 MB").
String formatBytes(int bytes) {
  if (bytes < 1024) return '${formatCount(bytes)} B';
  if (bytes < 1024 * 1024) return '${formatDecimal(bytes / 1024)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${formatDecimal(bytes / 1024 / 1024)} MB';
  }
  return '${formatDecimal(bytes / 1024 / 1024 / 1024, digits: 2)} GB';
}
