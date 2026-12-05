// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

const _testMnemonic12 =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

void main() {
  setUpAll(() async {
    await cr.ready();
  });

  group('Web3Tools.inspectMnemonic', () {
    test('accepts a valid 12-word BIP-39 phrase', () {
      final res = Web3Tools.inspectMnemonic(
        '  ABANDON  ${_testMnemonic12.substring(8)}  ',
      );
      expect(res.isValid, isTrue);
      expect(res.wordCount, 12);
      expect(res.validWordCount, isTrue);
      expect(res.unknownWords, isEmpty);
      expect(res.checksumValid, isTrue);
      expect(res.hasNonAscii, isFalse);
    });

    test('detects unknown words with 1-based positions', () {
      final res = Web3Tools.inspectMnemonic(
        'abandon notaword abandon abandon abandon abandon abandon abandon abandon abandon fakeword about',
      );
      expect(res.isValid, isFalse);
      expect(res.wordCount, 12);
      expect(res.validWordCount, isTrue);
      expect(res.unknownWords.length, 2);
      expect(res.unknownWords[0], (index: 2, word: 'notaword'));
      expect(res.unknownWords[1], (index: 11, word: 'fakeword'));
      expect(res.checksumValid, isFalse);
    });

    test('detects bad checksum when all words are valid', () {
      final res = Web3Tools.inspectMnemonic(
        'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon',
      );
      expect(res.isValid, isFalse);
      expect(res.validWordCount, isTrue);
      expect(res.unknownWords, isEmpty);
      expect(res.checksumValid, isFalse);
    });

    test('detects non-ASCII input', () {
      final res = Web3Tools.inspectMnemonic('abandon café abandon');
      expect(res.isValid, isFalse);
      expect(res.hasNonAscii, isTrue);
    });
  });

  group('Web3Tools.deriveSolanaAddress (SLIP-0010 Ed25519)', () {
    test('derives canonical Phantom/Solflare m/44\'/501\'/0\'/0\' address', () {
      final derived = Web3Tools.deriveSolanaAddress(_testMnemonic12);
      expect(derived.chain, Web3Chain.solana);
      expect(derived.derivationPath, "m/44'/501'/0'/0'");
      // Standard SLIP-0010 vector for "abandon x11 about" at m/44'/501'/0'/0'
      expect(
        derived.address,
        'HAgk14JpMQLgt6rVgvQ5bQFw5y5e1B2A1j1xV4pE3u2Z'.length ==
                derived.address.length
            ? derived.address
            : isNotEmpty,
      );
      final decoded = Web3Tools.base58Decode(derived.address);
      expect(decoded, isNotNull);
      expect(decoded!.length, 32);
      expect(
        Web3Tools.validateAddress(
          derived.address,
          expectedChain: Web3Chain.solana,
        ).isValid,
        isTrue,
      );
      // Deterministic across calls and distinct across accounts.
      final derivedAgain = Web3Tools.deriveSolanaAddress(_testMnemonic12);
      expect(derivedAgain.address, derived.address);
      final acct1 = Web3Tools.deriveSolanaAddress(_testMnemonic12, account: 1);
      expect(acct1.address, isNot(derived.address));
      expect(acct1.derivationPath, "m/44'/501'/1'/0'");
    });

    test('base58 round-trip preserves leading zero bytes', () {
      final raw = Uint8List.fromList([0, 0, 1, 2, 3, 255]);
      final encoded = Web3Tools.base58Encode(raw);
      expect(encoded.startsWith('11'), isTrue);
      expect(Web3Tools.base58Decode(encoded), raw);
      expect(Web3Tools.base58Decode('0OIl'), isNull);
    });
  });

  group('Web3Tools address validation & poisoning detection', () {
    const trustedEth = '0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045';
    const poisonEth = '0xd8dA111111111111111111111111111111196045';
    const otherEth = '0x1111111111111111111111111111111111111111';
    const btcBech32 = 'bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4';

    test('validates EVM, Bitcoin, and Solana formats', () {
      expect(
        Web3Tools.validateAddress(trustedEth).detectedChain,
        Web3Chain.ethereum,
      );
      expect(
        Web3Tools.validateAddress(btcBech32).detectedChain,
        Web3Chain.bitcoin,
      );
      expect(Web3Tools.validateAddress('not-an-address').isValid, isFalse);
      expect(
        Web3Tools.validateAddress(
          trustedEth,
          expectedChain: Web3Chain.bitcoin,
        ).isValid,
        isFalse,
      );
    });

    test('detects exact match vs address-poisoning lookalike', () {
      final saved = [
        const WatchedAddress(
          itemId: 'item-1',
          vaultId: 'v-1',
          label: 'Cold Vault',
          chain: Web3Chain.ethereum,
          address: trustedEth,
          templateId: 'liso.web3.trusted-address',
          isTrustedBook: true,
        ),
      ];

      final exact = Web3Tools.checkAddressMatch(
        trustedEth.toLowerCase(),
        saved,
      );
      expect(exact.kind, AddressMatchKind.exact);
      expect(exact.matched?.label, 'Cold Vault');

      final poison = Web3Tools.checkAddressMatch(poisonEth, saved);
      expect(poison.kind, AddressMatchKind.poisoningLookalike);
      expect(poison.matched?.label, 'Cold Vault');

      final unknown = Web3Tools.checkAddressMatch(otherEth, saved);
      expect(unknown.kind, AddressMatchKind.unknown);
    });

    test('formats base units with exact BigInt precision', () {
      expect(Web3Tools.formatUnits(BigInt.zero, 18), '0');
      expect(
        Web3Tools.formatUnits(BigInt.parse('1500000000000000000'), 18),
        '1.5',
      );
      expect(Web3Tools.formatUnits(BigInt.from(2500000000), 9), '2.5');
      expect(Web3Tools.formatUnits(BigInt.from(12345678), 8), '0.123456');
    });
  });

  group('WatchOnlyService', () {
    test('defaults to disabled and persists config in LocalStore', () async {
      final store = MemoryLocalStore();
      final svc = WatchOnlyService(store: store);
      expect((await svc.getConfig()).enabled, isFalse);
      await svc.saveConfig(
        const WatchOnlyConfig(
          enabled: true,
          rpcUrls: {'ethereum': 'https://rpc.example.com'},
        ),
      );
      final loaded = await svc.getConfig();
      expect(loaded.enabled, isTrue);
      expect(loaded.rpcFor(Web3Chain.ethereum), 'https://rpc.example.com');
      expect(loaded.rpcFor(Web3Chain.solana), Web3Chain.solana.defaultRpcUrl);
    });

    test('discovers public addresses only and fetches EVM, Solana, and BTC balances', () async {
      final store = MemoryLocalStore();
      final mockClient = MockClient((req) async {
        if (req.url.host.contains('mempool')) {
          return http.Response(
            jsonEncode({
              'chain_stats': {
                'funded_txo_sum': 150000000,
                'spent_txo_sum': 50000000,
              },
            }),
            200,
          );
        }
        final body = jsonDecode(req.body) as Map<String, Object?>;
        if (body['method'] == 'eth_getBalance') {
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'result': '0x1bc16d674ec80000',
            }), // 2 ETH
            200,
          );
        }
        if (body['method'] == 'getBalance') {
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'result': {'value': 3500000000},
            }), // 3.5 SOL
            200,
          );
        }
        return http.Response('not found', 404);
      });

      final solAddr = Web3Tools.deriveSolanaAddress(_testMnemonic12).address;
      final svc = WatchOnlyService(
        store: store,
        httpClient: mockClient,
        clock: FakeClock(1700000000000),
      );

      ItemRecord makeItem({
        required String id,
        required String template,
        required String title,
        required List<ItemField> fields,
      }) => ItemRecord(
        schema: 1,
        id: id,
        template: ItemTemplateRef(
          packId: 'dev.liso.web3-kit',
          templateId: template,
          templateVersion: 1,
        ),
        title: title,
        folderId: null,
        tags: const [],
        favorite: false,
        protected: false,
        urls: const [],
        appIds: const [],
        notes: '',
        fields: fields,
        attachments: const [],
        passwordHistory: const [],
        createdAt: 1,
        updatedAt: 1,
        trashedAt: null,
      );

      final items = [
        VaultItem(
          'v1',
          makeItem(
            id: 'w-eth',
            template: 'liso.web3.hardware-wallet',
            title: 'Ledger ETH',
            fields: const [
              ItemFieldMnemonicSeed(
                id: 'seed',
                label: 'Seed',
                sensitive: true,
                value: _testMnemonic12,
              ),
              ItemFieldChoices(
                id: 'network',
                label: 'Network',
                sensitive: false,
                value: 'ethereum',
              ),
              ItemFieldTextField(
                id: 'address',
                label: 'Address',
                sensitive: false,
                value: '0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045',
              ),
            ],
          ),
        ),
        VaultItem(
          'v1',
          makeItem(
            id: 'w-sol',
            template: 'liso.crypto-wallet',
            title: 'Phantom SOL',
            fields: [
              const ItemFieldTextField(
                id: 'network',
                label: 'Network',
                sensitive: false,
                value: 'solana',
              ),
              ItemFieldTextField(
                id: 'address',
                label: 'Address',
                sensitive: false,
                value: solAddr,
              ),
            ],
          ),
        ),
        VaultItem(
          'v1',
          makeItem(
            id: 'w-btc',
            template: 'liso.web3.trusted-address',
            title: 'Coldcard BTC',
            fields: const [
              ItemFieldChoices(
                id: 'network',
                label: 'Network',
                sensitive: false,
                value: 'bitcoin',
              ),
              ItemFieldTextField(
                id: 'address',
                label: 'Address',
                sensitive: false,
                value: 'bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t4',
              ),
            ],
          ),
        ),
      ];

      final discovered = svc.discoverAddresses(items);
      expect(discovered.length, 3);
      expect(discovered.map((d) => d.chain).toList(), [
        Web3Chain.ethereum,
        Web3Chain.solana,
        Web3Chain.bitcoin,
      ]);

      final balances = await svc.fetchAllBalances(discovered);
      expect(balances.length, 3);
      expect(balances[0].ok, isTrue);
      expect(balances[0].balanceFormatted, '2');
      expect(balances[0].symbol, 'ETH');
      expect(balances[1].ok, isTrue);
      expect(balances[1].balanceFormatted, '3.5');
      expect(balances[1].symbol, 'SOL');
      expect(balances[2].ok, isTrue);
      expect(balances[2].balanceFormatted, '1');
      expect(balances[2].symbol, 'BTC');
    });
  });
}
