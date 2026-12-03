// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/ids.dart';
import '../store/local_store.dart';
import 'items.dart';

/// Supported watch-only / verification chains for Liso's zero-custody Web3 Vault Kit.
///
/// Liso never signs transactions, never connects private keys to the network, and never injects
/// dApp providers. This enum covers public address validation, explorer links, offline Ed25519
/// (Solana) receive-address derivation, and optional public-address watch-only balance queries.
enum Web3Chain {
  ethereum(
    id: 'ethereum',
    label: 'Ethereum',
    symbol: 'ETH',
    decimals: 18,
    isEvm: true,
    defaultRpcUrl: 'https://ethereum-rpc.publicnode.com',
  ),
  base(
    id: 'base',
    label: 'Base',
    symbol: 'ETH',
    decimals: 18,
    isEvm: true,
    defaultRpcUrl: 'https://base-rpc.publicnode.com',
  ),
  arbitrum(
    id: 'arbitrum',
    label: 'Arbitrum',
    symbol: 'ETH',
    decimals: 18,
    isEvm: true,
    defaultRpcUrl: 'https://arbitrum-one-rpc.publicnode.com',
  ),
  optimism(
    id: 'optimism',
    label: 'Optimism',
    symbol: 'ETH',
    decimals: 18,
    isEvm: true,
    defaultRpcUrl: 'https://optimism-rpc.publicnode.com',
  ),
  polygon(
    id: 'polygon',
    label: 'Polygon',
    symbol: 'POL',
    decimals: 18,
    isEvm: true,
    defaultRpcUrl: 'https://polygon-bor-rpc.publicnode.com',
  ),
  solana(
    id: 'solana',
    label: 'Solana',
    symbol: 'SOL',
    decimals: 9,
    isEvm: false,
    defaultRpcUrl: 'https://api.mainnet-beta.solana.com',
  ),
  bitcoin(
    id: 'bitcoin',
    label: 'Bitcoin',
    symbol: 'BTC',
    decimals: 8,
    isEvm: false,
    defaultRpcUrl: 'https://mempool.space/api',
  );

  const Web3Chain({
    required this.id,
    required this.label,
    required this.symbol,
    required this.decimals,
    required this.isEvm,
    required this.defaultRpcUrl,
  });

  final String id;
  final String label;
  final String symbol;
  final int decimals;
  final bool isEvm;
  final String defaultRpcUrl;

  /// Parses a network field string (e.g. "Ethereum", "eth", "sol", "btc", "base").
  static Web3Chain? fromString(String? raw) {
    if (raw == null) return null;
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;
    return switch (s) {
      'ethereum' || 'eth' || 'mainnet' || 'erc20' || 'erc-20' => ethereum,
      'base' => base,
      'arbitrum' || 'arb' || 'arbitrum one' => arbitrum,
      'optimism' || 'op' => optimism,
      'polygon' || 'matic' || 'pol' => polygon,
      'solana' || 'sol' || 'spl' => solana,
      'bitcoin' || 'btc' => bitcoin,
      _ => null,
    };
  }
}

/// Result of offline BIP-39 mnemonic inspection.
class MnemonicInspection {
  const MnemonicInspection({
    required this.wordCount,
    required this.validWordCount,
    required this.unknownWords,
    required this.checksumValid,
    required this.hasNonAscii,
  });

  final int wordCount;
  final bool validWordCount;

  /// 1-based word positions whose tokens are not in the BIP-39 English wordlist.
  final List<({int index, String word})> unknownWords;
  final bool checksumValid;
  final bool hasNonAscii;

  bool get isValid =>
      !hasNonAscii && validWordCount && unknownWords.isEmpty && checksumValid;
}

/// Result of offline public address format validation.
class AddressValidation {
  const AddressValidation({
    required this.isValid,
    this.detectedChain,
    this.normalized,
    this.error,
  });

  final bool isValid;
  final Web3Chain? detectedChain;
  final String? normalized;
  final String? error;
}

