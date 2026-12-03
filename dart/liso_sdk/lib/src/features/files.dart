// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';

/// Upload progress: encrypted bytes sent of the total.
typedef FileProgress = void Function(int sent, int total);

/// Encrypted files (PLAN §6.6): LISO2F streams uploaded as 8 MiB multipart parts, range
/// downloads, and `file_manifest` records whose `sealed_dek` is wrapped under the vault's
/// file-wrap key (slot `file-dek`, scope `file_id`, kid `vk:<epoch>`). In local-only mode the
/// encrypted bytes stay in the LocalStore.
class FileService {
  FileService(this.liso);

  final Liso liso;

  static const int partBytes = LisoLimits.filePartBytes;

  FileManifestRecord? manifest(String vaultId, String fileId) {
    final p = liso.engine.get(vaultId, fileId)?.payload;
    return p is FileManifestRecord ? p : null;
  }

  /// Files in [vaultId], newest first.
  ///
  /// By default every file in the vault, whatever its folder. With `allFolders: false`, only
  /// the files directly in [folderId] (null = the vault root). A file whose `folder_id` names a
  /// folder that no longer exists counts as being at the root.
  List<FileManifestRecord> list(
    String vaultId, {
    String? folderId,
    bool allFolders = true,
  }) {
    var files = liso.engine.payloads<FileManifestRecord>(vaultId);
    if (!allFolders) {
      files = files.where((f) => folderOf(vaultId, f) == folderId);
    }
    return files.toList()..sort((a, b) {
      final c = b.createdAt.compareTo(a.createdAt);
      return c != 0 ? c : b.fileId.compareTo(a.fileId);
    });
  }

  /// The folder [file] is shown in: its `folder_id` if that folder exists in [vaultId],
  /// otherwise null (the vault root).
  String? folderOf(String vaultId, FileManifestRecord file) {
    final id = file.folderId;
    return id != null && liso.folders.get(vaultId, id) != null ? id : null;
  }

  /// Encrypts and uploads [bytes], then writes the manifest record (which commits the upload).
  /// [folderId] places the file in a folder of [vaultId] (null = the vault root).
  Future<FileManifestRecord> upload(
    String vaultId,
    Uint8List bytes, {
    required String name,
    String mime = 'application/octet-stream',
    int chunkSize = cr.defaultChunkSize,
    String? folderId,
    FileProgress? onProgress,
  }) async {
    _checkName(name);
    _checkFolder(vaultId, folderId);
    final v = liso.engine.vault(vaultId);
    final epoch = v.currentEpoch;
    final keys = liso.keyring.epoch(vaultId, epoch);
    final fileId = newUuidV7(clock: liso.clock);
    final fid = uuidBytes(fileId);
    final dek = cr.generateKey();
    final Uint8List enc;
    final String sealedDek;
    try {
      enc = cr.encryptFile(
        dek: dek,
        fileId: fid,
        plaintext: bytes,
        chunkSize: chunkSize,
      );
      sealedDek = b64(
        cr.wrapKey(
          wrappingKey: keys.fileWrapKey,
          key: dek,
          kid: 'vk:$epoch',
          slotType: cr.slotFileDek,
          scopeId: fid,
        ),
      );
    } finally {
      cr.wipe(dek);
    }
    final api = v.localOnly ? null : liso.api;
    if (api == null) {
      await liso.store.putFileBlob(vaultId, fileId, enc);
    } else {
      await api.createFile(vaultId, fileId, enc.length);
      var sent = 0;
      for (
        var part = 1;
        sent < enc.length || (enc.isEmpty && part == 1);
        part++
      ) {
        final end = (sent + partBytes) < enc.length
            ? sent + partBytes
            : enc.length;
        await api.uploadPart(
          vaultId,
          fileId,
          part,
          Uint8List.sublistView(enc, sent, end),
        );
        sent = end;
        onProgress?.call(sent, enc.length);
        if (enc.isEmpty) break;
      }
      await api.completeFile(vaultId, fileId);
      await liso.store.putFileBlob(vaultId, fileId, enc); // download cache
    }
    final m = FileManifestRecord(
      schema: LisoRecordSchemas.fileManifest,
      fileId: fileId,
      nameValue: name,
      folderId: folderId,
      mime: mime,
      size: bytes.length,
      chunkSize: chunkSize,
      sealedDek: sealedDek,
      sha256Plaintext: cr.toHex(cr.sha256(bytes)),
      createdAt: liso.clock.nowMs(),
    );
    await liso.engine.put(
      vaultId,
      m,
      fileIds: api == null ? const [] : [fileId],
    );
    return m;
  }

