// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart' show DeviceDetails;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/config.dart' show appVersionLabel;
import '../../core/build_flavor.dart';
import '../../core/device_details.dart';
import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart' show privacyUrl, termsUrl;
import 'support_chat_client.dart' show supportChatEnabled;
import 'support_chat_screen.dart';

/// Official Liso support email (README.md, SUPPORT.md).
const String supportEmail = 'hello@lisovault.com';

/// Official Liso help website.
final Uri supportWebsiteUrl = Uri.parse('https://lisovault.com/support');

/// Where the user asked for help, so the support email arrives labelled. [topic] goes in the
/// subject and [screen] in the details block; both stay in English so the inbox sorts the same
/// whatever language the user writes in.
@immutable
class SupportContext {
  const SupportContext({
    required this.topic,
    required this.screen,
    this.showServer = true,
  });

  final String topic;
  final String screen;

  /// False before the user has picked a server (the welcome screen).
  final bool showServer;

  static const settings = SupportContext(topic: 'Support', screen: 'Settings');
  static const diagnostics = SupportContext(
    topic: 'Diagnostics report',
    screen: 'Diagnostics',
  );

  /// Maps a sign-in route (`/unlock`, `/welcome`, `/onboarding/...`) to a topic. Anything else
  /// is a general support request.
  static SupportContext fromLocation(Uri? uri) {
    final path = uri?.path ?? '';
    switch (path) {
      case '/unlock':
        return const SupportContext(topic: "Can't unlock", screen: 'Unlock');
      case '/welcome':
        return const SupportContext(
          topic: 'Getting started',
          screen: 'Welcome',
          showServer: false,
        );
      case '/onboarding/server':
        final next = uri?.queryParameters['next'];
        return SupportContext(
          topic: switch (next) {
            'pair' => 'Pairing a device',
            'restore' => 'Restoring a vault',
            _ => 'Creating a vault',
          },
          screen: 'Choose server',
        );
      case '/onboarding/pair':
        return const SupportContext(topic: 'Pairing a device', screen: 'Pair');
      case '/onboarding/restore':
        return const SupportContext(
          topic: 'Restoring a vault',
          screen: 'Restore',
        );
      case '/onboarding/migrate':
        return const SupportContext(
          topic: 'Migrating from Liso 1',
          screen: 'Migrate',
        );
      case '/onboarding/create':
      case '/onboarding/password':
      case '/onboarding/device-unlock':
      case '/onboarding/phrase':
      case '/onboarding/confirm':
      case '/onboarding/kit':
        final step = path.substring('/onboarding/'.length);
        return SupportContext(
          topic: 'Creating a vault',
          screen: 'Create vault: $step',
        );
    }
    return settings;
  }

  /// The context for the screen [context] is in (its router location).
  static SupportContext of(BuildContext context) {
    Uri? uri;
    try {
      uri = GoRouter.maybeOf(context)?.routerDelegate.currentConfiguration.uri;
    } on Object {
      uri = null;
    }
    return fromLocation(uri);
  }
}

/// Facts about this install that are safe to send while the vault is locked: no hostnames,
/// Liso ID, account data or item counts.
@immutable
class SupportDetails {
  const SupportDetails({
    this.appVersion = appVersionLabel,
    this.build,
    this.platform,
    this.platformShort,
    this.server,
    this.language,
  });

  final String appVersion;

  /// "official build", "unofficial build, FOSS flavor", ...
  final String? build;

  /// "iOS 26.1", "Windows 11 24H2 (26100)", "Web: Chrome 131 on macOS".
  final String? platform;

  /// "iOS", "Android", "Web", ... for the subject.
  final String? platformShort;

  /// "Liso Cloud", "Self-hosted" or "This device only". Never the server address.
  final String? server;
  final String? language;
}

