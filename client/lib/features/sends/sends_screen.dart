// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import '../move/follow.dart' show MoveToCloudButton;
import '../../ui/insets.dart';

/// Zero-knowledge ephemeral encrypted links (Liso Send).
/// The decryption key lives strictly in the URL fragment (`#k=...`) and never leaves the client.
class SendsScreen extends ConsumerStatefulWidget {
  const SendsScreen({super.key});

  @override
  ConsumerState<SendsScreen> createState() => _SendsScreenState();
}

/// Opens the Liso Send creation dialog (optionally prefilled from a vault item), creates the
/// zero-knowledge Send, copies the `#k=` share URL to the clipboard, and returns the created Send.
Future<CreatedSend?> showCreateSendDialog(
  BuildContext context,
  WidgetRef ref, {
  String initialTitle = '',
  String initialText = '',
  String? initialNotes,
}) async {
  final liso = ref.read(lisoOrNullProvider);
  if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return null;
  final titleCtl = TextEditingController(text: initialTitle);
  final textCtl = TextEditingController(text: initialText);
  final passCtl = TextEditingController();
  var maxViews = 1;
  var ttlHours = 24;

  FocusManager.instance.primaryFocus?.unfocus();
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (c) => StatefulBuilder(
      builder: (c, setDlg) => AlertDialog(
        title: Text(t('create_send')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('send.title'),
                controller: titleCtl,
                decoration: InputDecoration(labelText: t('title')),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('send.text'),
                controller: textCtl,
                maxLines: 4,
                onChanged: (_) => setDlg(() {}),
                decoration: InputDecoration(labelText: t('send_secret_text')),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('send.password'),
                controller: passCtl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: t('send_optional_password'),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: maxViews,
                decoration: InputDecoration(labelText: t('send_max_views')),
                items: [
                  DropdownMenuItem(value: 1, child: Text('1')),
                  DropdownMenuItem(value: 5, child: Text('5')),
                  DropdownMenuItem(value: 10, child: Text('10')),
                  DropdownMenuItem(value: 0, child: Text(t('unlimited'))),
                ],
                onChanged: (v) {
                  if (v != null) setDlg(() => maxViews = v);
                },
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<int>(
                initialValue: ttlHours,
                decoration: InputDecoration(labelText: t('send_expires_in')),
                items: [
                  DropdownMenuItem(value: 1, child: Text('1h')),
                  DropdownMenuItem(value: 24, child: Text('24h')),
                  DropdownMenuItem(value: 168, child: Text('7d')),
                  DropdownMenuItem(value: 720, child: Text('30d')),
                ],
                onChanged: (v) {
                  if (v != null) setDlg(() => ttlHours = v);
                },
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(t('cancel')),
          ),
          FilledButton(
            key: const Key('send.submit'),
            onPressed: textCtl.text.trim().isEmpty
                ? null
                : () => Navigator.pop(c, true),
            child: Text(t('create')),
          ),
        ],
      ),
    ),
  );
  final title = titleCtl.text.trim();
  final text = textCtl.text;
  final pass = passCtl.text;
  titleCtl.dispose();
  textCtl.dispose();
  passCtl.dispose();
  if (confirmed != true || text.trim().isEmpty || !context.mounted) return null;

  try {
    final created = await liso.sends.create(
      title: title.isEmpty ? t('liso_send') : title,
      text: text,
      notes: initialNotes,
      password: pass.isEmpty ? null : pass,
      maxViews: maxViews == 0 ? null : maxViews,
      ttl: Duration(hours: ttlHours),
    );
    if (!context.mounted) return created;
    await ref.read(clipboardProvider).copy(created.shareUrl);
    if (context.mounted) {
      showSnack(context, t('send_created_copied'), kind: SnackKind.success);
    }
    return created;
  } on Object catch (e) {
    if (context.mounted) showError(context, e);
    return null;
  }
}

