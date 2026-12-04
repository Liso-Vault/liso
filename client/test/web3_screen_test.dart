// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso/features/web3/watch_only_screen.dart';
import 'package:liso/features/web3/web3_item_section.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

const _validMnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
const _trustedEth = '0xd8dA6BF26964aF9D7eEd9e03E53415D37aA96045';
const _poisonEth = '0xd8dA111111111111111111111111111111196045';

ItemRecord _walletItem({
  required String id,
  required String title,
  String templateId = 'liso.web3.hardware-wallet',
  String seed = _validMnemonic,
  String address = _trustedEth,
  String network = 'ethereum',
}) => ItemRecord(
  schema: 1,
  id: id,
  template: ItemTemplateRef(
    packId: 'dev.liso.web3-kit',
    templateId: templateId,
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
  fields: [
    if (seed.isNotEmpty)
      ItemFieldMnemonicSeed(
        id: 'seed',
        label: 'Recovery phrase',
        sensitive: true,
        value: seed,
      ),
    ItemFieldChoices(
      id: 'network',
      label: 'Network',
      sensitive: false,
      value: network,
    ),
    ItemFieldTextField(
      id: 'address',
      label: 'Public address',
      sensitive: false,
      value: address,
    ),
  ],
  attachments: const [],
  passwordHistory: const [],
  createdAt: 1,
  updatedAt: 1,
  trashedAt: null,
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await cr.ready();
  });

  testWidgets('Web3ItemSection validates BIP-39 seed and derives Solana offline', (
    tester,
  ) async {
    final item = _walletItem(
      id: 'i1',
      title: 'Cold Ledger',
      network: 'solana',
      address: Web3Tools.deriveSolanaAddress(_validMnemonic).address,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: Web3ItemSection(item: item, locked: false),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('web3.seed_check')), findsOneWidget);
    expect(find.textContaining('web3_seed_valid_detail'), findsOneWidget);
    expect(find.byKey(const Key('web3.derive_solana')), findsOneWidget);

    await tester.tap(find.byKey(const Key('web3.derive_solana')));
    await tester.pumpAndSettle();

    expect(find.textContaining("m/44'/501'/0'/0'"), findsOneWidget);
    expect(find.textContaining('web3_derived_matches'), findsOneWidget);
  });

  testWidgets('Web3WatchOnlyScreen detects exact match and address-poisoning lookalike', (
    tester,
  ) async {
    final store = MemoryLocalStore();
    final mockHttp = MockClient((req) async {
      return http.Response(
        jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0xde0b6b3a7640000'}),
        200,
      );
    });
    final liso = await Liso.open(
      LisoConfig(
        store: store,
        keyStore: InMemorySecureKeyStore(),
        httpClient: mockHttp,
        kdf: LisoKdfConfig.testing,
        kdfInIsolate: false,
        connectSocket: false,
      ),
    );
    addTearDown(liso.close);

    final vaultItems = [
      VaultItem('v1', _walletItem(id: 'i1', title: 'Treasury Safe')),
    ];

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lisoOrNullProvider.overrideWithValue(liso),
          itemsProvider(const ItemFilter()).overrideWithValue(vaultItems),
        ],
        child: const MaterialApp(home: Web3WatchOnlyScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Off by default.
    final sw = tester.widget<SwitchListTile>(
      find.byKey(const Key('web3.enable_switch')),
    );
    expect(sw.value, isFalse);
    expect(find.text('Treasury Safe'), findsOneWidget);

    // Exact match.
    await tester.enterText(
      find.byKey(const Key('web3.verify_input')),
      _trustedEth.toLowerCase(),
    );
    await tester.pump();
    expect(find.byKey(const Key('web3.verify_result.exact')), findsOneWidget);

    // Poisoning lookalike (same head + tail, different middle).
    await tester.enterText(
      find.byKey(const Key('web3.verify_input')),
      _poisonEth,
    );
    await tester.pump();
    expect(
      find.byKey(const Key('web3.verify_result.poisoningLookalike')),
      findsOneWidget,
    );

    // Enabling watch-only fetches public balance (1 ETH).
    await tester.tap(find.byKey(const Key('web3.enable_switch')));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 ETH'), findsOneWidget);
  });
}
