import 'dart:typed_data';

import 'crypto/legacy_aes.dart';
import 'errors.dart';
import 'model/legacy_models.dart';

/// Suffix v1 appended to encrypted uploads (`kEncryptedExtensionExtra`).
const legacyEncryptedSuffix = '.liso.enc';

/// One object from a listing of `<EIP55>/Files/` on the legacy bucket.
class LegacyStoredObject {
  const LegacyStoredObject({
    required this.key,
    required this.etag,
    this.size,
    this.lastModified,
  });

  /// Full object key, e.g. `0xAbc…/Files/photo.png.liso.enc`.
  final String key;

  /// ETag as the listing returned it (quotes optional).
  final String etag;
  final int? size;
  final DateTime? lastModified;

  /// File name with the `.liso.enc` suffix removed.
  String get originalName {
    final name = key.split('/').last;
    return name.endsWith(legacyEncryptedSuffix)
        ? name.substring(0, name.length - legacyEncryptedSuffix.length)
        : name;
  }

  bool get hasEncryptedSuffix => key.endsWith(legacyEncryptedSuffix);
}

/// Resolves v1 item attachment references (S3 ETags) against a bucket
/// listing. v1 never stored object keys on items, only ETags.
class LegacyAttachmentIndex {
  LegacyAttachmentIndex(Iterable<LegacyStoredObject> objects) {
    for (final o in objects) {
      _byEtag.putIfAbsent(LegacyAttachmentRef(o.etag).etag, () => []).add(o);
    }
  }

  final Map<String, List<LegacyStoredObject>> _byEtag = {};

  /// All objects whose ETag matches [ref] (identical content uploaded twice
  /// gives several). Empty if unresolved.
  List<LegacyStoredObject> resolve(LegacyAttachmentRef ref) =>
      List.unmodifiable(_byEtag[ref.etag] ?? const []);

  /// Splits [refs] into resolved (ref → objects) and unresolved refs.
  ({
    Map<LegacyAttachmentRef, List<LegacyStoredObject>> resolved,
    List<LegacyAttachmentRef> unresolved,
  }) resolveAll(Iterable<LegacyAttachmentRef> refs) {
    final resolved = <LegacyAttachmentRef, List<LegacyStoredObject>>{};
    final unresolved = <LegacyAttachmentRef>[];
    for (final r in refs) {
      final hit = resolve(r);
      if (hit.isEmpty) {
        unresolved.add(r);
      } else {
        resolved[r] = hit;
      }
    }
    return (resolved: resolved, unresolved: unresolved);
  }
}

/// Decrypted (or passed-through) attachment content.
class LegacyAttachmentPayload {
  const LegacyAttachmentPayload(this.bytes, {required this.wasEncrypted});

  final Uint8List bytes;

  /// False for pre-0.8.0 uploads stored in plaintext.
  final bool wasEncrypted;
}

/// Decrypts a v1 attachment. Pre-0.8.0 uploads may be unencrypted: if the
/// v1 cipher fails and the bytes start with a known file signature, they are
/// returned as-is with `wasEncrypted == false`.
LegacyAttachmentPayload decodeLegacyAttachment(
  Uint8List bytes,
  Uint8List cipherKey,
) {
  final plainMagic = hasKnownFileSignature(bytes);
  try {
    final out = LegacyAes.decrypt(bytes, cipherKey);
    // A plaintext file that happens to pass the padding check (~1/256): only
    // trust a strong (>= 4 byte) signature to override the decryption.
    if (hasKnownFileSignature(bytes, strongOnly: true) &&
        !hasKnownFileSignature(out)) {
      return LegacyAttachmentPayload(Uint8List.fromList(bytes),
          wasEncrypted: false);
    }
    return LegacyAttachmentPayload(out, wasEncrypted: true);
  } on LegacyDecryptException {
    if (plainMagic) {
      return LegacyAttachmentPayload(Uint8List.fromList(bytes),
          wasEncrypted: false);
    }
    rethrow;
  }
}

const List<List<int>> _signatures = [
  [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], // PNG
  [0xFF, 0xD8, 0xFF], // JPEG
  [0x47, 0x49, 0x46, 0x38], // GIF8
  [0x25, 0x50, 0x44, 0x46, 0x2D], // %PDF-
  [0x50, 0x4B, 0x03, 0x04], // ZIP / docx / xlsx / apk
  [0x52, 0x49, 0x46, 0x46], // RIFF (webp, wav, avi)
  [0x49, 0x44, 0x33], // ID3 (mp3)
  [0x1F, 0x8B], // gzip
  [0x42, 0x4D], // BMP
  [0x00, 0x00, 0x00], // ISO BMFF prefix (mp4/heic/mov) checked below
];

/// True if [bytes] begin with a common file signature. With [strongOnly],
/// only signatures of at least 4 bytes count.
bool hasKnownFileSignature(List<int> bytes, {bool strongOnly = false}) {
  bool starts(List<int> sig) {
    if (bytes.length < sig.length) return false;
    for (var i = 0; i < sig.length; i++) {
      if (bytes[i] != sig[i]) return false;
    }
    return true;
  }

  for (final sig in _signatures) {
    if (sig.length == 3 && sig.every((b) => b == 0)) {
      // ISO BMFF: bytes 4..7 == 'ftyp'
      if (bytes.length >= 8 &&
          bytes[4] == 0x66 &&
          bytes[5] == 0x74 &&
          bytes[6] == 0x79 &&
          bytes[7] == 0x70) {
        return true;
      }
      continue;
    }
    if (strongOnly && sig.length < 4) continue;
    if (starts(sig)) return true;
  }
  return false;
}
