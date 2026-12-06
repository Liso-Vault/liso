// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import '../../ui/insets.dart';
import '../../core/crypto_features.dart';

/// Opt-in Watch-Only Web3 Portfolio & Address-Poisoning Verifier (`/settings/web3`).
///
/// Strictly zero-custody: queries public addresses only, off by default, and never reads
/// seed phrases or private keys.
class Web3WatchOnlyScreen extends ConsumerStatefulWidget {
  const Web3WatchOnlyScreen({super.key});

  @override
  ConsumerState<Web3WatchOnlyScreen> createState() =>
      _Web3WatchOnlyScreenState();
}

class _Web3WatchOnlyScreenState extends ConsumerState<Web3WatchOnlyScreen> {
  WatchOnlyConfig _config = const WatchOnlyConfig();
  bool _loadedConfig = false;
  bool _loadingBalances = false;
  Map<String, WatchOnlyBalance> _balances = const {};
  final _verifyCtrl = TextEditingController();
  AddressMatchResult? _verifyResult;
  final Map<Web3Chain, TextEditingController> _rpcCtrls = {
    for (final c in Web3Chain.values) c: TextEditingController(),
  };

  @override
  void initState() {
    super.initState();
    // Never on iOS/macOS (see cryptoFeaturesAvailable): no config, no balance lookups.
    if (!cryptoFeaturesAvailable) return;
    _loadConfig();
  }

  @override
  void dispose() {
    _verifyCtrl.dispose();
    for (final c in _rpcCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadConfig() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null) return;
    final cfg = await liso.web3.getConfig();
    if (!mounted) return;
    for (final c in Web3Chain.values) {
      _rpcCtrls[c]!.text = cfg.rpcUrls[c.id] ?? '';
    }
    setState(() {
      _config = cfg;
      _loadedConfig = true;
    });
    // Already opted in: show balances on open instead of waiting for a Refresh tap.
    if (cfg.enabled) unawaited(_refreshBalances());
  }