class _SendsScreenState extends ConsumerState<SendsScreen> {
  List<SendSummary> _sends = const [];
  bool _loading = false;
  bool _creating = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await liso.sends.list();
      if (mounted) setState(() => _sends = list);
    } on Object catch (e) {
      if (mounted) setState(() => _error = describeError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _createSend() async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      final created = await showCreateSendDialog(context, ref);
      if (created != null && mounted) {
        await _load();
      }
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _openSend() async {
    final urlCtl = TextEditingController();
    final passCtl = TextEditingController();
    FocusManager.instance.primaryFocus?.unfocus();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t('open_send_link')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const Key('send.open_url'),
                controller: urlCtl,
                decoration: InputDecoration(
                  labelText: t('website'),
                  hintText: 'https://.../v1/sends/...#k=...',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('send.open_password'),
                controller: passCtl,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: t('send_optional_password'),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(t('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(t('open')),
          ),
        ],
      ),
    );
    final url = urlCtl.text.trim();
    final pass = passCtl.text;
    urlCtl.dispose();
    passCtl.dispose();
    if (ok != true || url.isEmpty || !mounted) return;

    try {
      // Opening a Send uses up one of its views, so block the screen while it loads: a user
      // who taps again on a slow link could burn a single-view Send.
      final nav = Navigator.of(context, rootNavigator: true);
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => const PopScope(
            canPop: false,
            child: Center(child: CircularProgressIndicator()),
          ),
        ),
      );
      final SendPayload payload;
      try {
        payload = await SendService.fetchShareUrl(
          url,
          password: pass.isEmpty ? null : pass,
        );
      } finally {
        nav.pop();
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(payload.title.isEmpty ? t('liso_send') : payload.title),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(payload.text),
                if (payload.notes != null && payload.notes!.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Divider(),
                  const SizedBox(height: 8),
                  SelectableText(
                    payload.notes!,
                    style: Theme.of(c).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await copyValue(context, ref, payload.text);
                if (c.mounted) Navigator.pop(c);
              },
              child: Text(t('copy')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c),
              child: Text(t('done')),
            ),
          ],
        ),
      );
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _delete(SendSummary s) async {
    final ok = await confirmDialog(
      context,
      title: t('delete'),
      message: t('delete_send_confirm'),
      confirmLabel: t('delete'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(lisoProvider).requireValue.sends.delete(s.id);
      if (mounted) {
        showSnack(context, t('deleted'), kind: SnackKind.success);
        await _load();
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    final canCreate = liso != null && liso.isUnlocked && !liso.isLocalOnly;
    return Scaffold(
      appBar: SettingsAppBar(
        title: t('liso_send'),
        actions: [
          if (canCreate)
            IconButton(
              tooltip: t('retry'),
              icon: const Icon(Symbols.refresh_rounded),
              onPressed: _loading ? null : _load,
            ),
          IconButton(
            tooltip: t('open_send_link'),
            icon: const Icon(Symbols.link_rounded),
            onPressed: _openSend,
          ),
        ],
      ),
      floatingActionButton: !canCreate
          ? null
          : FloatingActionButton.extended(
              key: const Key('send.create_fab'),
              onPressed: _creating ? null : _createSend,
              icon: const Icon(Symbols.send_rounded),
              label: Text(t('create_send')),
            ),
      body: PageBody(
        child: !canCreate
            ? EmptyState(
                icon: Symbols.cloud_off_rounded,
                title: t('liso_send'),
                message: t('send_requires_sync'),
                action: const MoveToCloudButton(),
              )
            : _loading && _sends.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: EdgeInsets.only(
                  bottom: bottomInset(context, extra: 96),
                ),
                children: [
                  SettingsNote(t('liso_send_desc'), top: 12),
                  if (_error != null)
                    SettingsCallout(
                      icon: Symbols.error_rounded,
                      title: _error!,
                      color: Theme.of(context).colorScheme.error,
                    ),
                  if (_sends.isEmpty)
                    EmptyState(
                      icon: Symbols.send_rounded,
                      title: t('no_active_sends'),
                      message: t('liso_send_desc'),
                    )
                  else
                    SettingsSection(
                      title: t('liso_send'),
                      topPadding: 12,
                      children: [
                        for (final s in _sends)
                          SettingsRow(
                            icon: s.hasPassword
                                ? Symbols.lock_rounded
                                : Symbols.link_rounded,
                            badgeColor: s.hasPassword
                                ? SettingsAccent.emerald(context)
                                : null,
                            title: s.id,
                            subtitle:
                                '${s.views}/${s.maxViews ?? "∞"} · ${humaneDate(DateTime.fromMillisecondsSinceEpoch(s.expiresAt))}',
                            showChevron: false,
                            trailing: IconButton(
                              tooltip: t('delete'),
                              icon: Icon(
                                Symbols.delete_rounded,
                                size: 20,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              onPressed: () => _delete(s),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
      ),
    );
  }
}
