// SPDX-License-Identifier: AGPL-3.0-only
// The agent approval sheet and its presenter: verbs (red for exec/delete/share/external),
// "Approve for 15 min" only for grantable actions, "Deny and pause" only for remote prompts,
// countdown expiry, oldest-first queue with "N more waiting", re-authentication before
// approving (unlocked and locked), and the desktop alert while the window is hidden.
import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodCall;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/core/recent_auth.dart';
import 'package:liso/features/agents/agent_bridge.dart' show sanitizeAgentText;
import 'package:liso/features/agents/approval_island.dart';
import 'package:liso/features/agents/approval_queue.dart';
import 'package:liso/features/agents/approval_sheet.dart' show approvalHeadline;
import 'package:liso/features/tray/desktop_bridge.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso/features/tray/quick_panel_controller.dart';
import 'package:liso/features/tray/system_notifier.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

typedef _Answer = (ApprovalDecision, int, int);

ApprovalPrompt _prompt(
  List<_Answer> answers, {
  String id = 'local:1',
  String action = 'read',
  ApprovalSource source = ApprovalSource.local,
  DateTime? receivedAt,
  DateTime? expiresAt,
  String? title = 'GitHub',
  String? reason = 'Push the release\u202e branch',
}) => ApprovalPrompt(
  id: id,
  source: source,
  action: action,
  tool: 'get_secret',
  profile: 'dev',
  clientName: 'Claude Code',
  clientVersion: '1.0',
  machine: source == ApprovalSource.remote ? 'MacBook Pro (macOS)' : null,
  itemTitle: title,
  vault: 'Personal',
  folder: 'Development',
  field: 'password',
  reason: reason,
  receivedAt: receivedAt,
  expiresAt: expiresAt ?? DateTime.now().add(const Duration(minutes: 2)),
  grantable: action == 'read' || action == 'write',
  answer: (d, g, p) async => answers.add((d, g, p)),
);

/// A desktop OS layer whose window is hidden in the tray.
class _HiddenBridge extends NoDesktopBridge {
  _HiddenBridge();
  final calls = <String>[];
  bool visible = false;

  @override
  bool get isSupported => true;
  @override
  bool get windowVisible => visible;
  @override
  Future<void> showMainWindow() async {
    calls.add('showMain');
    visible = true;
  }

  @override
  Future<void> setTrayBadge(int count, {String? tooltip}) async =>
      calls.add('badge $count');
}

class _FakeNotifier implements SystemNotifier {
  final shown = <String>[];
  final removed = <String>[];
  final tapsCtl = StreamController<String>.broadcast();

  @override
  Stream<String> get taps => tapsCtl.stream;

  @override
  bool get isSupported => true;
  @override
  Future<bool> show({
    required String tag,
    required String title,
    required String body,
  }) async {
    shown.add('$tag|$title|$body');
    return true;
  }

  @override
  Future<void> remove(String tag) async => removed.add(tag);
}