  Future<void> _toggleEnabled(bool value) async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null) return;
    final next = _config.copyWith(enabled: value);
    try {
      await liso.web3.saveConfig(next);
    } on Object catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (!mounted) return;
    setState(() {
      _config = next;
      if (!value) _balances = const {};
    });
    if (value) {
      await _refreshBalances();
    }
  }

  Future<void> _saveRpcs() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null) return;
    final map = <String, String>{};
    for (final c in Web3Chain.values) {
      final v = _rpcCtrls[c]!.text.trim();
      if (v.isNotEmpty) map[c.id] = v;
    }
    final next = _config.copyWith(rpcUrls: map);
    try {
      await liso.web3.saveConfig(next);
    } on Object catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (!mounted) return;
    setState(() => _config = next);
    showSnack(context, t('save_successful'), kind: SnackKind.success);
  }

  List<WatchedAddress> _discovered() {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null) return const [];
    final items = ref.read(itemsProvider(const ItemFilter()));
    return liso.web3.discoverAddresses(items);
  }

  Future<void> _refreshBalances() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !_config.enabled) return;
    final targets = _discovered();
    if (targets.isEmpty) return;
    setState(() => _loadingBalances = true);
    try {
      final res = await liso.web3.fetchAllBalances(targets, config: _config);
      if (!mounted) return;
      setState(() {
        _balances = {
          for (final b in res) '${b.watched.itemId}:${b.watched.address}': b,
        };
      });
    } finally {
      if (mounted) setState(() => _loadingBalances = false);
    }
  }

  void _checkCandidate(List<WatchedAddress> saved) {
    final raw = _verifyCtrl.text.trim();
    if (raw.isEmpty) {
      setState(() => _verifyResult = null);
      return;
    }
    setState(() {
      _verifyResult = Web3Tools.checkAddressMatch(raw, saved);
    });
  }

  Future<void> _showQr(BuildContext context, WatchedAddress w) async {
    await showAdaptiveSheet<void>(
      context,
      title: w.label,
      builder: (c) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(w.chain.label, style: Theme.of(c).textTheme.bodySmall),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(
                data: w.address,
                version: QrVersions.auto,
                size: 200,
              ),
            ),
            const SizedBox(height: 14),
            SelectableText(
              w.address,
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: w.address));
                if (c.mounted) {
                  showSnack(
                    c,
                    t('copied_to_clipboard'),
                    kind: SnackKind.success,
                  );
                }
              },
              icon: const Icon(Symbols.content_copy_rounded),
              label: Text(t('copy')),
            ),
          ],
        ),
      ),
    );
  }

  String _shortAddr(String addr) {
    if (addr.length <= 16) return addr;
    return '${addr.substring(0, 8)}…${addr.substring(addr.length - 6)}';
  }

  @override
  Widget build(BuildContext context) {
    if (!cryptoFeaturesAvailable) return const Scaffold();
    final liso = ref.watch(lisoOrNullProvider);
    final items = ref.watch(itemsProvider(const ItemFilter()));
    final saved = liso == null
        ? const <WatchedAddress>[]
        : liso.web3.discoverAddresses(items);
    final scheme = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: SettingsAppBar(
        title: t('web3_watch_only'),
        actions: [
          if (_config.enabled)
            IconButton(
              key: const Key('web3.refresh'),
              tooltip: t('reload'),
              onPressed: _loadingBalances ? null : _refreshBalances,
              icon: _loadingBalances
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Symbols.refresh_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
        children: [
          SettingsCallout(
            icon: Symbols.shield_lock_rounded,
            title: t('web3_watch_only_banner'),
          ),
          SettingsSection(
            topPadding: 4,
            children: [
              SettingsSwitchRow(
                tileKey: const Key('web3.enable_switch'),
                icon: Symbols.account_balance_wallet_rounded,
                title: t('web3_watch_only_toggle'),
                subtitle: t('web3_watch_only_toggle_desc'),
                value: _config.enabled,
                onChanged: _loadedConfig ? _toggleEnabled : null,
              ),
            ],
          ),
          SettingsSectionHeader(t('web3_address_verifier')),
          SettingsBlock(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('web3.verify_input'),
                  controller: _verifyCtrl,
                  decoration: InputDecoration(
                    labelText: t('web3_verify_address_hint'),
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      tooltip: t('paste'),
                      icon: const Icon(Symbols.content_paste_rounded),
                      onPressed: () async {
                        final data = await Clipboard.getData('text/plain');
                        if (data?.text != null) {
                          _verifyCtrl.text = data!.text!.trim();
                          _checkCandidate(saved);
                        }
                      },
                    ),
                  ),
                  onChanged: (_) => _checkCandidate(saved),
                ),
                const SizedBox(height: 10),
                FilledButton.tonalIcon(
                  key: const Key('web3.verify_button'),
                  onPressed: () => _checkCandidate(saved),
                  icon: const Icon(Symbols.verified_user_rounded),
                  label: Text(t('web3_check_address')),
                ),
                if (_verifyResult != null) ...[
                  const SizedBox(height: 10),
                  _VerifyResultBanner(result: _verifyResult!),
                ],
              ],
            ),
          ),
          if (saved.isEmpty) ...[
            SettingsSectionHeader(t('web3_watched_addresses')),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 24),
              child: EmptyState(
                icon: Symbols.account_balance_wallet_rounded,
                title: t('web3_no_addresses'),
                message: t('web3_no_addresses_desc'),
              ),
            ),
          ] else
            SettingsSection(
              title: t('web3_watched_addresses'),
              children: [
                for (final w in saved)
                  _WatchedAddressTile(
                    watched: w,
                    shortAddress: _shortAddr(w.address),
                    balance: _balances['${w.itemId}:${w.address}'],
                    watchEnabled: _config.enabled,
                    onTap: () =>
                        context.push('/vault/item/${w.vaultId}/${w.itemId}'),
                    onQr: () => _showQr(context, w),
                    onExplorer: () {
                      final url = Web3Tools.explorerUrl(w.chain, w.address);
                      if (url != null) {
                        launchUrl(url, mode: LaunchMode.externalApplication);
                      }
                    },
                  ),
              ],
            ),
          SettingsSectionHeader(t('web3_rpc_endpoints')),
          ExpansionTile(
            key: const Key('web3.rpc_expansion'),
            shape: const Border(),
            collapsedShape: const Border(),
            tilePadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 6,
            ),
            leading: SettingsIconBadge(
              icon: Symbols.dns_rounded,
              color: SettingsAccent.slate(context),
            ),
            title: Text(
              t('web3_custom_rpcs'),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.15,
                color: scheme.onSurface,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                t('web3_custom_rpcs_desc'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontSize: 13.5,
                  height: 1.3,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in Web3Chain.values) ...[
                      TextField(
                        key: Key('web3.rpc.${c.id}'),
                        controller: _rpcCtrls[c],
                        decoration: InputDecoration(
                          labelText: '${c.label} RPC',
                          hintText: c.defaultRpcUrl,
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    FilledButton(
                      key: const Key('web3.save_rpcs'),
                      onPressed: _saveRpcs,
                      child: Text(t('save')),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _VerifyResultBanner extends StatelessWidget {
  const _VerifyResultBanner({required this.result});
  final AddressMatchResult result;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (IconData icon, Color color, String text) = switch (result.kind) {
      AddressMatchKind.exact => (
        Symbols.verified_rounded,
        scheme.primary,
        '${t('web3_match_exact')}: ${result.matched!.label} (${result.matched!.chain.label})',
      ),
      AddressMatchKind.poisoningLookalike => (
        Symbols.gpp_bad_rounded,
        scheme.error,
        '${t('web3_match_poisoning')}: ${result.matched!.label} (${result.matched!.chain.label})',
      ),
      AddressMatchKind.unknown => (
        Symbols.help_outline_rounded,
        scheme.onSurfaceVariant,
        t('web3_match_unknown'),
      ),
    };
    return Container(
      key: Key('web3.verify_result.${result.kind.name}'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: color, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _WatchedAddressTile extends StatelessWidget {
  const _WatchedAddressTile({
    required this.watched,
    required this.shortAddress,
    required this.balance,
    required this.watchEnabled,
    required this.onTap,
    required this.onQr,
    required this.onExplorer,
  });

  final WatchedAddress watched;
  final String shortAddress;
  final WatchOnlyBalance? balance;
  final bool watchEnabled;
  final VoidCallback onTap;
  final VoidCallback onQr;
  final VoidCallback onExplorer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    String? balanceText;
    if (watchEnabled && balance != null) {
      balanceText = balance!.ok
          ? '${balance!.balanceFormatted} ${balance!.symbol}'
          : t('web3_rpc_error');
    }
    return SettingsRow(
      onTap: onTap,
      icon: Symbols.account_balance_wallet_rounded,
      leading: Container(
        width: 40,
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.primary.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark
                ? 0.18
                : 0.11,
          ),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          watched.chain.symbol,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: scheme.primary,
          ),
        ),
      ),
      title: watched.label,
      subtitle:
          '${watched.chain.label} · $shortAddress'
          '${balanceText != null ? ' · $balanceText' : ''}',
      showChevron: false,
      trailing: Wrap(
        spacing: 2,
        children: [
          IconButton(
            tooltip: t('web3_receive_qr'),
            icon: const Icon(Symbols.qr_code_rounded, size: 20),
            onPressed: onQr,
          ),
          IconButton(
            tooltip: t('web3_open_explorer'),
            icon: const Icon(Symbols.open_in_new_rounded, size: 20),
            onPressed: onExplorer,
          ),
        ],
      ),
    );
  }
}
