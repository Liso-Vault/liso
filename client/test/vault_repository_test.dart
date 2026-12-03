// SPDX-License-Identifier: AGPL-3.0-only
// Provider/repository level: account state, lock/unlock, item CRUD, folders, vaults, templates,
// OTP entries and the generator, on an in-memory SDK.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/settings/diagnostics_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import 'helpers.dart';

void main() {
  late ProviderContainer c;
  late Liso liso;

  setUp(() async {
    c = ProviderContainer(overrides: testOverrides(prefs: await testPrefs()));
    liso = await c.read(lisoProvider.future);
    // Widgets keep these alive in the app; tests listen the same way.
    c.listen(lisoStateProvider, (_, _) {});
    c.listen(vaultRepositoryProvider, (_, _) {});
  });

  tearDown(() => c.dispose());

  Future<VaultRepository> unlocked() async {
    await liso.createAccount(password: testPassword);
    await pumpEventQueue();
    final VaultRepository? repo = c.read(vaultRepositoryProvider);
    return repo!;
  }

  test('state follows create, lock and unlock; lock wipes keys', () async {
    expect(c.read(lisoStateProvider), LisoState.noAccount);
    final phrase = await liso.createAccount(password: testPassword);
    expect(phrase.split(' '), hasLength(12));
    await pumpEventQueue();
    expect(c.read(lisoStateProvider), LisoState.unlocked);
    expect(liso.isLocalOnly, isTrue);

    await liso.lock();
    await pumpEventQueue();
    expect(c.read(lisoStateProvider), LisoState.locked);
    expect(() => liso.keys, throwsA(isA<LisoLockedException>()));
    expect(c.read(vaultRepositoryProvider)!.ready, isFalse);

    await expectLater(
      liso.unlockWithPassword('wrong password'),
      throwsA(isA<LisoSdkException>()),
    );
    await liso.unlockWithPassword(testPassword);
    await pumpEventQueue();
    expect(c.read(lisoStateProvider), LisoState.unlocked);
  });

  test('item create, read, update, trash, restore, delete', () async {
    final repo = await unlocked();
    final vaultId = liso.personalVaultId;
    var item = repo.newItem('liso.login', title: 'GitHub');
    item = patchItem(item, {
      'fields': [
        for (final f in item.fields)
          f.toJson()['id'] == 'password' || f.toJson()['id'] == 'username'
              ? withFieldValue(
                  f,
                  f.toJson()['id'] == 'password' ? 's3cret!' : 'octocat',
                ).toJson()
              : f.toJson(),
      ],
    });
    final saved = await repo.save(vaultId, item);
    expect(repo.items(const ItemFilter()).map((v) => v.item.title), ['GitHub']);
    final found = repo.find(vaultId, saved.id)!.item;
    expect(
      found.fields.map(fieldValue),
      containsAll(<Object?>['octocat', 's3cret!']),
    );

    await repo.save(
      vaultId,
      patchItem(found, {
        'title': 'GitHub (work)',
        'tags': ['work'],
      }),
    );
    expect(repo.find(vaultId, saved.id)!.item.title, 'GitHub (work)');
    expect(repo.tags(), ['work']);
    expect(repo.items(const ItemFilter(query: 'work')), hasLength(1));
    expect(repo.items(const ItemFilter(query: 'nothing-matches')), isEmpty);

    await repo.setFavorite(vaultId, saved.id, true);
    expect(repo.items(const ItemFilter(favorites: true)), hasLength(1));

    await repo.trash(vaultId, saved.id);
    expect(repo.items(const ItemFilter()), isEmpty);
    expect(repo.items(const ItemFilter(trashed: true)), hasLength(1));
    await repo.restore(vaultId, saved.id);
    expect(repo.items(const ItemFilter()), hasLength(1));

    await repo.trash(vaultId, saved.id);
    await repo.deletePermanently(vaultId, saved.id);
    expect(repo.items(const ItemFilter(trashed: true)), isEmpty);
  });

  test('folders, extra local vaults and custom templates', () async {
    final repo = await unlocked();
    final folder = await liso.folders.create(liso.personalVaultId, 'Work');
    expect(repo.folders(liso.personalVaultId).map((f) => f.nameValue), [
      'Work',
    ]);

    final second = await repo.createVault('Family');
    expect(repo.vaults().map((v) => v.$2), containsAll(['Family']));
    expect(repo.vaultName(second), 'Family');
    expect(repo.canWrite(second), isTrue);
    final inSecond = await repo.save(
      second,
      repo.newItem('liso.secure-note', title: 'Wi-Fi'),
    );
    expect(repo.items(ItemFilter(vaultId: second)).single.item.id, inSecond.id);
    await repo.renameVault(second, 'Home');
    expect(repo.vaultName(second), 'Home');

    // Locking and unlocking keeps the extra vault readable (key wrapped by the AMK).
    await liso.lock();
    await liso.unlockWithPassword(testPassword);
    expect(repo.items(ItemFilter(vaultId: second)), hasLength(1));
    await repo.deleteVault(second);
    expect(repo.vaults().map((v) => v.$1.vaultId), isNot(contains(second)));

    final tpl = await repo.saveCustomTemplate(
      title: 'Locker',
      icon: 'lock',
      fields: [
        {'key': 'number', 'type': 'number', 'label': 'Number'},
        {'key': 'code', 'type': 'pin', 'label': 'Code', 'sensitive': true},
      ],
    );
    final templateId = tpl.definition.id;
    expect(repo.creatableTemplates().map((t) => t.id), contains(templateId));
    final item = repo.newItem(templateId, title: 'Gym');
    expect(item.fields, hasLength(2));
    final saved = await repo.save(
      liso.personalVaultId,
      patchItem(item, {'folder_id': folder.id}),
    );
    expect(
      repo.items(ItemFilter(folderId: folder.id)).single.item.id,
      saved.id,
    );
    expect(repo.templateFor(saved)!.title, 'Locker');
  });

  test('OTP entries and HOTP counter', () async {
    final repo = await unlocked();
    final item = await liso.items.create(
      templateId: 'liso.authenticator',
      title: 'Example',
      values: {
        'totp': const TotpValue(
          secret: 'JBSWY3DPEHPK3PXP',
          algorithm: OtpAlgorithm.sha1,
          digits: 6,
          period: 30,
        ).toJson(),
      },
    );
    final entries = repo.otpEntries();
    expect(entries.single.item.id, item.id);
    expect(Otp.totp(entries.single.totp!), matches(RegExp(r'^\d{6}$')));
  });

  test('generator: options, entropy and history', () async {
    await unlocked();
    final pw = liso.generator.generate(const GeneratorOptions(length: 24));
    expect(pw.value, hasLength(24));
    expect(pw.entropyBits, greaterThan(100));
    final phrase = liso.generator.generate(
      const GeneratorOptions(mode: GeneratorMode.passphrase, words: 5),
    );
    expect(phrase.value.split('-'), hasLength(5));
    final pin = liso.generator.generate(
      const GeneratorOptions(mode: GeneratorMode.pin, length: 6),
    );
    expect(pin.value, matches(RegExp(r'^\d{6}$')));
    await liso.generator.addToHistory(pw, usedFor: 'test');
    expect(liso.generator.history().map((h) => h.value), contains(pw.value));
  });

  test('Travel Mode hides vaults, items, diagnostics counts, and protects hidden trash on emptyTrash', () async {
    final repo = await unlocked();
    final personal = liso.personalVaultId;
    final travelVault = newUuidV7();
    final vk = cr.generateKey();
    await liso.engine.upsertVault(
      StoredVault(
        vaultId: travelVault,
        kind: VaultKind.personal.wire,
        role: VaultRole.owner.wire,
        ownerAccountId: liso.accountId,
        currentEpoch: 1,
        sealedKeys: {
          '1': personalVaultKeyEntry(
            amk: liso.keys.amk,
            vaultId: travelVault,
            vaultKey: vk,
          ),
        },
        localOnly: true,
      ),
    );

    final secretItem = await liso.items.create(
      vaultId: personal,
      templateId: 'liso.login',
      title: 'Hidden Secret',
      values: {'password': 'secret'},
    );
    final hiddenTrashed = await liso.items.create(
      vaultId: personal,
      templateId: 'liso.login',
      title: 'Hidden Trashed',
      values: {'password': 'secret'},
    );
    await liso.items.trash(personal, hiddenTrashed.id);

    final safeItem = await liso.items.create(
      vaultId: travelVault,
      templateId: 'liso.login',
      title: 'Travel Safe Item',
      values: {'password': 'safe'},
    );

    await liso.travelMode.setVaultSafe(travelVault, safe: true);
    await liso.travelMode.enable();

    expect(repo.vaults().map((v) => v.$1.vaultId), [travelVault]);
    expect(repo.defaultVaultId(), travelVault);
    expect(repo.items(const ItemFilter()).map((vi) => vi.item.id), [safeItem.id]);
    expect(repo.find(personal, secretItem.id), isNull);

    // Diagnostics counts must not leak hidden vaults or items
    final diag = await buildRedactedDiagnostics(
      liso: liso,
      serverMode: 'localOnly',
      socketState: 'disconnected',
      packs: const [],
    );
    final counts = diag['counts']! as Map<String, Object?>;
    expect(counts['vaults'], 1);
    expect(counts['items'], 1);

    // emptyTrash while Travel Mode is ON must NOT delete hidden vault's trash!
    expect(await repo.emptyTrash(), 0);
    await liso.travelMode.disable();
    expect(
      liso.items.list(vaultId: personal, trashed: true).map((vi) => vi.item.id),
      contains(hiddenTrashed.id),
    );
  });
}
