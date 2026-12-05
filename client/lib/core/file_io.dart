// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'file_types.dart';
import 'secure_platform.dart';

class PickedFile {
  const PickedFile(this.name, this.bytes);
  final String name;
  final Uint8List bytes;
}

/// Lets the user pick one file and reads it into memory (K3b). The platform picker may copy
/// the file into the app's temp/cache directory (iOS `asCopy`, Android cache copies); those
/// copies are deleted right after reading, and again on lock.
Future<PickedFile?> pickFileBytes({List<String>? extensions}) =>
    BackgroundLockSuppressor.run(() async {
      try {
        final f = await FilePicker.pickFile(
          type: extensions == null ? FileType.any : FileType.custom,
          allowedExtensions: extensions,
        );
        if (f == null) return null;
        return PickedFile(f.name, await f.readAsBytes());
      } finally {
        await clearPickerTemporaryFiles();
      }
    });

/// Deletes file_picker's temporary copies (no-op where the platform keeps none).
Future<void> clearPickerTemporaryFiles() async {
  if (kIsWeb) return;
  try {
    await FilePicker.clearTemporaryFiles();
  } on Object {
    // unsupported on this platform, or nothing to clear
  }
}

/// Asks where to save [bytes]; returns false when the user cancelled.
Future<bool> saveBytes(
  String fileName,
  Uint8List bytes, {
  String mime = 'application/octet-stream',
}) => BackgroundLockSuppressor.run(() async {
  try {
    return await FilePicker.saveFile(
          fileName: fileName,
          bytes: bytes,
          mimeType: mime,
        ) !=
        null;
  } finally {
    await clearPickerTemporaryFiles();
  }
});

/// MIME type stored with an uploaded file, guessed from its name.
String guessMime(String name) => mimeForName(name);
