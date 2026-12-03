// SPDX-License-Identifier: Apache-2.0
import 'validator.dart';

/// No file system on the web: load packs from bytes with `PackValidator.check` /
/// `PackRegistry.loadFiles`.
(List<PackFile>, List<String>) readPackDirectory(String dir) =>
    throw UnsupportedError('reading a pack folder needs dart:io');
