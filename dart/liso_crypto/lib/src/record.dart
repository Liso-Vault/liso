import 'dart:typed_data';

import 'aead.dart';
import 'encoding.dart';
import 'errors.dart';

const recordVersion = 0x01;
const recordMaxBlob = 262144;

class RecordContext {
  RecordContext({
    required this.vaultId,
    required this.recordId,
    required this.recordType,
    required this.keyEpoch,
    required this.rev,
  });

  final Uint8List vaultId;
  final Uint8List recordId;
  final String recordType;
  final int keyEpoch;
  final int rev;
}

/// AAD = T("liso/v2/record", vault_id, record_id, record_type, u64 key_epoch, u64 rev).
Uint8List recordAad(RecordContext ctx) {
  requireLength(ctx.vaultId, 16, 'vaultId');
  requireLength(ctx.recordId, 16, 'recordId');
  if (!isPrintableAscii(ctx.recordType, 1, 64)) {
    fail(LisoErrorCode.invalidArgument, 'recordType');
  }
  return encodeTuple([
    'liso/v2/record',
    ctx.vaultId,
    ctx.recordId,
    ctx.recordType,
    u64(ctx.keyEpoch),
    u64(ctx.rev),
  ]);
}

/// SPEC §6: v ‖ nonce(24) ‖ ct ‖ tag, at most 256 KiB in total.
Uint8List encryptRecord({
  required Uint8List recordKey,
  required RecordContext context,
  required Uint8List plaintext,
  Uint8List? nonce,
}) {
  if (1 + 24 + plaintext.length + 16 > recordMaxBlob) {
    fail(LisoErrorCode.tooLarge, 'record too large');
  }
  final n = nonce ?? newNonce();
  final ct = aeadEncrypt(recordKey, n, plaintext, recordAad(context));
  return concatBytes([
    Uint8List.fromList([recordVersion]),
    n,
    ct,
  ]);
}

Uint8List decryptRecord({
  required Uint8List recordKey,
  required RecordContext context,
  required Uint8List blob,
}) {
  if (blob.length > recordMaxBlob) {
    fail(LisoErrorCode.tooLarge, 'record too large');
  }
  if (blob.length < 1 + 24 + 16) {
    fail(LisoErrorCode.malformed, 'record too short');
  }
  if (blob[0] != recordVersion) {
    fail(LisoErrorCode.unsupported, 'record version');
  }
  return aeadDecrypt(
    recordKey,
    Uint8List.sublistView(blob, 1, 25),
    Uint8List.sublistView(blob, 25),
    recordAad(context),
  );
}
