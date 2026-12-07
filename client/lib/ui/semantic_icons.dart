// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_packs/liso_packs.dart' show Template;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

/// A curated Material Symbol + semantic accent color for Tier 2 smart fallback and manual `icon:<id>` overrides.
class SemanticIconEntry {
  const SemanticIconEntry({
    required this.id,
    required this.label,
    required this.icon,
    required this.color,
  });

  final String id;
  final String label;
  final IconData icon;
  final Color color;
}

/// Offline Tier 2 semantic icon resolver and curated icon library (`icon:<id>`).
///
/// Replaces plain letter monograms with contextually relevant Material Symbols based on
/// manual `icon:<id>` overrides, template category, folder name, domain/URLs, 2FA issuer,
/// and item title.
class SemanticIcons {
  SemanticIcons._();

  static const List<SemanticIconEntry> all = [
    SemanticIconEntry(
      id: 'key',
      label: 'Key',
      icon: Symbols.key_rounded,
      color: Color(0xFFD97706),
    ),
    SemanticIconEntry(
      id: 'api-key',
      label: 'API Key & Token',
      icon: Symbols.vpn_key_rounded,
      color: Color(0xFFB45309),
    ),
    SemanticIconEntry(
      id: 'globe',
      label: 'Website',
      icon: Symbols.language_rounded,
      color: Color(0xFF2563EB),
    ),
    SemanticIconEntry(
      id: 'totp',
      label: '2FA / Security Code',
      icon: Symbols.shield_lock_rounded,
      color: Color(0xFF059669),
    ),
    SemanticIconEntry(
      id: 'shield',
      label: 'Security',
      icon: Symbols.shield_rounded,
      color: Color(0xFF10B981),
    ),
    SemanticIconEntry(
      id: 'lock',
      label: 'Lock',
      icon: Symbols.lock_rounded,
      color: Color(0xFF4F46E5),
    ),
    SemanticIconEntry(
      id: 'bank',
      label: 'Banking & Finance',
      icon: Symbols.account_balance_rounded,
      color: Color(0xFF0D9488),
    ),
    SemanticIconEntry(
      id: 'card',
      label: 'Card & Payment',
      icon: Symbols.credit_card_rounded,
      color: Color(0xFF4338CA),
    ),
    SemanticIconEntry(
      id: 'wallet',
      label: 'Wallet & Crypto',
      icon: Symbols.account_balance_wallet_rounded,
      color: Color(0xFFEA580C),
    ),
    SemanticIconEntry(
      id: 'mail',
      label: 'Email',
      icon: Symbols.mail_rounded,
      color: Color(0xFF0284C7),
    ),
    SemanticIconEntry(
      id: 'server',
      label: 'Server & Hosting',
      icon: Symbols.dns_rounded,
      color: Color(0xFF0891B2),
    ),
    SemanticIconEntry(
      id: 'database',
      label: 'Database',
      icon: Symbols.storage_rounded,
      color: Color(0xFF7C3AED),
    ),
    SemanticIconEntry(
      id: 'cloud',
      label: 'Cloud',
      icon: Symbols.cloud_rounded,
      color: Color(0xFF0EA5E9),
    ),
    SemanticIconEntry(
      id: 'terminal',
      label: 'Terminal & SSH',
      icon: Symbols.terminal_rounded,
      color: Color(0xFF334155),
    ),
    SemanticIconEntry(
      id: 'code',
      label: 'Developer',
      icon: Symbols.code_rounded,
      color: Color(0xFF6366F1),
    ),
    SemanticIconEntry(
      id: 'ai',
      label: 'AI & Automation',
      icon: Symbols.auto_awesome_rounded,
      color: Color(0xFF9333EA),
    ),
    SemanticIconEntry(
      id: 'wifi',
      label: 'Wi-Fi & Network',
      icon: Symbols.wifi_rounded,
      color: Color(0xFF06B6D4),
    ),
    SemanticIconEntry(
      id: 'telecom',
      label: 'Telecom & ISP',
      icon: Symbols.cell_tower_rounded,
      color: Color(0xFF0284C7),
    ),
    SemanticIconEntry(
      id: 'shopping',
      label: 'Shopping',
      icon: Symbols.shopping_bag_rounded,
      color: Color(0xFFDB2777),
    ),
    SemanticIconEntry(
      id: 'flight',
      label: 'Travel & Flights',
      icon: Symbols.flight_rounded,
      color: Color(0xFF0284C7),
    ),
    SemanticIconEntry(
      id: 'hotel',
      label: 'Hotel & Stay',
      icon: Symbols.hotel_rounded,
      color: Color(0xFF0D9488),
    ),
    SemanticIconEntry(
      id: 'game',
      label: 'Gaming',
      icon: Symbols.sports_esports_rounded,
      color: Color(0xFF7C3AED),
    ),
    SemanticIconEntry(
      id: 'media',
      label: 'Streaming & Media',
      icon: Symbols.play_circle_rounded,
      color: Color(0xFFDC2626),
    ),
    SemanticIconEntry(
      id: 'music',
      label: 'Music & Audio',
      icon: Symbols.music_note_rounded,
      color: Color(0xFFE11D48),
    ),
    SemanticIconEntry(
      id: 'social',
      label: 'Social & Community',
      icon: Symbols.forum_rounded,
      color: Color(0xFF2563EB),
    ),
    SemanticIconEntry(
      id: 'health',
      label: 'Health & Insurance',
      icon: Symbols.health_and_safety_rounded,
      color: Color(0xFF16A34A),
    ),
    SemanticIconEntry(
      id: 'gov',
      label: 'Government & Legal',
      icon: Symbols.gavel_rounded,
      color: Color(0xFF475569),
    ),
    SemanticIconEntry(
      id: 'school',
      label: 'Education',
      icon: Symbols.school_rounded,
      color: Color(0xFF4F46E5),
    ),
    SemanticIconEntry(
      id: 'work',
      label: 'Work & HR',
      icon: Symbols.work_rounded,
      color: Color(0xFF2563EB),
    ),
    SemanticIconEntry(
      id: 'badge',
      label: 'Identity',
      icon: Symbols.badge_rounded,
      color: Color(0xFF0D9488),
    ),
    SemanticIconEntry(
      id: 'document',
      label: 'Note & Document',
      icon: Symbols.sticky_note_2_rounded,
      color: Color(0xFFCA8A04),
    ),
    SemanticIconEntry(
      id: 'phone',
      label: 'Phone',
      icon: Symbols.phone_rounded,
      color: Color(0xFF16A34A),
    ),
    SemanticIconEntry(
      id: 'home',
      label: 'Home & Utilities',
      icon: Symbols.home_rounded,
      color: Color(0xFFEA580C),
    ),
    SemanticIconEntry(
      id: 'car',
      label: 'Vehicle & Transport',
      icon: Symbols.directions_car_rounded,
      color: Color(0xFFDC2626),
    ),
    SemanticIconEntry(
      id: 'gift',
      label: 'Rewards & Gift',
      icon: Symbols.card_giftcard_rounded,
      color: Color(0xFFE11D48),
    ),
    SemanticIconEntry(
      id: 'book',
      label: 'Library & Reading',
      icon: Symbols.menu_book_rounded,
      color: Color(0xFF9333EA),
    ),
  ];