  /// Renames a file. Only the manifest changes; the encrypted contents and `file_id` stay.
  Future<FileManifestRecord> rename(
    String vaultId,
    String fileId,
    String name,
  ) {
    _checkName(name);
    return _rewrite(vaultId, fileId, {'name': name});
  }

  /// Moves a file into [folderId], a folder of [vaultId] (null = the vault root).
  Future<FileManifestRecord> move(
    String vaultId,
    String fileId,
    String? folderId,
  ) {
    _checkFolder(vaultId, folderId);
    return _rewrite(vaultId, fileId, {'folder_id': folderId});
  }

  /// Rewrites the manifest with [changes] at the current schema (a schema 1 manifest becomes
  /// schema 2). A null `folder_id` is omitted (root).
  Future<FileManifestRecord> _rewrite(
    String vaultId,
    String fileId,
    Map<String, Object?> changes,
  ) async {
    final m =
        manifest(vaultId, fileId) ??
        (throw LisoNotFoundException('no file manifest $fileId'));
    final next = FileManifestRecord.fromJson({
      ...m.toJson(),
      ...changes,
      'schema': LisoRecordSchemas.fileManifest,
    });
    await liso.engine.put(vaultId, next);
    return next;
  }

  static void _checkName(String name) {
    if (name.trim().isEmpty || name.length > 255) {
      throw ArgumentError.value(name, 'name', 'must be 1 to 255 characters');
    }
  }

  void _checkFolder(String vaultId, String? folderId) {
    if (folderId != null && liso.folders.get(vaultId, folderId) == null) {
      throw LisoNotFoundException('no folder $folderId in vault $vaultId');
    }
  }

  Uint8List _dek(String vaultId, FileManifestRecord m) {
    final kid = cr.parseWrappedKeyHeader(unb64(m.sealedDek)).kid;
    final epoch = kid.startsWith('vk:') ? int.tryParse(kid.substring(3)) : null;
    if (epoch == null) throw const LisoSecurityException('bad sealed_dek kid');
    try {
      return cr.unwrapKey(
        wrappingKey: liso.keyring.epoch(vaultId, epoch).fileWrapKey,
        wrapped: unb64(m.sealedDek),
        slotType: cr.slotFileDek,
        scopeId: uuidBytes(m.fileId),
      );
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('file key does not open');
    }
  }

  Future<Uint8List> _encrypted(String vaultId, String fileId) async {
    final cached = await liso.store.fileBlob(vaultId, fileId);
    if (cached != null) return cached;
    final api = liso.engine.vault(vaultId).localOnly ? null : liso.api;
    if (api == null) {
      throw LisoNotFoundException('file $fileId is not on this device');
    }
    final enc = await api.downloadFile(vaultId, fileId);
    await liso.store.putFileBlob(vaultId, fileId, enc);
    return enc;
  }

  /// Downloads (or reads from cache) and decrypts the whole file; checks its SHA-256.
  Future<Uint8List> download(String vaultId, String fileId) async {
    final m =
        manifest(vaultId, fileId) ??
        (throw LisoNotFoundException('no file manifest $fileId'));
    final dek = _dek(vaultId, m);
    try {
      final f = cr.decryptFile(
        dek: dek,
        data: await _encrypted(vaultId, fileId),
      );
      if (!cr.bytesEqual(uuidBytes(m.fileId), f.fileId)) {
        throw const LisoSecurityException('file id mismatch');
      }
      if (cr.toHex(cr.sha256(f.plaintext)) != m.sha256Plaintext) {
        throw const LisoSecurityException('file hash mismatch');
      }
      return f.plaintext;
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('file does not decrypt');
    } finally {
      cr.wipe(dek);
    }
  }

