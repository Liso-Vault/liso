// SPDX-License-Identifier: AGPL-3.0-only
// The AI Agents page's status card: a sandbox refusal (EPERM from binding the approval
// socket) asks for the CLI folder instead of showing the raw error, other failures offer
// Try Again with the error behind Details, and a running link says it's ready.
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/agents/agents_controller.dart';
import 'package:liso/features/agents/agents_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The page only exists on desktop.
final _mac = TargetPlatformVariant.only(TargetPlatform.macOS);

class _Fixed extends AgentsController {
  _Fixed(this.fixed);
  final AgentsState fixed;
  int retries = 0;
  int picks = 0;

  @override
  AgentsState build() => fixed;
  @override
  void refresh() {}
  @override
  Future<void> retry() async => retries++;
  @override
  Future<void> chooseFolder() async => picks++;
}

Future<_Fixed> _pump(WidgetTester tester, AgentsState s) async {
  tester.view
    ..physicalSize = const Size(1000, 1400)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  await tester.runAsync(() => initLocalization(quiet: true));
  final fake = _Fixed(s);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          overrides: [agentsProvider.overrideWith(() => fake)],
          child: Builder(
            builder: (c) => MaterialApp(
              localizationsDelegates: c.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: c.l10nLocale,
              home: const AgentsScreen(),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  return fake;
}

void main() {
  test('sandbox refusals count as a blocked folder', () {
    const eperm = OSError('Operation not permitted', 1);
    expect(
      sandboxBlocked(
        const SocketException('Failed to create server socket', osError: eperm),
      ),
      isTrue,
    );
    expect(sandboxBlocked(const FileSystemException('x', '/p', eperm)), isTrue);
    expect(
      sandboxBlocked(
        const FileSystemException('x', '/p', OSError('Permission denied', 13)),
      ),
      isTrue,
    );
    expect(
      sandboxBlocked(
        const SocketException('in use', osError: OSError('Address in use', 48)),
      ),
      isFalse,
    );
    expect(sandboxBlocked(StateError('x')), isFalse);
  }, testOn: 'mac-os || linux');

  testWidgets('a blocked folder asks for the folder, not a raw error', (
    tester,
  ) async {
    final fake = await _pump(
      tester,
      const AgentsState(
        configDir: '/Users/me/Library/Application Support/liso',
        socketPath: '/Users/me/Library/Application Support/liso/run/a.sock',
        linked: true,
        folderBlocked: true,
        error: 'Operation not permitted',
      ),
    );
    expect(find.byKey(const Key('agents.status.needsFolder')), findsOneWidget);
    expect(find.text(t('agents_status_folder_title')), findsOneWidget);
    expect(
      find.text('/Users/me/Library/Application Support/liso'),
      findsOneWidget,
    );
    expect(find.text('Operation not permitted'), findsNothing);
    // profiles and tokens say why they're empty
    expect(find.text(t('agents_needs_folder')), findsNWidgets(3));
    await tester.tap(find.byKey(const Key('agents.status.choose_folder')));
    expect(fake.picks, 1);
    await tester.tap(find.byKey(const Key('agents.status.details')));
    await tester.pump();
    expect(find.byKey(const Key('agents.status.error')), findsOneWidget);
  }, variant: _mac);

  testWidgets('another failure offers Try Again', (tester) async {
    final fake = await _pump(
      tester,
      const AgentsState(
        configDir: '/c',
        socketPath: '/c/run/a.sock',
        linked: true,
        error: 'Address already in use',
      ),
    );
    expect(find.byKey(const Key('agents.status.failed')), findsOneWidget);
    expect(find.text('Address already in use'), findsNothing);
    await tester.tap(find.byKey(const Key('agents.status.retry')));
    expect(fake.retries, 1);
  }, variant: _mac);

  testWidgets('a running link is ready', (tester) async {
    await _pump(
      tester,
      const AgentsState(
        configDir: '/c',
        socketPath: '/c/run/a.sock',
        linked: true,
        listening: true,
      ),
    );
    expect(find.byKey(const Key('agents.status.ready')), findsOneWidget);
    expect(find.byKey(const Key('agents.status.unlink')), findsOneWidget);
    expect(find.byKey(const Key('agents.status.retry')), findsNothing);
  }, variant: _mac);
}