  static final Map<String, SemanticIconEntry> _byId = {
    for (final e in all) e.id: e,
  };

  static SemanticIconEntry? byId(String id) => _byId[id.toLowerCase()];

  static List<SemanticIconEntry> search(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return all;
    return all
        .where(
          (e) =>
              e.label.toLowerCase().contains(q) ||
              e.id.toLowerCase().contains(q),
        )
        .toList();
  }

  /// Resolves the best semantic icon for an item when no brand mark applies.
  static SemanticIconEntry resolve({
    String? overrideIcon,
    Template? template,
    String? title,
    Iterable<String> urls = const [],
    String? folderName,
    String? issuer,
  }) {
    if (overrideIcon != null && overrideIcon.startsWith('icon:')) {
      final hit = byId(overrideIcon.substring(5));
      if (hit != null) return hit;
    }

    // Specialized non-login templates use their dedicated icon directly.
    final tid = template?.id;
    final shortId = (tid != null && tid.startsWith('liso.'))
        ? tid.substring(5)
        : tid;
    switch (shortId) {
      case 'ssh-key':
        return _byId['terminal']!;
      case 'card' || 'v1-cashCard':
        return _byId['card']!;
      case 'v1-bankAccount':
        return _byId['bank']!;
      case 'database' || 'v1-database':
        return _byId['database']!;
      case 'wifi' || 'v1-wirelessRouter':
        return _byId['wifi']!;
      case 'crypto-wallet' || 'v1-cryptoWallet':
        return _byId['wallet']!;
      case 'identity' || 'v1-identity' || 'v1-driversLicense' || 'v1-passport':
        return _byId['badge']!;
      case 'secure-note' || 'document' || 'v1-note':
        return _byId['document']!;
      case 'server' || 'v1-server':
        return _byId['server']!;
      case 'api-credential' || 'v1-apiCredential':
        return _byId['api-key']!;
      case 'passkey':
        return _byId['totp']!;
    }

    // Combine non-sensitive metadata for semantic matching.
    final cleanedTitle = (title ?? '')
        .replaceAll(RegExp(r'\s*\(Alt\s*-\s*[^)]+\)\s*$', caseSensitive: false), '')
        .trim();
    final haystack = [
      cleanedTitle,
      issuer ?? '',
      folderName ?? '',
      ...urls,
    ].join(' ').toLowerCase();

    for (final (id, terms) in _rules) {
      for (final term in terms) {
        if (_containsTerm(haystack, term)) {
          return _byId[id]!;
        }
      }
    }

    // Fallbacks based on template kind / presence of a URL.
    if (shortId == 'authenticator' ||
        shortId == 'v1-otp' ||
        template?.legacyCategory == 'otp') {
      return _byId['totp']!;
    }
    if (urls.any((u) => u.trim().isNotEmpty)) {
      return _byId['globe']!;
    }
    if (template?.icon != null) {
      final mapped = _fromTemplateIcon(template!.icon!);
      if (mapped != null) return mapped;
    }
    return _byId['key']!;
  }

