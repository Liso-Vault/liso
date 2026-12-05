// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart' show FileManifestRecord;
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import '../config.dart';
import '../items_view.dart';
import '../session.dart' show agentTokenPattern;

/// A tool call that the profile does not allow, or that targets something out of scope.
/// Out-of-scope items are reported exactly like missing ones.
class ScopeDenied implements Exception {
  const ScopeDenied(this.message);
  final String message;
}

/// A hard block (PLAN §9.3): recovery phrase, master password, keyset, AMK and vault keys are
/// never returned through any tool, whatever the profile or approval.
class HardBlocked implements Exception {
  const HardBlocked(this.reason);
  final String reason;
}

/// Enforces an agent profile on every tool call.
class ProfileScope {
  ProfileScope(this.profile);

  final McpProfile profile;

  bool vaultAllowed(Liso l, String vaultId) {
    // Travel Mode hides non-safe vaults on every device it syncs to; agents must not see them
    // either, whatever the profile says.
    if (l.travelMode.isEnabled && !l.travelMode.isVaultSafe(vaultId)) return false;
    if (profile.vaults.isEmpty) return true;
    final name = (l.sharing.vaultName(vaultId) ?? '').toLowerCase();
    return profile.vaults.any((v) => v == vaultId || v.toLowerCase() == name);
  }

  bool folderAllowed(Liso l, String vaultId, String? folderId) {
    if (profile.folders.isEmpty) return true;
    if (folderId == null) return false;
    final name = (folderName(l, vaultId, folderId) ?? '').toLowerCase();
    return profile.folders.any((f) => f == folderId || (name.isNotEmpty && f.toLowerCase() == name));
  }

  bool tagsAllowed(List<String> tags) =>
      profile.tags.isEmpty || tags.any(profile.tags.contains);

  /// Whether the profile can see [vi] (trashed items are never visible to agents, except to
  /// the trash tools with [trashed]).
  bool itemAllowed(Liso l, VaultItem vi, {bool trashed = false}) =>
      (vi.item.trashedAt != null) == trashed &&
      vaultAllowed(l, vi.vaultId) &&
      folderAllowed(l, vi.vaultId, vi.item.folderId) &&
      tagsAllowed(vi.item.tags);

  /// Every item the profile may see ([trashed]: the trashed ones instead).
  List<VaultItem> visibleItems(Liso l, {bool trashed = false}) => [
    for (final vi in l.items.list(trashed: trashed))
      if (itemAllowed(l, vi, trashed: trashed)) vi,
  ];

  /// Vault ids in scope.
  List<String> visibleVaults(Liso l) => [
    for (final v in l.engine.vaults)
      if (vaultAllowed(l, v.vaultId)) v.vaultId,
  ];

  /// Files carry no tags, so a profile limited by tags sees no files.
  bool fileAllowed(Liso l, String vaultId, FileManifestRecord m) =>
      profile.tags.isEmpty && vaultAllowed(l, vaultId) && folderAllowed(l, vaultId, l.files.folderOf(vaultId, m));

  void requireRead() {
    if (!profile.read) throw ScopeDenied('profile "${profile.name}" is not allowed to read secrets (--read)');
  }

  void requireWrite() {
    if (!profile.write) throw ScopeDenied('profile "${profile.name}" is not allowed to write (--write)');
  }

  void requireDelete() {
    if (!profile.delete) {
      throw ScopeDenied('profile "${profile.name}" is not allowed to delete permanently or remove members (--delete)');
    }
  }

  void requireFiles() {
    if (!profile.files) throw ScopeDenied('profile "${profile.name}" has no access to files (--files)');
  }

  void requireShare() {
    if (!profile.share) throw ScopeDenied('profile "${profile.name}" cannot manage shared-vault members (--share)');
  }

  void requireExec() {
    if (!profile.exec) throw ScopeDenied('profile "${profile.name}" is not allowed to run commands (--exec)');
  }

  /// Listing metadata within the scope is allowed for every profile.
  void requireListing() {}
}

String _norm(String s) => foldText(s).replaceAll(RegExp('[^a-z0-9]'), '');

/// Names that ask for Liso's own key material. A tool argument naming one of these is blocked
/// before anything is looked up.
const Set<String> blockedNames = {
  'recoveryphrase',
  'lisorecoveryphrase',
  'masterpassword',
  'lisomasterpassword',
  'keyset',
  'accountkeyset',
  'amk',
  'accountmasterkey',
  'masterkey',
  'vaultkey',
  'vaultkeys',
  'identitykey',
  'identitysecretkey',
  'sharingkey',
  'sharingsecretkey',
  'devicekey',
  'sessionkey',
  'lisosession',
  'agenttoken',
  'lisoagenttoken',
};

