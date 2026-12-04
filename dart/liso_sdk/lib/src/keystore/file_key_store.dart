// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../core/ids.dart';
import 'secure_key_store.dart';

/// Stores secrets in a JSON file readable only by the current user (mode 0600 on POSIX,
/// protected current-user-only ACL on Windows).
///
/// For the CLI on systems without a usable OS keychain. It is not hardware-backed: anyone who
/// can read the file can impersonate the device (but cannot decrypt the vault, which also needs
/// the master password). No biometric support.
class FileSecureKeyStore implements SecureKeyStore {
  FileSecureKeyStore(this.path, {this.restrictFile});

  final String path;

  /// Optional platform-specific permission restrictor (e.g. Win32 DACL FFI in the CLI).
  /// When omitted, defaults to `chmod 600` on POSIX and `icacls` on Windows.
  final void Function(String path)? restrictFile;

  Map<String, String> _load() {
    final f = File(path);
    if (!f.existsSync()) return {};
    final json = jsonDecode(f.readAsStringSync());
    if (json is! Map<String, Object?>) return {};
    return {
      for (final e in json.entries)
        if (e.value is String) e.key: e.value! as String,
    };
  }

  void _restrict(String filePath) {
    final custom = restrictFile;
    if (custom != null) {
      custom(filePath);
      return;
    }
    if (Platform.isWindows) {
      final user = Platform.environment['USERNAME'];
      final domain = Platform.environment['USERDOMAIN'];
      final account = (user != null && user.isNotEmpty)
          ? (domain != null && domain.isNotEmpty ? '$domain\\$user' : user)
          : null;
      if (account != null) {
        try {
          Process.runSync('icacls', [
            filePath,
            '/inheritance:r',
            '/grant:r',
            '$account:(F)',
          ]);
        } on Object {
          // best effort
        }
      }
      return;
    }
    try {
      Process.runSync('chmod', ['600', filePath]);
    } on Object {
      // best effort
    }
  }

  void _save(Map<String, String> m) {
    final f = File(path);
    f.parent.createSync(recursive: true);
    final tmp = File('$path.tmp');
    if (tmp.existsSync()) tmp.deleteSync();
    // Create empty and restrict permissions BEFORE writing any key material (audit B3b).
    tmp.createSync();
    _restrict(tmp.path);
    tmp.writeAsStringSync(jsonEncode(m), flush: true);
    tmp.renameSync(path);
    _restrict(path);
  }

  @override
  Future<void> write(String key, Uint8List value) async {
    final m = _load();
    m[key] = b64(value);
    _save(m);
  }

  @override
  Future<Uint8List?> read(String key) async {
    final v = _load()[key];
    return v == null ? null : unb64(v);
  }

  @override
  Future<void> delete(String key) async {
    final m = _load();
    if (m.remove(key) != null) _save(m);
  }

  @override
  Future<bool> get supportsBiometric async => false;

  @override
  Future<bool> get supportsDeviceCredential async => false;

  @override
  Future<void> writeBiometric(
    String key,
    Uint8List value, {
    bool allowDeviceCredential = false,
  }) => throw UnsupportedError('FileSecureKeyStore has no biometric storage');

  @override
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  }) async => null;

  @override
  Future<void> deleteBiometric(
    String key, {
    bool allowDeviceCredential = false,
  }) async {}
}
