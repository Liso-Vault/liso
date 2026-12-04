import 'dart:typed_data';

import 'argon2.dart';
import 'chunked.dart';
import 'encoding.dart';
import 'errors.dart';

final Uint8List exportMagic = utf8Bytes('LISO2E');
const exportVersion = 0x01;
const exportHeaderLength = 8 + kdfParamsLength + 16 + 4;
const exportDomain = 'liso/v2/export';

class ExportHeader {
  ExportHeader({
    required this.params,
    required this.exportId,
    required this.chunkSize,
    required this.header,
  });

  final KdfParams params;
  final Uint8List exportId;
  final int chunkSize;
  final Uint8List header;
}

class DecryptedExport {
  DecryptedExport({
    required this.exportId,
    required this.params,
    required this.plaintext,
  });

  final Uint8List exportId;
  final KdfParams params;
  final Uint8List plaintext;
}

/// SPEC §11.1: "LISO2E" ‖ 0x00 ‖ 0x01 ‖ KdfParams(26) ‖ export_id(16) ‖ u32 chunk_size.
Uint8List encodeExportHeader(
  KdfParams params,
  Uint8List exportId, {
  int chunkSize = defaultChunkSize,
}) {
  requireLength(exportId, 16, 'exportId');
  validateChunkSize(chunkSize);
  return concatBytes([
    exportMagic,
    Uint8List.fromList([0x00, exportVersion]),
    encodeKdfParams(params),
    exportId,
    u32(chunkSize),
  ]);
}

ExportHeader parseExportHeader(Uint8List data) {
  if (data.length < exportHeaderLength) {
    fail(LisoErrorCode.malformed, 'export shorter than header');
  }
  if (!bytesEqual(Uint8List.sublistView(data, 0, 6), exportMagic) ||
      data[6] != 0x00) {
    fail(LisoErrorCode.malformed, 'bad magic');
  }
  if (data[7] != exportVersion) {
    fail(LisoErrorCode.unsupported, 'export version');
  }
  final params = decodeKdfParams(
    Uint8List.sublistView(data, 8, 8 + kdfParamsLength),
  );
  const o = 8 + kdfParamsLength;
  final chunkSize = readU32(data, o + 16);
  validateChunkSize(chunkSize);
  return ExportHeader(
    params: params,
    exportId: Uint8List.fromList(data.sublist(o, o + 16)),
    chunkSize: chunkSize,
    header: Uint8List.fromList(data.sublist(0, exportHeaderLength)),
  );
}

ChunkStream _stream(Uint8List exportId, Uint8List header, int chunkSize) =>
    ChunkStream(
      domain: exportDomain,
      streamId: exportId,
      header: header,
      chunkSize: chunkSize,
    );

/// Builds a `.liso` export: passphrase-encrypted, chunked like LISO2F.
Uint8List encryptExport({
  required Object passphrase,
  required KdfParams params,
  required Uint8List exportId,
  required Uint8List plaintext,
  int chunkSize = defaultChunkSize,
  List<Uint8List>? nonces,
  bool allowWeakForTesting = false,
}) {
  if (!allowWeakForTesting) assertWriterKdfParams(params);
  final header = encodeExportHeader(params, exportId, chunkSize: chunkSize);
  final key = deriveArgon2idKey(passphrase, params);
  try {
    return concatBytes([
      header,
      encryptChunks(
        key,
        _stream(exportId, header, chunkSize),
        plaintext,
        nonces: nonces,
      ),
    ]);
  } finally {
    key.fillRange(0, key.length, 0);
  }
}

DecryptedExport decryptExport({
  required Object passphrase,
  required Uint8List data,
}) {
  final h = parseExportHeader(data);
  assertClientKdfParams(h.params);
  final key = deriveArgon2idKey(passphrase, h.params);
  try {
    final plaintext = decryptChunks(
      key,
      _stream(h.exportId, h.header, h.chunkSize),
      Uint8List.sublistView(data, exportHeaderLength),
    );
    return DecryptedExport(
      exportId: h.exportId,
      params: h.params,
      plaintext: plaintext,
    );
  } finally {
    key.fillRange(0, key.length, 0);
  }
}