/// Result of comparing a pasted/candidate address against the user's trusted/saved addresses.
enum AddressMatchKind { exact, poisoningLookalike, unknown }

class AddressMatchResult {
  const AddressMatchResult({
    required this.kind,
    this.matched,
  });

  final AddressMatchKind kind;
  final WatchedAddress? matched;
}

/// A public receiving address derived offline from a BIP-39 recovery phrase.
/// Never carries private key material.
class DerivedPublicAddress {
  const DerivedPublicAddress({
    required this.chain,
    required this.address,
    required this.derivationPath,
  });

  final Web3Chain chain;
  final String address;
  final String derivationPath;
}

/// A public address discovered from a vault item for watch-only balance tracking or
/// address-poisoning protection. Never contains secrets.
class WatchedAddress {
  const WatchedAddress({
    required this.itemId,
    required this.vaultId,
    required this.label,
    required this.chain,
    required this.address,
    required this.templateId,
    required this.isTrustedBook,
  });

  final String itemId;
  final String vaultId;
  final String label;
  final Web3Chain chain;
  final String address;
  final String templateId;
  final bool isTrustedBook;
}

/// One watch-only balance lookup result (public address only).
class WatchOnlyBalance {
  const WatchOnlyBalance({
    required this.watched,
    required this.symbol,
    required this.fetchedAtMs,
    this.balanceFormatted,
    this.rawUnits,
    this.error,
  });

  final WatchedAddress watched;
  final String symbol;
  final int fetchedAtMs;
  final String? balanceFormatted;
  final BigInt? rawUnits;
  final String? error;

  bool get ok => error == null && balanceFormatted != null;
}

/// Local-only opt-in configuration for watch-only RPC balance checks.
class WatchOnlyConfig {
  const WatchOnlyConfig({
    this.enabled = false,
    this.rpcUrls = const {},
  });

  /// Strictly off by default so Liso makes zero blockchain RPC calls unless opted in.
  final bool enabled;

  /// Optional per-chain RPC overrides keyed by [Web3Chain.id].
  final Map<String, String> rpcUrls;

  String rpcFor(Web3Chain chain) {
    final custom = rpcUrls[chain.id]?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return chain.defaultRpcUrl;
  }

  WatchOnlyConfig copyWith({
    bool? enabled,
    Map<String, String>? rpcUrls,
  }) => WatchOnlyConfig(
    enabled: enabled ?? this.enabled,
    rpcUrls: rpcUrls ?? this.rpcUrls,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'rpcUrls': rpcUrls,
  };

  static WatchOnlyConfig fromJson(Map<String, Object?> j) {
    final rawRpcs = j['rpcUrls'];
    final map = <String, String>{};
    if (rawRpcs is Map) {
      for (final e in rawRpcs.entries) {
        if (e.key is String && e.value is String && (e.value as String).trim().isNotEmpty) {
          map[e.key as String] = (e.value as String).trim();
        }
      }
    }
    return WatchOnlyConfig(
      enabled: j['enabled'] == true,
      rpcUrls: map,
    );
  }
}

