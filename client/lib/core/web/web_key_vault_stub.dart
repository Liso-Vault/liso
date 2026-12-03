// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:typed_data';

/// Native builds never use the web key vault (see `web_key_vault.dart`).
class WebKeyVault {
  WebKeyVault._();

  static final WebKeyVault instance = WebKeyVault._();

  Never _unsupported() => throw UnsupportedError('WebKeyVault is web-only');

  Future<void> write(String name, Uint8List value) async => _unsupported();
  Future<Uint8List?> read(String name) async => _unsupported();
  Future<void> delete(String name) async => _unsupported();
}
