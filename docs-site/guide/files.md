---
title: "Encrypted Files and Encryption Tool"
description: "Store documents and photos in Liso's encrypted Files tab, preview them on your device, and encrypt or decrypt text and files with the Encryption Tool."
---

# Encrypted Files and Encryption Tool

The **Files** tab stores documents, photos and other files next to your passwords. Each file is
encrypted on your device before it uploads, and previews open in memory on your device. The
**Encryption Tool** encrypts or decrypts text and files you want to keep or send outside Liso.

## Encrypted Files <Badge type="tip" text="Premium on Liso Cloud" />

### Requirements

Files need a sync server with file storage:

| Where you sync | Files |
| --- | --- |
| Liso Cloud | Premium, Lifetime and Families plans (not Free) |
| Self-hosted server | Only if the server owner turned on Cloudflare R2 storage |
| This Device Only | Not available |

Without storage, the Files tab says "File storage is not available on this server".

### Storage limits on Liso Cloud

| Plan | Total storage | Largest single file |
| --- | --- | --- |
| Free | None | None |
| Premium | 10 GiB | 2 GiB |
| Lifetime | 5 GiB | 800 MiB |
| Families | 10 GiB per member | 2 GiB |

Self-hosted servers are free and set their own limits. See [Plans](/guide/plans) or
[pricing](https://lisovault.com/pricing).

**Settings → Liso Cloud** shows a **File Storage** bar ("About X of Y used").

### Upload a file

1. Open the **Files** tab and go to the folder you want.
2. Tap **+** (or **Upload** in an empty folder) and pick a file.
3. Liso encrypts it on the device and uploads it. The file goes into the open folder.

To attach a file to an item instead, open the item editor and tap **Attach File**. See
[Vault and items](/guide/vault-and-items#attach-files-to-an-item).

### Browse and organize

The Files tab works like a file browser:

- **Folders:** **New Folder** creates one. The path bar at the top shows where you are; tap a part
  of it to go back up. Files share the vault's folder tree with items.
- **Search:** looks in all folders.
- **Sort:** **Name**, **Date Added** or **Size**.
- **View:** **Grid View** or **List View**.
- **File menu:** **Open**, **Save**, **Rename**, **Move to Folder** and **Delete**.
- **Select several:** hold a file (or Cmd/Ctrl-click) to move or delete several at once.
- **Drag and drop (desktop):** drag a file onto a folder or onto a part of the path bar to move
  it.

Renaming or moving a file never changes its contents. Deleted files can't be recovered.

### Preview a file

- **Phones:** **Open** shows a full-screen preview with **Save** and **Rename**.
- **Tablets and desktops:** click a file to see its preview and details beside the list. Files up
  to 48 MB load on their own; bigger ones show **Load Preview**.

Previews run entirely on your device. No file content or name is sent to any server.

::: details Supported formats
- **Images:** JPG, PNG, GIF, WebP, BMP, ICO; HEIC on Apple devices only; SVG.
- **PDF:** with page and zoom controls. Asks for the password of protected PDFs.
- **Video and audio:** on Android, iOS, macOS and the web. Windows and Linux show **Save**
  instead.
- **Documents:** Word (.docx) and OpenDocument text (.odt); PowerPoint (.pptx) and .odp slide text
  with speaker notes; Excel (.xlsx) and OpenDocument sheets; CSV and TSV. Office files show text
  and tables only, not the original layout.
- **Data and code:** Markdown, JSON / JSONL / GeoJSON as a tree, Jupyter notebooks, SQLite
  databases (read only), diffs, and source code or text with syntax highlighting.
- **Archives:** ZIP, TAR and GZ are listed, not extracted. Open an entry to preview it.
- **Other:** calendars (.ics), contacts (.vcf), email (.eml), subtitles (.srt, .vtt), fonts and
  Lottie animations.
:::

**Not previewed** (use **Save** to open them in another app): old Office formats
(.doc, .xls, .ppt), RTF, EPUB, Pages and Keynote, RAW, PSD and TIFF images, 7z and RAR archives,
and MKV, AVI or WMV-style video.

Each kind of file has a preview size limit, for example 512 MB for video, 128 MB for PDF and
48 MB for images. Larger files say "This file is too large to preview. Download it to open it."

::: info Previews are built to be safe
- HTML is shown as source or plain text, never rendered, so nothing loads from the internet.
- Links ask before opening ("Open Link?").
- Web images inside Markdown are blocked and show a placeholder.
- Video and audio play from memory. Nothing decrypted is written to disk. On Android, iOS and
  macOS, Liso streams the file to its own player through a private server that only the device
  itself can reach (`127.0.0.1`, a new random address for each preview). It stops when the
  preview closes or the vault locks. On the web, the file stays in browser memory.
:::

### Over the limit after a downgrade

If a Liso Cloud plan ends and you have more files than the new plan allows, nothing is deleted.
Existing files stay downloadable and deletable. Only new uploads are refused until you are back
under the limit or upgrade.

## Encryption Tool

The Encryption Tool encrypts or decrypts text and files outside your vault. Open it from the
sidebar on tablets and desktops, or **Settings → Encryption Tool** on phones. It is free on every
plan.

### Choose the key

- **Vault key (default):** only your Liso account can decrypt the result.
- **Use a Passphrase:** anyone with the passphrase can decrypt the result, without your vault. Use
  this to send something to another person; share the passphrase through a different channel.

### Encrypt or decrypt text

1. Open the Encryption Tool.
2. Optional: turn on **Use a Passphrase** and enter the **Passphrase**.
3. Type or paste into **Text**.
4. Tap **Encrypt** or **Decrypt**, then copy the result.

### Encrypt or decrypt a file

1. Choose the key as above.
2. Under **Files**, tap **Encrypt File** or **Decrypt File** and pick the file.
3. Save the result where you want it.

### Sign and verify messages

**Sign Message** signs text with your account key. **Verify Signature** checks a signed message
and shows who signed it, for example "Valid Ed25519 + ML-DSA-65 signature from ...". See
[Security and cryptography](/guide/security-and-crypto).

### Liso v1 text

The Encryption Tool can decrypt text and files made by the Liso v1 Cipher Tool:

1. Expand **Liso v1 Compatible Output** and enter your **Liso v1 Recovery Phrase**.
2. Paste the v1 text and tap **Decrypt** (or use **Decrypt File**).
3. Liso confirms "Decrypted with your Liso v1 recovery phrase".

See [Migrate from Liso v1](/guide/migrate-from-v1).

## Troubleshooting

- **"File storage is not available on this server."** Your self-hosted server has no R2 storage.
  Ask the server owner to turn it on. See [Self-hosting](/guide/self-hosting).
- **"Encrypted files are part of Liso Cloud Premium."** Liso Cloud Free has no file storage.
- **"This file is larger than your plan allows" / "You're out of file storage".** Delete files or
  see [Plans](/guide/plans).
- **Video won't play on Windows or Linux.** In-app playback isn't available there. Use **Save**
  and open it in another app.
- **"This file couldn't be previewed."** The file may be damaged or in an unsupported variant. Use
  **Save**.

## Related

- [Vault and items](/guide/vault-and-items)
- [Plans](/guide/plans)
- [Self-hosting](/guide/self-hosting)
- [Security and cryptography](/guide/security-and-crypto)
