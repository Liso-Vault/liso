---
title: "Migrating to Liso"
description: "Import vaults locally on-device from 1Password, Bitwarden, KeePass 2.x, Google Authenticator, FIDO CXF, or legacy Liso v1 backups with zero plaintext uploads."
---

# Migrating to Liso

All imports in Liso v2 run **100% locally on your device**. Your exported files are parsed in
memory, encrypted with your vault key using XChaCha20-Poly1305, and never uploaded in plaintext.

## Supported Sources

| Source | Format | Notes |
| --- | --- | --- |
| **1Password** | `.1pux`, `.csv` | Preserves logins, TOTP seeds, notes, tags, URLs, and custom fields. |
| **Bitwarden** | `.json` (unencrypted), `.csv` | Imports folders, logins, cards, identities, secure notes, and TOTP URIs from unencrypted `.json` or `.csv` exports. |
| **KeePass** | KeePass 2.x `.xml`, `.csv` | Imports groups, entries, notes, and TOTP fields from KeePass 2.x XML (`.xml`) or CSV (`.csv`) exports (export from KeePass first rather than importing binary `.kdbx` directly). |
| **Google Authenticator** | `otpauth-migration://` QR codes | Scan export QR codes directly to import TOTP/HOTP accounts offline. |
| **FIDO CXF** | Credential Exchange Format (`.cxf` / OS exchange) | Standards-based passkey and credential portability across compliant managers. |
| **Liso v1** | Legacy `.hive` vault backup | Quarantined read-only importer (`dart/liso_legacy_v1`) copies your v1 file before reading so the original is never modified. |

## Recommended Migration Steps

1. **Export from your previous manager** into a temporary local directory.
2. **Import in Liso**: Open **Settings → Import**, choose your source format, and select the
   exported file (or scan the Google Authenticator migration QR code).
3. **Preview & verify**: Review the item count, TOTP codes, and folder structure before confirming.
4. **Securely delete the plaintext export**: Remove the temporary export file from your computer
   and empty the Trash once you have confirmed all items are safely synced in Liso.
