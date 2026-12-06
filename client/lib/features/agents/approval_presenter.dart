// SPDX-License-Identifier: AGPL-3.0-only
// Shows agent approval requests wherever the user is (plan §4.2): mounted above the router, it
// opens the sheet on the root navigator over any route, one request at a time, oldest first.
// On desktop, while the window is hidden in the tray (or is the quick panel), a new request
// brings the main window back and posts a system notification; the tray icon carries the
// waiting count.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;
import 'package:material_ui/material_ui.dart';

import '../../app/router.dart' show routerProvider;
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart' show mediumBreakpoint;
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import '../tray/quick_panel_controller.dart';
import '../tray/system_notifier.dart';
import 'agent_bridge.dart' show sanitizeAgentText;
import 'agents_controller.dart';
import 'approval_island.dart';
import 'approval_queue.dart';
import 'approval_sheet.dart';
import 'remote_approvals_controller.dart';

class AgentApprovalPresenter extends ConsumerStatefulWidget {
  const AgentApprovalPresenter({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<AgentApprovalPresenter> createState() =>
      _AgentApprovalPresenterState();
}

class _AgentApprovalPresenterState
    extends ConsumerState<AgentApprovalPresenter> {
  /// The prompt id whose sheet is open.
  String? _showing;
  bool _scheduled = false;
  final Set<String> _seen = {};
  final Set<String> _notified = {};

  StreamSubscription<String>? _taps;

  @override
  void initState() {
    super.initState();
    _schedule();
    // A click on a request's system notification (macOS, Linux): the window comes forward and
    // the sheet opens there.
    try {
      _taps = ref
          .read(systemNotifierProvider)
          .taps
          .listen(
            (_) => unawaited(_onNotificationTap()),
            onError: (Object _) {},
          );
    } on Object {
      _taps = null;
    }
  }

  @override
  void dispose() {
    unawaited(_taps?.cancel());
    super.dispose();
  }

  Future<void> _onNotificationTap() async {
    if (!mounted) return;
    final bridge = ref.read(desktopBridgeProvider);
    if (bridge.isSupported) {
      try {
        await ref.read(quickPanelProvider.notifier).openMain();
      } on Object {
        // the window stays where it is; the sheet still opens
      }
    }
    if (mounted) _schedule();
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    final binding = WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _scheduled = false;
        if (mounted) unawaited(_maybeShow());
      });
    // A request can arrive while the app sits idle in front (socket event, foreground push):
    // nothing else asks for a frame then, so the callback above would wait for the next touch.
    binding.ensureVisualUpdate();
  }

  BuildContext? get _navContext {
    try {
      return ref
          .read(routerProvider)
          .routerDelegate
          .navigatorKey
          .currentContext;
    } on Object {
      return null;
    }
  }

  Future<void> _maybeShow() async {
    if (_showing != null) return;
    final queue = ref.read(agentApprovalQueueProvider.notifier);
    final p = queue.current;
    if (p == null) return;
    final nav = _navContext;
    if (nav == null || !nav.mounted) {
      _schedule(); // the router is not up yet
      return;
    }
    final id = p.id;
    _showing = id;
    void gone() {
      if (_showing != id) return;
      _showing = null;
      if (mounted) _schedule();
    }

    ApprovalSheetResult? result;
    try {
      // Phones and narrow windows: a bottom sheet within thumb reach. Wider: a dialog.
      final phone = MediaQuery.sizeOf(nav).width < mediumBreakpoint;
      Widget sheet(BuildContext _) => PopScope(
        canPop: false,
        child: AgentApprovalSheet(
          key: ValueKey('agent_approval.$id'),
          prompt: p,
          onGone: gone,
          asBottomSheet: phone,
        ),
      );
      // Drop the keyboard of a field the user was typing in; closing the prompt must not
      // bring it back.
      FocusManager.instance.primaryFocus?.unfocus();
      result = phone
          ? await showModalBottomSheet<ApprovalSheetResult>(
              context: nav,
              useRootNavigator: true,
              isScrollControlled: true,
              useSafeArea: true,
              // Answered with a button only: no swipe or tap outside.
              isDismissible: false,
              enableDrag: false,
              shape: const RoundedRectangleBorder(
                borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
              ),
              builder: sheet,
            )
          : await showDialog<ApprovalSheetResult>(
              context: nav,
              useRootNavigator: true,
              barrierDismissible: false,
              builder: sheet,
            );
    } on Object {
      result = null;
    }
    gone();
    if (!mounted) return;
    final ctx = _navContext;
    if (ctx == null || !ctx.mounted) return;
    switch (result) {
      case ApprovalSheetResult.expired:
        showSnack(ctx, t('agent_approval_expired'));
      case ApprovalSheetResult.closed:
        final a = ref
            .read(agentApprovalActivityProvider.notifier)
            .forPrompt(id);
        if (a?.outcome == ApprovalOutcome.answeredElsewhere &&
            a?.approver != null) {
          showSnack(
            ctx,
            t(
              'agent_approval_answered_elsewhere',
              args: {'device': sanitizeAgentText(a!.approver, 80) ?? '?'},
            ),
          );
        }
      case ApprovalSheetResult.answered || null:
        break;
    }
  }

