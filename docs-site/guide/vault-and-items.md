---
title: "Vault and Items"
description: "Create and organize items in Liso: templates, fields, folders, tags, favorites, search, protected items, version history, trash, import and export."
---

# Vault and Items

<img class="page-art" src="/img/vault.webp" alt="" width="168" height="168" />

Everything you save in Liso is an **item** inside a **vault**. This page covers creating and
editing items, organizing them, finding them again, and getting them back after a mistake.

## Vaults

A vault is an encrypted container for items. Every account starts with a **Personal** vault.

- Add more in **Settings → Vaults → New Vault**.
- Each vault has its own key, so you can share one vault without sharing the rest. See
  [Shared vaults](/guide/sharing).
- Move an item to another vault from the item's menu with **Move to Vault**.

::: info Liso Cloud limits
On Liso Cloud the number of vaults you own depends on your plan. Self-hosted servers and
**This Device Only** have no limit. See [Plans](/guide/plans).
:::

## Item types and templates

Item types come from **templates**. Tap **+** to open **Choose a template**. The common types
appear as large tiles:

- **Login**
- **Secure Note**
- **Payment Card**
- **Identity**
- **Wi-Fi Network**
- **Document**

Everything else (bank accounts, software licenses, SSH keys and more) is under
**More Templates**, or type in the search box. Installed [content packs](/guide/content-packs)
can add more templates.

### Build your own template

1. Open **Settings → Templates**.
2. Tap **Build a Custom Template**.
3. Give it a **Template Name** and add the fields you need.
4. Save. The template now appears in **Choose a template**.

Deleting a template does not change existing items: items made from it keep their fields.

## Create and edit an item

1. Tap **+** (or **Add Item** in an empty vault).
2. Choose a template.
3. Fill in the main fields. A login starts with **Username**, **Password**, **Website** and
   **2FA**.
4. Tap **Save**.

The editor keeps things short:

- **Show N More Fields** reveals the rest of the template's fields.
- **Add Field** adds a custom field. Common field types come first; the rest are under
  **More Field Types**.
- **More Options** holds the folder, tags, favorite, **Protect**, the vault and extra websites.
- Folded sections open by themselves when they already hold a value.
- Leaving with unsaved changes asks **Discard Changes?**

### Field types

Custom fields can be text, multiline text, password, secret text, email, URL, phone, number,
date, date and time, time, month / year, yes / no, choice, slider, address, coordinates, card
number, PIN, passport, seed phrase, SSH key, passkey, file, 2FA code (TOTP or HOTP), rich text
and tags, plus layout fields (section, divider, spacer).

Date fields use a date picker. Card expiry uses month and year pickers and shows as `MM/YY`.

### Websites and autofill

A login's **Website** is also the address the [browser extension](/guide/browser-extension)
fills on. Add more addresses under **More Options → Other Websites**. Each website has a match
rule: **Domain**, **Exact Host**, **Exact URL** or **Never Autofill**.

### Attach files to an item

In the editor, tap **Attach File**, then **Upload New File** or **Choose Existing File** from
your [encrypted files](/guide/files). Attachments need a server with file storage.

## Item details

Open an item to see its fields as cards. Dates read in plain words ("Modified: 5 minutes ago",
"Yesterday"); hold or hover to see the exact date and time.

The item menu offers, depending on the item and your access:

| Action | What it does |
| --- | --- |
| **Edit** | Opens the editor. |
| **Duplicate** | Copies the item under a new ID in the same vault. |
| **Wi-Fi QR Code** | Wi-Fi items: a QR code a phone camera can scan to join the network. |
| **Version History** | Earlier versions of the item (synced accounts only). |
| **Protect** / **Unprotect** | Asks for authentication every time the item opens. |
| **Move to Folder** / **Move to Vault** | Reorganizes the item. |
| **Move to trash** | Deletes the item (recoverable for 30 days). |

## Protected items

Turn on **Protect** (in **More Options** or the item menu) for items you want behind an extra
check. Liso then asks for authentication every time the item opens, in the details view, the
editor, or the detail pane on wide screens.

Liso tries, in order: Face ID / fingerprint or screen lock (if turned on), then a passkey (if
set up), then the PIN (if set), then the master password. Cancelling one moves to the next. The
item is hidden again as soon as you leave it, and when the vault locks.

Protected 2FA codes stay hidden in the 2FA tab until you authenticate. **Unprotect** on a locked
protected item also asks for authentication.

## Organize

### Folders

Each vault has one folder tree, shared by items and [files](/guide/files).

- Manage folders in **Settings → Folders**, in the Files tab, or, in windows 1200 px or wider,
  in the sidebar under **Collections** (**+** adds a folder; right-click or hold a folder to
  **Rename** or **Delete**).
- Click a folder in the sidebar to see its items. On smaller screens, use the folder chip above
  the item list.
- Move items with **Move to Folder** (multi-select works too) or, on desktop, drag an item onto a
  sidebar folder.
