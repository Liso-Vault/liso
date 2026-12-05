---
title: "Import from Another Manager"
description: "Move your passwords into Liso from Bitwarden, 1Password, LastPass, KeePass, Chrome, Firefox, Apple Passwords, Dashlane, NordPass, Proton Pass or any CSV."
---

# Import from another manager

<img class="page-art" src="/img/migration.webp" alt="" width="168" height="168" />

Liso imports the export files that other password managers and browsers make. This page lists
every supported source, shows how to export from each one, and explains what comes across.

Imports run on your device. Liso reads the file in memory, encrypts each item with your vault
key, and only then syncs it. The export file itself is never uploaded.

::: tip Coming from Liso 1.x?
Use [Migrate from Liso v1](/guide/migrate-from-v1) instead. It has its own screen and keeps
templates, trash and attachments.
:::

## Supported sources

The importers come from the first-party **Core importers** pack
([`packs/core-importers`](https://github.com/Liso-Vault/liso/tree/main/packs/core-importers)),
plus two built-in readers for open formats.

| Source | File | Importer | What comes across |
| --- | --- | --- | --- |
| Bitwarden | `.json` (unencrypted) | Bitwarden (JSON) | Logins with every URL, secure notes, cards, identities, SSH keys, folders or collections, favorites, custom fields (hidden ones stay hidden), dates |
| Bitwarden | `.csv` | Bitwarden (CSV) | Logins with every URL and secure notes, folders or collections, favorites |
| 1Password | `.1pux` | 1Password (1PUX) | Every account and vault (vault names become folders): logins with every URL, passwords, cards, notes, identities, SSH keys, licences, databases, Wi-Fi, servers, API credentials, passports, driver's licences, crypto wallets, tags, favorites, custom fields, dates |
| 1Password | `.csv` | 1Password (CSV) | Logins, favorites, tags |
| LastPass | `.csv` | LastPass (CSV) | Logins and secure notes, folders, favorites |
| KeePassXC | `.csv` | KeePass / KeePassXC (CSV) | Logins, groups as folders, TOTP, dates |
| KeePass 2.x | `.xml` | Detect Automatically | Entries, groups, TOTP and custom fields |
| Chrome, Edge, Brave | `.csv` | Chrome / Edge / Brave (CSV) | Logins |
| Firefox | `.csv` | Firefox (CSV) | Logins, dates |
| Apple Passwords, Safari | `.csv` | Apple Passwords (CSV) | Logins, 2FA codes, notes |
| Dashlane | `.zip` (or one of its CSVs) | Dashlane (CSV) | Logins, secure notes, cards, bank accounts, IDs, personal info, categories as folders, 2FA codes |
| NordPass | `.csv` | NordPass (CSV) | Logins with every URL, notes, cards, identities, folders, custom fields |
| Proton Pass | `.zip` (or the `.json` inside) | Proton Pass (JSON) | Logins, aliases, cards, identities, Wi-Fi, SSH keys, notes, vaults as folders, pinned items, custom fields |
| Proton Pass | `.csv` | Proton Pass (CSV) | Logins, aliases and notes, vaults as folders |
| Google Authenticator | Export QR code | 2FA tab | Every 2FA account in the QR code |
| Any CSV | `.csv` with a header row | Generic CSV | Logins; extra columns become custom fields |
| FIDO Credential Exchange (CXF v1) | `.json` | Detect Automatically | Logins, passkeys, 2FA, SSH keys, notes |
| Liso backup | `.liso` | Restore a Backup | Everything in the backup |

::: info Not supported directly
- **KeePass `.kdbx` databases.** Liso refuses binary `.kdbx` files. Export to CSV (KeePassXC) or
  KeePass 2.x XML first.
- **Encrypted exports.** Password-protected Bitwarden JSON and PGP-encrypted Proton Pass exports
  can't be read. Export again without encryption.
- **Dashlane's secure `.dash` archive.** Use Dashlane's CSV export (a `.zip`) instead.

Zipped exports are fine: pick the 1Password `.1pux`, the Proton Pass `.zip` or the Dashlane `.zip`
as it is. Liso opens it on your device.
:::

## How importing works

1. Open **Settings → Import Items**.
2. If you have more than one vault, choose the **Destination Vault**.
3. Tap **Detect Automatically** and pick the export file (a zip export too). Liso finds the
   matching importer. If it can't, it says "Could not detect the file format. Choose an importer
   below."
4. Or pick the importer yourself under **Importers**. The cards are grouped into **Apps**,
   **Browsers** and **Files**. If the file doesn't belong to that importer, Liso says so instead
   of importing empty items: "This file isn't a _name_ export…".
5. Check the preview: "Import _N_ items and _N_ folders? _N_ entries will be skipped."
6. Tap **Import**. Liso shows "Imported _N_ items".

Folders in the export are created in Liso when they don't exist yet. Every import adds new
items, so importing the same file twice creates duplicates.

### From the command line

The `liso` CLI uses the same importers:

```sh
liso import --list-formats                     # every importer and its short name
liso import auto ~/Downloads/export.csv --dry-run
liso import bitwarden-json ~/Downloads/bitwarden_export.json
liso import auto ~/Downloads/1PasswordExport.1pux  # zips are opened directly
liso import dashlane-csv ~/Downloads/dashlane-export.zip
liso import chrome-csv - < passwords.csv       # read from stdin
liso import liso backup.liso                   # restore an encrypted .liso backup
```

`--vault <name>` picks the target vault (the default is your personal vault). `--dry-run`
prints the item, folder and skipped counts without writing anything. Zip exports (1Password
`.1pux`, Proton Pass and Dashlane `.zip`) are opened directly, as in the app. A file that doesn't
match the named format is refused with the reason. See [CLI reference](/guide/cli-reference).

::: tip Export menus change
The export steps below follow each app's current layout. If a menu name differs in your version,
look for **Export** in that app's settings or help pages. The Liso side of each import stays the
same.
:::

## Bitwarden

Use the JSON export. It is the only Bitwarden format that carries cards, identities and SSH keys.

**Export from Bitwarden**

1. Open the Bitwarden web vault, or the desktop app.
2. Go to **Tools → Export vault** (desktop: **File → Export vault**).
3. Choose the **.json** file format. Do not choose the encrypted or password-protected option.
4. Enter your Bitwarden master password and save the file.

**Import in Liso:** **Settings → Import Items → Bitwarden (JSON)**, or **Detect Automatically**.

| Bitwarden | Liso |
| --- | --- |
| Login | Login: username, password, every URI (the first is the website), TOTP, notes |
| Secure note | Secure note |
| Card | Card: cardholder, number, expiry (month/year), CVC, brand |
| Identity | Identity: names, email, phone, company, username, passport, license, SSN as national ID, address |
| SSH key | SSH key: private key, public key, fingerprint |
| Folder (or organization collection), favorite | Folder, favorite |
| Custom fields | Custom fields (hidden fields stay masked) |
| Created and revised dates | Created and updated dates |

The **CSV** export only holds logins and secure notes. Cards and identities are missing from it.
Bitwarden's export doesn't include passkeys or attachments.

## 1Password

The 1PUX export keeps the most. 1Password's CSV export holds logins only.

**Export from 1Password 8**

1. Open the 1Password desktop app and unlock it.
2. Choose **File → Export** and pick the account.
3. Enter your 1Password password.
4. Choose **1PUX** (or **CSV**) and save.

**Import a 1PUX file in Liso**

A `.1pux` file is a zip archive. Liso opens it on your device and reads the `export.data` file
inside it.

1. **Settings → Import Items → 1Password (1PUX)**, or **Detect Automatically**.
2. Pick the `.1pux` file.

Every account and vault in the export comes across, and each vault's name becomes a folder.
Fields that have no matching Liso field (security questions, extra sections) become custom
fields; concealed ones stay masked.

| 1Password category | Liso |
| --- | --- |
| Login | Login: username, password, every website, one-time password, notes |
| Password | Login: password, website, notes |
| Credit Card | Card: cardholder, number, expiry, verification number, type, PIN, issuing bank, phone |
| Secure Note | Secure note |
| Identity | Identity: names, birth date, company, job title, email, phone, address, username |
| SSH Key | SSH key: private key, public key, fingerprint, key type |
| Software License | Software license: version, license key, licensed to, email, publisher, download page, purchase date, order number |
| Database | Database: type, server, port, database, username, password |
| Wireless Router | Wi-Fi: network name, password, security, router address and password |
| Server | Server: host, username, password, admin console, hosting provider |
| API Credential | API credential: username, credential, type, host, expiry |
| Passport, Driver License | Document: number, full name, issuing authority, dates |
| Crypto Wallet | Crypto wallet: recovery phrase, password, address |
| Any other category (bank account, membership, document...) | Secure note with every field as a custom field |
| Tags, favorites, created and updated dates | Tags, favorites, dates |

Archived items are imported like the others. Items in 1Password's trash and the files attached to
items or Document items are not imported.

::: details Liso can't open your .1pux?
Older Liso versions can't open the zip. Unzip the `.1pux` file first (rename it to `.zip` if your
system won't open it), then pick `export.data`.
:::

**CSV:** **1Password (CSV)** reads title, website, username, password, one-time password,
favorite, tags and notes.

## LastPass

**Export from LastPass**

1. Sign in to the LastPass web vault.
2. Open **Advanced options → Export**.
3. Confirm with your master password. LastPass downloads a CSV file (some browsers show it as
   text: save it as `.csv`).

**Import in Liso:** **Settings → Import Items → LastPass (CSV)**.

- Rows whose URL is `http://sn` are LastPass secure notes. They become Liso secure notes.
- Everything else becomes a login with username, password, website, TOTP and notes (the `extra`
  column). Rows with the placeholder URL `http://` get no website.
- The `grouping` column becomes the folder, and `fav` the favorite flag.

## KeePass and KeePassXC

Liso doesn't open `.kdbx` databases. If you pick one, it says: "KeePass binary .kdbx files are
not read directly. Export as KeePass 2.x XML (.xml) or CSV (.csv) and import that file."

**KeePassXC (CSV)**

1. In KeePassXC, open and unlock the database.
2. Choose **Database → Export → CSV File** and save it.
3. In Liso: **Settings → Import Items → KeePass / KeePassXC (CSV)**.

Groups become folders (the database's top-level group, `Root` or whatever it's named, is
dropped). Title, username, password, URL, notes and TOTP come across, along with the created and
last-modified dates.

**KeePass 2.x (XML)**

1. In KeePass 2.x, choose **File → Export** and pick **KeePass XML (2.x)**.
2. In Liso: **Settings → Import Items → Detect Automatically** and pick the `.xml` file.

The XML reader keeps nested groups, TOTP and custom fields. It is only reachable through
**Detect Automatically**.

## Chrome, Edge and Brave

All Chromium browsers export the same CSV.

**Export from Chrome**

1. Open **Settings → Autofill and passwords → Google Password Manager**.
2. Open **Settings** in Password Manager and choose **Export passwords**.
3. Confirm with your device password and save the CSV.

In Edge, open **Settings → Profiles → Passwords** and use **Export passwords** from the menu.
Brave has the same Password Manager screen as Chrome.

**Import in Liso:** **Settings → Import Items → Browsers → Chrome / Edge / Brave (CSV)**.

Each row becomes a login. The title is the `name` column, or the site's host name when the name
is empty. Notes come across when the export has a `note` column.

## Firefox

**Export from Firefox**

1. Open `about:logins` (or **Settings → Privacy & Security → Saved Passwords**).
2. Open the **⋯** menu and choose **Export Passwords**.
3. Confirm and save the CSV.

**Import in Liso:** **Settings → Import Items → Browsers → Firefox (CSV)**.

Each row becomes a login titled with the site's host name, with username, password, website and
the created and changed dates. Firefox's own sync entry (`chrome://FirefoxAccounts`) is skipped.

## Apple Passwords and Safari

**Export on a Mac**

1. Open the **Passwords** app (or Safari's password settings on older macOS).
2. Choose **File → Export All Passwords to File** (Safari: **File → Export → Passwords**).
3. Confirm with Touch ID or your Mac password and save the CSV.

**Import in Liso:** **Settings → Import Items → Apple Passwords (CSV)**.

Title (or URL when empty), username, password, website, notes and the 2FA code (`OTPAuth`
column) come across.

## Dashlane

**Export from Dashlane**

1. Open the Dashlane web app and go to **Settings → Export data**.
2. Choose the CSV export (not the secure `.dash` archive). Dashlane downloads a zip with one CSV
   per item type.

**Import in Liso:** **Settings → Import Items → Dashlane (CSV)**, or **Detect Automatically**,
and pick the `.zip` as it is. Liso reads every CSV in it together. You can also pick a single
CSV from the zip.

| Dashlane file | Liso |
| --- | --- |
| `credentials.csv` | Login: title, the first non-empty username column, password, URL, 2FA code, note; category as folder |
| `securenotes.csv` | Secure note |
| `payments.csv` | Card (cardholder, number, code, expiry, bank); bank accounts become secure notes with their details as custom fields |
| `ids.csv` | Document: passports, driver's licences, ID cards and other ID numbers |
| `personalInfo.csv` | Identity: one item per name, email, phone number or address |

## NordPass

**Export from NordPass**

1. Open the NordPass desktop app.
2. Go to **Settings → Export Items** and confirm with your master password.
3. Save the CSV.

**Import in Liso:** **Settings → Import Items → NordPass (CSV)**.

| NordPass type | Liso |
| --- | --- |
| Password | Login: username, password, website plus every additional URL, note, custom fields |
| Note | Secure note |
| Credit card | Card: cardholder, number, CVC, PIN, expiry |
| Identity | Identity: full name, email, phone, address |
| Folder rows | Skipped (folders come from each item's `folder` column) |

## Proton Pass

**Export from Proton Pass**

1. Open Proton Pass and go to **Settings → Export**.
2. Choose **JSON** (unencrypted) or **CSV**. Don't choose the PGP-encrypted option.
3. Confirm and save. The JSON export comes as a zip.

**Import in Liso:** **Settings → Import Items → Proton Pass (JSON)** or **Proton Pass (CSV)**, or
**Detect Automatically**. Pick the `.zip` as it is; Liso reads the `data.json` inside it.

- **JSON:** logins (username or email, password, every URL, TOTP, note), aliases, credit cards,
  identities, Wi-Fi networks, SSH keys and notes come across, with each vault's name as the
  folder, pinned items as favorites and custom fields (hidden ones stay masked). Items in the
  trash are skipped.
- **CSV:** logins (every URL), aliases and notes, with each item's vault as its folder.

## Google Authenticator

Google Authenticator exports accounts as one or more QR codes (`otpauth-migration://` links).
Liso reads them from the 2FA tab, not from **Import Items**.

1. In Google Authenticator, open the menu and choose **Transfer accounts → Export accounts**.
2. Select the accounts. The app shows one or more QR codes.
3. In Liso, open the **2FA** tab, tap **+**, then **Scan QR Code**.
4. Scan each QR code in turn. Every account in a code is added.

No camera? Choose **Enter Setup Key** and paste the `otpauth-migration://` text into the key
field instead. In the web
app, camera scanning works in browsers with a built-in barcode detector (Chrome, Edge, Safari).

## Generic CSV

Use this for any manager not listed above. The file needs a header row and a `password` column.
Column names are matched without regard to case.

| Liso field | Recognized column names |
| --- | --- |
| Title | `title`, `name`, `account`, `url`, `website`, `web site` |
| Username | `username`, `user`, `user name`, `login`, `login name`, `email` |
| Password | `password`, `pass` |
| Website | `url`, `website`, `web site`, `uri`, `login_uri` |
| 2FA code | `totp`, `otp`, `otpauth`, `2fa` |
| Notes | `notes`, `note`, `comments`, `comment`, `extra` |
| Folder | `folder`, `group`, `grouping`, `vault`, `category` |
| Favorite | `favorite`, `fav` |
| Tags | `tags`, `labels` (comma-separated) |

Every other column becomes a custom field on the item, so nothing in the file is lost.

```csv
title,username,password,url,totp,notes,folder,tags
Example,alice@example.com,correct-horse-battery,https://example.com,,Work account,Work,"email,primary"
```

## FIDO Credential Exchange (CXF)

Liso reads Credential Exchange Format v1 JSON files: logins, passkeys, 2FA, SSH keys and notes.
Pick the file with **Settings → Import Items → Detect Automatically**. Liso can also export CXF
(**Settings → Export Vault → FIDO CXF v1 (.json)**), which is the easiest way to move to another
manager that supports it.

## What doesn't come across

- **Attachments and files.** No importer reads attached files, including the files inside a
  1Password `.1pux`. Download them from your old manager and add them to Liso's
  [Files](/guide/files).
- **Passkeys,** except from a CXF file. Most managers don't include passkeys in their exports.
- **Password history** and item revision history.
- **Item types an importer doesn't cover.** For example Bitwarden CSV cards and identities,
  1Password CSV non-logins, and Proton Pass CSV cards. Use the richer format listed above where
  there is one.
- **Columns a known importer doesn't use.** Most first-party CSV importers drop columns they don't
  map. Generic CSV keeps them as custom fields.

Items whose template isn't installed are left out with a warning. The core templates are always
installed, so this only happens with importers from third-party packs.

## After you import

1. Compare the item count with your old manager.
2. Open a few logins, cards and notes and check their fields.
3. Check that 2FA codes match the ones in your old app before you delete anything there.
4. Delete the export file. It holds every password in plain text.
   - Empty the Trash or Recycle Bin afterwards.
   - Delete any unzipped folders and the original zip.
   - Check that your Downloads folder isn't synced to a cloud drive. If it is, delete the file
     there as well, including the cloud drive's own trash.
5. When you're sure everything arrived, delete the data in your old manager or close the account.

::: warning
An export file is your whole vault in plain text. Don't email it, put it in chat, or leave it in a
synced folder, even for a few minutes.
:::

## Troubleshooting

| Message or symptom | What to do |
| --- | --- |
| "Could not detect the file format. Choose an importer below." | Pick the importer for your source yourself. Check the file still has its header row. |
| "KeePass binary .kdbx files are not read directly…" | Export to CSV (KeePassXC) or KeePass 2.x XML and import that file. |
| "Password-protected Bitwarden JSON is not supported directly…" | Export again and choose the unencrypted **.json** format. |
| "This export is encrypted…" | Export again without a password or PGP encryption. |
| "This file isn't a _name_ export…" | The file belongs to another app, or it's a different export type. Use **Detect Automatically**, or pick the importer for that file. |
| "This zip has no export Liso can read…" | Pick the zip your password manager made, without renaming files inside it, or unzip it and pick the export file. |
| "No items were found in this file." | The file is empty or holds only folders or trashed items. Export again. |
| An older Liso can't open a 1PUX or Proton Pass / Dashlane zip | Update Liso, or unzip it and pick `export.data`, the `.json` file or `credentials.csv`. |
| A Liso v1 `.liso` file opens the v1 screen | v1 and v2 backups share the `.liso` extension. Liso sends v1 files to [Migrate from Liso v1](/guide/migrate-from-v1). |
| Everything was imported twice | Each import adds new items. Delete the duplicates, or delete the folder you imported into and import once. |
| Some entries were skipped | The preview counts rows the importer skips, such as NordPass folder rows and empty rows. |

## Related

- [Migrate from Liso v1](/guide/migrate-from-v1)
- [Vault and items](/guide/vault-and-items)
- [Authenticator](/guide/authenticator)
- [Content packs](/guide/content-packs): importers are pack data, so new ones can ship without an app update
- [CLI reference](/guide/cli-reference)