  static SemanticIconEntry? _fromTemplateIcon(String iconName) =>
      switch (iconName) {
        'key' || 'key-round' => _byId['key'],
        'lock' => _byId['lock'],
        'note' || 'file-text' => _byId['document'],
        'book' => _byId['book'],
        'code' || 'terminal' => _byId['terminal'],
        'cloud' => _byId['cloud'],
        'wifi' => _byId['wifi'],
        'wallet' => _byId['wallet'],
        'timer' => _byId['totp'],
        'shield' => _byId['shield'],
        'server' || 'container' || 'boxes' || 'package' => _byId['server'],
        'database' => _byId['database'],
        'id-card' || 'badge' => _byId['badge'],
        'heart-pulse' || 'stethoscope' => _byId['health'],
        'fingerprint' => _byId['totp'],
        'credit-card' => _byId['card'],
        'scale' => _byId['gov'],
        'phone' => _byId['phone'],
        'mail' => _byId['mail'],
        'landmark' => _byId['bank'],
        'gift' => _byId['gift'],
        'car' => _byId['car'],
        _ => null,
      };

  static bool _containsTerm(String haystack, String term) {
    if (term.contains(' ') || term.contains('.')) {
      return haystack.contains(term);
    }
    var start = 0;
    while (true) {
      final idx = haystack.indexOf(term, start);
      if (idx < 0) return false;
      final beforeOk = idx == 0 || !_isWord(haystack.codeUnitAt(idx - 1));
      final afterIdx = idx + term.length;
      final afterOk =
          afterIdx == haystack.length || !_isWord(haystack.codeUnitAt(afterIdx));
      if (beforeOk && afterOk) return true;
      start = idx + 1;
    }
  }

  static bool _isWord(int c) =>
      (c >= 0x30 && c <= 0x39) || (c >= 0x61 && c <= 0x7a);

