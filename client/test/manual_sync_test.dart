// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/state/providers.dart';

void main() {
  test(
    'a manual sync shows as running, ignores a second tap, then clears',
    () async {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final gate = Completer<void>();
      var runs = 0;
      final first = c.read(manualSyncProvider.notifier).run(() {
        runs++;
        return gate.future;
      });
      expect(c.read(manualSyncProvider), isTrue);
      await c.read(manualSyncProvider.notifier).run(() async => runs++);
      expect(runs, 1);
      gate.complete();
      await first;
      expect(c.read(manualSyncProvider), isFalse);
    },
  );

  test('a failed sync still clears the spinner and rethrows', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    await expectLater(
      c
          .read(manualSyncProvider.notifier)
          .run(() async => throw StateError('x')),
      throwsStateError,
    );
    expect(c.read(manualSyncProvider), isFalse);
  });
}
