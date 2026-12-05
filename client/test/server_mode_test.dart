// SPDX-License-Identifier: AGPL-3.0-only
// The server mode screens watch must follow a finished move: the engine stays the same
// unlocked instance, so nothing else tells Settings and billing that Liso Cloud is now in use.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/state/providers.dart';

import 'helpers.dart';

void main() {
  test('adoptServer updates serverModeProvider for its watchers', () async {
    final c = ProviderContainer(
      overrides: testOverrides(prefs: await testPrefs()),
    );
    addTearDown(c.dispose);
    await c.read(lisoProvider.future);

    final seen = <ServerMode>[];
    c.listen(serverModeProvider, (_, m) => seen.add(m), fireImmediately: true);
    expect(seen, [ServerMode.localOnly]);

    c.read(lisoProvider.notifier).adoptServer(ServerMode.cloud);
    expect(c.read(serverModeProvider), ServerMode.cloud);
    expect(seen.last, ServerMode.cloud);
    expect(c.read(prefsProvider).serverMode, ServerMode.cloud);
  });
}
