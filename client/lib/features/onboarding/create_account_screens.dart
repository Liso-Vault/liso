// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:printing/printing.dart' deferred as printing;
import 'package:material_symbols_icons/symbols.dart';

import '../../app/deferred_load.dart';
import '../../core/emergency_kit.dart' deferred as kit;
import '../../core/strength.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'onboarding_layout.dart';
import 'server_mode_screen.dart';

const int minPasswordLength = 8;

class CreatePasswordScreen extends ConsumerStatefulWidget {
  const CreatePasswordScreen({super.key});

  @override
  ConsumerState<CreatePasswordScreen> createState() =>
      _CreatePasswordScreenState();
}

class _CreatePasswordScreenState extends ConsumerState<CreatePasswordScreen> {
  final _form = GlobalKey<FormState>();
  final _pw = TextEditingController();
  final _confirm = TextEditingController();

  /// Strength of [_pw], scored after typing pauses (zxcvbn is slow on long input).
  bool _strong = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _pw.addListener(_changed);
    _confirm.addListener(_changed);
  }

  void _changed() {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final v = _pw.text;
      setState(() => _strong = v.isNotEmpty && Strength.score(v) >= 2);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _pw.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (!_form.currentState!.validate()) return;
    final liso = ref.read(lisoProvider).requireValue;
    final codes = ref.read(registrationCodesProvider);
    ref.read(onboardingProvider.notifier).begin();
    final phrase = await liso.createAccount(
      password: _pw.text,
      setupCode: codes.setupCode,
      inviteCode: codes.inviteCode,
      vaultName: t('personal'),
    );
    _pw.clear();
    _confirm.clear();
    ref.read(onboardingProvider.notifier).setPhrase(phrase);
    if (mounted) context.go('/onboarding/phrase');
  }

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    return Form(
      key: _form,
      child: AuthScaffold(
        step: 2,
        steps: ob.totalSteps,
        title: t('create_password_title'),
        subtitle: t('master_password_v2_desc'),
        actions: [
          BusyButton(
            key: const Key('create.submit'),
            label: t('create_your_vault'),
            onPressed: _create,
          ),
        ],
        children: [
          if (ob.isMigrating) ...[
            Callout(
              key: const Key('create.v1_context'),
              icon: Symbols.history_rounded,
              text: t('onboarding_v1_context'),
            ),
            const SizedBox(height: 16),
          ],
          PasswordField(
            fieldKey: const Key('create.password'),
            controller: _pw,
            label: t('master_password'),
            autofocus: isAuthSplit(context),
            showStrength: true,
            textInputAction: TextInputAction.next,
            validator: (v) {
              if (v == null || v.length < minPasswordLength) {
                return t(
                  'password_too_short',
                  args: {'min': '$minPasswordLength'},
                );
              }
              if (Strength.score(v) < 2) return t('password_too_weak');
              return null;
            },
          ),
          const SizedBox(height: 12),
          PasswordField(
            fieldKey: const Key('create.confirm'),
            controller: _confirm,
            label: t('confirm_password'),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _create(),
            validator: (v) =>
                v != _pw.text ? t('passwords_do_not_match') : null,
          ),
          const SizedBox(height: 16),
          _Requirement(
            met: _pw.text.length >= minPasswordLength,
            label: t('req_min_chars', args: {'min': '$minPasswordLength'}),
          ),
          _Requirement(met: _strong, label: t('req_strong')),
          _Requirement(
            met: _confirm.text.isNotEmpty && _confirm.text == _pw.text,
            label: t('req_match'),
          ),
          const SizedBox(height: 20),
          Callout(
            icon: Symbols.lock_reset_rounded,
            tone: CalloutTone.warning,
            title: t('master_password_no_reset_title'),
            text: t('master_password_no_reset'),
          ),
          const SizedBox(height: 12),
          Callout(icon: Symbols.lightbulb_rounded, text: t('passphrase_tip')),
        ],
      ),
    );
  }
}

