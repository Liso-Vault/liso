import 'dart:typed_data';

import 'aead.dart';
import 'encoding.dart';
import 'errors.dart';
import 'hash.dart';

const chunkOverhead = 40;
const defaultChunkSize = 65536;
const maxChunkSize = 16777216;

/// Parameters of one chunked stream (LISO2F file or `.liso` export body).
class ChunkStream {
  ChunkStream({
    required this.domain,
    required this.streamId,
    required this.header,
    required this.chunkSize,
  }) : headerHash = sha256(header);

  /// AAD domain label, e.g. "liso/v2/file" or "liso/v2/export".
  final String domain;

  /// 16-byte stream id (file_id or export_id).
  final Uint8List streamId;

  /// Full header bytes; SHA-256 of it is bound into every chunk.
  final Uint8List header;
  final int chunkSize;
  final Uint8List headerHash;
}

void validateChunkSize(int chunkSize) {
  if (chunkSize < 1 || chunkSize > maxChunkSize) {
    fail(LisoErrorCode.malformed, 'chunk size out of range');
  }
}

/// AAD = T(domain, stream_id, u64 index, u8 is_final, SHA-256(header)).
Uint8List chunkAad(
  String domain,
  Uint8List streamId,
  int index,
  bool isFinal,
  Uint8List headerHash,
) {
  requireLength(streamId, 16, 'streamId');
  requireLength(headerHash, 32, 'headerHash');
  return encodeTuple([
    domain,
    streamId,
    u64(index),
    u8(isFinal ? 1 : 0),
    headerHash,
  ]);
}

/// Number of chunks for a plaintext length (an empty plaintext is one empty final chunk).
int chunkCount(int plaintextLength, int chunkSize) {
  final n = (plaintextLength + chunkSize - 1) ~/ chunkSize;
  return n < 1 ? 1 : n;
}

Uint8List encryptChunk(
  Uint8List key,
  ChunkStream s,
  int index,
  bool isFinal,
  Uint8List chunk, {
  Uint8List? nonce,
}) {
  if (chunk.length > s.chunkSize) {
    fail(LisoErrorCode.invalidArgument, 'chunk larger than chunk size');
  }
  if (!isFinal && chunk.length != s.chunkSize) {
    fail(LisoErrorCode.invalidArgument, 'non-final chunk must be full');
  }
  final n = nonce ?? newNonce();
  final aad = chunkAad(s.domain, s.streamId, index, isFinal, s.headerHash);
  return concatBytes([n, aeadEncrypt(key, n, chunk, aad)]);
}

Uint8List decryptChunk(
  Uint8List key,
  ChunkStream s,
  int index,
  bool isFinal,
  Uint8List sealed,
) {
  if (sealed.length < chunkOverhead) {
    fail(LisoErrorCode.truncated, 'chunk shorter than overhead');
  }
  if (sealed.length > s.chunkSize + chunkOverhead) {
    fail(LisoErrorCode.malformed, 'chunk too long');
  }
  final aad = chunkAad(s.domain, s.streamId, index, isFinal, s.headerHash);
  return aeadDecrypt(
    key,
    Uint8List.sublistView(sealed, 0, 24),
    Uint8List.sublistView(sealed, 24),
    aad,
  );
}

/// Encrypts a whole plaintext into the chunk body (header not included).
Uint8List encryptChunks(
  Uint8List key,
  ChunkStream s,
  Uint8List plaintext, {
  List<Uint8List>? nonces,
}) {
  validateChunkSize(s.chunkSize);
  final n = chunkCount(plaintext.length, s.chunkSize);
  if (nonces != null && nonces.length != n) {
    fail(LisoErrorCode.invalidArgument, 'expected $n nonces');
  }
  final out = BytesBuilder(copy: false);
  for (var i = 0; i < n; i++) {
    final start = i * s.chunkSize;
    final end = start + s.chunkSize < plaintext.length
        ? start + s.chunkSize
        : plaintext.length;
    out.add(
      encryptChunk(
        key,
        s,
        i,
        i == n - 1,
        Uint8List.sublistView(plaintext, start, end),
        nonce: nonces?[i],
      ),
    );
  }
  return out.toBytes();
}

/// Decrypts a chunk body. Detects truncation, reordering, splicing and trailing data.
Uint8List decryptChunks(Uint8List key, ChunkStream s, Uint8List body) {
  validateChunkSize(s.chunkSize);
  if (body.isEmpty) fail(LisoErrorCode.truncated, 'no chunks');
  final full = s.chunkSize + chunkOverhead;
  final out = BytesBuilder(copy: false);
  var offset = 0;
  for (var i = 0; ; i++) {
    final remaining = body.length - offset;
    if (remaining > full) {
      out.add(
        decryptChunk(
          key,
          s,
          i,
          false,
          Uint8List.sublistView(body, offset, offset + full),
        ),
      );
      offset += full;
      continue;
    }
    final last = Uint8List.sublistView(body, offset);
    if (last.length < chunkOverhead) {
      fail(LisoErrorCode.truncated, 'partial chunk');
    }
    try {
      out.add(decryptChunk(key, s, i, true, last));
    } on LisoCryptoException {
      if (last.length == full) {
        var nonFinalOk = false;
        try {
          decryptChunk(key, s, i, false, last);
          nonFinalOk = true;
        } on LisoCryptoException {
          // fall through to the original error
        }
        if (nonFinalOk) {
          fail(LisoErrorCode.truncated, 'stream ends before the final chunk');
        }
      }
      rethrow;
    }
    break;
  }
  return out.toBytes();
}