  /// Decrypts plaintext bytes `[start, start + length)` fetching only the chunks needed
  /// (HTTP Range requests when the file is not cached).
  Future<Uint8List> downloadRange(
    String vaultId,
    String fileId,
    int start,
    int length,
  ) async {
    final m =
        manifest(vaultId, fileId) ??
        (throw LisoNotFoundException('no file manifest $fileId'));
    if (start < 0 || length < 0 || start + length > m.size) {
      throw RangeError('range outside the file');
    }
    if (length == 0) return Uint8List(0);
    final cs = m.chunkSize;
    final n = cr.chunkCount(m.size, cs);
    final first = start ~/ cs;
    final last = (start + length - 1) ~/ cs;
    final encStart = cr.fileChunkOffset(cs, first);
    final encEnd = last == n - 1
        ? cr.fileHeaderLength +
              (n - 1) * (cs + cr.chunkOverhead) +
              (m.size - (n - 1) * cs) +
              cr.chunkOverhead
        : cr.fileChunkOffset(cs, last + 1);
    final cached = await liso.store.fileBlob(vaultId, fileId);
    Uint8List header;
    Uint8List body;
    if (cached != null) {
      header = Uint8List.sublistView(cached, 0, cr.fileHeaderLength);
      body = Uint8List.sublistView(cached, encStart, encEnd);
    } else {
      final api = liso.requireApi;
      header = await api.downloadFile(
        vaultId,
        fileId,
        start: 0,
        endInclusive: cr.fileHeaderLength - 1,
      );
      body = await api.downloadFile(
        vaultId,
        fileId,
        start: encStart,
        endInclusive: encEnd - 1,
      );
    }
    if (!cr.bytesEqual(cr.parseFileHeader(header).fileId, uuidBytes(fileId))) {
      throw const LisoSecurityException('file id mismatch');
    }
    final dek = _dek(vaultId, m);
    final out = BytesBuilder(copy: false);
    try {
      var off = 0;
      for (var i = first; i <= last; i++) {
        final isFinal = i == n - 1;
        final ptLen = isFinal ? m.size - i * cs : cs;
        final ctLen = ptLen + cr.chunkOverhead;
        final pt = cr.decryptFileChunk(
          dek: dek,
          header: header,
          index: i,
          isFinal: isFinal,
          chunk: Uint8List.sublistView(body, off, off + ctLen),
        );
        off += ctLen;
        final from = i == first ? start - i * cs : 0;
        final to = i == last ? start + length - i * cs : pt.length;
        out.add(Uint8List.sublistView(pt, from, to));
      }
    } on cr.LisoCryptoException {
      throw const LisoSecurityException('file chunk does not decrypt');
    } finally {
      cr.wipe(dek);
    }
    return out.toBytes();
  }

  /// Deletes the manifest (and the server object once nothing references it).
  Future<void> delete(String vaultId, String fileId) async {
    await liso.engine.delete(vaultId, fileId);
    await liso.store.deleteFileBlob(vaultId, fileId);
    final api = liso.engine.vault(vaultId).localOnly ? null : liso.api;
    if (api != null) {
      try {
        await api.deleteFile(vaultId, fileId);
      } on LisoSdkException {
        // the server removes unreferenced objects itself
      }
    }
  }

  /// Attaches an uploaded file to an item (`attachments`).
  Future<void> attach(String vaultId, String itemId, String fileId) async {
    final i =
        liso.items.get(vaultId, itemId) ??
        (throw LisoNotFoundException('no item $itemId'));
    await liso.items.save(
      vaultId,
      ItemRecord.fromJson({
        ...i.toJson(),
        'attachments': {...i.attachments, fileId}.toList(),
      }),
    );
  }
}