- Deleting a folder moves what was in it up one level. Nothing is deleted.

### Tags and favorites

- Add **Tags** under **More Options**. Separate tags with commas.
- Mark an item as a **Favorite** from **More Options**, from multi-select, or (on phones) by
  swiping the item right. On wide windows, favorites appear in the sidebar.

### Sort

Use the sort chip above the list: **Name**, **Recently Modified** or **Recently Created**. Liso
remembers your choice on that device.

### Select several items

Hold an item, Cmd/Ctrl-click it, or use the checklist button at the top on tablets and desktops.
The selection bar offers **Select All**, **Favorite**, **Move to Folder** (items from one vault
only) and **Move to trash**. The message that follows has **Undo**.

On phones, swipe an item right to favorite or unfavorite it, or left to move it to the trash.

## Search

- The search field at the top of the list searches your items.
- On tablets and desktops, press <kbd>Cmd</kbd>+<kbd>K</kbd> (macOS) or
  <kbd>Ctrl</kbd>+<kbd>K</kbd> (Windows, Linux) for the **Command Palette**, which searches items
  and actions.

## Version history and password history

**Version History** (item menu) lists earlier revisions of the item, newest first. Tap
**Restore** on a revision to replace the current item with it. Secrets replaced this way are kept
in the item's password history, so nothing is lost.

Version history is stored encrypted on your sync server, so it is not available in **This Device
Only** mode.

**Password History** on the item shows earlier passwords. Liso records a password there when you
change it and keeps up to 50 entries per item.

## Trash

Deleted items go to **Settings → Trash**.

- **Restore** puts an item back where it was. **Delete Permanently** removes it at once.
- Items in the trash are deleted forever after 30 days.
- **Empty Trash** deletes everything in it at once. It skips shared vaults where you can only view.

## Travel Mode

**Settings → Security → Travel Mode** hides every vault that is not marked travel-safe, across
the app, the `liso` CLI and AI agents. Pick which vaults stay visible under **Travel-Safe
Vaults**. Turning Travel Mode off asks you to authenticate. See
[Security settings](/guide/security-settings#travel-mode).

## Import and export

- **Import:** **Settings → Import Items** brings in items from Bitwarden, 1Password, LastPass,
  KeePass, Chrome, Firefox, Apple, Dashlane, NordPass, Proton Pass and generic CSV. See
  [Migration](/guide/migration).
- **Export:** **Settings → Export Vault** (or **Account → Export My Data**) saves an
  **Encrypted Backup (.liso)**, an **Unencrypted CSV**, an **Unencrypted JSON**, or a **FIDO CXF
  v1 (.json)** file.

::: warning Unencrypted exports
CSV and JSON exports contain your passwords in plain text. Liso asks you to authenticate first.
Delete the file as soon as you are done with it.
:::

## Advanced tools & Settings search

Settings includes a search bar at the top and a collapsible **Advanced** section for power-user
tools:

- **Liso Send (**Settings → Advanced → Liso Send**, or `liso send` in the CLI):** create
  end-to-end encrypted, time-limited, view-limited sharing links for text or files, with an
  optional password. The decryption key stays in the URL `#k=` fragment and never reaches the
  server; you can revoke active Sends anytime.
- **Email Aliases (**Settings → Advanced → Email Aliases**, or MCP `create_email_alias`):**
  connect your **SimpleLogin**, **addy.io**, or **Fastmail** API key (stored encrypted in your
  vault) to generate masked email addresses without tying your Liso account to an email provider.
- **Web3 Watch-Only (**Settings → Advanced → Web3 Watch-Only**, Android, Windows, Linux & Web):**
  offline BIP-39 recovery phrase checks, Solana address derivation checks, address-poisoning
  lookalike detection, and opt-in watch-only RPC balance checks. Not included in iOS or macOS App
  Store builds.

## Platform layout

| | Phones | Tablets and desktops |
| --- | --- | --- |
| Navigation | Tab bar: Vault, 2FA, Files, with the add button beside it | Sidebar: Vault, 2FA, Files, Health, Generator, Encryption Tool, Account, Settings |
| Folders and favorites | Folder chip above the list | Sidebar, from 1200 px wide |
| Lock | **Settings** | Lock button at the top right of each screen |
| Item details | Full screen | Detail pane beside the list |

## Troubleshooting

- **"This item was edited on two devices. Both values were kept."** Two devices changed the same
  item before syncing. Both versions are in the item; keep the right one.
- **"Select items from one vault to move them to a folder."** Folders belong to a vault. Move
  items from each vault separately.
- **No Version History in the menu.** The vault is on **This Device Only**, or the item is still
  locked as a protected item.

## Related

- [Authenticator (2FA codes)](/guide/authenticator)
- [Files](/guide/files)
- [Shared vaults](/guide/sharing)
- [Migration](/guide/migration)
- [Content packs](/guide/content-packs)
