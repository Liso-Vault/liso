import 'dart:typed_data';

import 'chunked.dart';
import 'encoding.dart';
import 'errors.dart';

final Uint8List fileMagic = utf8Bytes('LISO2F');
const fileVersion = 0x01;
const fileHeaderLength = 28;
const fileDomain = 'liso/v2/file';

class FileHeader {
  FileHeader({
    required this.fileId,
    required this.chunkSize,
    required this.header,
  });

  final Uint8List fileId;
  final int chunkSize;

  /// The raw 28 header bytes.
  final Uint8List header;
}

class DecryptedFile {
  DecryptedFile({
    required this.fileId,
    required this.chunkSize,
    required this.plaintext,
  });

  final Uint8List fileId;
  final int chunkSize;
  final Uint8List plaintext;
}

/// SPEC §7.1: "LISO2F" ‖ 0x00 ‖ 0x01 ‖ file_id(16) ‖ u32 chunk_size.
Uint8List encodeFileHeader(
  Uint8List fileId, {
  int chunkSize = defaultChunkSize,
}) {
  requireLength(fileId, 16, 'fileId');
  validateChunkSize(chunkSize);
  return concatBytes([
    fileMagic,
    Uint8List.fromList([0x00, fileVersion]),
    fileId,
    u32(chunkSize),
  ]);
}

FileHeader parseFileHeader(Uint8List data) {
  if (data.length < fileHeaderLength) {
    fail(LisoErrorCode.malformed, 'file shorter than header');
  }
  if (!bytesEqual(Uint8List.sublistView(data, 0, 6), fileMagic) ||
      data[6] != 0x00) {
    fail(LisoErrorCode.malformed, 'bad magic');
  }
  if (data[7] != fileVersion) fail(LisoErrorCode.unsupported, 'file version');
  final chunkSize = readU32(data, 24);
  validateChunkSize(chunkSize);
  return FileHeader(
    fileId: Uint8List.fromList(data.sublist(8, 24)),
    chunkSize: chunkSize,
    header: Uint8List.fromList(data.sublist(0, fileHeaderLength)),
  );
}

ChunkStream _stream(Uint8List fileId, Uint8List header, int chunkSize) =>
    ChunkStream(
      domain: fileDomain,
      streamId: fileId,
      header: header,
      chunkSize: chunkSize,
    );

/// Encrypts a whole file with its DEK. [nonces] (one per chunk) is for test vectors only.
Uint8List encryptFile({
  required Uint8List dek,
  required Uint8List fileId,
  required Uint8List plaintext,
  int chunkSize = defaultChunkSize,
  List<Uint8List>? nonces,
}) {
  final header = encodeFileHeader(fileId, chunkSize: chunkSize);
  final body = encryptChunks(
    dek,
    _stream(fileId, header, chunkSize),
    plaintext,
    nonces: nonces,
  );
  return concatBytes([header, body]);
}

DecryptedFile decryptFile({required Uint8List dek, required Uint8List data}) {
  final h = parseFileHeader(data);
  final plaintext = decryptChunks(
    dek,
    _stream(h.fileId, h.header, h.chunkSize),
    Uint8List.sublistView(data, fileHeaderLength),
  );
  return DecryptedFile(
    fileId: h.fileId,
    chunkSize: h.chunkSize,
    plaintext: plaintext,
  );
}

/// Byte offset of chunk [index] inside a LISO2F file (random access).
int fileChunkOffset(int chunkSize, int index) =>
    fileHeaderLength + index * (chunkSize + chunkOverhead);

/// Encrypts one chunk for streaming / multipart upload.
Uint8List encryptFileChunk({
  required Uint8List dek,
  required Uint8List header,
  required int index,
  required bool isFinal,
  required Uint8List chunk,
  Uint8List? nonce,
}) {
  final h = parseFileHeader(header);
  return encryptChunk(
    dek,
    _stream(h.fileId, h.header, h.chunkSize),
    index,
    isFinal,
    chunk,
    nonce: nonce,
  );
}

/// Decrypts one chunk (random access). The caller states whether it is the final chunk.
Uint8List decryptFileChunk({
  required Uint8List dek,
  required Uint8List header,
  required int index,
  required bool isFinal,
  required Uint8List chunk,
}) {
  final h = parseFileHeader(header);
  return decryptChunk(
    dek,
    _stream(h.fileId, h.header, h.chunkSize),
    index,
    isFinal,
    chunk,
  );
}
