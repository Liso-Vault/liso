// SPDX-License-Identifier: AGPL-3.0-only
// Redeem a Liso Cloud gift code (docs plan 2026-12-04-gift-codes §7.3). Only reachable on
// the web app, Windows and Linux: the `/redeem` route and the entry points don't exist on iOS,
// Android or macOS (store rules, §3).
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../../ui/humane_time.dart';
import '../settings/settings_tiles.dart';
import 'billing.dart';
import 'cloud_plan.dart';
import 'gifts.dart';
import 'paywall_widgets.dart' show manageSubscription;
import '../../ui/insets.dart';

class RedeemScreen extends ConsumerStatefulWidget {
  const RedeemScreen({super.key, this.initialCode, this.debounce});

  /// A code from `/redeem?code=` (as typed or a link).
  final String? initialCode;

  /// Delay before the preview call while typing (tests shorten it).
  final Duration? debounce;

  @override
  ConsumerState<RedeemScreen> createState() => _RedeemScreenState();
}

class _RedeemScreenState extends ConsumerState<RedeemScreen> {
  final _field = TextEditingController();
  Timer? _debounce;

  /// The normalized code the preview below is for.
  String? _code;
  GiftPreview? _preview;
  bool _previewing = false;
  bool _redeeming = false;
  String? _error;
  GiftRedemption? _done;

