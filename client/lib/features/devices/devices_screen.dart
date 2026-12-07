// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../otp/qr_scan_screen.dart';
import '../settings/settings_tiles.dart';
import '../move/follow.dart' show MoveToCloudButton;
import '../onboarding/onboarding_layout.dart' show Callout, CalloutTone;
import '../../ui/insets.dart';

final devicesProvider = FutureProvider.autoDispose<List<AccountDevice>>((
  ref,
) async {
  final liso = ref.watch(lisoOrNullProvider);
  if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return const [];
  return liso.devices.list();
}, retry: (_, _) => null);

/// Why a scanned or pasted pairing code was refused. Pairing is v2 only (X-Wing, SPEC §15.7): a
/// code from an older Liso (`"v":1`, or any other version) gets an "update the new device"
/// message instead of the generic one.
String pairingQrErrorText(String text) {
  try {
    final j = jsonDecode(text.trim());
    if (j is Map && j['v'] is int && j['v'] != 2) {
      return t('pairing_qr_outdated');
    }
  } on FormatException {
    // Not JSON at all: not a pairing code.
  }
  return t('invalid_pairing_qr');
}

/// Devices of this account: verified enrollments, revoke, and approving a new device by QR.
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  Future<void> _revoke(
    BuildContext context,
    WidgetRef ref,
    AccountDevice d,
  ) async {
    final ok = await confirmDialog(
      context,
      title: t('revoke_device'),
      message: d.isThisDevice
          ? t('revoke_this_device_desc')
          : t('revoke_device_desc'),
      destructive: true,
      confirmLabel: t('revoke'),
    );
    if (!ok) return;
    try {
      await ref.read(lisoProvider).requireValue.devices.revoke(d.info.deviceId);
      ref.invalidate(devicesProvider);
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _choosePairingMode(BuildContext context, WidgetRef ref) async {
    final choice = await showAdaptiveSheet<String>(
      context,
      title: t('approve_new_device'),
      builder: (c) {
        final showQr = ListTile(
          key: const Key('devices.show_qr'),
          leading: const Icon(Symbols.qr_code_2_rounded),
          title: Text(t('pairing_show_qr_option')),
          subtitle: Text(t('pairing_show_qr_option_desc')),
          onTap: () => Navigator.pop(c, 'offer'),
        );
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Desktops: entering the code (from a phone or `liso login --qr`) comes first.
              if (!qrPasteFirst) showQr,
              ListTile(
                key: const Key('devices.scan_qr'),
                leading: Icon(
                  qrPasteFirst
                      ? Symbols.keyboard_rounded
                      : Symbols.qr_code_scanner_rounded,
                ),
                title: Text(
                  t(
                    qrPasteFirst
                        ? 'pairing_enter_code_option'
                        : 'pairing_scan_qr_option',
                  ),
                ),
                subtitle: Text(
                  t(
                    qrPasteFirst
                        ? 'pairing_enter_code_option_desc'
                        : 'pairing_scan_qr_option_desc',
                  ),
                ),
                onTap: () => Navigator.pop(c, 'scan'),
              ),
              if (qrPasteFirst) showQr,
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (!context.mounted || choice == null) return;
    if (choice == 'offer') {
      await _offer(context, ref);
    } else {
      await _approve(context, ref);
    }
  }

  Future<void> _offer(BuildContext context, WidgetRef ref) async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('approve_device_reason'),
          level: ReauthLevel.strong,
        ) ||
        !context.mounted) {
      return;
    }
    try {
      final s = await ref.read(lisoProvider).requireValue.offerPairing();
      if (!context.mounted) {
        await s.cancel();
        return;
      }
      await showResponsiveDialog<void>(
        context,
        barrierDismissible: false,
        builder: (_, isSheet) => OfferPairingDialog(
          session: s,
          isSheet: isSheet,
        ),
      );
      ref.invalidate(devicesProvider);
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _approve(BuildContext context, WidgetRef ref) async {
    final text = await scanQrCode(
      context,
      title: t('pairing_enter_code_option'),
      hint: t('pairing_paste_hint'),
    );
    if (text == null || !context.mounted) return;
    final PairingQr qr;
    try {
      qr = decodePairingQr(text.trim());
    } on Object {
      showSnack(context, pairingQrErrorText(text), kind: SnackKind.error);
      return;
    }
    if (!await reauthenticate(
          context,
          ref,
          reason: t('approve_device_reason'),
          level: ReauthLevel.strong,
        ) ||
        !context.mounted) {
      return;
    }
    try {
      final s = await ref.read(lisoProvider).requireValue.approvePairing(qr);
      if (!context.mounted) {
        await s.cancel();
        return;
      }
      await showResponsiveDialog<void>(
        context,
        barrierDismissible: false,
        builder: (_, isSheet) => ApprovePairingDialog(
          session: s,
          isSheet: isSheet,
        ),
      );
      ref.invalidate(devicesProvider);
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    if (liso.isLocalOnly) {
      return Scaffold(
        appBar: SettingsAppBar(title: t('devices')),
        body: EmptyState(
          icon: Symbols.devices_rounded,
          title: t('devices'),
          message: t('needs_sync_server'),
          action: const MoveToCloudButton(),
        ),
      );
    }
    final devices = ref.watch(devicesProvider);
    return Scaffold(
      appBar: SettingsAppBar(title: t('devices')),
      floatingActionButton: GradientFab(
        onPressed: () => _choosePairingMode(context, ref),
        icon: const Icon(Symbols.qr_code_scanner_rounded),
        label: Text(t('approve_new_device')),
      ),
      body: devices.when(
        loading: () => const SkeletonList(count: 3),
        error: (e, _) => EmptyState(
          icon: Symbols.cloud_off_rounded,
          title: t('failed_to_load'),
          message: describeError(e),
          action: FilledButton(
            onPressed: () => ref.invalidate(devicesProvider),
            child: Text(t('retry')),
          ),
        ),
        data: (list) {
          final mine = list.where((d) => d.isThisDevice && !d.revoked);
          final others =
              list.where((d) => !d.isThisDevice && !d.revoked).toList()..sort(
                (a, b) => (b.info.lastSeenAt ?? b.info.createdAt).compareTo(
                  a.info.lastSeenAt ?? a.info.createdAt,
                ),
              );
          final revoked = list.where((d) => d.revoked).toList()
            ..sort(
              (a, b) =>
                  (b.info.revokedAt ?? 0).compareTo(a.info.revokedAt ?? 0),
            );
          Widget row(AccountDevice d) => DeviceRow(
            key: Key('device.${d.info.deviceId}'),
            device: d,
            onTap: () => _showDetails(context, ref, d),
          );
          return RefreshIndicator(
            onRefresh: () => ref.refresh(devicesProvider.future),
            child: ListView(
              padding: EdgeInsets.only(bottom: bottomInset(context, extra: 88)),
              children: [
                SettingsSection(
                  topPadding: 12,
                  title: t('this_device'),
                  children: [for (final d in mine) row(d)],
                ),
                SettingsSection(
                  title: t('device_section_other'),
                  children: [for (final d in others) row(d)],
                ),
                SettingsSection(
                  title: t('device_section_revoked'),
                  children: [for (final d in revoked) row(d)],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _showDetails(
    BuildContext context,
    WidgetRef ref,
    AccountDevice d,
  ) => showAdaptiveSheet<void>(
    context,
    title: d.displayName,
    builder: (sheetCtx) => DeviceDetailsView(
      device: d,
      onRename: d.revoked
          ? null
          : () async {
              Navigator.of(sheetCtx).pop();
              await _rename(context, ref, d);
            },
      onRevoke: d.revoked
          ? null
          : () async {
              Navigator.of(sheetCtx).pop();
              await _revoke(context, ref, d);
            },
    ),
  );

  Future<void> _rename(
    BuildContext context,
    WidgetRef ref,
    AccountDevice d,
  ) async {
    final name = await textInputDialog(
      context,
      title: t('rename_device'),
      label: t('device_name_label'),
      initial: d.displayName,
      confirmLabel: t('save'),
      textCapitalization: TextCapitalization.sentences,
      inputFormatters: [
        LengthLimitingTextInputFormatter(DeviceService.maxLabelLength),
      ],
    );
    if (name == null || !context.mounted) return;
    try {
      // Saving the enrollment name again clears the custom one.
      final clear =
          name.trim().isEmpty ||
          (d.label == null && name.trim() == d.displayName);
      await ref
          .read(lisoProvider)
          .requireValue
          .devices
          .rename(d.info.deviceId, clear ? null : name);
      ref.invalidate(devicesProvider);
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }
}

/// Icon for a device: its form factor when it reported one, else its platform.
IconData deviceIcon(AccountDevice d) {
  switch (d.details?.formFactor) {
    case 'phone':
      return Symbols.smartphone_rounded;
    case 'tablet':
      return Symbols.tablet_rounded;
    case 'browser':
      return Symbols.public_rounded;
    case 'terminal':
      return Symbols.terminal_rounded;
    case 'desktop':
      return d.info.platform == DevicePlatform.macos
          ? Symbols.laptop_mac_rounded
          : Symbols.computer_rounded;
  }
  return switch (d.info.platform) {
    DevicePlatform.ios || DevicePlatform.android => Symbols.smartphone_rounded,
    DevicePlatform.web => Symbols.public_rounded,
    DevicePlatform.extensionValue => Symbols.extension_rounded,
    DevicePlatform.cli => Symbols.terminal_rounded,
    _ => Symbols.computer_rounded,
  };
}

/// "iOS", "Browser extension", ... for a platform.
String platformLabel(DevicePlatform p) => switch (p) {
  DevicePlatform.ios => 'iOS',
  DevicePlatform.android => 'Android',
  DevicePlatform.macos => 'macOS',
  DevicePlatform.windows => 'Windows',
  DevicePlatform.linux => 'Linux',
  DevicePlatform.web => t('device_platform_web'),
  DevicePlatform.extensionValue => t('device_platform_extension'),
  DevicePlatform.cli => t('device_platform_cli'),
};

/// Regional-indicator flag for a two-letter country code ("PT" -> 🇵🇹), or empty.
String countryFlag(String? code) {
  final c = code?.toUpperCase() ?? '';
  if (!RegExp(r'^[A-Z]{2}$').hasMatch(c) || c == 'XX' || c == 'T1') return '';
  return String.fromCharCodes(c.codeUnits.map((u) => 0x1F1E6 + u - 0x41));
}

/// "🇵🇹 Lisbon, Lisbon, PT" (repeated parts dropped), or null when nothing is known.
String? networkPlace(DeviceNetwork? n) {
  if (n == null) return null;
  final parts = <String>[];
  for (final p in [n.city, n.region, n.country]) {
    if (p != null && p.isNotEmpty && !parts.contains(p)) parts.add(p);
  }
  if (parts.isEmpty) return null;
  final flag = countryFlag(n.country);
  return [if (flag.isNotEmpty) flag, parts.join(', ')].join(' ');
}

/// "Online now", "Active 2 hours ago", or "Not seen yet".
String deviceActivity(AccountDevice d) {
  if (d.online ?? false) return t('device_online_now');
  final seen = d.info.lastSeenAt;
  if (seen == null) return t('device_never_seen');
  if (DateTime.now().millisecondsSinceEpoch - seen < 60000) {
    return t('device_active_just_now');
  }
  return t('device_active_ago', args: {'time': timeAgo(seen)});
}

/// One device in the list: name, model and OS, then activity and approximate place.
class DeviceRow extends StatelessWidget {
  const DeviceRow({super.key, required this.device, this.onTap});

  final AccountDevice device;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final d = device;
    final hw = [
      d.details?.modelLabel ?? platformLabel(d.info.platform),
      ?d.details?.osLabel,
      ?d.details?.browserLabel,
    ];
    final status = d.revoked
        ? [
            t('revoked'),
            if (d.info.revokedAt != null)
              humaneDate(
                DateTime.fromMillisecondsSinceEpoch(d.info.revokedAt!),
              ),
          ].join(' · ')
        : [
            deviceActivity(d),
            ?networkPlace(d.info.lastNetwork),
            if (!d.verified) t('unverified_enrollment'),
          ].join(' · ');
    return SettingsRow(
      icon: deviceIcon(d),
      badgeColor: d.revoked
          ? SettingsAccent.slate(context)
          : !d.verified
          ? SettingsAccent.amber(context)
          : (d.online ?? false)
          ? SettingsAccent.emerald(context)
          : SettingsAccent.blue(context),
      title: d.displayName,
      subtitle: '${hw.join(' · ')}\n$status',
      onTap: onTap,
    );
  }
}

/// Everything known about one device: status, hardware and software it reported (encrypted in
/// the vault), where it connected from (as the server saw it), and its enrollment keys.
class DeviceDetailsView extends ConsumerWidget {
  const DeviceDetailsView({
    super.key,
    required this.device,
    this.onRename,
    this.onRevoke,
  });

  final AccountDevice device;
  final VoidCallback? onRename;
  final VoidCallback? onRevoke;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = device;
    final x = d.details;
    final theme = Theme.of(context);
    String when(int ms) => '${humaneDateTime(ms)} (${timeAgo(ms)})';

    List<Widget> network(String title, DeviceNetwork? n) {
      if (n == null) return const [];
      return [
        _DetailHeader(title),
        _Detail(t('device_location'), networkPlace(n) ?? t('device_unknown')),
        if (n.ip != null) _Detail(t('device_ip'), n.ip!, monospace: true),
        if (n.network != null)
          _Detail(t('device_network_operator'), n.network!),
        _Detail(t('device_seen_at'), when(n.at)),
      ];
    }

    final children = <Widget>[
      _DetailHeader(t('device_status')),
      if (d.isThisDevice) _Detail(t('device_this'), t('yes')),
      if (d.revoked && d.info.revokedAt != null)
        _Detail(t('revoked'), when(d.info.revokedAt!)),
      if (!d.revoked && (d.online ?? false))
        _Detail(
          t('device_last_active'),
          t('device_online_now'),
          color: SettingsAccent.emerald(context),
        )
      else if (d.info.lastSeenAt != null)
        _Detail(t('device_last_active'), when(d.info.lastSeenAt!))
      else
        _Detail(t('device_last_active'), t('device_never_seen')),
      _Detail(t('device_added'), when(d.info.createdAt)),
      if (x?.addedVia != null)
        _Detail(t('device_added_via'), switch (x!.addedVia!) {
          DeviceAddedVia.created => t('device_added_via_created'),
          DeviceAddedVia.pairing => t('device_added_via_pairing'),
          DeviceAddedVia.recovery => t('device_added_via_recovery'),
        }),

      _DetailHeader(t('device_hardware')),
      _Detail(t('device_platform'), platformLabel(d.info.platform)),
      if (x?.modelLabel != null) _Detail(t('device_model'), x!.modelLabel!),
      if (x?.osLabel != null) _Detail(t('device_os'), x!.osLabel!),
      if (x?.browserLabel != null)
        _Detail(t('device_browser'), x!.browserLabel!),
      if (x?.appLabel != null) _Detail(t('device_app_version'), x!.appLabel!),
      if (x?.hostname != null) _Detail(t('device_computer_name'), x!.hostname!),
      if (d.info.nameValue != null && d.displayName != d.info.nameValue)
        _Detail(t('device_enrolled_name'), d.info.nameValue!),
      if (x?.locale != null) _Detail(t('device_language'), x!.locale!),
      if (x?.timeZone != null) _Detail(t('device_time_zone'), x!.timeZone!),
      if (x == null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            t('device_details_unavailable'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),

      ...network(t('device_last_network'), d.info.lastNetwork),
      if (d.info.firstNetwork != null &&
          d.info.firstNetwork!.at != d.info.lastNetwork?.at)
        ...network(t('device_first_network'), d.info.firstNetwork),
      if (d.info.lastNetwork != null || d.info.firstNetwork != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            t('device_location_note'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),

      _DetailHeader(t('device_security')),
      _Detail(
        t('device_enrollment'),
        !d.verified
            ? t('unverified_enrollment')
            : d.pqVerified
            ? t('device_enrollment_pq')
            : t('device_enrollment_classical'),
        color: d.verified && d.pqVerified
            ? SettingsAccent.emerald(context)
            : SettingsAccent.amber(context),
      ),
      _Detail(
        t('device_key_fingerprint'),
        d.keyFingerprint,
        monospace: true,
        onCopy: () =>
            copyValue(context, ref, d.keyFingerprint, sensitive: false),
      ),
      _Detail(
        t('device_id'),
        d.info.deviceId,
        monospace: true,
        onCopy: () =>
            copyValue(context, ref, d.info.deviceId, sensitive: false),
      ),
    ];
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      children: [
        ...children,
        if (onRename != null || onRevoke != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 16, 8, 0),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                if (onRename != null)
                  OutlinedButton.icon(
                    key: const Key('device.rename'),
                    onPressed: onRename,
                    icon: const Icon(Symbols.edit_rounded),
                    label: Text(t('rename')),
                  ),
                if (onRevoke != null)
                  OutlinedButton.icon(
                    key: const Key('device.revoke'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                    ),
                    onPressed: onRevoke,
                    icon: const Icon(Symbols.block_rounded),
                    label: Text(t('revoke')),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _DetailHeader extends StatelessWidget {
  const _DetailHeader(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        text,
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(
    this.label,
    this.value, {
    this.monospace = false,
    this.color,
    this.onCopy,
  });

  final String label;
  final String value;
  final bool monospace;
  final Color? color;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      title: Text(
        label,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      subtitle: SelectableText(
        value,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: color,
          fontFamily: monospace ? 'monospace' : null,
          fontFamilyFallback: monospace ? const ['Menlo', 'Consolas'] : null,
        ),
      ),
      trailing: onCopy == null
          ? null
          : IconButton(
              tooltip: t('copy'),
              icon: const Icon(Symbols.content_copy_rounded, size: 18),
              onPressed: onCopy,
            ),
    );
  }
}

IconData _platformIcon(DevicePlatform p) => switch (p) {
  DevicePlatform.ios || DevicePlatform.android => Symbols.smartphone_rounded,
  DevicePlatform.macos => Symbols.laptop_mac_rounded,
  DevicePlatform.web => Symbols.public_rounded,
  DevicePlatform.extensionValue => Symbols.extension_rounded,
  DevicePlatform.cli => Symbols.terminal_rounded,
  _ => Symbols.computer_rounded,
};

String _peerTitle(PairingPeerInfo p) {
  final raw = p.deviceName?.trim();
  if (raw != null && raw.isNotEmpty && raw.toLowerCase() != 'localhost') {
    return raw;
  }
  return platformLabel(p.platform);
}

String _peerSubtitle(PairingPeerInfo p) {
  final placeParts = [
    if (p.city != null && p.city!.isNotEmpty) p.city!,
    if (p.country != null && p.country!.isNotEmpty) p.country!,
  ];
  final flag = countryFlag(p.country);
  final location = placeParts.isEmpty
      ? null
      : [if (flag.isNotEmpty) flag, placeParts.join(', ')].join(' ');
  final title = _peerTitle(p);
  final plat = platformLabel(p.platform);
  final showPlat = title.toLowerCase() != plat.toLowerCase();
  return [if (showPlat) plat, ?location].join(' · ');
}

class _PairingPeerCard extends StatelessWidget {
  const _PairingPeerCard({required this.peer});
  final PairingPeerInfo peer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sub = _peerSubtitle(peer);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: scheme.outlineVariant.withValues(alpha: 0.45),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: Icon(
              _platformIcon(peer.platform),
              size: 24,
              color: scheme.primary,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _peerTitle(peer),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    sub,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PairingSuccessView extends StatelessWidget {
  const _PairingSuccessView({this.peer, required this.onDone});
  final PairingPeerInfo? peer;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final p = peer;
    final detail = p == null
        ? null
        : [
            _peerTitle(p),
            if (_peerSubtitle(p).isNotEmpty) _peerSubtitle(p),
          ].join(' · ');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Center(
          child: Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.14),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              Symbols.check_circle_rounded,
              size: 36,
              fill: 1,
              color: scheme.primary,
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          t('pairing_completed'),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (detail != null) ...[
          const SizedBox(height: 6),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 24),
        FilledButton(onPressed: onDone, child: Text(t('close'))),
      ],
    );
  }
}

class _PairingClosedView extends StatelessWidget {
  const _PairingClosedView({this.error, required this.onClose});
  final Object? error;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 8),
        Center(
          child: Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(
              Symbols.link_off_rounded,
              size: 28,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          t('pairing_closed'),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: 6),
          Text(
            describeError(error!),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 20),
        FilledButton(onPressed: onClose, child: Text(t('close'))),
      ],
    );
  }
}

/// Approver side (PLAN §5.3): warning with the new device's platform and location, then the
/// 6-digit code to type there.
class ApprovePairingDialog extends StatefulWidget {
  const ApprovePairingDialog({
    super.key,
    required this.session,
    this.isSheet = false,
  });
  final PairingApproverSession session;
  final bool isSheet;

  @override
  State<ApprovePairingDialog> createState() => _ApprovePairingDialogState();
}

class _ApprovePairingDialogState extends State<ApprovePairingDialog> {
  PairingPeerInfo? _peer;
  PairingStatus _status = PairingStatus.connecting;
  StreamSubscription<PairingStatus>? _sub;
  bool _confirmed = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _status = widget.session.status;
    _sub = widget.session.statusChanges.listen((s) {
      if (mounted) setState(() => _status = s);
    });
    unawaited(
      widget.session.peer.then((p) {
        if (mounted) setState(() => _peer = p);
      }, onError: (Object _) {}),
    );
    unawaited(
      widget.session.done.then((_) {
        if (mounted) setState(() => _finished = true);
      }, onError: (Object _) {}),
    );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _cancel() async {
    if (!_finished) await widget.session.cancel();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = _peer;
    final closed =
        _status == PairingStatus.closed || _status == PairingStatus.failed;
    return AdaptiveDialogSurface(
      isSheet: widget.isSheet,
      dialogWidth: 400,
      showTopPaddingWhenSheet: true,
      title: _finished || closed ? null : Text(t('approve_new_device')),
      content: SingleChildScrollView(
        child: _finished
            ? _PairingSuccessView(peer: p, onDone: _cancel)
            : closed
            ? _PairingClosedView(onClose: _cancel)
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (p != null) ...[
                    _PairingPeerCard(peer: p),
                    const SizedBox(height: 12),
                  ],
                  Callout(
                    icon: Symbols.verified_user_rounded,
                    tone: CalloutTone.warning,
                    text: t('pairing_warning'),
                  ),
                  const SizedBox(height: 18),
                  if (!_confirmed)
                    FilledButton(
                      onPressed: p == null
                          ? null
                          : () => setState(() => _confirmed = true),
                      child: Text(t('device_is_in_front_of_me')),
                    )
                  else ...[
                    Text(t('pairing_type_code'), textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    SelectableText(
                      widget.session.code,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.displaySmall?.copyWith(
                        letterSpacing: 8,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextButton(onPressed: _cancel, child: Text(t('cancel'))),
                ],
              ),
      ),
    );
  }
}

/// Approver-initiated (`offer`) pairing dialog (SPEC §15.7): shows a QR code for the new
/// device to scan, then confirms the joining device's platform and location before approving.
class OfferPairingDialog extends StatefulWidget {
  const OfferPairingDialog({
    super.key,
    required this.session,
    this.isSheet = false,
  });
  final PairingOfferSession session;
  final bool isSheet;

  @override
  State<OfferPairingDialog> createState() => _OfferPairingDialogState();
}

class _OfferPairingDialogState extends State<OfferPairingDialog> {
  PairingPeerInfo? _peer;
  PairingStatus _status = PairingStatus.connecting;
  StreamSubscription<PairingStatus>? _sub;
  bool _approved = false;
  bool _finished = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _status = widget.session.status;
    _sub = widget.session.statusChanges.listen((s) {
      if (mounted) setState(() => _status = s);
    });
    unawaited(
      widget.session.peer.then((p) {
        if (mounted) setState(() => _peer = p);
      }, onError: (Object _) {}),
    );
    unawaited(
      widget.session.done.then(
        (_) {
          if (mounted) setState(() => _finished = true);
        },
        onError: (Object e) {
          if (mounted) setState(() => _error = e);
        },
      ),
    );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _cancel() async {
    if (!_finished) await widget.session.cancel();
    if (mounted) Navigator.pop(context);
  }

  void _approve() {
    if (_approved) return;
    setState(() => _approved = true);
    widget.session.approve();
  }

  @override
  Widget build(BuildContext context) {
    final p = _peer;
    final closed =
        _error != null ||
        _status == PairingStatus.closed ||
        _status == PairingStatus.failed;
    return AdaptiveDialogSurface(
      isSheet: widget.isSheet,
      dialogWidth: 400,
      showTopPaddingWhenSheet: true,
      title: _finished || closed ? null : Text(t('approve_new_device')),
      content: SingleChildScrollView(
        child: _finished
            ? _PairingSuccessView(peer: p, onDone: _cancel)
            : closed
            ? _PairingClosedView(error: _error, onClose: _cancel)
            : p == null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(18),
                      ),
                      child: QrImageView(
                        key: const Key('offer_pairing.qr'),
                        data: widget.session.qrText,
                        size: 220,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    t('pairing_offer_hint'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TextButton.icon(
                        key: const Key('offer_pairing.copy'),
                        icon: const Icon(
                          Symbols.content_copy_rounded,
                          size: 18,
                        ),
                        label: Text(t('copy')),
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: widget.session.qrText),
                          );
                          if (context.mounted) {
                            showSnack(context, t('copied_to_clipboard'));
                          }
                        },
                      ),
                      const SizedBox(width: 8),
                      TextButton(onPressed: _cancel, child: Text(t('cancel'))),
                    ],
                  ),
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _PairingPeerCard(peer: p),
                  const SizedBox(height: 12),
                  Callout(
                    icon: Symbols.verified_user_rounded,
                    tone: CalloutTone.warning,
                    text: t('pairing_warning'),
                  ),
                  const SizedBox(height: 18),
                  if (_approved)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else ...[
                    FilledButton(
                      key: const Key('offer_pairing.approve'),
                      onPressed: _approve,
                      child: Text(t('approve')),
                    ),
                    const SizedBox(height: 8),
                    TextButton(onPressed: _cancel, child: Text(t('cancel'))),
                  ],
                ],
              ),
      ),
    );
  }
}
