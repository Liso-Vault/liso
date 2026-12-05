// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../app/deferred_load.dart';
import '../../core/emergency_kit.dart' deferred as kit;
import '../../core/file_io.dart';
import '../../core/secure_platform.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/billing.dart';
import '../onboarding/create_account_screens.dart' show BackupPhraseScreen;
import '../onboarding/onboarding_layout.dart';
import 'move_state.dart';
import '../../ui/insets.dart';

enum _Step { intro, check, choices, plan, phrase, review, progress, done }

/// `/account/move`: moves this account to Liso Cloud (docs/superpowers/plans/
/// 2026-12-04-move-to-liso-cloud.md §4.2). Back is safe until "Move my vault".
class MoveScreen extends ConsumerStatefulWidget {
  const MoveScreen({super.key});

  @override
  ConsumerState<MoveScreen> createState() => _MoveScreenState();
}

class _MoveScreenState extends ConsumerState<MoveScreen> {
  _Step _step = _Step.intro;
  MoveInventory? _inv;
  Object? _checkError;
  bool _checking = false;
  bool _targetOk = false;
  bool _withoutSource = false;
  final Set<String> _skipVaults = {};
  bool _copyShared = true;
  final _phrase = TextEditingController();
  String? _phraseOk;
  bool _phraseBad = false;

  @override
  void initState() {
    super.initState();
    final run = ref.read(moveRunProvider);
    if (run.running || run.error != null) _step = _Step.progress;
    if (run.done) _step = _Step.done;
  }

  @override
  void dispose() {
    _phrase.dispose();
    unawaited(SecurePlatform.setSecureScreen(false));
    super.dispose();
  }

  Liso get _liso => ref.read(lisoProvider).requireValue;

  bool get _needsChoices {
    final inv = _inv;
    if (inv == null) return false;
    return inv.sharedWithMe > 0 ||
        (!inv.localOnly && inv.vaults.any((v) => v.owned && !v.personal)) ||
        _oversizeFiles.isNotEmpty;
  }

  /// Files over the trial's per-file upload limit: they stay behind.
  List<FileManifestRecord> get _oversizeFiles {
    final limit = ref.read(cloudPlansProvider).value?.trial.maxUploadBytes;
    final inv = _inv;
    if (limit == null || inv == null || inv.largestFileBytes <= limit) {
      return const [];
    }
    return [
      for (final v in inv.vaults)
        for (final f in _liso.files.list(v.vaultId))
          if (f.size > limit) f,
    ];
  }

