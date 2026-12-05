// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../vault/field_views.dart';

/// Offline Web3 verification & receive-QR card rendered inside Web3 / Crypto Wallet items.
///
/// Strictly zero-custody: never signs transactions and never sends secrets over the network.
class Web3ItemSection extends StatefulWidget {
  const Web3ItemSection({super.key, required this.item, required this.locked});

  final ItemRecord item;
  final bool locked;

  static const Set<String> web3Templates = {
    'liso.crypto-wallet',
    'liso.v1.cryptoWallet',
    'liso.web3.hardware-wallet',
    'liso.web3.multisig-safe',
    'liso.web3.defi-staking',
    'liso.web3.domain',
    'liso.web3.trusted-address',
  };

  static bool appliesTo(ItemRecord item) {
    if (web3Templates.contains(item.template.templateId)) return true;
    return item.fields.any((f) => f is ItemFieldMnemonicSeed);
  }

  @override
  State<Web3ItemSection> createState() => _Web3ItemSectionState();
}

class _Web3ItemSectionState extends State<Web3ItemSection> {
  DerivedPublicAddress? _derivedSolana;
  String? _deriveError;

  @override
  void didUpdateWidget(covariant Web3ItemSection old) {
    super.didUpdateWidget(old);
    // A derived address (and its "matches" badge) belongs to the seed it came from: drop it
    // when the item changes or is edited.
    if (old.item.id != widget.item.id ||
        old.item.updatedAt != widget.item.updatedAt) {
      _derivedSolana = null;
      _deriveError = null;
    }
  }

  String? _seedValue() {
    for (final f in widget.item.fields) {
      if (f is ItemFieldMnemonicSeed && f.value.trim().isNotEmpty) {
        return f.value.trim();
      }
    }
    return null;
  }

  String _passphraseValue() {
    for (final f in widget.item.fields) {
      if (f.id == 'passphrase' && f is ItemFieldPassword) {
        return f.value;
      }
    }
    return '';
  }

  String? _addressValue() {
    for (final f in widget.item.fields) {
      if (f.id == 'address' && f is ItemFieldTextField) {
        final v = f.value.trim();
        if (v.isNotEmpty) return v;
      }
    }
    return null;
  }

  Web3Chain? _networkChain() {
    for (final f in widget.item.fields) {
      if (f.id == 'network') {
        if (f is ItemFieldChoices) return Web3Chain.fromString(f.value);
        if (f is ItemFieldTextField) return Web3Chain.fromString(f.value);
      }
    }
    return null;
  }

  void _deriveSolana() {
    final seed = _seedValue();
    if (seed == null) return;
    try {
      final derived = Web3Tools.deriveSolanaAddress(
        seed,
        passphrase: _passphraseValue(),
      );
      setState(() {
        _derivedSolana = derived;
        _deriveError = null;
      });
    } on Object catch (e) {
      setState(() {
        _derivedSolana = null;
        _deriveError = e.toString();
      });
    }
  }

  Future<void> _showReceiveQr(
    BuildContext context, {
    required String address,
    required String title,
    String? subtitle,
  }) async {
    await showAdaptiveSheet<void>(
      context,
      title: title,
      builder: (c) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (subtitle != null) ...[
              Text(subtitle, style: Theme.of(c).textTheme.bodySmall),
              const SizedBox(height: 12),
            ],
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(
                data: address,
                version: QrVersions.auto,
                size: 200,
              ),
            ),
            const SizedBox(height: 14),
            SelectableText(
              address,
              textAlign: TextAlign.center,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: address));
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

