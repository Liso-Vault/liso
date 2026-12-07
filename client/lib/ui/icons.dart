// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart' show Template;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../state/providers.dart';
import '../state/vault_repository.dart';
import 'brand_catalog.dart';
import 'brand_logo.dart';
import 'favicon_service.dart';
import 'semantic_icons.dart';

/// Pack icon names (Lucide-style ids in templates) mapped to Material icons.
IconData packIcon(String? name) => switch (name) {
  'key' || 'key-round' => Symbols.key_rounded,
  'lock' => Symbols.lock_rounded,
  'note' || 'file-text' => Symbols.sticky_note_2_rounded,
  'book' => Symbols.menu_book_rounded,
  'code' || 'terminal' => Symbols.terminal_rounded,
  'cloud' => Symbols.cloud_rounded,
  'wifi' => Symbols.wifi_rounded,
  'wallet' => Symbols.account_balance_wallet_rounded,
  'timer' => Symbols.timer_rounded,
  'shield' => Symbols.shield_rounded,
  'server' || 'container' || 'boxes' || 'package' => Symbols.dns_rounded,
  'database' => Symbols.storage_rounded,
  'id-card' || 'badge' => Symbols.badge_rounded,
  'heart-pulse' || 'stethoscope' => Symbols.health_and_safety_rounded,
  'fingerprint' => Symbols.fingerprint_rounded,
  'credit-card' => Symbols.credit_card_rounded,
  'workflow' => Symbols.account_tree_rounded,
  'users' => Symbols.groups_rounded,
  'trees' => Symbols.forest_rounded,
  'shapes' => Symbols.category_rounded,
  'scale' => Symbols.gavel_rounded,
  'phone' => Symbols.phone_rounded,
  'mail' => Symbols.mail_rounded,
  'landmark' => Symbols.account_balance_rounded,
  'gift' => Symbols.card_giftcard_rounded,
  'car' => Symbols.directions_car_rounded,
  _ => Symbols.description_rounded,
};

/// Icons offered in the template builder (pack icon ids).
const List<String> builderIcons = [
  'key',
  'lock',
  'note',
  'credit-card',
  'id-card',
  'wallet',
  'server',
  'database',
  'cloud',
  'wifi',
  'shield',
  'mail',
  'phone',
  'car',
  'gift',
  'landmark',
  'users',
  'code',
  'shapes',
];

/// Logins, passwords and 2FA entries historically used a monogram; retained for callers checking
/// item category semantics.
bool usesMonogram(Template? t) =>
    t?.category == 'login' ||
    const {'login', 'password', 'otp', 'email'}.contains(t?.legacyCategory);

/// Collects all URLs stored on [item] (both `item.urls` and any `url` field values).
List<String> itemIconUrls(ItemRecord item) {
  final out = <String>[];
  final seen = <String>{};
  void add(String raw) {
    final s = raw.trim();
    if (s.isNotEmpty && seen.add(s)) out.add(s);
  }

  for (final u in item.urls) {
    add(u.url);
  }
  for (final f in item.fields) {
    if (f is ItemFieldUrl) {
      add(f.value);
    } else if (f.type == 'url') {
      final v = f.toJson()['value'];
      if (v is String) add(v);
    }
  }
  return out;
}

/// Extracts the first non-empty TOTP/HOTP issuer from [item], if any.
String? itemOtpIssuer(ItemRecord item) {
  for (final f in item.fields) {
    if (f is ItemFieldTotp) {
      final issuer = f.value?.issuer?.trim();
      if (issuer != null && issuer.isNotEmpty) return issuer;
    }
  }
  return null;
}

/// Unified 3-tier item avatar:
/// 1. Manual override (`brand:<slug>` or `icon:<id>`)
/// 2. Tier 1: Offline bundled Simple Icons brand mark (via domain, app ID, issuer, or title)
/// 3. Tier 3 (opt-in): Cached bare-domain website icon when `showWebsiteIcons` is enabled
/// 4. Tier 2: Smart semantic Material Symbol based on template, folder, domain, and title
class ItemAvatar extends ConsumerStatefulWidget {
  const ItemAvatar({
    super.key,
    required this.template,
    required this.title,
    this.size = 44,
    this.overrideIcon,
    this.urls = const [],
    this.appIds = const [],
    this.folderName,
    this.issuer,
    this.item,
    this.vaultId,
  });

  final Template? template;
  final String title;
  final double size;
  final String? overrideIcon;
  final List<String> urls;
  final List<String> appIds;
  final String? folderName;
  final String? issuer;
  final ItemRecord? item;
  final String? vaultId;

  @override
  ConsumerState<ItemAvatar> createState() => _ItemAvatarState();
}

class _ItemAvatarState extends ConsumerState<ItemAvatar> {
  String? _requestedHost;

  void _ensureFavicon(String host) {
    if (_requestedHost == host) return;
    _requestedHost = host;
    unawaited(
      FaviconService.instance.fetch(host).then((bytes) {
        if (mounted && _requestedHost == host && bytes != null) {
          setState(() {});
        }
      }),
    );
  }