  Future<void> _runCheck() async {
    setState(() {
      _checking = true;
      _checkError = null;
      _step = _Step.check;
    });
    try {
      final config = ref.read(appConfigProvider);
      final cloud = ApiClient(serverUrl: Uri.parse(cloudUrlOf(config)));
      try {
        await cloud.meta();
        _targetOk = true;
      } on LisoClientOutdatedException {
        rethrow;
      } on Object {
        _targetOk = false;
      } finally {
        cloud.close();
      }
      ref.invalidate(cloudPlansProvider);
      await ref.read(cloudPlansProvider.future);
      final inv = await _liso.moves.inventory();
      if (!mounted) return;
      setState(() => _inv = inv);
    } on Object catch (e) {
      if (mounted) setState(() => _checkError = e);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  bool get _blocked {
    final inv = _inv;
    return inv == null ||
        !_targetOk ||
        inv.travelModeOn ||
        (!inv.sourceReachable && !_withoutSource);
  }

  void _go(_Step s) {
    // The steps share one URL, so the router's form cleanup never runs between them. On web,
    // drop the engine's hidden autofill forms when leaving the phrase step so the words typed
    // there don't stay in the DOM.
    if (kIsWeb && _step == _Step.phrase && s != _Step.phrase) {
      TextInput.finishAutofillContext(shouldSave: false);
    }
    unawaited(SecurePlatform.setSecureScreen(s == _Step.phrase));
    setState(() => _step = s);
  }

  void _back() {
    switch (_step) {
      case _Step.intro:
      case _Step.progress:
      case _Step.done:
        context.go('/account');
      case _Step.check:
        _go(_Step.intro);
      case _Step.choices:
        _go(_Step.check);
      case _Step.plan:
        _go(_needsChoices ? _Step.choices : _Step.check);
      case _Step.phrase:
        _go(_Step.plan);
      case _Step.review:
        _go(_Step.phrase);
    }
  }

  @override
  Widget build(BuildContext context) {
    final run = ref.watch(moveRunProvider);
    if (run.done && _step == _Step.progress) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _step = _Step.done);
      });
    }
    final steps = _Step.values.length;
    return PopScope(
      canPop:
          _step == _Step.intro ||
          _step == _Step.done ||
          _step == _Step.progress,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            icon: const Icon(Symbols.arrow_back_rounded),
            onPressed: _back,
          ),
          title: Text(t('move_title')),
        ),
        body: PageBody(
          maxWidth: 560,
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              8,
              20,
              bottomInset(context, extra: 40),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                StepBar(step: _step.index + 1, steps: steps),
                const SizedBox(height: 20),
                ...switch (_step) {
                  _Step.intro => _intro(context),
                  _Step.check => _check(context),
                  _Step.choices => _choices(context),
                  _Step.plan => _plan(context),
                  _Step.phrase => _phraseStep(context),
                  _Step.review => _review(context),
                  _Step.progress => _progress(context, run),
                  _Step.done => _done(context, run),
                },
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ steps

  Widget _heading(String title, [String? subtitle]) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            liveRegion: true,
            child: Text(
              title,
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 6),
            Text(subtitle, style: text.bodyMedium),
          ],
        ],
      ),
    );
  }

  Widget _row(IconData icon, String text, {Color? color}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          icon,
          size: 20,
          color: color ?? Theme.of(context).colorScheme.primary,
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(text)),
      ],
    ),
  );

  Widget _card(String title, List<Widget> children, {Widget? trailing}) => Card(
    margin: const EdgeInsets.only(bottom: 12),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 6),
          ...children,
        ],
      ),
    ),
  );

  List<Widget> _intro(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider)!;
    final source = liso.account?.serverUrl;
    final plans = ref.watch(cloudPlansProvider).value ?? CloudPlans.fallback;
    if (moveBlockedOnThisWebOrigin) {
      return [
        _heading(t('move_title')),
        Callout(icon: Symbols.devices_rounded, text: t('move_web_unavailable')),
      ];
    }
    return [
      _heading(t('move_intro_title'), t('move_intro_subtitle')),
      _card(t('move_stays_same'), [
        _row(Symbols.check_rounded, t('move_same_phrase')),
        _row(Symbols.check_rounded, t('move_same_id')),
        _row(Symbols.check_rounded, t('move_same_items')),
        if (liso.hasLocalUnlockMethod)
          _row(Symbols.check_rounded, t('move_same_unlock')),
      ]),
      _card(t('move_what_changes'), [
        _row(
          Symbols.cloud_rounded,
          t(
            'move_change_sync',
            args: {'host': hostOf(cloudUrlOf(ref.read(appConfigProvider)))},
          ),
        ),
        _row(Symbols.lock_rounded, t('move_change_encrypted')),
        _row(
          Symbols.workspace_premium_rounded,
          t('move_change_trial', args: {'days': '${plans.trialDays}'}),
        ),
      ]),
      if (source != null)
        Callout(
          icon: Symbols.info_rounded,
          text: t('move_intro_selfhosted', args: {'host': hostOf(source)}),
        ),
      const SizedBox(height: 20),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          key: const Key('move.check'),
          onPressed: _runCheck,
          icon: const Icon(Symbols.fact_check_rounded),
          label: Text(t('move_check_vault')),
        ),
      ),
    ];
  }

  List<Widget> _check(BuildContext context) {
    final inv = _inv;
    final scheme = Theme.of(context).colorScheme;
    if (_checking || (inv == null && _checkError == null)) {
      return [
        _heading(t('move_checking')),
        const LinearProgressIndicator(),
        const SizedBox(height: 16),
        _row(Symbols.cloud_sync_rounded, t('move_checking_desc')),
      ];
    }
    if (_checkError != null) {
      return [
        _heading(t('move_check_failed')),
        Callout(
          icon: Symbols.error_rounded,
          tone: CalloutTone.warning,
          text: _checkError is LisoClientOutdatedException
              ? t('move_needs_update')
              : t('move_check_failed_desc'),
          action: TextButton(onPressed: _runCheck, child: Text(t('retry'))),
        ),
      ];
    }
    final i = inv!;
    final source = hostOf(i.sourceUrl);
    final leftOut = [
      if (!i.localOnly) t('move_left_history'),
      if ((i.sends ?? 0) > 0) tp('move_left_sends', i.sends!),
      if ((i.emergencyContacts ?? 0) > 0)
        tp('move_left_emergency', i.emergencyContacts!),
      if (i.unsupportedRecords > 0)
        tp('move_left_unsupported', i.unsupportedRecords),
    ];
    return [
      _heading(_blocked ? t('move_needs_attention') : t('move_ready')),
      if (!_targetOk)
        Callout(
          icon: Symbols.cloud_off_rounded,
          tone: CalloutTone.warning,
          text: t('move_cloud_unreachable'),
          action: TextButton(onPressed: _runCheck, child: Text(t('retry'))),
        ),
      if (i.travelModeOn) ...[
        const SizedBox(height: 8),
        Callout(
          icon: Symbols.flight_rounded,
          tone: CalloutTone.warning,
          text: t('move_travel_mode_on'),
          action: TextButton(
            onPressed: () async {
              if (!await reauthenticate(
                context,
                ref,
                reason: t('travel_mode_disable_auth'),
                level: ReauthLevel.password,
              )) {
                return;
              }
              await _liso.travelMode.disable();
              await _runCheck();
            },
            child: Text(t('move_turn_off')),
          ),
        ),
      ],
      if (!i.sourceReachable && !_withoutSource) ...[
        const SizedBox(height: 8),
        Callout(
          icon: Symbols.wifi_off_rounded,
          tone: CalloutTone.warning,
          text: t('move_source_unreachable', args: {'host': source}),
          action: Wrap(
            spacing: 8,
            children: [
              TextButton(onPressed: _runCheck, child: Text(t('retry'))),
              TextButton(
                onPressed: () async {
                  final ok = await confirmDialog(
                    context,
                    title: t('move_without_source', args: {'host': source}),
                    message: t(
                      'move_without_source_desc',
                      args: {'host': source},
                    ),
                    confirmLabel: t('continue'),
                  );
                  if (ok) setState(() => _withoutSource = true);
                },
                child: Text(t('move_without_source', args: {'host': source})),
              ),
            ],
          ),
        ),
      ],
      const SizedBox(height: 12),
      _card(t('move_moves'), [
        Text(
          [
            tp('move_count_items', i.items),
            tp('move_count_vaults', i.vaults.length),
            if (i.files > 0)
              '${tp('move_count_files', i.files)} (${formatBytes(i.fileBytes)})',
          ].join(' · '),
        ),
      ]),
      if (_needsChoices)
        _card(t('move_needs_choice'), [
          if (i.sharedWithMe > 0)
            Text(tp('move_shared_with_me', i.sharedWithMe)),
          if (_oversizeFiles.isNotEmpty)
            Text(tp('move_files_too_big', _oversizeFiles.length)),
        ]),
      if (leftOut.isNotEmpty)
        _card(
          t('move_doesnt_move'),
          [
            Text(
              leftOut.join(' · '),
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
          trailing: TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (c) => AlertDialog(
                title: Text(t('move_doesnt_move')),
                content: Text(
                  i.localOnly
                      ? t('move_why_left_local')
                      : t('move_why_left', args: {'host': source}),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c),
                    child: Text(t('close')),
                  ),
                ],
              ),
            ),
            child: Text(t('move_why')),
          ),
        ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          key: const Key('move.check_continue'),
          onPressed: _blocked
              ? null
              : () => _go(_needsChoices ? _Step.choices : _Step.plan),
          child: Text(t('continue')),
        ),
      ),
    ];
  }

  List<Widget> _choices(BuildContext context) {
    final i = _inv!;
    final source = hostOf(i.sourceUrl);
    final ownedShared = i.vaults.where((v) => v.owned && !v.personal).toList();
    final joined = i.vaults.where((v) => v.sharedWithMe).toList();
    final big = _oversizeFiles;
    String name(MoveVault v) => v.name ?? t('vault');
    return [
      _heading(t('move_choices_title')),
      if (!i.localOnly && ownedShared.isNotEmpty)
        _card(t('move_owned_shared'), [
          Text(t('move_owned_shared_desc', args: {'host': source})),
          for (final v in ownedShared)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: !_skipVaults.contains(v.vaultId),
              title: Text(name(v)),
              subtitle: Text(tp('move_count_items', v.items)),
              onChanged: (on) => setState(() {
                on == true
                    ? _skipVaults.remove(v.vaultId)
                    : _skipVaults.add(v.vaultId);
              }),
            ),
        ]),
      if (joined.isNotEmpty)
        _card(t('move_joined'), [
          Text(t('move_joined_desc')),
          SwitchListTile(
            key: const Key('move.keep_copies'),
            contentPadding: EdgeInsets.zero,
            value: _copyShared,
            title: Text(t('move_keep_copies')),
            subtitle: Text(joined.map(name).join(', ')),
            onChanged: (v) => setState(() => _copyShared = v),
          ),
        ]),
      if (big.isNotEmpty)
        _card(t('move_big_files'), [
          Text(
            i.localOnly
                ? t('move_big_files_local')
                : t('move_big_files_desc', args: {'host': source}),
          ),
          const SizedBox(height: 6),
          for (final f in big)
            _row(
              Symbols.description_rounded,
              '${f.nameValue} · ${formatBytes(f.size)}',
            ),
        ]),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: () => _go(_Step.plan),
          child: Text(t('continue')),
        ),
      ),
    ];
  }

  List<Widget> _plan(BuildContext context) {
    final i = _inv!;
    final plans = ref.watch(cloudPlansProvider).value ?? CloudPlans.fallback;
    final free = plans.free;
    final vaults = i.vaults.length;
    return [
      _heading(t('move_plan_title', args: {'days': '${plans.trialDays}'})),
      _card(t('move_plan_after_trial'), [
        if (i.totpCount > 0)
          _row(Symbols.pin_rounded, tp('move_plan_totp', i.totpCount)),
        if (i.files > 0 && (free.storageBytes ?? 1) == 0)
          _row(
            Symbols.folder_rounded,
            t('move_plan_files', args: {'size': formatBytes(i.fileBytes)}),
          ),
        if (free.maxVaults != null && vaults > free.maxVaults!)
          _row(
            Symbols.inventory_2_rounded,
            t(
              'move_plan_vaults',
              args: {'count': '$vaults', 'free': '${free.maxVaults}'},
            ),
          ),
        _row(Symbols.health_and_safety_rounded, t('move_plan_health')),
      ]),
      if (!i.localOnly)
        Callout(icon: Symbols.info_rounded, text: t('move_plan_selfhosted')),
      const SizedBox(height: 8),
      Text(t('move_plan_choose_later')),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: () => _go(_Step.phrase),
          child: Text(t('continue')),
        ),
      ),
    ];
  }

  Future<void> _checkPhrase() async {
    final phrase = _phrase.text
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .join(' ');
    if (!Liso.validateRecoveryPhrase(phrase) ||
        !await _liso.moves.checkPhrase(phrase)) {
      if (mounted) setState(() => _phraseBad = true);
      return;
    }
    _phrase.clear();
    setState(() {
      _phraseOk = phrase;
      _phraseBad = false;
    });
    _go(_Step.review);
  }

  Future<void> _lostPhrase() async {
    final ok = await confirmDialog(
      context,
      title: t('move_new_phrase'),
      message: t('move_new_phrase_desc'),
      confirmLabel: t('continue'),
    );
    if (!ok || !mounted) return;
    if (!await reauthenticate(
          context,
          ref,
          reason: t('move_new_phrase'),
          level: ReauthLevel.password,
        ) ||
        !mounted) {
      return;
    }
    final phrase = await runWithProgress(
      context,
      t('rotating_recovery_phrase'),
      () => _liso.rotateRecoveryPhrase(preserveQuickUnlock: !_liso.hasPassword),
    );
    if (!mounted) return;
    final confirmed = await BackgroundLockSuppressor.run(
      () => Navigator.of(context, rootNavigator: true).push<bool>(
        MaterialPageRoute<bool>(
          builder: (_) => BackupPhraseScreen(phrase: phrase),
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _phraseOk = phrase);
    // Don't leave the phrase in the text field (on web, a hidden DOM input) once it's checked.
    _phrase.clear();
    _go(_Step.review);
  }

  List<Widget> _phraseStep(BuildContext context) => [
    _heading(t('move_phrase_title'), t('move_phrase_desc')),
    TextField(
      key: const Key('move.phrase'),
      controller: _phrase,
      autofocus: true,
      minLines: 3,
      maxLines: 5,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      // No autofill: the browser must never offer to save the phrase, and on web an
      // autofill-enabled field is kept in a hidden form after it closes.
      autofillHints: null,
      inputFormatters: [FilteringTextInputFormatter.deny(RegExp('[0-9]'))],
      decoration: InputDecoration(
        labelText: t('recovery_phrase'),
        errorText: _phraseBad ? t('move_phrase_wrong') : null,
        border: const OutlineInputBorder(),
      ),
      onChanged: (_) {
        if (_phraseBad) setState(() => _phraseBad = false);
      },
      onSubmitted: (_) => _checkPhrase(),
    ),
    const SizedBox(height: 8),
    Align(
      alignment: Alignment.centerLeft,
      child: TextButton(
        key: const Key('move.lost_phrase'),
        onPressed: _lostPhrase,
        child: Text(t('move_cant_find_phrase')),
      ),
    ),
    const SizedBox(height: 12),
    Align(
      alignment: Alignment.centerRight,
      child: BusyButton(
        key: const Key('move.phrase_continue'),
        label: t('continue'),
        onPressed: _checkPhrase,
      ),
    ),
  ];

  List<Widget> _review(BuildContext context) {
    final i = _inv!;
    final config = ref.read(appConfigProvider);
    final mb = i.fileBytes / (1024 * 1024);
    final minutes = (i.items / 600 + mb / 40).ceil().clamp(1, 999);
    return [
      _heading(t('move_review_title')),
      _card(t('move_review_route'), [
        Text(
          t(
            'move_review_from_to',
            args: {
              'from': i.localOnly ? t('local_only') : hostOf(i.sourceUrl),
              'to': hostOf(cloudUrlOf(config)),
            },
          ),
        ),
        const SizedBox(height: 4),
        Text(
          [
            tp('move_count_items', i.items),
            tp('move_count_vaults', i.vaults.length - _skipVaults.length),
            if (i.files > 0) tp('move_count_files', i.files),
          ].join(' · '),
        ),
        const SizedBox(height: 4),
        Text(tp('move_review_minutes', minutes)),
        if (mb > 200) Text(t('move_review_wifi')),
      ]),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton.icon(
          key: const Key('move.start'),
          icon: const Icon(Symbols.rocket_launch_rounded),
          label: Text(t('move_start')),
          onPressed: () async {
            if (!await reauthenticate(
                  context,
                  ref,
                  reason: t('move_title'),
                  level: ReauthLevel.strong,
                ) ||
                !mounted) {
              return;
            }
            final limit = ref
                .read(cloudPlansProvider)
                .value
                ?.trial
                .maxUploadBytes;
            _go(_Step.progress);
            unawaited(
              ref
                  .read(moveRunProvider.notifier)
                  .start(
                    phrase: _phraseOk!,
                    skipVaults: Set.of(_skipVaults),
                    skipFiles: {
                      for (final f in _oversizeFiles)
                        if (limit != null && f.size > limit) f.fileId,
                    },
                    copySharedWithMe: _copyShared,
                    allowUnreachableSource: _withoutSource,
                  ),
            );
          },
        ),
      ),
    ];
  }

  List<Widget> _progress(BuildContext context, MoveRun run) {
    final p = run.progress;
    final stage = p?.stage ?? MoveStage.register;
    final scheme = Theme.of(context).colorScheme;
    Widget stageRow(String label, List<MoveStage> stages) {
      final idx = MoveStage.values.indexOf(stage);
      final first = MoveStage.values.indexOf(stages.first);
      final last = MoveStage.values.indexOf(stages.last);
      final done = run.done || idx > last;
      final active = !done && idx >= first && idx <= last;
      final failed = active && run.error != null;
      return _row(
        failed
            ? Symbols.error_rounded
            : done
            ? Symbols.check_circle_rounded
            : active
            ? Symbols.progress_activity_rounded
            : Symbols.radio_button_unchecked_rounded,
        active && p != null && p.total > 0
            ? '$label · ${t('move_count_of', args: {'done': formatCount(p.done), 'total': formatCount(p.total)})}'
            : active && p != null && p.bytesDone > 0
            ? '$label · ${formatBytes(p.bytesDone)}'
            : label,
        color: failed
            ? scheme.error
            : (done || active ? scheme.primary : scheme.outline),
      );
    }

    final error = run.error;
    return [
      _heading(
        error != null ? t('move_paused') : t('move_moving'),
        error != null ? null : t('move_moving_desc'),
      ),
      if (error == null)
        LinearProgressIndicator(
          value: run.running && p != null && p.fraction > 0 ? p.fraction : null,
        ),
      const SizedBox(height: 16),
      stageRow(t('move_stage_account'), [MoveStage.register, MoveStage.vaults]),
      stageRow(t('move_stage_items'), [MoveStage.records, MoveStage.files]),
      stageRow(t('move_stage_check'), [MoveStage.verify, MoveStage.notice]),
      stageRow(t('move_stage_switch'), [MoveStage.switching, MoveStage.done]),
      const SizedBox(height: 16),
      if (error != null) ...[
        Callout(
          icon: Symbols.error_rounded,
          tone: CalloutTone.warning,
          text: _errorText(error),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          alignment: WrapAlignment.end,
          children: [
            TextButton(onPressed: _cancelMove, child: Text(t('move_cancel'))),
            if (error is! MoveException ||
                error.failure != MoveFailure.accountIdTaken)
              FilledButton(
                onPressed: run.phrase == null
                    ? () => _go(_Step.phrase)
                    : () => ref
                          .read(moveRunProvider.notifier)
                          .start(
                            phrase: run.phrase!,
                            skipVaults: Set.of(_skipVaults),
                            copySharedWithMe: _copyShared,
                            allowUnreachableSource: _withoutSource,
                          ),
                child: Text(t('retry')),
              ),
          ],
        ),
      ] else
        Wrap(
          spacing: 8,
          alignment: WrapAlignment.end,
          children: [
            TextButton(onPressed: _cancelMove, child: Text(t('move_cancel'))),
            OutlinedButton(
              onPressed: () => context.go('/account'),
              child: Text(t('move_background')),
            ),
          ],
        ),
    ];
  }

  String _errorText(Object e) {
    if (e is MoveException) {
      return switch (e.failure) {
        MoveFailure.wrongPhrase => t('move_phrase_wrong'),
        MoveFailure.travelMode => t('move_travel_mode_on'),
        MoveFailure.accountIdTaken => t('move_id_taken'),
        MoveFailure.quota => t('move_quota'),
        MoveFailure.verifyFailed => t('move_verify_failed'),
        MoveFailure.cancelled => t('move_cancelled'),
        MoveFailure.nothingToDo => t('move_already_there'),
      };
    }
    if (e is LisoNetworkException) return t('move_offline');
    return t('move_failed_generic');
  }

  Future<void> _cancelMove() async {
    final ok = await confirmDialog(
      context,
      title: t('move_cancel'),
      message: t('move_cancel_desc'),
      confirmLabel: t('move_cancel'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await runWithProgress(
        context,
        t('move_cancelling'),
        () => ref.read(moveRunProvider.notifier).cancel(),
      );
      if (mounted) {
        showSnack(context, t('move_cancelled'), kind: SnackKind.success);
        context.go('/account');
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  List<Widget> _done(BuildContext context, MoveRun run) {
    final liso = ref.watch(lisoOrNullProvider)!;
    final st = ref.watch(moveStateProvider).value;
    final source = st?.sourceUrl;
    final config = ref.watch(appConfigProvider);
    final billing = cloudBillingVisible(
      config,
      ref.watch(serverModeProvider),
      liso,
    );
    Future<void> saveKit() async {
      final phrase = run.phrase;
      if (phrase == null) {
        context.go('/settings/security');
        return;
      }
      if (!await loadDeferred(context, kit.loadLibrary) || !context.mounted) {
        return;
      }
      final bytes = await kit.buildEmergencyKit(
        phrase: phrase,
        lisoId: liso.lisoId,
        server: liso.account?.serverUrl ?? '',
        createdAt: DateTime.now(),
      );
      if (await saveBytes(
            'Liso-Emergency-Kit.pdf',
            bytes,
            mime: 'application/pdf',
          ) &&
          context.mounted) {
        ref.read(moveRunProvider.notifier).forgetPhrase();
        showSnack(context, t('save_successful'), kind: SnackKind.success);
      }
    }

    return [
      _heading(t('move_done_title'), t('move_done_subtitle')),
      _card(
        t('move_done_kit'),
        [Text(t('move_done_kit_desc'))],
        trailing: FilledButton.tonalIcon(
          key: const Key('move.save_kit'),
          onPressed: saveKit,
          icon: const Icon(Symbols.picture_as_pdf_rounded),
          label: Text(t('save_emergency_kit')),
        ),
      ),
      if (source != null) ...[
        const _DevicesCard(),
        _card(
          t('move_done_remove_old', args: {'host': hostOf(source)}),
          [
            Text(
              t('move_done_remove_old_desc', args: {'host': hostOf(source)}),
            ),
          ],
          trailing: TextButton(
            onPressed: () => context.go('/account/move/remove-old'),
            child: Text(t('move_review_button')),
          ),
        ),
      ] else
        _card(
          t('move_done_add_device'),
          [Text(t('move_done_add_device_desc'))],
          trailing: TextButton(
            onPressed: () => context.go('/settings/devices'),
            child: Text(t('devices')),
          ),
        ),
      if (billing)
        _card(
          t('move_done_plan'),
          [Text(t('move_done_plan_desc'))],
          trailing: TextButton(
            onPressed: () => context.go('/account/cloud'),
            child: Text(t('move_see_premium')),
          ),
        ),
      const SizedBox(height: 12),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: () {
            ref.read(moveRunProvider.notifier).reset();
            context.go('/');
          },
          child: Text(t('done')),
        ),
      ),
    ];
  }
}

/// This account's devices on the old server and whether each has switched.
class _DevicesCard extends ConsumerStatefulWidget {
  const _DevicesCard();

  @override
  ConsumerState<_DevicesCard> createState() => _DevicesCardState();
}

class _DevicesCardState extends ConsumerState<_DevicesCard> {
  late Future<(List<DeviceInfo>, List<DeviceInfo>?)> _load = _fetch();

  Future<(List<DeviceInfo>, List<DeviceInfo>?)> _fetch() async {
    final liso = ref.read(lisoProvider).requireValue;
    return (
      await liso.moves.targetDevices(),
      await liso.moves.devicesLeftBehind(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider)!;
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
        child: FutureBuilder(
          future: _load,
          builder: (context, snap) {
            final data = snap.data;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        t('move_done_devices'),
                        style: Theme.of(context).textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                    IconButton(
                      tooltip: t('retry'),
                      onPressed: () => setState(() => _load = _fetch()),
                      icon: const Icon(Symbols.refresh_rounded),
                    ),
                  ],
                ),
                if (data == null)
                  const LinearProgressIndicator()
                else ...[
                  for (final d in data.$1)
                    if (d.deviceId != liso.deviceId)
                      Text(
                        '${d.nameValue ?? d.platform.wire} · ${t('move_device_switched')}',
                      ),
                  for (final d in data.$2 ?? const <DeviceInfo>[])
                    Text(
                      '${d.nameValue ?? d.platform.wire} · ${t('move_device_waiting')}',
                    ),
                  if (data.$2 == null) Text(t('move_devices_unknown')),
                  if (data.$1.length <= 1 && (data.$2 ?? const []).isEmpty)
                    Text(t('move_devices_none')),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}