/// The app with no account (it sits on the welcome route), or with an account, unlocked
/// unless [locked].
Future<ProviderContainer> _pump(
  WidgetTester tester, {
  bool account = false,
  bool locked = false,
  bool keepRecentAuth = false,
  List<Override> extra = const [],
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore();
  if (account) {
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
  }
  final prefs = await testPrefs({'auto_lock_seconds': 0});
  final c = await pumpLisoApp(tester, [
    ...testOverrides(prefs: prefs, store: store, keyStore: keys),
    ...extra,
  ]);
  if (account && !locked) {
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    expect(c.read(lisoStateProvider), LisoState.unlocked);
    // The unlock above would let the next read/write approval skip its prompt (< 10 s).
    if (!keepRecentAuth) c.read(recentAuthProvider).clear();
  }
  return c;
}

AgentApprovalQueue _queue(ProviderContainer c) =>
    c.read(agentApprovalQueueProvider.notifier);

final _sheet = find.byKey(const Key('agent_approval.sheet'));

Future<void> _confirmPassword(WidgetTester tester) async {
  final field = find.descendant(
    of: find.byType(AdaptiveDialogSurface),
    matching: find.byType(TextField),
  );
  expect(field, findsOneWidget, reason: 'the password re-authentication');
  await tester.enterText(field, testPassword);
  await tester.pump();
  await tester.tap(find.text(t('confirm')));
  await settle(tester, rounds: 15);
}

void main() {
  testWidgets('opens over a non-agents route, with the request details', (
    tester,
  ) async {
    final answers = <_Answer>[];
    final c = await _pump(tester);
    expect(
      c.read(routerProvider).routerDelegate.currentConfiguration.uri.path,
      '/welcome',
    );
    _queue(c).add(_prompt(answers));
    await settle(tester);
    expect(_sheet, findsOneWidget);
    expect(find.text('Read a secret'), findsOneWidget);
    expect(find.textContaining('Claude Code'), findsWidgets);
    expect(find.textContaining('1.0'), findsOneWidget);
    expect(find.byKey(const Key('agent_approval.item')), findsOneWidget);
    expect(find.textContaining('Personal › Development'), findsOneWidget);
    expect(find.textContaining('this computer'), findsOneWidget);
    // untrusted text: quoted, bidi override replaced
    expect(find.text('"Push the release  branch"'), findsOneWidget);
    expect(find.byKey(const Key('agent_approval.more_waiting')), findsNothing);

    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(_sheet, findsNothing);
    expect(answers, [(ApprovalDecision.deny, 0, 0)]);
    final log = c.read(agentApprovalActivityProvider);
    expect(log.single.outcome, ApprovalOutcome.denied);
    expect(log.single.itemTitle, 'GitHub');
  });

  testWidgets(
    'headlines; a sensitive chip for exec, delete, share and external',
    (tester) async {
      final c = await _pump(tester);
      const titles = {
        'read': 'Read a secret',
        'write': 'Change an item',
        'create': 'Create an item',
        'delete': 'Delete something',
        'share': 'Change sharing',
        'exec': 'Run a command with your secrets',
        'external': 'Check a password online',
      };
      for (final e in titles.entries) {
        final answers = <_Answer>[];
        _queue(c).add(_prompt(answers, id: 'local:${e.key}', action: e.key));
        await settle(tester);
        final title = tester.widget<Text>(
          find.byKey(const Key('agent_approval.title')),
        );
        expect(title.data, e.value);
        final sensitive = {
          'exec',
          'delete',
          'share',
          'external',
        }.contains(e.key);
        expect(
          find.byKey(const Key('agent_approval.sensitive')),
          sensitive ? findsOneWidget : findsNothing,
          reason: '${e.key} sensitive: $sensitive',
        );
        await tester.tap(find.byKey(const Key('agent_approval.deny')));
        await settle(tester);
        expect(answers.single.$1, ApprovalDecision.deny);
      }
    },
  );

  testWidgets('"Approve for 15 min" only for grantable actions', (
    tester,
  ) async {
    final c = await _pump(tester);
    for (final (action, grantable) in [
      ('read', true),
      ('write', true),
      ('create', false),
      ('exec', false),
    ]) {
      _queue(c).add(_prompt([], id: 'local:$action', action: action));
      await settle(tester);
      expect(
        find.byKey(const Key('agent_approval.approve_for')),
        grantable ? findsOneWidget : findsNothing,
        reason: action,
      );
      expect(find.byKey(const Key('agent_approval.approve')), findsOneWidget);
      await tester.tap(find.byKey(const Key('agent_approval.deny')));
      await settle(tester);
    }
  });

  testWidgets('tool headlines beat the action (sign_data travels as exec)', (
    tester,
  ) async {
    expect(
      approvalHeadline(
        ApprovalPrompt(
          id: 'local:s',
          source: ApprovalSource.local,
          action: 'exec',
          tool: 'sign_data',
          profile: 'p',
          expiresAt: DateTime.now().add(const Duration(minutes: 1)),
          grantable: false,
          answer: (_, _, _) async {},
        ),
      ),
      'Sign a message with your Liso identity',
    );
  });

  testWidgets('"Deny and pause" only for remote prompts', (tester) async {
    final c = await _pump(tester);
    final local = <_Answer>[];
    _queue(c).add(_prompt(local));
    await settle(tester);
    expect(find.byKey(const Key('agent_approval.deny_pause')), findsNothing);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);

    final remote = <_Answer>[];
    _queue(c)
        .add(_prompt(remote, id: 'remote:1', source: ApprovalSource.remote));
    await settle(tester);
    expect(find.textContaining('MacBook Pro (macOS)'), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('agent_approval.deny_pause')),
    );
    await tester.tap(find.byKey(const Key('agent_approval.deny_pause')));
    await settle(tester);
    expect(_sheet, findsNothing);
    expect(remote, [(ApprovalDecision.deny, 0, 3600)]);
    expect(
      c.read(agentApprovalActivityProvider).first.outcome,
      ApprovalOutcome.deniedAndPaused,
    );
  });

  testWidgets('a failed answer shows its error inside the sheet', (
    tester,
  ) async {
    final c = await _pump(tester);
    var calls = 0;
    _queue(c).add(
      ApprovalPrompt(
        id: 'remote:9',
        source: ApprovalSource.remote,
        action: 'read',
        tool: 'get_secret',
        profile: 'dev',
        clientName: 'Claude Code',
        itemTitle: 'GitHub',
        expiresAt: DateTime.now().add(const Duration(minutes: 2)),
        grantable: true,
        answer: (_, _, _) async {
          if (calls++ == 0) throw StateError('offline');
        },
      ),
    );
    await settle(tester);
    expect(find.byKey(const Key('agent_approval.error')), findsNothing);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    // Shown in the sheet, not in a snack bar hidden behind it; the request stays open.
    expect(_sheet, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('agent_approval.error')),
        matching: find.text(t('agent_approval_send_failed')),
      ),
      findsOneWidget,
    );
    expect(find.byType(SnackBar), findsNothing);
    // A retry clears it and goes through.
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(_sheet, findsNothing);
    expect(calls, 2);
  });

  testWidgets('a local prompt never sends a pause, even when asked', (
    tester,
  ) async {
    final c = await _pump(tester);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await tester.runAsync(
      () => _queue(c).answer('local:1', ApprovalDecision.deny, pause: true),
    );
    expect(answers, [(ApprovalDecision.deny, 0, 0)]);
    await settle(tester);
  });

  testWidgets('countdown expiry closes the sheet with "Request expired"', (
    tester,
  ) async {
    final c = await _pump(tester);
    var clock = DateTime(2026, 12, 4, 10);
    _queue(c).now = () => clock;
    final answers = <_Answer>[];
    _queue(c).add(
      _prompt(
        answers,
        receivedAt: clock,
        expiresAt: clock.add(const Duration(seconds: 90)),
      ),
    );
    await settle(tester);
    expect(find.text('1:30'), findsOneWidget);
    clock = clock.add(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1:00'), findsOneWidget);
    clock = clock.add(const Duration(seconds: 61));
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(_sheet, findsNothing);
    expect(find.text('Request expired'), findsOneWidget);
    expect(answers, isEmpty);
    expect(_queue(c).state, isEmpty);
    expect(
      c.read(agentApprovalActivityProvider).single.outcome,
      ApprovalOutcome.expired,
    );
  });

  testWidgets('oldest first, one at a time, with "N more waiting"', (
    tester,
  ) async {
    final c = await _pump(tester);
    final now = DateTime.now();
    final answers = <_Answer>[];
    _queue(c)
      ..add(
        _prompt(
          answers,
          id: 'local:new',
          title: 'Newer',
          receivedAt: now.add(const Duration(seconds: 2)),
        ),
      )
      ..add(_prompt(answers, id: 'local:old', title: 'Older', receivedAt: now))
      ..add(
        _prompt(
          answers,
          id: 'local:mid',
          title: 'Middle',
          receivedAt: now.add(const Duration(seconds: 1)),
        ),
      );
    await settle(tester);
    expect(_sheet, findsOneWidget);
    expect(find.text('Older'), findsOneWidget);
    expect(find.text('2 more waiting'), findsOneWidget);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(_sheet, findsOneWidget);
    expect(find.text('Middle'), findsOneWidget);
    expect(find.text('1 more waiting'), findsOneWidget);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(find.text('Newer'), findsOneWidget);
    expect(find.byKey(const Key('agent_approval.more_waiting')), findsNothing);
    // the source withdraws it: the sheet closes without an answer
    _queue(c).remove('local:new');
    await settle(tester);
    expect(_sheet, findsNothing);
    expect(answers, hasLength(2));
    expect(
      c.read(agentApprovalActivityProvider).first.outcome,
      ApprovalOutcome.cancelled,
    );
  });

  testWidgets('approving exec re-authenticates first', (tester) async {
    final c = await _pump(tester, account: true);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers, action: 'exec'));
    await settle(tester);
    await tester.tap(find.byKey(const Key('agent_approval.approve')));
    await settle(tester);
    expect(answers, isEmpty, reason: 'no answer before re-authentication');
    await _confirmPassword(tester);
    expect(answers, [(ApprovalDecision.approve, 0, 0)]);
    expect(_sheet, findsNothing);
  });

  testWidgets('cancelled re-authentication keeps the request open', (
    tester,
  ) async {
    final c = await _pump(tester, account: true);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await settle(tester);
    await tester.tap(find.byKey(const Key('agent_approval.approve_for')));
    await settle(tester);
    await tester.tap(find.text(t('cancel')));
    await settle(tester);
    expect(answers, isEmpty);
    expect(_sheet, findsOneWidget);
    expect(find.text(t('agent_approval_reauth_failed')), findsOneWidget);
    await tester.tap(find.byKey(const Key('agent_approval.approve_for')));
    await settle(tester);
    await _confirmPassword(tester);
    expect(answers, [(ApprovalDecision.approve, 900, 0)]);
  });

  testWidgets('a read right after unlock skips the second prompt, once', (
    tester,
  ) async {
    final c = await _pump(tester, account: true, keepRecentAuth: true);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await settle(tester);
    await tester.tap(find.byKey(const Key('agent_approval.approve')));
    await settle(tester);
    expect(answers, [(ApprovalDecision.approve, 0, 0)], reason: 'no prompt');
    expect(find.byType(AdaptiveDialogSurface), findsNothing);
    // The grace was used up: the next approval asks again.
    final more = <_Answer>[];
    _queue(c).add(_prompt(more, id: 'local:2', action: 'write'));
    await settle(tester);
    await tester.tap(find.byKey(const Key('agent_approval.approve')));
    await settle(tester);
    expect(more, isEmpty);
    await _confirmPassword(tester);
    expect(more, [(ApprovalDecision.approve, 0, 0)]);
  });

  testWidgets('strong actions ask even right after unlock', (tester) async {
    final c = await _pump(tester, account: true, keepRecentAuth: true);
    for (final action in ['exec', 'delete', 'share', 'external', 'other']) {
      c.read(recentAuthProvider).mark();
      final answers = <_Answer>[];
      _queue(c).add(_prompt(answers, id: 'local:$action', action: action));
      await settle(tester);
      await tester.tap(find.byKey(const Key('agent_approval.approve')));
      await settle(tester);
      expect(answers, isEmpty, reason: '$action needs its own re-auth');
      await _confirmPassword(tester);
      expect(answers, [(ApprovalDecision.approve, 0, 0)], reason: action);
    }
  });

  testWidgets('the grace ends 10 s after the unlock', (tester) async {
    var now = DateTime(2026, 12, 4, 12);
    final recent = RecentAuth(clock: () => now);
    final c = await _pump(
      tester,
      account: true,
      keepRecentAuth: true,
      extra: [recentAuthProvider.overrideWithValue(recent)],
    );
    expect(recent.lastAt, now, reason: 'the unlock screen marks it');
    now = now.add(approvalReauthGrace);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await settle(tester);
    await tester.tap(find.byKey(const Key('agent_approval.approve')));
    await settle(tester);
    expect(answers, isEmpty, reason: '10 s later it asks again');
    await _confirmPassword(tester);
    expect(answers, [(ApprovalDecision.approve, 0, 0)]);
    // A successful re-authentication counts too.
    expect(recent.lastAt, now);
  });

  testWidgets('a locked app shows the sheet and approves after re-auth', (
    tester,
  ) async {
    final c = await _pump(tester, account: true, locked: true);
    expect(c.read(lisoStateProvider), LisoState.locked);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await settle(tester);
    expect(_sheet, findsOneWidget);
    expect(find.byKey(const Key('agent_approval.locked')), findsOneWidget);
    await tester.tap(find.byKey(const Key('agent_approval.approve')));
    await settle(tester);
    await _confirmPassword(tester);
    expect(answers, [(ApprovalDecision.approve, 0, 0)]);
    expect(c.read(lisoStateProvider), LisoState.locked);
  });

  testWidgets('locking keeps the pending request and its sheet', (
    tester,
  ) async {
    final c = await _pump(tester, account: true);
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await settle(tester);
    expect(_sheet, findsOneWidget);
    await tester.runAsync(() => c.read(lisoOrNullProvider)!.lock());
    await settle(tester, rounds: 15);
    expect(c.read(lisoStateProvider), LisoState.locked);
    expect(_queue(c).state, hasLength(1));
    expect(_sheet, findsOneWidget);
    expect(answers, isEmpty);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(answers, [(ApprovalDecision.deny, 0, 0)]);
  });

  testWidgets('activity: lock drops item titles, sign-out clears the list', (
    tester,
  ) async {
    final c = await _pump(tester, account: true);
    final activity = c.read(agentApprovalActivityProvider.notifier);
    activity.record(_prompt([]), ApprovalOutcome.approved);
    expect(c.read(agentApprovalActivityProvider).single.itemTitle, 'GitHub');
    await tester.runAsync(() => c.read(lisoOrNullProvider)!.lock());
    await settle(tester, rounds: 15);
    expect(c.read(lisoStateProvider), LisoState.locked);
    final kept = c.read(agentApprovalActivityProvider).single;
    expect(kept.itemTitle, isNull);
    expect(kept.tool, 'get_secret');
    expect(kept.outcome, ApprovalOutcome.approved);
    await tester.runAsync(() => c.read(lisoOrNullProvider)!.signOut());
    await settle(tester, rounds: 15);
    expect(c.read(lisoStateProvider), LisoState.noAccount);
    expect(c.read(agentApprovalActivityProvider), isEmpty);
  });

  test('sanitizeAgentText removes the Arabic letter mark and other format characters', () {
    expect(
      sanitizeAgentText('a\u061cb\u202ec\u2028d\u2066e\ufefff'),
      'a b c d e f',
    );
  });

  testWidgets('desktop, window hidden: notification, window shown, badge', (
    tester,
  ) async {
    final bridge = _HiddenBridge();
    final notifier = _FakeNotifier();
    final c = await _pump(
      tester,
      extra: [
        desktopBridgeProvider.overrideWithValue(bridge),
        systemNotifierProvider.overrideWithValue(notifier),
      ],
    );
    final answers = <_Answer>[];
    _queue(c).add(_prompt(answers));
    await settle(tester);
    expect(notifier.shown, [
      'local:1|Claude Code wants to read a secret|GitHub',
    ]);
    expect(bridge.calls, containsAllInOrder(['badge 1', 'showMain']));
    expect(_sheet, findsOneWidget);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(bridge.calls.last, 'badge 0');
    expect(notifier.removed, ['local:1']);
  });

  testWidgets(
    'Mac notch: requests go to the island, not a notification or the window',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final states = <Map<Object?, Object?>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ApprovalIsland.channel,
        (MethodCall call) async {
          if (call.method == 'state') states.add(call.arguments as Map);
          return true;
        },
      );
      final bridge = _HiddenBridge();
      final notifier = _FakeNotifier();
      final c = await _pump(
        tester,
        extra: [
          desktopBridgeProvider.overrideWithValue(bridge),
          systemNotifierProvider.overrideWithValue(notifier),
        ],
      );
      final answers = <_Answer>[];
      final prompt = _prompt(
        answers,
        id: 'remote:5',
        source: ApprovalSource.remote,
      );
      _queue(c).add(prompt);
      await settle(tester);
      final req = (states.last['requests']! as List).single as Map;
      expect(req['id'], 'remote:5');
      expect(req['headline'], approvalHeadline(prompt));
      expect(req['item'], contains('GitHub'));
      expect(req['reason'], isNotEmpty);
      expect(req['profile_tool'], isNotEmpty);
      expect(req['grantable'], isTrue);
      expect(req['can_pause'], isTrue);
      expect(notifier.shown, isEmpty);
      expect(bridge.calls, isNot(contains('showMain')));

      // Approving needs Touch ID; without it the window comes forward and nothing is sent.
      await c
          .read(approvalIslandProvider.notifier)
          .answer('remote:5', approve: true);
      await settle(tester);
      expect(answers, isEmpty);
      expect(bridge.calls, contains('showMain'));

      // Deny and pause straight from the notch.
      await c
          .read(approvalIslandProvider.notifier)
          .answer('remote:5', approve: false, pause: true);
      await settle(tester);
      expect(answers, [(ApprovalDecision.deny, 0, 3600)]);
      expect(states.last['requests'], isEmpty);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        ApprovalIsland.channel,
        null,
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('clicking the notification brings the window back', (
    tester,
  ) async {
    final bridge = _HiddenBridge();
    final notifier = _FakeNotifier();
    final c = await _pump(
      tester,
      extra: [
        desktopBridgeProvider.overrideWithValue(bridge),
        systemNotifierProvider.overrideWithValue(notifier),
      ],
    );
    _queue(c).add(_prompt([]));
    await settle(tester);
    expect(bridge.calls.where((e) => e == 'showMain'), hasLength(1));
    // The user hid the window again, then clicked the notification.
    bridge.visible = false;
    notifier.tapsCtl.add('local:1');
    await settle(tester);
    expect(bridge.calls.where((e) => e == 'showMain'), hasLength(2));
    expect(_sheet, findsOneWidget);
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
  });

  testWidgets('desktop, window visible: no notification', (tester) async {
    final bridge = _HiddenBridge()..visible = true;
    final notifier = _FakeNotifier();
    final c = await _pump(
      tester,
      extra: [
        desktopBridgeProvider.overrideWithValue(bridge),
        systemNotifierProvider.overrideWithValue(notifier),
      ],
    );
    _queue(c).add(_prompt([]));
    await settle(tester);
    expect(notifier.shown, isEmpty);
    expect(bridge.calls, isNot(contains('showMain')));
    expect(bridge.calls, contains('badge 1'));
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
  });
}