  // Ordered from specific to general so "API token" matches api-key before generic rules.
  static const List<(String, List<String>)> _rules = [
    (
      'api-key',
      [
        'keys & signing',
        'api key',
        'apikey',
        'api token',
        'access token',
        'secret key',
        'signing',
        'keystore',
        'jks',
        'p12',
        'oauth',
        'webhook',
        'pat',
        'gpg',
        'pgp',
        'token',
        'secret',
        'credential',
      ],
    ),
    (
      'bank',
      [
        'finance & banking',
        'bank',
        'banking',
        'bpi',
        'bdo',
        'unionbank',
        'metrobank',
        'landbank',
        'securitybank',
        'chinabank',
        'rcbc',
        'eastwest',
        'seabank',
        'gotyme',
        'tonik',
        'cimb',
        'gcash',
        'maya',
        'paymaya',
        'loan',
        'mortgage',
        'invest',
        'broker',
        'stock',
        'tax',
        'bir',
        'irs',
        'payroll',
        'invoice',
        'accounting',
        'treasury',
      ],
    ),
    (
      'card',
      [
        'payments',
        'payment',
        'billing',
        'checkout',
        'credit card',
        'debit card',
      ],
    ),
    (
      'wallet',
      [
        'wallet',
        'crypto',
        'bitcoin',
        'ethereum',
        'solana',
        'defi',
        'web3',
        'mnemonic',
        'seed phrase',
        'blockchain',
      ],
    ),
    (
      'mail',
      [
        'accounts & email',
        'email',
        'webmail',
        'mail',
        'smtp',
        'imap',
        'inbox',
        'newsletter',
      ],
    ),
    (
      'server',
      [
        'servers',
        'server',
        'vps',
        'cpanel',
        'whm',
        'plesk',
        'ssh',
        'host',
        'dns',
        'domain',
        'proxmox',
        'nas',
        'homelab',
        'admin panel',
        'router',
        'modem',
      ],
    ),
    (
      'database',
      [
        'database',
        'postgres',
        'postgresql',
        'mysql',
        'mariadb',
        'mongodb',
        'redis',
        'sqlite',
      ],
    ),
    (
      'telecom',
      [
        'starlink',
        'telecom',
        'fiber',
        'broadband',
        'internet',
        'pldt',
        'converge',
        'globe telecom',
        'smart',
        'dito',
        'cellular',
        'carrier',
      ],
    ),
    (
      'flight',
      [
        'flight',
        'airline',
        'airways',
        'airport',
        'cebupacific',
        'philippine airlines',
        'travel',
        'trip',
        'passport',
      ],
    ),
    (
      'hotel',
      [
        'hotel',
        'resort',
        'stay',
        'hostel',
      ],
    ),
    (
      'shopping',
      [
        'shopping & services',
        'shop',
        'shopping',
        'store',
        'mall',
        'ecommerce',
        'order',
        'courier',
        'delivery',
        'parcel',
        'lazada',
        'zalora',
      ],
    ),
    (
      'game',
      [
        'game',
        'gaming',
        'arcade',
        'esports',
        'mmorpg',
        'rpg',
        'clan',
        'guild',
      ],
    ),
    (
      'media',
      [
        'stream',
        'streaming',
        'movie',
        'cinema',
        'anime',
        'video',
        'tv',
      ],
    ),
    (
      'music',
      [
        'music',
        'audio',
        'podcast',
        'radio',
      ],
    ),
    (
      'social',
      [
        'social & media',
        'forum',
        'community',
        'social',
        'chat',
        'club',
        'blog',
      ],
    ),
    (
      'health',
      [
        'health',
        'medical',
        'clinic',
        'hospital',
        'pharmacy',
        'dental',
        'insurance',
        'hmo',
        'maxicare',
        'medicard',
      ],
    ),
    (
      'gov',
      [
        'gov',
        'government',
        'sss',
        'philhealth',
        'pagibig',
        'nbi',
        'dfa',
        'lto',
        'prc',
        'sec',
        'dti',
        'municipal',
        'court',
        'legal',
      ],
    ),
    (
      'school',
      [
        'school',
        'university',
        'college',
        'academy',
        'course',
        'learning',
        'student',
        'campus',
      ],
    ),
    (
      'ai',
      [
        'ai',
        'llm',
        'gpt',
        'chatgpt',
        'openai',
        'model',
        'prompt',
      ],
    ),
    (
      'work',
      [
        'work',
        'hr',
        'payroll',
        'erp',
        'crm',
        'office',
      ],
    ),
    (
      'home',
      [
        'meralco',
        'maynilad',
        'water',
        'electric',
        'utility',
        'utilities',
        'home',
      ],
    ),
    (
      'cloud',
      [
        'cloud',
        'storage',
        'backup',
      ],
    ),
  ];
}