/// Builds a `mailto:` URI for emailing support. Subject:
/// `Liso Support · <topic> · <version> · <platform>`. Body: the localized prompts, then an English
/// details block (app, platform, screen, server, language), then the redacted diagnostics JSON
/// when given. Uses RFC 6068 percent-encoding (`%20`, not `+`) so mail clients on every OS
/// display spaces cleanly.
Uri buildSupportEmailUri({
  SupportContext context = SupportContext.settings,
  SupportDetails details = const SupportDetails(),
  String? diagnosticsJson,
  String? questionSummary,
  String? bodyPrompt,
  String? tryingPrompt,
  String? detailsNote,
}) {
  final subject = [
    'Liso Support',
    context.topic,
    details.appVersion,
    ?details.platformShort,
  ].join(' · ');
  final b = StringBuffer();
  if (questionSummary != null && questionSummary.isNotEmpty) {
    b
      ..writeln(questionSummary)
      ..writeln();
  }
  for (final prompt in [bodyPrompt, tryingPrompt]) {
    if (prompt == null || prompt.isEmpty) continue;
    b
      ..writeln(prompt)
      ..writeln()
      ..writeln()
      ..writeln();
  }
  b.writeln('— ${detailsNote ?? 'Please keep the lines below.'} —');
  b.writeln(
    'App:       Liso ${details.appVersion}'
    '${details.build == null ? '' : ', ${details.build}'}',
  );
  if (details.platform != null) b.writeln('Platform:  ${details.platform}');
  b.writeln('Screen:    ${context.screen}');
  if (context.showServer && details.server != null) {
    b.writeln('Server:    ${details.server}');
  }
  if (details.language != null) b.writeln('Language:  ${details.language}');
  if (diagnosticsJson != null && diagnosticsJson.isNotEmpty) {
    b
      ..writeln()
      ..writeln('--- Redacted Diagnostics ---')
      ..write(diagnosticsJson);
  }
  final params = <String, String>{'subject': subject, 'body': b.toString()};
  final query = params.entries
      .map(
        (e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
      )
      .join('&');
  return Uri(scheme: 'mailto', path: supportEmail, query: query);
}

String serverModeLabel(ServerMode mode) => switch (mode) {
  ServerMode.cloud => 'Liso Cloud',
  ServerMode.selfHosted => 'Self-hosted',
  ServerMode.localOnly => 'This device only',
};

/// Formats what the device reports (see [collectDeviceDetails]) for the details block. Only
/// the OS (and browser on the web); never the model, hostname or time zone.
({String platform, String short}) describePlatform(DeviceDetails d) {
  final os = d.os ?? '';
  final osFull = [os, ?d.osVersion].where((s) => s.isNotEmpty).join(' ');
  if (kIsWeb || d.formFactor == 'browser') {
    final browser = [
      ?d.browser,
      ?d.browserVersion,
    ].where((s) => s.isNotEmpty).join(' ');
    final parts = [
      if (browser.isNotEmpty) browser,
      if (osFull.isNotEmpty) 'on $osFull',
    ];
    return (
      platform: parts.isEmpty ? 'Web' : 'Web: ${parts.join(' ')}',
      short: 'Web',
    );
  }
  final short = os.startsWith('Windows') ? 'Windows' : os;
  return (
    platform: osFull.isEmpty ? 'Unknown' : osFull,
    short: short.isEmpty ? 'Unknown' : short,
  );
}

/// Gathers [SupportDetails] at tap time. Each part is best effort: a failure leaves it out
/// rather than blocking the email.
Future<SupportDetails> collectSupportDetails(
  BuildContext context,
  WidgetRef ref,
) async {
  String? build;
  String? server;
  String? language;
  try {
    final official = ref.read(appConfigProvider).officialBuild;
    build = [
      official ? 'official build' : 'unofficial build',
      if (isFossAndroid) 'FOSS flavor',
    ].join(', ');
  } on Object {
    build = null;
  }
  try {
    server = serverModeLabel(ref.read(prefsProvider).serverMode);
  } on Object {
    server = null;
  }
  try {
    language = context.l10nLocale.toLanguageTag();
  } on Object {
    language = null;
  }
  String? platform;
  String? short;
  try {
    final d = await collectDeviceDetails().timeout(const Duration(seconds: 2));
    final p = describePlatform(d);
    platform = p.platform;
    short = p.short;
  } on Object {
    platform = null;
  }
  return SupportDetails(
    build: build,
    platform: platform,
    platformShort: short,
    server: server,
    language: language,
  );
}

/// Opens a support email draft for [supportContext]. Without a mail app, copies
/// [fallbackCopy] (the address by default) and says so.
Future<void> emailSupport(
  BuildContext context,
  WidgetRef ref, {
  required SupportContext supportContext,
  String? diagnosticsJson,
  String? questionSummary,
  Future<bool> Function(Uri uri)? launcher,
}) async {
  final details = await collectSupportDetails(context, ref);
  final uri = buildSupportEmailUri(
    context: supportContext,
    details: details,
    diagnosticsJson: diagnosticsJson,
    questionSummary: questionSummary,
    bodyPrompt: t('support_email_prompt'),
    tryingPrompt: t('support_email_trying'),
    detailsNote: t('support_email_details_note'),
  );
  var opened = false;
  try {
    opened = launcher != null
        ? await launcher(uri)
        : await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Object {
    opened = false;
  }
  if (opened || !context.mounted) return;
  final report = diagnosticsJson;
  await ref
      .read(clipboardProvider)
      .copy(report ?? supportEmail, sensitive: false);
  if (!context.mounted) return;
  showSnack(
    context,
    t(
      report == null
          ? 'support_email_address_copied'
          : 'support_email_fallback',
      args: {'email': supportEmail},
    ),
  );
}

/// The Contact Support sheet: Email Support, Diagnostics (only with an unlocked vault, via
/// [onDiagnostics]), Help Website, Privacy Policy and Terms of Use.
Future<void> showSupportSheet(
  BuildContext context,
  WidgetRef ref, {
  SupportContext? supportContext,
  VoidCallback? onDiagnostics,
}) {
  final sc = supportContext ?? SupportContext.of(context);
  return showAdaptiveSheet<void>(
    context,
    title: t('contact_support'),
    builder: (sheetCtx) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      children: [
        if (supportChatEnabled)
          ListTile(
            key: const Key('support.chat'),
            leading: const Icon(Symbols.chat_rounded),
            title: Text(t('ask_liso_help')),
            onTap: () {
              Navigator.of(sheetCtx).pop();
              unawaited(
                showSupportChat(
                  context,
                  supportContext: sc,
                  onDiagnostics: onDiagnostics,
                ),
              );
            },
          ),
        ListTile(
          key: const Key('support.email'),
          leading: const Icon(Symbols.mail_rounded),
          title: Text(t('email_support')),
          subtitle: const Text(supportEmail),
          onTap: () {
            Navigator.of(sheetCtx).pop();
            unawaited(emailSupport(context, ref, supportContext: sc));
          },
        ),
        if (onDiagnostics != null)
          ListTile(
            key: const Key('support.diagnostics'),
            leading: const Icon(Symbols.troubleshoot_rounded),
            title: Text(t('diagnostics')),
            subtitle: Text(t('support_send_diagnostics_desc')),
            onTap: () {
              Navigator.of(sheetCtx).pop();
              onDiagnostics();
            },
          ),
        ListTile(
          key: const Key('support.website'),
          leading: const Icon(Symbols.language_rounded),
          title: Text(t('support_website')),
          subtitle: Text(supportWebsiteUrl.host),
          onTap: () async {
            Navigator.of(sheetCtx).pop();
            await launchUrl(
              supportWebsiteUrl,
              mode: LaunchMode.externalApplication,
            );
          },
        ),
        ListTile(
          key: const Key('support.privacy'),
          leading: const Icon(Symbols.policy_rounded),
          title: Text(t('privacy_policy')),
          onTap: () async {
            Navigator.of(sheetCtx).pop();
            await launchUrl(privacyUrl, mode: LaunchMode.externalApplication);
          },
        ),
        ListTile(
          key: const Key('support.terms'),
          leading: const Icon(Symbols.gavel_rounded),
          title: Text(t('terms_of_use')),
          onTap: () async {
            Navigator.of(sheetCtx).pop();
            await launchUrl(termsUrl, mode: LaunchMode.externalApplication);
          },
        ),
      ],
    ),
  );
}

/// The (?) button in the top bar of the sign-in screens: opens [showSupportSheet] labelled for
/// the current screen.
class SupportHelpButton extends ConsumerWidget {
  const SupportHelpButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => IconButton(
    key: const Key('support.help'),
    tooltip: t('contact_support'),
    icon: const Icon(Symbols.help_rounded),
    onPressed: () => showSupportSheet(context, ref),
  );
}

/// "Version 2.2.0 (76)" in small muted text; a tap copies the version for a support email.
class AppVersionLabel extends ConsumerWidget {
  const AppVersionLabel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final label = t('version_n', args: {'v': appVersionLabel});
    return Semantics(
      button: true,
      label: label,
      hint: t('copy'),
      excludeSemantics: true,
      child: InkWell(
        key: const Key('support.version'),
        borderRadius: BorderRadius.circular(8),
        onTap: () =>
            copyValue(context, ref, 'Liso $appVersionLabel', sensitive: false),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.75),
            ),
          ),
        ),
      ),
    );
  }
}