  /// Ignores answers for a code the person has since changed.
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialCode;
    if (initial != null && initial.trim().isNotEmpty) {
      _field.text = initial;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _changed(initial, immediate: true);
      });
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _field.dispose();
    super.dispose();
  }

  void _changed(String text, {bool immediate = false}) {
    _debounce?.cancel();
    final code = normalizeGiftCode(text);
    if (code != null) {
      // A pasted link or a sloppy code becomes LISO-XXXXX-XXXXX.
      final formatted = formatGiftCode(code);
      if (_field.text != formatted) {
        _field.value = TextEditingValue(
          text: formatted,
          selection: TextSelection.collapsed(offset: formatted.length),
        );
      }
    }
    if (code == _code && (_preview != null || _previewing)) return;
    _seq++;
    setState(() {
      _code = code;
      _preview = null;
      _error = null;
      _previewing = code != null;
    });
    if (code == null) return;
    final seq = _seq;
    if (immediate) {
      _runPreview(code, seq);
    } else {
      _debounce = Timer(
        widget.debounce ?? const Duration(milliseconds: 350),
        () => _runPreview(code, seq),
      );
    }
  }

  Future<void> _runPreview(String code, int seq) async {
    final service = ref.read(giftServiceProvider);
    if (service == null) return;
    try {
      final p = await service.preview(code);
      if (!mounted || seq != _seq) return;
      setState(() {
        _preview = p;
        _previewing = false;
        _error = p.valid ? null : t('gift_error_invalid');
      });
    } on Object catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() {
        _previewing = false;
        _error = giftErrorMessage(e, formatDate: _fmt);
      });
    }
  }

  Future<void> _redeem() async {
    final service = ref.read(giftServiceProvider);
    final code = _code;
    if (service == null || code == null || _redeeming) return;
    setState(() {
      _redeeming = true;
      _error = null;
    });
    try {
      final r = await service.redeem(code);
      ref
        ..invalidate(cloudPlanProvider)
        ..invalidate(billingStatusProvider);
      if (!mounted) return;
      unawaited(HapticFeedback.mediumImpact());
      setState(() {
        _done = r;
        _redeeming = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _redeeming = false;
        _error = giftErrorMessage(e, formatDate: _fmt);
      });
    }
  }

  String _fmt(DateTime d) => dateWithYear(d);

  void _close() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      GoRouter.maybeOf(context)?.go('/vault');
    }
  }

  @override
  Widget build(BuildContext context) {
    final available = giftRedeemSurface() != null
        ? ref.watch(giftAvailabilityProvider)
        : const AsyncData(false);
    final Widget body;
    if (_done case final done?) {
      body = _success(done);
    } else if (available.isLoading && !available.hasValue) {
      body = const Center(child: CircularProgressIndicator());
    } else if (available.value != true) {
      body = EmptyState(
        key: const Key('gift.unavailable'),
        icon: Symbols.redeem_rounded,
        title: t('gift_error_unavailable'),
      );
    } else {
      body = _form();
    }
    return Scaffold(
      appBar: SettingsAppBar(title: t('gift_redeem_title'), onBack: _close),
      body: PageBody(child: body),
    );
  }

  Widget _form() {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final p = _preview;
    final valid = p != null && p.valid && p.plan != null;
    final until = valid && p.months != null
        ? addCalendarMonths(DateTime.now(), p.months!)
        : null;
    return ListView(
      padding: EdgeInsets.only(top: 8, bottom: bottomInset(context, extra: 40)),
      children: [
        SettingsBlock(
          child: TextField(
            key: const Key('gift.code'),
            controller: _field,
            autofocus: widget.initialCode == null,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            onTapOutside: dismissKeyboard,
            decoration: InputDecoration(
              labelText: t('gift_code_label'),
              hintText: 'LISO-XXXXX-XXXXX',
              helperText: t('gift_code_help'),
              prefixIcon: const Icon(Symbols.redeem_rounded),
            ),
            onChanged: _changed,
            onSubmitted: (_) => valid ? _redeem() : null,
          ),
        ),
        if (_previewing)
          const SettingsBlock(
            child: LinearProgressIndicator(key: Key('gift.previewing')),
          ),
        if (valid) ...[
          SettingsBlock(
            top: 12,
            child: Container(
              key: const Key('gift.preview'),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                color: c.primary.withValues(alpha: 0.10),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: brandGradient(c),
                    ),
                    child: Icon(
                      Symbols.featured_seasonal_and_gifts_rounded,
                      color: c.onPrimary,
                      weight: 600,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Text(
                      giftPreviewText(p.plan!, p.months),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SettingsBlock(
            top: 16,
            child: FilledButton(
              key: const Key('gift.redeem'),
              onPressed: _redeeming ? null : _redeem,
              child: _redeeming
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Text(giftRedeemButtonText(p.plan!, p.months)),
            ),
          ),
          SettingsNote(
            until == null
                ? t('gift_confirm_note_lifetime')
                : t('gift_confirm_note', args: {'date': _fmt(until)}),
            key: const Key('gift.note'),
          ),
        ],
        if (_error case final e?)
          SettingsCallout(
            key: const Key('gift.error'),
            icon: Symbols.error_rounded,
            color: SettingsAccent.rose(context),
            title: e,
          ),
      ],
    );
  }

  Widget _success(GiftRedemption r) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final end = r.endsAt;
    final billing = ref.watch(billingProvider);
    return ListView(
      key: const Key('gift.success'),
      padding: EdgeInsets.fromLTRB(0, 24, 0, bottomInset(context, extra: 40)),
      children: [
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: brandGradient(c),
            ),
            child: Icon(
              Symbols.verified_rounded,
              color: c.onPrimary,
              size: 36,
              weight: 600,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          t('gift_success_title'),
          textAlign: TextAlign.center,
          style: theme.textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          giftPlanName(r.plan),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 2),
        Text(
          end == null || r.plan == 'lifetime'
              ? t('gift_yours_for_life')
              : t('gift_free_until', args: {'date': _fmt(end)}),
          key: const Key('gift.success_until'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyLarge?.copyWith(color: c.onSurfaceVariant),
        ),
        if (r.alsoSubscribed case final also?)
          SettingsCallout(
            key: const Key('gift.also_subscribed'),
            icon: Symbols.info_rounded,
            color: SettingsAccent.amber(context),
            title: t(
              also == 'dodo'
                  ? 'gift_also_subscribed_dodo'
                  : 'gift_also_subscribed_store',
            ),
            action: also == 'dodo' && billing != null
                ? TextButton(
                    key: const Key('gift.manage'),
                    onPressed: () => manageSubscription(context, billing, null),
                    child: Text(t('manage_subscription')),
                  )
                : null,
          ),
        if (r.plan == 'families')
          SettingsBlock(
            top: 16,
            child: FilledButton.icon(
              key: const Key('gift.invite_family'),
              icon: const Icon(Symbols.family_restroom_rounded),
              label: Text(t('gift_invite_family')),
              onPressed: () => context.go(familyLocation(context)),
            ),
          ),
        SettingsBlock(
          top: r.plan == 'families' ? 4 : 16,
          child: r.plan == 'families'
              ? OutlinedButton(
                  key: const Key('gift.done'),
                  onPressed: _close,
                  child: Text(t('done')),
                )
              : FilledButton(
                  key: const Key('gift.done'),
                  onPressed: _close,
                  child: Text(t('done')),
                ),
        ),
      ],
    );
  }
}