  void _onQueue(List<ApprovalPrompt> prev, List<ApprovalPrompt> next) {
    final ids = {for (final p in next) p.id};
    for (final p in next) {
      if (_seen.add(p.id)) unawaited(_alert(p));
    }
    _seen.retainAll(ids);
    final notifier = ref.read(systemNotifierProvider);
    for (final id in [..._notified]) {
      if (!ids.contains(id)) {
        _notified.remove(id);
        unawaited(notifier.remove(id));
      }
    }
    if (prev.length != next.length) {
      final bridge = ref.read(desktopBridgeProvider);
      if (bridge.isSupported) {
        unawaited(
          bridge.setTrayBadge(
            next.length,
            tooltip: next.isEmpty
                ? null
                : t(
                    'agent_approval_tray_tooltip',
                    args: {'n': formatCount(next.length)},
                  ),
          ),
        );
      }
    }
    _schedule();
  }

  /// Desktop, window hidden in the tray or showing the quick panel: notify and bring the main
  /// window back, where the sheet opens.
  Future<void> _alert(ApprovalPrompt p) async {
    final bridge = ref.read(desktopBridgeProvider);
    if (!bridge.isSupported) return;
    // On a Mac the notch shows the request with its buttons, whatever app is in front.
    if (ref.read(approvalIslandProvider)) return;
    final panelOpen = ref.read(quickPanelProvider).visible;
    if (bridge.windowVisible && !panelOpen) return;
    final notifier = ref.read(systemNotifierProvider);
    // Local requests arrive in plaintext on this machine, so the item title may show; remote
    // ones get the generic text.
    final body = p.source == ApprovalSource.local
        ? (sanitizeAgentText(p.itemTitle) ??
              sanitizeAgentText(p.tool, 60) ??
              '')
        : t('agent_approval_notif');
    try {
      if (await notifier.show(tag: p.id, title: approvalTitle(p), body: body)) {
        _notified.add(p.id);
      }
    } on Object {
      // no notification; the window still comes back
    }
    if (!mounted) return;
    await ref.read(quickPanelProvider.notifier).openMain();
  }

  @override
  Widget build(BuildContext context) {
    // Keeps the local approval server running for the app's lifetime (it feeds the queue).
    ref.listen(agentsProvider, (_, _) {});
    // Requests from the account's other devices (socket events and push wake-ups).
    ref.listen(remoteApprovalsProvider, (_, _) {});
    // The Mac's notch (no-op elsewhere).
    ref.listen(approvalIslandProvider, (_, _) {});
    // Decided requests: titles go on lock, the whole list on sign-out or account change.
    ref.listen<LisoState?>(
      lisoStateProvider,
      (prev, next) => ref
          .read(agentApprovalActivityProvider.notifier)
          .onLisoState(prev, next),
    );
    // Deny on the iPhone Live Activity: confirm once it was sent (after the unlock).
    ref.listen<int>(remoteApprovalsProvider.select((s) => s.liveDenies), (
      prev,
      next,
    ) {
      final ctx = _navContext;
      if (next > (prev ?? 0) && ctx != null && ctx.mounted) {
        showSnack(
          ctx,
          t('agent_approvals_outcome_denied'),
          kind: SnackKind.success,
        );
      }
    });
    ref.listen<List<ApprovalPrompt>>(
      agentApprovalQueueProvider,
      (prev, next) => _onQueue(prev ?? const [], next),
    );
    return widget.child;
  }
}