  String? _folderName(VaultRepository? repo) {
    if (widget.folderName != null) return widget.folderName;
    final item = widget.item;
    final vid = widget.vaultId;
    if (repo == null || item == null || vid == null || item.folderId == null) {
      return null;
    }
    for (final f in repo.folders(vid)) {
      if (f.id == item.folderId) return f.nameValue;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final showWebsiteIcons = ref.watch(
      uiSettingsProvider.select((s) => s.showWebsiteIcons),
    );
    final packs = ref.watch(packsProvider);
    final repo = ref.watch(vaultRepositoryProvider);

    final item = widget.item;
    final effectiveOverride = widget.overrideIcon ?? item?.icon;
    final effectiveUrls = widget.urls.isNotEmpty
        ? widget.urls
        : (item == null ? const <String>[] : itemIconUrls(item));
    final effectiveAppIds = widget.appIds.isNotEmpty
        ? widget.appIds
        : (item?.appIds ?? const <String>[]);
    final effectiveIssuer =
        widget.issuer ?? (item == null ? null : itemOtpIssuer(item));
    final effectiveFolder = _folderName(repo);

    return ListenableBuilder(
      listenable: BrandCatalog.instance,
      builder: (context, _) {
        final brand = BrandCatalog.instance.resolve(
          overrideIcon: effectiveOverride,
          urls: effectiveUrls,
          appIds: effectiveAppIds,
          title: widget.title,
          issuer: effectiveIssuer,
          packs: packs,
        );
        if (brand != null) {
          return _BrandTile(entry: brand, size: widget.size);
        }

        final semantic = SemanticIcons.resolve(
          overrideIcon: effectiveOverride,
          template: widget.template,
          title: widget.title,
          urls: effectiveUrls,
          folderName: effectiveFolder,
          issuer: effectiveIssuer,
        );
        final fallback = _SemanticTile(entry: semantic, size: widget.size);

        final hasExplicitOverride =
            effectiveOverride != null && effectiveOverride.isNotEmpty;
        if (showWebsiteIcons && !hasExplicitOverride) {
          final host = FaviconService.publicHost(effectiveUrls);
          if (host != null) {
            if (kIsWeb) {
              return _WebFaviconTile(
                host: host,
                size: widget.size,
                fallback: fallback,
              );
            }
            if (FaviconService.instance.hasCached(host)) {
              final bytes = FaviconService.instance.peek(host);
              if (bytes != null) {
                return _MemoryFaviconTile(
                  bytes: bytes,
                  size: widget.size,
                  fallback: fallback,
                );
              }
            } else {
              _ensureFavicon(host);
            }
          }
        }

        return fallback;
      },
    );
  }
}

class _BrandTile extends StatelessWidget {
  const _BrandTile({required this.entry, required this.size});

  final BrandEntry entry;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = legibleBrandColor(entry.color, scheme.surface, scheme.onSurface);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? 0.16 : 0.10),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: BrandMark(
        path: BrandCatalog.instance.pathFor(entry),
        color: fg,
        size: size * 0.52,
      ),
    );
  }
}

class _SemanticTile extends StatelessWidget {
  const _SemanticTile({required this.entry, required this.size});

  final SemanticIconEntry entry;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = legibleBrandColor(entry.color, scheme.surface, scheme.primary);
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fg.withValues(alpha: dark ? 0.20 : 0.12),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(entry.icon, color: fg, size: size * 0.52),
    );
  }
}

class _FaviconFrame extends StatelessWidget {
  const _FaviconFrame({required this.size, required this.child});

  final double size;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: dark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.black.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(size * 0.18),
        child: child,
      ),
    );
  }
}

class _MemoryFaviconTile extends StatelessWidget {
  const _MemoryFaviconTile({
    required this.bytes,
    required this.size,
    required this.fallback,
  });

  final Uint8List bytes;
  final double size;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final dim = size * 0.64;
    return Image.memory(
      bytes,
      width: dim,
      height: dim,
      fit: BoxFit.contain,
      frameBuilder: (_, child, frame, wasSync) => frame != null || wasSync
          ? _FaviconFrame(size: size, child: child)
          : fallback,
      errorBuilder: (_, _, _) => fallback,
    );
  }
}

class _WebFaviconTile extends StatelessWidget {
  const _WebFaviconTile({
    required this.host,
    required this.size,
    required this.fallback,
  });

  final String host;
  final double size;
  final Widget fallback;

  @override
  Widget build(BuildContext context) {
    final dim = size * 0.64;
    return Image.network(
      FaviconService.endpointFor(host).toString(),
      width: dim,
      height: dim,
      fit: BoxFit.contain,
      frameBuilder: (_, child, frame, wasSync) => frame != null || wasSync
          ? _FaviconFrame(size: size, child: child)
          : fallback,
      errorBuilder: (_, _, _) => fallback,
    );
  }
}

/// Preview widget for a specific [BrandEntry] or [SemanticIconEntry] (used in icon picker).
class IconBadgePreview extends StatelessWidget {
  const IconBadgePreview.brand(this.brand, {super.key, this.size = 44})
    : semantic = null;

  const IconBadgePreview.semantic(this.semantic, {super.key, this.size = 44})
    : brand = null;

  final BrandEntry? brand;
  final SemanticIconEntry? semantic;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (brand != null) return _BrandTile(entry: brand!, size: size);
    if (semantic != null) return _SemanticTile(entry: semantic!, size: size);
    return SizedBox.square(dimension: size);
  }
}
