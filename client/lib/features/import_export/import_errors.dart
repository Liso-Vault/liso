// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_sdk/liso_sdk.dart'
    show ImportFileError, ImportFileException;

import '../../l10n/l10n.dart';

/// The translation key and arguments that explain why [e]'s file could not be imported.
(String, Map<String, String>) importFileErrorKey(ImportFileException e) =>
    switch (e.error) {
      ImportFileError.empty => ('import_nothing_found', const {}),
      ImportFileError.notDetected => ('importer_not_detected', const {}),
      ImportFileError.wrongFile => (
        'import_wrong_file',
        {'name': e.importerTitle ?? ''},
      ),
      ImportFileError.zipWithoutExport => ('import_zip_no_export', const {}),
      ImportFileError.encrypted =>
        e.source == 'bitwarden'
            ? ('import_bitwarden_encrypted_unsupported', const {})
            : ('import_encrypted_unsupported', const {}),
      ImportFileError.keepassDatabase => (
        'import_keepass_kdbx_unsupported',
        const {},
      ),
      ImportFileError.tooLarge => ('import_file_too_large', const {}),
    };

/// Localized text for [e].
String importFileErrorText(ImportFileException e) {
  final (key, args) = importFileErrorKey(e);
  return t(key, args: args);
}
