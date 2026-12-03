// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_packs/liso_packs.dart' show Template;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import 'widgets.dart';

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

/// Logins, passwords and 2FA entries get a letter tile (they are told apart by name); other
/// items show their template's icon.
bool usesMonogram(Template? t) =>
    t?.category == 'login' ||
    const {'login', 'password', 'otp', 'email'}.contains(t?.legacyCategory);

class ItemAvatar extends StatelessWidget {
  const ItemAvatar({
    super.key,
    required this.template,
    required this.title,
    this.size = 44,
  });
  final Template? template;
  final String title;
  final double size;

  @override
  Widget build(BuildContext context) => usesMonogram(template)
      ? Monogram(title, size: size, fallbackIcon: packIcon(template?.icon))
      : ItemIcon(packIcon(template?.icon), size: size);
}