/// Offline, zero-custody Web3 utilities (BIP-39 validation, SLIP-0010 Ed25519 Solana public
/// address derivation, address format validation, address-poisoning detection, explorer URLs).
abstract final class Web3Tools {
  static const _validWordCounts = {12, 15, 18, 21, 24};
  static final _whitespace = RegExp(r'[ \t\r\n]+');
  static final _evmRegex = RegExp(r'^0x[0-9a-fA-F]{40}$');
  static final _btcBech32Regex = RegExp(r'^(bc1)[ac-hj-np-z02-9]{25,87}$');
  static final _btcLegacyRegex = RegExp(r'^[13][1-9A-HJ-NP-Za-km-z]{25,34}$');
  static final Set<String> _bip39Words = cr.bip39EnglishWordlist.toSet();
  static const _base58Alphabet =
      '123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  static final Map<int, int> _base58Index = {
    for (var i = 0; i < _base58Alphabet.length; i++)
      _base58Alphabet.codeUnitAt(i): i,
  };

  /// Inspects a BIP-39 mnemonic completely offline, reporting exact unknown words and checksum.
  static MnemonicInspection inspectMnemonic(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      return const MnemonicInspection(
        wordCount: 0,
        validWordCount: false,
        unknownWords: [],
        checksumValid: false,
        hasNonAscii: false,
      );
    }
    if (!cr.isAscii(trimmed)) {
      return const MnemonicInspection(
        wordCount: 0,
        validWordCount: false,
        unknownWords: [],
        checksumValid: false,
        hasNonAscii: true,
      );
    }
    final words = trimmed
        .toLowerCase()
        .split(_whitespace)
        .where((w) => w.isNotEmpty)
        .toList();
    final validCount = _validWordCounts.contains(words.length);
    final unknown = <({int index, String word})>[];
    for (var i = 0; i < words.length; i++) {
      if (!_bip39Words.contains(words[i])) {
        unknown.add((index: i + 1, word: words[i]));
      }
    }
    var checksumOk = false;
    if (validCount && unknown.isEmpty) {
      checksumOk = cr.validateMnemonic(words.join(' '));
    }
    return MnemonicInspection(
      wordCount: words.length,
      validWordCount: validCount,
      unknownWords: unknown,
      checksumValid: checksumOk,
      hasNonAscii: false,
    );
  }

  /// Derives a Solana public receiving address offline via SLIP-0010 Ed25519
  /// (`m/44'/501'/<account>'/0'`, matching Phantom/Solflare/Backpack).
  ///
  /// Uses only `HMAC-SHA512` + libsodium `Ed25519` (no additional crypto algorithms).
  /// All intermediate key bytes are wiped before returning; only the public address is returned.
  static DerivedPublicAddress deriveSolanaAddress(
    String mnemonic, {
    String passphrase = '',
    int account = 0,
  }) {
    if (account < 0 || account > 0x7fffffff) {
      throw RangeError.range(account, 0, 0x7fffffff, 'account');
    }
    final seed = cr.mnemonicToSeed(mnemonic, passphrase: passphrase);
    var key = Uint8List(0);
    var chainCode = Uint8List(0);
    cr.SigningKeyPair? kp;
    try {
      final master = cr.hmacSha512(
        Uint8List.fromList(utf8.encode('ed25519 seed')),
        seed,
      );
      try {
        key = Uint8List.fromList(master.sublist(0, 32));
        chainCode = Uint8List.fromList(master.sublist(32, 64));
      } finally {
        cr.wipe(master);
      }

      final pathIndices = <int>[44, 501, account, 0];
      for (final index in pathIndices) {
        final data = Uint8List(1 + 32 + 4);
        data[0] = 0x00;
        data.setRange(1, 33, key);
        final hardened = index | 0x80000000;
        data[33] = (hardened >> 24) & 0xff;
        data[34] = (hardened >> 16) & 0xff;
        data[35] = (hardened >> 8) & 0xff;
        data[36] = hardened & 0xff;
        final derived = cr.hmacSha512(chainCode, data);
        cr.wipe(data);
        cr.wipe(key);
        cr.wipe(chainCode);
        try {
          key = Uint8List.fromList(derived.sublist(0, 32));
          chainCode = Uint8List.fromList(derived.sublist(32, 64));
        } finally {
          cr.wipe(derived);
        }
      }

      kp = cr.signingKeyPairFromSeed(key);
      final pubBase58 = base58Encode(kp.publicKey);
      return DerivedPublicAddress(
        chain: Web3Chain.solana,
        address: pubBase58,
        derivationPath: "m/44'/501'/$account'/0'",
      );
    } finally {
      cr.wipe(seed);
      cr.wipe(key);
      cr.wipe(chainCode);
      if (kp != null) cr.wipe(kp.secretKey);
    }
  }

  /// Pure Base58 encoding (Bitcoin/Solana alphabet).
  static String base58Encode(Uint8List bytes) {
    if (bytes.isEmpty) return '';
    var leadingZeros = 0;
    while (leadingZeros < bytes.length && bytes[leadingZeros] == 0) {
      leadingZeros++;
    }
    var value = BigInt.zero;
    for (final b in bytes) {
      value = (value << 8) | BigInt.from(b);
    }
    final chars = <String>[];
    final fiftyEight = BigInt.from(58);
    while (value > BigInt.zero) {
      final rem = (value % fiftyEight).toInt();
      value = value ~/ fiftyEight;
      chars.add(_base58Alphabet[rem]);
    }
    final buf = StringBuffer();
    for (var i = 0; i < leadingZeros; i++) {
      buf.write('1');
    }
    for (var i = chars.length - 1; i >= 0; i--) {
      buf.write(chars[i]);
    }
    return buf.toString();
  }

  /// Pure Base58 decoding. Returns null if any character is outside the Base58 alphabet.
  static Uint8List? base58Decode(String input) {
    if (input.isEmpty) return Uint8List(0);
    var leadingOnes = 0;
    while (leadingOnes < input.length && input.codeUnitAt(leadingOnes) == 0x31) {
      leadingOnes++;
    }
    var value = BigInt.zero;
    final fiftyEight = BigInt.from(58);
    for (var i = 0; i < input.length; i++) {
      final digit = _base58Index[input.codeUnitAt(i)];
      if (digit == null) return null;
      value = value * fiftyEight + BigInt.from(digit);
    }
    final bytes = <int>[];
    while (value > BigInt.zero) {
      bytes.add((value & BigInt.from(0xff)).toInt());
      value = value >> 8;
    }
    final out = Uint8List(leadingOnes + bytes.length);
    for (var i = 0; i < bytes.length; i++) {
      out[leadingOnes + i] = bytes[bytes.length - 1 - i];
    }
    return out;
  }

  /// Validates an EVM, Solana, or Bitcoin public address offline.
  static AddressValidation validateAddress(
    String raw, {
    Web3Chain? expectedChain,
  }) {
    final addr = raw.trim();
    if (addr.isEmpty) {
      return const AddressValidation(isValid: false, error: 'Empty address');
    }

    if (_evmRegex.hasMatch(addr)) {
      if (expectedChain != null && !expectedChain.isEvm) {
        return AddressValidation(
          isValid: false,
          error: 'Expected ${expectedChain.label} address, got EVM hex',
        );
      }
      return AddressValidation(
        isValid: true,
        detectedChain: expectedChain ?? Web3Chain.ethereum,
        normalized: addr,
      );
    }

    if (_btcBech32Regex.hasMatch(addr.toLowerCase()) ||
        _btcLegacyRegex.hasMatch(addr)) {
      if (expectedChain != null && expectedChain != Web3Chain.bitcoin) {
        return AddressValidation(
          isValid: false,
          error: 'Expected ${expectedChain.label} address, got Bitcoin',
        );
      }
      return AddressValidation(
        isValid: true,
        detectedChain: Web3Chain.bitcoin,
        normalized: addr.toLowerCase().startsWith('bc1')
            ? addr.toLowerCase()
            : addr,
      );
    }

    final decoded = base58Decode(addr);
    if (decoded != null && decoded.length == 32) {
      if (expectedChain != null && expectedChain != Web3Chain.solana) {
        return AddressValidation(
          isValid: false,
          error: 'Expected ${expectedChain.label} address, got Solana Base58',
        );
      }
      return AddressValidation(
        isValid: true,
        detectedChain: Web3Chain.solana,
        normalized: addr,
      );
    }

    return const AddressValidation(
      isValid: false,
      error: 'Unrecognized EVM, Solana, or Bitcoin address format',
    );
  }

  /// Checks a pasted/candidate address against saved vault & trusted addresses to detect
  /// either an exact match or an address-poisoning lookalike (matching prefix & suffix,
  /// different middle).
  static AddressMatchResult checkAddressMatch(
    String candidateRaw,
    List<WatchedAddress> saved,
  ) {
    final candidate = candidateRaw.trim();
    if (candidate.isEmpty) {
      return const AddressMatchResult(kind: AddressMatchKind.unknown);
    }
    final candNorm = _stripPrefix(candidate).toLowerCase();

    // 1. Exact match first.
    for (final entry in saved) {
      final same = entry.chain.isEvm
          ? entry.address.toLowerCase() == candidate.toLowerCase()
          : entry.address == candidate;
      if (same) {
        return AddressMatchResult(kind: AddressMatchKind.exact, matched: entry);
      }
    }

    // 2. Lookalike / address-poisoning check (same first 4 & last 4 chars, different middle).
    if (candNorm.length >= 12) {
      final candHead = candNorm.substring(0, 4);
      final candTail = candNorm.substring(candNorm.length - 4);
      for (final entry in saved) {
        final savedNorm = _stripPrefix(entry.address).toLowerCase();
        if (savedNorm.length < 12) continue;
        final head = savedNorm.substring(0, 4);
        final tail = savedNorm.substring(savedNorm.length - 4);
        if (candHead == head && candTail == tail && candNorm != savedNorm) {
          return AddressMatchResult(
            kind: AddressMatchKind.poisoningLookalike,
            matched: entry,
          );
        }
      }
    }

    return const AddressMatchResult(kind: AddressMatchKind.unknown);
  }

  static String _stripPrefix(String addr) {
    final lower = addr.toLowerCase();
    if (lower.startsWith('0x')) return addr.substring(2);
    if (lower.startsWith('bc1q')) return addr.substring(4);
    if (lower.startsWith('bc1p')) return addr.substring(4);
    if (lower.startsWith('bc1')) return addr.substring(3);
    return addr;
  }

  /// Zero-tracking public block explorer URL for a chain and address.
  static Uri? explorerUrl(Web3Chain chain, String address) {
    final a = address.trim();
    if (a.isEmpty) return null;
    final encoded = Uri.encodeComponent(a);
    return switch (chain) {
      Web3Chain.ethereum => Uri.parse('https://etherscan.io/address/$encoded'),
      Web3Chain.base => Uri.parse('https://basescan.org/address/$encoded'),
      Web3Chain.arbitrum => Uri.parse('https://arbiscan.io/address/$encoded'),
      Web3Chain.optimism =>
        Uri.parse('https://optimistic.etherscan.io/address/$encoded'),
      Web3Chain.polygon => Uri.parse('https://polygonscan.com/address/$encoded'),
      Web3Chain.solana => Uri.parse('https://solscan.io/account/$encoded'),
      Web3Chain.bitcoin => Uri.parse('https://mempool.space/address/$encoded'),
    };
  }

  /// Formats an integer base-unit balance (wei, lamports, satoshis) into a human-readable
  /// decimal string without floating-point precision loss.
  static String formatUnits(BigInt raw, int decimals, {int maxFractionDigits = 6}) {
    if (raw == BigInt.zero) return '0';
    final negative = raw.isNegative;
    final abs = negative ? -raw : raw;
    final divisor = BigInt.from(10).pow(decimals);
    final whole = abs ~/ divisor;
    final remainder = abs % divisor;
    if (remainder == BigInt.zero) return '${negative ? '-' : ''}$whole';
    var frac = remainder.toString().padLeft(decimals, '0');
    if (frac.length > maxFractionDigits) {
      frac = frac.substring(0, maxFractionDigits);
    }
    frac = frac.replaceFirst(RegExp(r'0+$'), '');
    if (frac.isEmpty) return '${negative ? '-' : ''}$whole';
    return '${negative ? '-' : ''}$whole.$frac';
  }
}