/// Distinctive names matched anywhere inside a field label ("Recovery phrase (backup)").
const Set<String> _labelSubstrings = {
  'recoveryphrase',
  'masterpassword',
  'accountkeyset',
  'accountmasterkey',
  'identitysecretkey',
  'sharingsecretkey',
  'lisosession',
  'agenttoken',
};

bool isBlockedName(String? s) => s != null && blockedNames.contains(_norm(s));

/// A field label that names Liso key material, also inside a longer label.
bool isBlockedLabel(String? s) {
  if (s == null) return false;
  final n = _norm(s);
  return blockedNames.contains(n) || _labelSubstrings.any(n.contains);
}

/// An item title that says it holds Liso's own recovery phrase, master password or keys
/// ("My Liso master password", "liso recovery phrase backup").
bool isBlockedTitle(String? s) {
  if (s == null) return false;
  final n = _norm(s);
  if (!n.contains('liso')) return false;
  return _labelSubstrings.any(n.contains) || n.contains('vaultkey') || n.contains('keyset');
}

// ---------------------------------------------------------------- text folding

const Map<int, String> _latinFold = {
  0xe0: 'a', 0xe1: 'a', 0xe2: 'a', 0xe3: 'a', 0xe4: 'a', 0xe5: 'a', 0xe7: 'c', 0xe8: 'e',
  0xe9: 'e', 0xea: 'e', 0xeb: 'e', 0xec: 'i', 0xed: 'i', 0xee: 'i', 0xef: 'i', 0xf1: 'n',
  0xf2: 'o', 0xf3: 'o', 0xf4: 'o', 0xf5: 'o', 0xf6: 'o', 0xf8: 'o', 0xf9: 'u', 0xfa: 'u',
  0xfb: 'u', 0xfc: 'u', 0xfd: 'y', 0xff: 'y',
  // Cyrillic and Greek letters that look like Latin ones
  0x430: 'a', 0x435: 'e', 0x43e: 'o', 0x440: 'p', 0x441: 'c', 0x443: 'y', 0x445: 'x',
  0x456: 'i', 0x458: 'j', 0x455: 's', 0x3bf: 'o', 0x3b1: 'a', 0x3b9: 'i', 0x3ba: 'k',
  0x3bd: 'v', 0x3c1: 'p', 0x3c4: 't', 0x3c5: 'u', 0x3c7: 'x',
};