  @override
  Widget build(BuildContext context) {
    if (!Web3ItemSection.appliesTo(widget.item)) {
      return const SizedBox.shrink();
    }
    final seed = _seedValue();
    final address = _addressValue();
    final network = _networkChain();
    final addrValidation = address != null
        ? Web3Tools.validateAddress(address, expectedChain: network)
        : null;
    final chain = network ?? addrValidation?.detectedChain;
    final explorer = (address != null && chain != null)
        ? Web3Tools.explorerUrl(chain, address)
        : null;
    final inspection = (seed != null && !widget.locked)
        ? Web3Tools.inspectMnemonic(seed)
        : null;

    if (seed == null && address == null) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(t('web3_offline_tools')),
        FieldGroup(
          children: [
            if (seed != null)
              ListTile(
                key: const Key('web3.seed_check'),
                leading: Icon(
                  widget.locked
                      ? Symbols.lock_rounded
                      : (inspection!.isValid
                            ? Symbols.verified_rounded
                            : Symbols.warning_rounded),
                  color: widget.locked
                      ? scheme.onSurfaceVariant
                      : (inspection!.isValid ? scheme.primary : scheme.error),
                ),
                title: Text(
                  widget.locked
                      ? t('web3_seed_locked')
                      : (inspection!.isValid
                            ? t('web3_seed_valid')
                            : t('web3_seed_invalid')),
                ),
                subtitle: widget.locked
                    ? null
                    : Text(_seedStatusDetail(inspection!)),
              ),
            if (address != null)
              ListTile(
                key: const Key('web3.address_check'),
                leading: Icon(
                  addrValidation!.isValid
                      ? Symbols.qr_code_2_rounded
                      : Symbols.error_outline_rounded,
                  color: addrValidation.isValid ? scheme.primary : scheme.error,
                ),
                title: Text(
                  addrValidation.isValid
                      ? '${chain?.label ?? 'Web3'} ${t('web3_address_valid')}'
                      : (addrValidation.error ?? t('web3_address_invalid')),
                ),
                subtitle: Text(
                  address,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                ),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      key: const Key('web3.show_qr'),
                      tooltip: t('web3_receive_qr'),
                      icon: const Icon(Symbols.qr_code_rounded),
                      onPressed: () => _showReceiveQr(
                        context,
                        address: address,
                        title: widget.item.title,
                        subtitle: chain?.label,
                      ),
                    ),
                    if (explorer != null)
                      IconButton(
                        key: const Key('web3.open_explorer'),
                        tooltip: t('web3_open_explorer'),
                        icon: const Icon(Symbols.open_in_new_rounded),
                        onPressed: () => launchUrl(
                          explorer,
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                  ],
                ),
              ),
            if (seed != null && !widget.locked && inspection!.isValid)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('web3.derive_solana'),
                      onPressed: _deriveSolana,
                      icon: const Icon(Symbols.key_rounded, size: 18),
                      label: Text(t('web3_derive_solana_offline')),
                    ),
                    if (_deriveError != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        _deriveError!,
                        style: TextStyle(color: scheme.error, fontSize: 12),
                      ),
                    ],
                    if (_derivedSolana != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest.withValues(
                            alpha: 0.45,
                          ),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Solana (${_derivedSolana!.derivationPath})',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelMedium,
                                  ),
                                ),
                                IconButton(
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Symbols.qr_code_rounded),
                                  onPressed: () => _showReceiveQr(
                                    context,
                                    address: _derivedSolana!.address,
                                    title: t('web3_solana_receive_address'),
                                    subtitle: _derivedSolana!.derivationPath,
                                  ),
                                ),
                              ],
                            ),
                            SelectableText(
                              _derivedSolana!.address,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                              ),
                            ),
                            if (address != null &&
                                chain == Web3Chain.solana) ...[
                              const SizedBox(height: 6),
                              Text(
                                address == _derivedSolana!.address
                                    ? t('web3_derived_matches')
                                    : t('web3_derived_mismatch'),
                                style: TextStyle(
                                  fontSize: 12,
                                  color: address == _derivedSolana!.address
                                      ? scheme.primary
                                      : scheme.error,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }

  String _seedStatusDetail(MnemonicInspection r) {
    if (r.isValid) {
      return t('web3_seed_valid_detail', args: {'count': '${r.wordCount}'});
    }
    if (r.hasNonAscii) return t('web3_seed_non_ascii');
    if (!r.validWordCount) {
      return t('web3_seed_bad_count', args: {'count': '${r.wordCount}'});
    }
    if (r.unknownWords.isNotEmpty) {
      final preview = r.unknownWords
          .take(3)
          .map((w) => '#${w.index} "${w.word}"')
          .join(', ');
      return t('web3_seed_unknown_words', args: {'words': preview});
    }
    return t('web3_seed_bad_checksum', args: {'count': '${r.wordCount}'});
  }
}
