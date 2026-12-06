// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';

/// Whether this build offers crypto features: the Web3 vault kit pack (wallet, multisig, staking,
/// exchange-key and trusted-address templates, its audits and blueprint), the crypto wallet
/// templates for new items, the item Web3 section (address checks, receive QR, explorer links)
/// and watch-only balances.
///
/// False on iOS and macOS (owner decision 2026-12-05: App Store guidelines 3.1.5(i) and
/// 5.1.1(ix) for an individual developer account). It depends only on the platform the app runs
/// on, never on remote config, a server flag or a pack, so nothing can turn these features on in
/// the Apple apps. Existing crypto items stay readable there as ordinary items, so nobody loses
/// access to their own data.
bool get cryptoFeaturesAvailable =>
    kIsWeb ||
    (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.macOS);

/// The bundled Web3 vault kit pack.
const String web3KitPackId = 'dev.liso.web3-kit';

/// Bundled pack directory name of [web3KitPackId].
const String web3KitPackName = 'web3-kit';

/// Crypto templates outside the Web3 vault kit (core vault and Liso 1 categories).
const Set<String> _coreCryptoTemplateIds = {
  'liso.crypto-wallet',
  'liso.v1.cryptoWallet',
};

/// Whether [templateId] is a crypto template, which [cryptoFeaturesAvailable] = false builds do
/// not offer for new items.
bool isCryptoTemplateId(String templateId) =>
    _coreCryptoTemplateIds.contains(templateId) ||
    templateId.startsWith('liso.web3.');