/// One live password rule: a check that fills in once it is met.
class _Requirement extends StatelessWidget {
  const _Requirement({required this.met, required this.label});
  final bool met;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: Icon(
              met
                  ? Symbols.check_circle_rounded
                  : Symbols.radio_button_unchecked_rounded,
              key: ValueKey(met),
              size: 18,
              fill: met ? 1 : 0,
              color: met ? s.primary : s.outline,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: met ? s.onSurface : s.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The recovery phrase, shown once (PLAN §5.1).
class PhraseDisplayScreen extends ConsumerStatefulWidget {
  const PhraseDisplayScreen({super.key});

  @override
  ConsumerState<PhraseDisplayScreen> createState() =>
      _PhraseDisplayScreenState();
}

class _PhraseDisplayScreenState extends ConsumerState<PhraseDisplayScreen> {
  bool _written = false;

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    final phrase = ob.phrase ?? '';
    final words = phrase.split(' ');
    final s = Theme.of(context).colorScheme;
    return AuthScaffold(
      step: 3,
      steps: ob.totalSteps,
      showBack: false,
      title: t('recovery_phrase'),
      subtitle: t('recovery_phrase_desc'),
      actions: [
        FilledButton(
          key: const Key('phrase.next'),
          onPressed: _written ? () => context.go('/onboarding/confirm') : null,
          child: Text(t('next')),
        ),
      ],
      children: [
        Callout(
          icon: Symbols.visibility_off_rounded,
          tone: CalloutTone.warning,
          text: t(
            'make_sure_youre_in_a_safe_location_and_free_from_prying_eyes',
          ),
        ),
        const SizedBox(height: 20),
        PhraseGrid(words: words),
        const SizedBox(height: 16),
        Material(
          color: _written
              ? s.primary.withValues(alpha: 0.06)
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: _written
                  ? s.primary
                  : s.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: CheckboxListTile(
            key: const Key('phrase.written'),
            value: _written,
            onChanged: (v) => setState(() => _written = v ?? false),
            title: Text(t('i_have_written_down_my_seed')),
            controlAffinity: ListTileControlAffinity.leading,
          ),
        ),
      ],
    );
  }
}

/// Columns for the recovery word grid: 24 words fill 8 rows of 3 on a phone (360 px) and 6
/// rows of 4 once there is room; very narrow boxes fall back to 2.
int phraseGridColumns(double width) => width >= 520
    ? 4
    : width >= 270
    ? 3
    : 2;

/// The recovery words in a grid, with "Copy All Words" below (a sensitive copy: hidden from
/// clipboard history, not synced to other devices, cleared after the clipboard timeout).
class PhraseGrid extends ConsumerWidget {
  const PhraseGrid({super.key, required this.words, this.copyable = true});
  final List<String> words;
  final bool copyable;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _grid(),
      if (copyable) ...[
        const SizedBox(height: 8),
        Align(
          child: TextButton.icon(
            key: const Key('phrase.copy'),
            onPressed: () => copyValue(context, ref, words.join(' ')),
            icon: const Icon(Symbols.content_copy_rounded),
            label: Text(t('copy_all_words')),
          ),
        ),
      ],
    ],
  );

  Widget _grid() => LayoutBuilder(
    builder: (context, c) {
      final theme = Theme.of(context);
      final sc = theme.colorScheme;
      final cols = phraseGridColumns(c.maxWidth);
      final compact = c.maxWidth / cols < 120;
      final gap = compact ? 6.0 : 8.0;
      final w = ((c.maxWidth - (cols - 1) * gap) / cols).floorToDouble();
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (var i = 0; i < words.length; i++)
            Container(
              key: Key('phrase.word.$i'),
              width: w,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 12,
                vertical: compact ? 9 : 12,
              ),
              decoration: BoxDecoration(
                color: softFill(sc).withValues(alpha: softFill(sc).a * 1.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: compact ? 20 : 24,
                    child: Text(
                      '${i + 1}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: sc.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        words[i],
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

/// Asks for three random words to prove the phrase was written down.
class PhraseConfirmScreen extends ConsumerStatefulWidget {
  const PhraseConfirmScreen({super.key});

  @override
  ConsumerState<PhraseConfirmScreen> createState() =>
      _PhraseConfirmScreenState();
}

class _PhraseConfirmScreenState extends ConsumerState<PhraseConfirmScreen> {
  late final List<int> _positions;
  late final List<TextEditingController> _ctl;

  @override
  void initState() {
    super.initState();
    final n = (ref.read(onboardingProvider).phrase ?? '').split(' ').length;
    final all = List.generate(n, (i) => i)..shuffle(Random.secure());
    _positions = (all.take(3).toList()..sort());
    _ctl = List.generate(3, (_) => TextEditingController());
  }

  @override
  void dispose() {
    for (final c in _ctl) {
      c.dispose();
    }
    super.dispose();
  }

  void _verify() {
    final words = (ref.read(onboardingProvider).phrase ?? '').split(' ');
    for (var i = 0; i < 3; i++) {
      if (_ctl[i].text.trim().toLowerCase() != words[_positions[i]]) {
        showSnack(context, t('phrase_words_mismatch'), kind: SnackKind.error);
        return;
      }
    }
    context.go('/onboarding/kit');
  }

  @override
  Widget build(BuildContext context) => AuthScaffold(
    step: 4,
    steps: ref.watch(onboardingProvider).totalSteps,
    onBack: () => context.go('/onboarding/phrase'),
    title: t('confirm_recovery_phrase'),
    subtitle: t('confirm_recovery_phrase_desc'),
    actions: [
      FilledButton(
        key: const Key('confirm.submit'),
        onPressed: _verify,
        child: Text(t('confirm')),
      ),
    ],
    children: [
      for (var i = 0; i < 3; i++) ...[
        TextField(
          key: Key('confirm.word.$i'),
          controller: _ctl[i],
          autofocus: i == 0 && isAuthSplit(context),
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textCapitalization: TextCapitalization.none,
          textInputAction: i < 2 ? TextInputAction.next : TextInputAction.done,
          onSubmitted: i < 2 ? null : (_) => _verify(),
          style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
          decoration: InputDecoration(
            labelText: t('word_number', args: {'n': '${_positions[i] + 1}'}),
          ),
        ),
        const SizedBox(height: 12),
      ],
    ],
  );
}

/// Emergency Kit (print or save) and the biometric opt-in, then into the vault.
class EmergencyKitScreen extends ConsumerStatefulWidget {
  const EmergencyKitScreen({super.key});

  @override
  ConsumerState<EmergencyKitScreen> createState() => _EmergencyKitScreenState();
}

class _EmergencyKitScreenState extends ConsumerState<EmergencyKitScreen> {
  bool? _bioAvailable;
  bool _bio = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      ref.read(lisoProvider).requireValue.biometricAvailable.then((v) {
        if (mounted) setState(() => _bioAvailable = v);
      }),
    );
  }

  Future<Uint8List?> _pdf() async {
    final liso = ref.read(lisoProvider).requireValue;
    final phrase = ref.read(onboardingProvider).phrase ?? '';
    final server = liso.account?.serverUrl ?? t('local_only');
    // The pdf package is a deferred library (web download on demand).
    if (!await loadDeferred(context, kit.loadLibrary)) return null;
    return kit.buildEmergencyKit(
      phrase: phrase,
      lisoId: liso.lisoId,
      server: server,
      createdAt: DateTime.now(),
    );
  }

  Future<void> _print() async {
    final bytes = await _pdf();
    if (bytes == null || !mounted) return;
    if (!await loadDeferred(context, printing.loadLibrary)) return;
    await printing.Printing.layoutPdf(
      onLayout: (_) async => bytes,
      name: t('emergency_kit'),
    );
  }

  Future<void> _save() async {
    final bytes = await _pdf();
    if (bytes == null) return;
    final uri = await FilePicker.saveFile(
      fileName: 'Liso-Emergency-Kit.pdf',
      bytes: bytes,
      mimeType: 'application/pdf',
    );
    if (uri != null && mounted) {
      showSnack(context, t('save_successful'), kind: SnackKind.success);
    }
  }

  Future<void> _finish() async {
    final liso = ref.read(lisoProvider).requireValue;
    if (_bio) await liso.enableBiometric();
    if (ref.read(onboardingProvider).isMigrating) {
      if (mounted) context.go('/onboarding/migrate');
      return;
    }
    ref.read(onboardingProvider.notifier).finish();
  }

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    return AuthScaffold(
      step: 5,
      steps: ob.totalSteps,
      showBack: false,
      icon: Symbols.health_and_safety_rounded,
      title: t('emergency_kit'),
      subtitle: t('emergency_kit_desc'),
      actions: [
        BusyButton(
          key: const Key('kit.done'),
          label: ob.isMigrating
              ? t('continue_to_import_v1')
              : t('open_my_vault'),
          onPressed: _finish,
        ),
      ],
      children: [
        // The printing plugin's web path runs eval and loads pdf.js from a CDN, which the
        // web app's CSP blocks: on the web the kit is saved and printed from the browser.
        Row(
          children: [
            Expanded(
              child: BusyButton(
                label: t('save_pdf'),
                icon: Symbols.download_rounded,
                outlined: true,
                onPressed: _save,
              ),
            ),
            if (!kIsWeb) ...[
              const SizedBox(width: 12),
              Expanded(
                child: BusyButton(
                  label: t('print'),
                  icon: Symbols.print_rounded,
                  outlined: true,
                  onPressed: _print,
                ),
              ),
            ],
          ],
        ),
        if (_bioAvailable ?? false) ...[
          const SizedBox(height: 20),
          Material(
            color: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant
                    .withValues(alpha: 0.6),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              value: _bio,
              onChanged: (v) => setState(() => _bio = v),
              secondary: const Icon(Symbols.fingerprint_rounded),
              title: Text(t('unlock_with_biometrics')),
              subtitle: Text(t('unlock_with_biometrics_desc')),
            ),
          ),
        ],
      ],
    );
  }
}