/// Compatibility folding for guard checks (a small NFKD + case fold): lowercase, fullwidth
/// ASCII to ASCII, combining marks and zero-width/format characters removed, accented Latin
/// and Latin-looking Cyrillic/Greek letters mapped to ASCII.
String foldText(String input) {
  final b = StringBuffer();
  for (final r in input.toLowerCase().runes) {
    var c = r;
    if (c >= 0xff01 && c <= 0xff5e) c -= 0xfee0; // fullwidth forms
    if ((c >= 0x300 && c <= 0x36f) || // combining marks
        (c >= 0x200b && c <= 0x200f) ||
        (c >= 0x2060 && c <= 0x2064) ||
        c == 0xfeff ||
        c == 0xad) {
      continue;
    }
    final f = _latinFold[c];
    if (f != null) {
      b.write(f);
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString().toLowerCase();
}

// ---------------------------------------------------------------- BIP-39 runs

final Map<String, String> _bip39Prefix = () {
  final m = <String, String>{};
  for (final w in cr.bip39EnglishWordlist) {
    if (w.length >= 4) m[w.substring(0, 4)] = w;
  }
  return m;
}();
final Set<String> _bip39 = cr.bip39EnglishWordlist.toSet();

/// Splits a run of letters into BIP-39 words ("abandonability" -> [abandon, ability]); null
/// when it cannot be split.
List<String>? _segment(String run) {
  if (run.length > 400) return null;
  final best = List<List<String>?>.filled(run.length + 1, null);
  best[0] = const [];
  for (var i = 0; i < run.length; i++) {
    final prev = best[i];
    if (prev == null) continue;
    for (var len = 3; len <= 8 && i + len <= run.length; len++) {
      final w = run.substring(i, i + len);
      if (_bip39.contains(w) && best[i + len] == null) best[i + len] = [...prev, w];
    }
  }
  return best[run.length];
}

/// Maximal runs of consecutive BIP-39 words in [text], after folding. Words may be separated
/// by anything that is not a letter (spaces, newlines, commas, numbering like "1." or "(2)"),
/// written in any case, run together without separators, or abbreviated to their unique
/// first four letters.
List<List<String>> bip39Runs(String text) {
  final runs = <List<String>>[];
  var cur = <String>[];
  void flush() {
    if (cur.isNotEmpty) runs.add(cur);
    cur = <String>[];
  }

  for (final m in RegExp('[a-z]+|[^a-z]+').allMatches(foldText(text))) {
    final t = m.group(0)!;
    if (!RegExp('^[a-z]').hasMatch(t)) {
      // digits and punctuation separate words but do not end a run
      continue;
    }
    if (_bip39.contains(t)) {
      cur.add(t);
    } else if (t.length == 4 && _bip39Prefix.containsKey(t)) {
      cur.add(_bip39Prefix[t]!);
    } else if (_segment(t) case final seg?) {
      cur.addAll(seg);
    } else {
      flush();
    }
  }
  flush();
  return runs;
}

// ---------------------------------------------------------------- encoded forms

final RegExp _hexRun = RegExp(r'(?:[0-9a-fA-F]{2}[\s:-]?){16,}');
final RegExp _b64Run = RegExp(r'[A-Za-z0-9+/_\-\s]{22,}={0,2}');

/// Byte strings hidden in [text] as hex or base64/base64url (whitespace and `:`/`-` separators
/// ignored). Each candidate is at least 16 bytes.
List<Uint8List> decodedForms(String text) {
  final out = <Uint8List>[];
  final seen = <String>{};
  void add(Uint8List b) {
    if (b.length >= 16 && seen.add(cr.toBase64Url(b))) out.add(b);
  }

  for (final m in _hexRun.allMatches(text)) {
    final h = m.group(0)!.replaceAll(RegExp(r'[\s:-]'), '');
    try {
      add(cr.fromHex(h.length.isOdd ? h.substring(0, h.length - 1).toLowerCase() : h.toLowerCase()));
    } on Object {
      // not hex
    }
  }
  for (final m in _b64Run.allMatches(text)) {
    var t = m.group(0)!.replaceAll(RegExp(r'\s'), '').replaceAll('=', '');
    if (t.length < 22) continue;
    t = t.replaceAll('+', '-').replaceAll('/', '_');
    // try every alignment so a prefix or suffix does not hide the payload
    for (var cut = 0; cut < 4 && t.length - cut >= 22; cut++) {
      var u = t.substring(cut);
      if (u.length % 4 == 1) u = u.substring(0, u.length - 1);
      try {
        add(base64Url.decode(base64Url.normalize(u)));
      } on Object {
        // not base64
      }
    }
  }
  return out;
}

bool _containsBytes(Uint8List hay, Uint8List needle) {
  if (needle.isEmpty || needle.length > hay.length) return false;
  outer:
  for (var i = 0; i <= hay.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}

String? _utf8Text(Uint8List b) {
  try {
    final s = utf8.decode(b);
    return s.runes.every((r) => r >= 0x20 || r == 9 || r == 10 || r == 13) ? s : null;
  } on Object {
    return null;
  }
}

/// Checks values before they leave through MCP.
class SecretGuard {
  SecretGuard(this.liso, {this.maxPhraseDerivations = 256});

  final Liso liso;

  /// Upper bound on PBKDF2 phrase derivations in one check; above it the value is blocked
  /// (fail closed) instead of spending unbounded time.
  final int maxPhraseDerivations;

  /// Raw bytes of every key in memory (AMK, keyset secrets, vault keys).
  List<Uint8List> _keys() {
    final keys = liso.keys;
    final out = <Uint8List>[
      keys.amk,
      keys.keyset.identitySeed,
      keys.keyset.identitySecretKey,
      keys.keyset.pqSharingSeed,
      keys.keyset.pqSharingSecretKey,
      keys.keyset.pqIdentitySeed,
      keys.keyset.pqIdentitySecretKey,
      cr.encodeAccountKeyset(keys.keyset),
    ];
    final ring = liso.keyring;
    for (final v in liso.engine.vaults) {
      for (final e in ring.epochs(v.vaultId)) {
        out.add(ring.epoch(v.vaultId, e).vaultKey);
      }
    }
    return out;
  }

  /// Text encodings of every key in memory.
  List<String> _keyEncodings() => [
    for (final k in _keys()) ...[cr.toBase64Url(k), base64.encode(k).replaceAll('=', ''), cr.toHex(k)],
  ];

  static final RegExp _sessionRe = RegExp(r'ls1\.[A-Za-z0-9_-]{43}');

  /// Throws [HardBlocked] if [text] contains key material, a session key or an agent token
  /// (cheap; used on every tool result).
  void scanText(String text) {
    if (_sessionRe.hasMatch(text) || agentTokenPattern.hasMatch(text)) throw const HardBlocked('session key');
    final lower = text.toLowerCase();
    for (final enc in _keyEncodings()) {
      if (enc.length >= 32 && (text.contains(enc) || lower.contains(enc.toLowerCase()))) {
        throw const HardBlocked('vault key material');
      }
    }
  }

  /// Whether [text] holds this account's recovery phrase anywhere: any window of 12/15/18/21/24
  /// consecutive BIP-39 words (see [bip39Runs]) is checksum-checked, derived and compared with
  /// the account's recovery auth key; hex/base64 forms of the phrase text or of its entropy
  /// are decoded and checked too. The phrase is never stored; candidates are wiped after use.
  bool containsRecoveryPhrase(String text, {int depth = 0}) {
    final want = liso.account!.info.recoveryAuthPubkey;
    var budget = maxPhraseDerivations;
    bool matches(String phrase) {
      if (!cr.validateMnemonic(phrase)) return false;
      if (--budget < 0) throw const HardBlocked('too many phrase candidates');
      final seed = cr.mnemonicToSeed(phrase);
      final kp = cr.deriveRecoveryAuthKeyPair(seed);
      cr.wipe(seed);
      final pub = cr.toBase64Url(kp.publicKey);
      cr.wipe(kp.secretKey);
      cr.wipe(kp.seed);
      return pub == want;
    }

    for (final run in bip39Runs(text)) {
      if (run.length < 12) continue;
      for (final n in const [12, 15, 18, 21, 24]) {
        for (var i = 0; i + n <= run.length; i++) {
          if (matches(run.sublist(i, i + n).join(' '))) return true;
        }
      }
    }
    if (depth < 2) {
      for (final b in decodedForms(text)) {
        if (const {16, 20, 24, 28, 32}.contains(b.length) && matches(cr.entropyToMnemonic(b))) return true;
        final t = _utf8Text(b);
        if (t != null && containsRecoveryPhrase(t, depth: depth + 1)) return true;
      }
    }
    return false;
  }

  /// Key material in decoded (hex/base64, any separators or alignment) forms of [text].
  bool containsEncodedKey(String text) {
    final forms = decodedForms(text);
    if (forms.isEmpty) return false;
    final keys = _keys();
    for (final b in forms) {
      for (final k in keys) {
        if (_containsBytes(b, k)) return true;
      }
      final t = _utf8Text(b);
      if (t != null) {
        try {
          scanText(t);
        } on HardBlocked {
          return true;
        }
      }
    }
    return false;
  }

  /// Texts that could carry the master password inside [value]: the value, trimmed, without a
  /// `label:` prefix, its lines, and decoded text forms (bounded, each costs one Argon2id).
  static List<String> passwordCandidates(String value) {
    final out = <String>{};
    void add(String s) {
      if (s.isNotEmpty && s.length <= 512 && out.length < 8) out.add(s);
    }

    add(value);
    add(value.trim());
    final m = RegExp(r'^[^:\n]{1,40}:\s*(.+)$').firstMatch(value.trim());
    if (m != null) add(m.group(1)!.trim());
    final lines = value.split(RegExp(r'\r?\n')).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    if (lines.length > 1) {
      for (final l in lines.take(4)) {
        add(l);
      }
    }
    for (final b in decodedForms(value).take(2)) {
      final t = _utf8Text(b);
      if (t != null) add(t.trim());
    }
    return out.toList();
  }

  /// Full check of one secret value before `get_secret` returns it: key material (also when
  /// encoded), this account's recovery phrase anywhere in the value, and the master password
  /// (checked against the password slot, also inside the value: see [passwordCandidates]).
  Future<void> checkSecret(String value) async {
    scanText(value);
    if (containsEncodedKey(value)) throw const HardBlocked('vault key material');
    if (containsRecoveryPhrase(value)) throw const HardBlocked('recovery phrase');
    for (final c in passwordCandidates(value)) {
      if (await liso.verifyPassword(c)) throw const HardBlocked('master password');
    }
  }

  /// Item-wide check (cheap, no Argon2id): the recovery phrase split across fields, the title
  /// and the notes, or key material anywhere in the item. Blocks every field of such an item.
  void checkItem(VaultItem vi, List<String> fieldTexts) {
    final pieces = [vi.item.title, ...fieldTexts, ...vi.item.urls.map((u) => u.url), vi.item.notes]
        .where((x) => x.trim().isNotEmpty)
        .toList();
    final all = pieces.join('\n');
    scanText(all);
    if (containsEncodedKey(all)) throw const HardBlocked('vault key material');
    if (containsRecoveryPhrase(all) || containsRecoveryPhrase(pieces.reversed.join('\n'))) {
      throw const HardBlocked('recovery phrase');
    }
    // the phrase may be split over two pieces in any order (notes first, then a field)
    final wordy = [for (final x in pieces) if (bip39Runs(x).isNotEmpty) x];
    if (wordy.length > 8) return;
    for (final a in wordy) {
      for (final b in wordy) {
        if (!identical(a, b) && containsRecoveryPhrase('$a\n$b')) throw const HardBlocked('recovery phrase');
      }
    }
  }
}

/// Field types whose raw value is never returned (TOTP returns the current code instead).
const Set<String> derivedOnlyFieldTypes = {'totp', 'hotp', 'passkey'};
