---
title: "Authenticator (2FA Codes)"
description: "Store two-factor codes in Liso: scan a QR code, enter a setup key, import from Google Authenticator, copy codes, and move them to another app."
---

# Authenticator (2FA Codes)

Liso generates the one-time codes websites ask for during two-step sign-in. Codes live in your
encrypted vault and sync to every device, the browser extension and the desktop quick panel.

## Add a 2FA code <Badge type="tip" text="Premium on Liso Cloud" />

You can add a standalone 2FA entry from the **2FA** tab, or attach a code to an existing login.

### Scan a QR code

1. Open the **2FA** tab and tap **+**, then **Add 2FA**.
2. Tap **Scan QR Code** and point the camera at the QR code the website shows.
3. Check the current code against the website, then tap **Add 2FA**.

### Enter a setup key

Use this when you can't scan, or on a device without a camera (it goes straight here).

1. In the 2FA tab, tap **+** → **Add 2FA** → **Enter Setup Key**.
2. Fill in **Service**, **Account (optional)** and **Setup Key**. Websites show this key next to
   the QR code, often under "Can't scan the code?".
3. Liso shows the current code. Check that it matches the website.
4. Tap **Add 2FA**.

Pasting an `otpauth://` link into the key field fills in everything it carries.

::: details Advanced Options
Most sites need none of these. Change them only if the site says so.

| Option | Choices |
| --- | --- |
| **Type** | **Time-based** (TOTP) or **Counter-based** (HOTP) |
| **Digits** | 6 or 8 |
| **New Code Every** | 30 or 60 seconds (time-based) |
| **Counter** | the starting counter (counter-based) |
| **Algorithm** | SHA-1 (the default), SHA-256 or SHA-512 |

Counter-based codes don't change on their own: tap **Next Code** (2FA tab) or **Show Next Code**
(on the item) to get the next one.
:::

### Import from Google Authenticator

Liso reads Google Authenticator's bulk export QR codes (`otpauth-migration://`). Scan the export
QR code, or paste its text, and Liso adds every code in it at once ("Imported N codes").

### Add a code to a login

1. Open the login and tap **Edit**.
2. Tap **Set Up 2FA** and scan the QR code or enter the setup key.
3. Save. The code now shows on the login and in the 2FA tab.

**Change** or **Remove** in the editor replaces or clears it.

::: tip Importing from another password manager
Importers keep 2FA secrets from other password managers. See [Migration](/guide/migration).
:::

## Use a code

- **Copy:** tap a code in the 2FA tab to copy it. Copied codes are cleared from the clipboard on
  your [clipboard timer](/guide/security-settings#clipboard).
- **Search and sort:** search is at the top; sort with **A–Z** or **Recent**.
- **Browser extension:** the extension shows and fills codes. See
  [Browser extension](/guide/browser-extension).
- **Desktop:** the quick panel has a 2FA tab with live codes. See
  [Desktop quick panel](/guide/desktop-quick-panel).
- **Terminal:** `liso get totp <item>`. See [CLI reference](/guide/cli-reference).

### Actions on a code

On phones, hold a code. On tablets and desktops, click it to open a detail pane with a large code,
its settings (type, digits, interval, algorithm, vault) and the same actions.

| Action | What it does |
| --- | --- |
| **Copy Code** | Copies the current code. |
| **Rename** | Changes the name shown in the list. |
| **Show QR Code** | Shows a QR code to move the code to another app (asks for authentication). |
| **Open Item** | Opens the item the code belongs to. |
| **Delete** | Standalone 2FA entries: moves the entry to the trash, with **Undo**. |
| **Remove 2FA** | Logins: removes only the code. The login itself stays. |

::: warning Before you delete a code
Make sure you can still sign in to that site, for example with another authenticator or the
site's recovery codes.
:::

## Move codes to another authenticator app

1. Hold (phone) or click (desktop) the code.
2. Tap **Show QR Code** and authenticate.
3. Under **Move to Another App**, scan the QR code with the other app.

::: danger
Anyone who sees that QR code can generate your codes. Show it only on a screen nobody else can
see.
:::

## Protected 2FA codes

If the item is [protected](/guide/vault-and-items#protected-items), its code stays hidden in the
2FA tab until you authenticate.

## Plans

| | Liso Cloud Free | Premium, Lifetime, Families | Self-hosted | This Device Only |
| --- | --- | --- | --- | --- |
| Store 2FA secrets | Yes | Yes | Yes | Yes |
| Show and copy codes | No | Yes | Yes | Yes |

On **Liso Cloud Free**, you can still add, rename, export and move entries with **Show QR Code**.
Where the code would be, Liso shows **Upgrade to see codes** (in the app, the browser extension
and the quick panel). The CLI and AI agents return "2FA codes need Liso Premium".

If the app can't reach the server, it uses the last plan it saw on that device. If it has never
seen one, codes stay visible, so nobody gets locked out of a login while offline.

See [Plans](/guide/plans) or [pricing](https://lisovault.com/pricing).

## Troubleshooting

- **"This QR code is not a valid 2FA code."** The QR code isn't a 2FA setup code. Use
  **Enter Setup Key** and type the key the site shows.
- **"Invalid 2FA secret."** The key has a typo or extra characters. Copy it again from the site.
- **The code doesn't work on the site.** Check the device clock is set automatically; time-based
  codes depend on it. If the site uses unusual settings, set them under **Advanced Options**.
- **No camera scanning in the web app.** QR scanning in the browser works where the browser has a
  built-in barcode detector (Chrome, Edge, Safari). Elsewhere, use **Paste QR Code Text** or the
  setup key.

## Related

- [Vault and items](/guide/vault-and-items)
- [Generator and Health](/guide/generator-and-health) (the **Missing 2FA** check)
- [Browser extension](/guide/browser-extension)
- [Desktop quick panel](/guide/desktop-quick-panel)
- [Plans](/guide/plans)
