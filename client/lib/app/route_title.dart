// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';

/// Web: the browser tab says which page is open ("Settings · Liso"), so tabs, history and
/// bookmarks can be told apart. Section names only: never an item's title, a vault name or
/// anything else from the vault, since the title lands in browser history.
class RouteTitle extends StatefulWidget {
  const RouteTitle({super.key, required this.router, required this.child});

  final GoRouter router;
  final Widget child;

  @override
  State<RouteTitle> createState() => _RouteTitleState();
}

class _RouteTitleState extends State<RouteTitle> {
  late Listenable _source;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void didUpdateWidget(RouteTitle old) {
    super.didUpdateWidget(old);
    if (!identical(old.router, widget.router)) {
      _source.removeListener(_onRoute);
      _subscribe();
    }
  }

  void _subscribe() {
    _source = Listenable.merge([
      widget.router.routerDelegate,
      widget.router.routeInformationProvider,
    ]);
    if (kIsWeb) _source.addListener(_onRoute);
  }

  String? _current() =>
      pageTitleKey(widget.router.routeInformationProvider.value.uri);

  /// The router can notify while the app is building (the first route, redirects): rebuild
  /// after the frame instead of mid-build. The title is read fresh at build time, so a burst
  /// of route changes settles on the last one.
  void _onRoute() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _source.removeListener(_onRoute);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return widget.child;
    final app = t('app_name');
    final page = _current();
    return Title(
      title: page == null ? app : '${t(page)} · $app',
      color: Theme.of(context).colorScheme.primary,
      child: widget.child,
    );
  }
}

/// The translation key for the section [uri] is in, or null for the app name alone.
@visibleForTesting
String? pageTitleKey(Uri uri) => switch (uri.pathSegments) {
  ['unlock', ...] => 'unlock',
  ['vault', ...] => 'vault',
  ['otp', ...] => 'two_factor',
  ['files', ...] => 'files',
  ['health', ...] => 'password_health',
  ['settings', ...] => 'settings',
  ['generator', ...] => 'password_generator',
  ['cipher', ...] => 'encryption_tool',
  ['account', ...] => 'account',
  ['agents', ...] => 'ai_agents',
  _ => null,
};