/// Opt-in watch-only public-address discovery and balance lookup service.
///
/// Security invariant: this service NEVER reads `mnemonicSeed`, `private_key`, or `passphrase`
/// fields from vault items and NEVER signs or broadcasts transactions.
class WatchOnlyService {
  WatchOnlyService({
    required this.store,
    http.Client? httpClient,
    this.clock = const SystemClock(),
  }) : _http = httpClient;

  static const _metaKey = 'web3.watch_only_config';

  static const Set<String> _web3TemplateIds = {
    'liso.crypto-wallet',
    'liso.v1.cryptoWallet',
    'liso.web3.hardware-wallet',
    'liso.web3.multisig-safe',
    'liso.web3.defi-staking',
    'liso.web3.domain',
    'liso.web3.trusted-address',
  };

  final LocalStore store;
  final http.Client? _http;
  final Clock clock;

  /// Loads the local watch-only settings (defaults to `enabled: false`).
  Future<WatchOnlyConfig> getConfig() async {
    final raw = await store.getMeta(_metaKey);
    if (raw == null || raw.isEmpty) return const WatchOnlyConfig();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, Object?>) {
        return WatchOnlyConfig.fromJson(decoded);
      }
    } on Object {
      // Ignore malformed config and fall back to safe disabled default.
    }
    return const WatchOnlyConfig();
  }

  /// Saves the local watch-only settings.
  Future<void> saveConfig(WatchOnlyConfig config) async {
    await store.putMeta(_metaKey, jsonEncode(config.toJson()));
  }

  /// Extracts only public addresses from Web3 vault items. Never reads secrets.
  List<WatchedAddress> discoverAddresses(Iterable<VaultItem> items) {
    final out = <WatchedAddress>[];
    for (final entry in items) {
      final item = entry.item;
      if (item.trashedAt != null) continue;
      final tmplId = item.template.templateId;
      if (!_web3TemplateIds.contains(tmplId)) continue;

      String? address;
      String? network;
      for (final f in item.fields) {
        if (f.id == 'address' && f is ItemFieldTextField) {
          address = f.value.trim();
        } else if (f.id == 'network') {
          if (f is ItemFieldTextField) network = f.value.trim();
          if (f is ItemFieldChoices) network = f.value.trim();
        }
      }
      if (address == null || address.isEmpty) continue;

      final parsedChain = Web3Chain.fromString(network);
      final validation = Web3Tools.validateAddress(
        address,
        expectedChain: parsedChain,
      );
      final chain = parsedChain ?? validation.detectedChain;
      if (chain == null) continue;

      out.add(
        WatchedAddress(
          itemId: item.id,
          vaultId: entry.vaultId,
          label: item.title,
          chain: chain,
          address: validation.normalized ?? address,
          templateId: tmplId,
          isTrustedBook:
              tmplId == 'liso.web3.trusted-address' ||
              tmplId == 'liso.web3.multisig-safe',
        ),
      );
    }
    return out;
  }

  /// Fetches the native public balance for a single [WatchedAddress].
  Future<WatchOnlyBalance> fetchBalance(
    WatchedAddress target, {
    WatchOnlyConfig? config,
    http.Client? client,
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final cfg = config ?? await getConfig();
    final rpcUrl = cfg.rpcFor(target.chain);
    final uri = Uri.tryParse(rpcUrl);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: 'Invalid RPC URL',
      );
    }

    final ownsClient = client == null && _http == null;
    final c = client ?? _http ?? http.Client();
    try {
      if (target.chain.isEvm) {
        return await _fetchEvmBalance(c, uri, target, timeout);
      } else if (target.chain == Web3Chain.solana) {
        return await _fetchSolanaBalance(c, uri, target, timeout);
      } else {
        return await _fetchBitcoinBalance(c, uri, target, timeout);
      }
    } on Object catch (e) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: e.toString(),
      );
    } finally {
      if (ownsClient) c.close();
    }
  }

  /// Fetches native public balances for all [targets] in parallel.
  Future<List<WatchOnlyBalance>> fetchAllBalances(
    List<WatchedAddress> targets, {
    WatchOnlyConfig? config,
    http.Client? client,
  }) async {
    if (targets.isEmpty) return const [];
    final cfg = config ?? await getConfig();
    final ownsClient = client == null && _http == null;
    final c = client ?? _http ?? http.Client();
    try {
      return await Future.wait([
        for (final t in targets) fetchBalance(t, config: cfg, client: c),
      ]);
    } finally {
      if (ownsClient) c.close();
    }
  }

  Future<WatchOnlyBalance> _fetchEvmBalance(
    http.Client c,
    Uri uri,
    WatchedAddress target,
    Duration timeout,
  ) async {
    final res = await c
        .post(
          uri,
          headers: const {'content-type': 'application/json'},
          body: jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'eth_getBalance',
            'params': [target.address, 'latest'],
          }),
        )
        .timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: 'RPC HTTP ${res.statusCode}',
      );
    }
    final body = jsonDecode(res.body) as Map<String, Object?>;
    if (body['error'] != null) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: 'RPC error: ${body['error']}',
      );
    }
    final hexStr = (body['result'] as String? ?? '0x0').replaceFirst('0x', '');
    final wei = hexStr.isEmpty ? BigInt.zero : BigInt.parse(hexStr, radix: 16);
    return WatchOnlyBalance(
      watched: target,
      symbol: target.chain.symbol,
      fetchedAtMs: clock.nowMs(),
      rawUnits: wei,
      balanceFormatted: Web3Tools.formatUnits(wei, target.chain.decimals),
    );
  }

  Future<WatchOnlyBalance> _fetchSolanaBalance(
    http.Client c,
    Uri uri,
    WatchedAddress target,
    Duration timeout,
  ) async {
    final res = await c
        .post(
          uri,
          headers: const {'content-type': 'application/json'},
          body: jsonEncode({
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'getBalance',
            'params': [target.address],
          }),
        )
        .timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: 'RPC HTTP ${res.statusCode}',
      );
    }
    final body = jsonDecode(res.body) as Map<String, Object?>;
    if (body['error'] != null) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: 'RPC error: ${body['error']}',
      );
    }
    final result = body['result'] as Map<String, Object?>?;
    final lamportsNum = result?['value'];
    final lamports = lamportsNum is int
        ? BigInt.from(lamportsNum)
        : BigInt.tryParse('$lamportsNum') ?? BigInt.zero;
    return WatchOnlyBalance(
      watched: target,
      symbol: target.chain.symbol,
      fetchedAtMs: clock.nowMs(),
      rawUnits: lamports,
      balanceFormatted: Web3Tools.formatUnits(lamports, target.chain.decimals),
    );
  }

  Future<WatchOnlyBalance> _fetchBitcoinBalance(
    http.Client c,
    Uri baseUri,
    WatchedAddress target,
    Duration timeout,
  ) async {
    final base = baseUri.toString().replaceFirst(RegExp(r'/+$'), '');
    final url = Uri.parse(
      '$base/address/${Uri.encodeComponent(target.address)}',
    );
    final res = await c.get(url).timeout(timeout);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      return WatchOnlyBalance(
        watched: target,
        symbol: target.chain.symbol,
        fetchedAtMs: clock.nowMs(),
        error: 'Esplora HTTP ${res.statusCode}',
      );
    }
    final body = jsonDecode(res.body) as Map<String, Object?>;
    final stats = body['chain_stats'] as Map<String, Object?>?;
    final funded = (stats?['funded_txo_sum'] as num?)?.toInt() ?? 0;
    final spent = (stats?['spent_txo_sum'] as num?)?.toInt() ?? 0;
    final sats = BigInt.from(funded - spent);
    return WatchOnlyBalance(
      watched: target,
      symbol: target.chain.symbol,
      fetchedAtMs: clock.nowMs(),
      rawUnits: sats,
      balanceFormatted: Web3Tools.formatUnits(sats, target.chain.decimals),
    );
  }
}
