// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'onboarding_layout.dart';

/// Setup or invite code for a self-hosted server, kept until `createAccount`.
class RegistrationCodes {
  const RegistrationCodes({this.setupCode, this.inviteCode});
  final String? setupCode;
  final String? inviteCode;
}

final registrationCodesProvider =
    NotifierProvider<RegistrationCodesNotifier, RegistrationCodes>(
      RegistrationCodesNotifier.new,
    );

class RegistrationCodesNotifier extends Notifier<RegistrationCodes> {
  @override
  RegistrationCodes build() => const RegistrationCodes();
  void set(RegistrationCodes c) => state = c;
}

/// Liso Cloud, self-hosted or local-only (PLAN §3). [next] is `create`, `restore` or `pair`.
class ServerModeScreen extends ConsumerStatefulWidget {
  const ServerModeScreen({super.key, required this.next});
  final String next;

  @override
  ConsumerState<ServerModeScreen> createState() => _ServerModeScreenState();
}

class _ServerModeScreenState extends ConsumerState<ServerModeScreen> {
  late ServerMode _mode;
  final _url = TextEditingController();
  final _code = TextEditingController();

  /// Registration mode of the chosen server, once its /v1/meta has been read.
  RegistrationMode? _registrationMode;

  bool get _showCode =>
      widget.next == 'create' &&
      _mode != ServerMode.localOnly &&
      (_mode == ServerMode.selfHosted ||
          _registrationMode == RegistrationMode.owner ||
          _registrationMode == RegistrationMode.invite);

  bool get _needsServer => widget.next != 'create';

  @override
  void initState() {
    super.initState();
    final prefs = ref.read(prefsProvider);
    // Setup always starts on Liso Cloud. A mode saved by an earlier, abandoned setup on this
    // device (e.g. "This Device Only") is not carried over; a self-hosted URL is still prefilled.
    _mode = ServerMode.cloud;
    _url.text = prefs.selfHostedUrl;
  }

  @override
  void dispose() {
    _url.dispose();
    _code.dispose();
    super.dispose();
  }

  bool _busy = false;

  /// Single entry for the button and the keyboard's Done key, so a second press cannot start
  /// another server switch or push the next screen twice. Errors are shown here because the
  /// Done key path bypasses [BusyButton]'s handler.
  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _continue();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _continue() async {
    final ctl = ref.read(lisoProvider.notifier);
    String? url;
    if (_mode == ServerMode.selfHosted) {
      url = _url.text.trim();
      final u = Uri.tryParse(url);
      if (u == null ||
          !(u.scheme == 'https' || u.scheme == 'http') ||
          u.host.isEmpty) {
        showSnack(context, t('invalid_server_url'), kind: SnackKind.error);
        return;
      }
    }
    final liso = await ctl.setServerMode(_mode, selfHostedUrl: url);
    var codes = const RegistrationCodes();
    if (_mode != ServerMode.localOnly) {
      final meta = await liso.serverMeta();
      final code = _code.text.trim();
      if (widget.next == 'pair' && !meta.capabilities.pairing) {
        throw StateError(t('pairing_unavailable'));
      }
      final regMode = meta.capabilities.registrationMode;
      final needsCode =
          regMode == RegistrationMode.owner ||
          regMode == RegistrationMode.invite;
      if (widget.next == 'create' && needsCode && code.isEmpty) {
        // The server only accepts new accounts with a setup or invite code: ask for it here
        // instead of failing later with a 403 on account creation.
        if (mounted) {
          setState(() => _registrationMode = regMode);
          showSnack(
            context,
            t('registration_code_help'),
            kind: SnackKind.error,
          );
        }
        return;
      }
      codes = switch (regMode) {
        RegistrationMode.owner => RegistrationCodes(
          setupCode: code.isEmpty ? null : code,
        ),
        RegistrationMode.invite => RegistrationCodes(
          inviteCode: code.isEmpty ? null : code,
        ),
        RegistrationMode.open => const RegistrationCodes(),
      };
    }
    ref.read(registrationCodesProvider.notifier).set(codes);
    if (!mounted) return;
    switch (widget.next) {
      case 'restore':
        await context.push('/onboarding/restore');
      case 'pair':
        await context.push('/onboarding/pair');
      default:
        ref.read(onboardingProvider.notifier).begin();
        await context.push('/onboarding/create');
    }
  }

  Widget _option(
    ServerMode m,
    IconData icon,
    String title,
    String subtitle, {
    bool enabled = true,
    String? badge,
  }) {
    final selected = _mode == m;
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: ChoiceCard(
        key: Key('server.${m.name}'),
        icon: icon,
        title: title,
        description: subtitle,
        badge: badge,
        selected: selected,
        trailing: Icon(
          selected
              ? Symbols.check_circle_rounded
              : Symbols.radio_button_unchecked_rounded,
          fill: selected ? 1 : 0,
          color: selected ? scheme.primary : scheme.outline,
        ),
        onTap: enabled
            ? () => setState(() {
                _mode = m;
                _registrationMode = null;
              })
            : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final official = ref.watch(appConfigProvider).officialBuild;
    final ob = ref.watch(onboardingProvider);
    final migrating = widget.next == 'create' && ob.isMigrating;
    return AuthScaffold(
      step: 1,
      steps: widget.next == 'create' ? ob.totalSteps : 2,
      title: t('choose_server'),
      subtitle: t('choose_server_desc'),
      actions: [
        BusyButton(
          key: const Key('server.continue'),
          label: t('continue'),
          busy: _busy,
          onPressed: _submit,
        ),
      ],
      children: [
        if (migrating) ...[
          Callout(
            key: const Key('server.v1_context'),
            icon: Symbols.history_rounded,
            text: t('onboarding_v1_context'),
          ),
          const SizedBox(height: 16),
        ],
        _option(
          ServerMode.cloud,
          Symbols.cloud_rounded,
          t('liso_cloud'),
          official ? t('liso_cloud_desc') : t('liso_cloud_desc_foss'),
          badge: official ? t('recommended') : null,
        ),
        _option(
          ServerMode.selfHosted,
          Symbols.dns_rounded,
          t('self_hosted'),
          t('self_hosted_desc'),
        ),
        _option(
          ServerMode.localOnly,
          Symbols.devices_off_rounded,
          t('local_only'),
          _needsServer ? t('local_only_needs_server') : t('local_only_desc'),
          enabled: !_needsServer,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_mode == ServerMode.selfHosted) ...[
                const SizedBox(height: 4),
                TextField(
                  key: const Key('server.url'),
                  controller: _url,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  textCapitalization: TextCapitalization.none,
                  textInputAction: _showCode
                      ? TextInputAction.next
                      : TextInputAction.done,
                  onSubmitted: _showCode ? null : (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: t('server_url'),
                    hintText: 'https://sync.example.com',
                    prefixIcon: const Icon(Symbols.link_rounded),
                  ),
                ),
              ],
              if (_showCode) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const Key('server.code'),
                  controller: _code,
                  autocorrect: false,
                  enableSuggestions: false,
                  textCapitalization: TextCapitalization.none,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                  decoration: InputDecoration(
                    labelText: t('registration_code'),
                    helperText: t('registration_code_help'),
                    helperMaxLines: 3,
                    prefixIcon: const Icon(Symbols.confirmation_number_rounded),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
