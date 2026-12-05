---
title: "Web App"
description: "Use Liso in your browser at app.lisovault.com: supported browsers, what works, how your data is stored, and the limits compared with the native apps."
---

# Web App

The Liso web app at [app.lisovault.com](https://app.lisovault.com) is the same app as on your phone
or computer, running in a browser tab. Use it on a computer where you can't install Liso, or as
your main app if you prefer the browser.

## Supported browsers

| Browser | Supported |
|---|---|
| Chrome | Current version |
| Edge | Current version |
| Firefox | Current version |
| Safari | 18.2 or later |

Browsers without WebAssembly GC support fall back to a slower JavaScript build. It works, but
unlocking and large vaults feel slower.

## Get started

1. Open [app.lisovault.com](https://app.lisovault.com).
2. Choose one:
   - **Create your vault** to start a new account. See [Getting Started](/guide/getting-started).
   - **I already have a vault** → **Pair with Another Device** to add this browser from a
     signed-in device.
   - **I already have a vault** → **Restore with Recovery Phrase** to sign in with your 24 words.

The browser counts as one of your devices. You'll see it in **Settings → Devices** on your other
devices, and you can revoke it from there.

## What works

Almost everything in the native apps works on the web:

- Vaults, items, folders, tags, favorites, templates and the Trash.
- 2FA codes, the password generator and Password Health with the breach check.
- Encrypted files, with previews that run in the browser. Opened files stay in browser memory.
- Shared vaults, emergency access, devices and pairing.
- Import, export and encrypted `.liso` backups.
- Liso Cloud plans, bought through a browser checkout. See [Plans](/guide/plans).
- [Move to Liso Cloud](/guide/move-to-liso-cloud), on app.lisovault.com only.

The web app loads nothing from third-party servers, fonts included, and its pages are served so
that no proxy or CDN can inject scripts into them.

## What's different on the web

| Feature | Native apps | Web app |
|---|---|---|
| Biometric unlock | iOS, Android, macOS | No |
| PIN unlock | Yes | No |
| Passkey unlock | iOS 18+, macOS 15+, Android, Windows | Yes, in browsers with WebAuthn PRF |
| OS autofill | iOS, Android, macOS | No. Use the [browser extension](/guide/browser-extension). |
| Desktop quick panel | macOS, Windows, Linux | No |
| AI Agents approvals page | Desktop apps | No |
| Emergency Kit | **Print** or **Save PDF** | **Save PDF**, then print from the browser |
| Clipboard auto-clear | Runs in the background on most platforms | Only while the tab is open |
| QR code scanning | Camera | Chrome, Edge and Safari; elsewhere paste the QR text |
| Import from an installed Liso 1.x | Yes, on the same device | No. Import a v1 export file instead. |

### Unlocking

On the web you unlock with your master password, or with a passkey where the browser supports it.

To add a passkey: **Settings → Security → Unlock with Passkey → Add Passkey**, enter your master
password, then confirm with your passkey. Passkey unlock needs:

- A browser with the WebAuthn PRF extension: current Chrome, Edge, Safari 18+, or Firefox with PRF
  support.
- A passkey that supports PRF, such as one from iCloud Keychain, Google Password Manager or Windows
  Hello, or a security key with PRF/hmac-secret.

Passkeys added on app.lisovault.com also work with the native apps' passkey unlock, because they
share the same domain. A self-hosted copy of the web app runs on its own domain, so its passkeys
are separate.

## Where your data lives

The web app keeps two things in your browser's storage (IndexedDB) for app.lisovault.com:

- The encrypted vault database.
- This device's key, itself encrypted with a browser key that can't be exported.

Nothing there is readable until you unlock.

::: warning Clearing site data removes this device
Clearing app.lisovault.com's site data, or using a private window, removes this browser as a
device. Your vault is safe on the server. Sign in again with your recovery phrase or pair from
another device.
:::

::: danger Don't use This Device Only in the web app unless you back up
A This Device Only vault in the browser lives only in that browser's storage. Clearing site data
deletes it. Export an **Encrypted Backup (.liso)** regularly, or use Liso Cloud or a self-hosted
server.
:::

## Security tips for the browser

- Lock the vault with the lock button at the top right when you step away. Auto-lock still applies.
- Don't use the web app on a shared or public computer you don't trust. Browser extensions you
  installed can see pages you open.
- Bookmark [app.lisovault.com](https://app.lisovault.com) and always check the address before you
  type your master password.

## Troubleshooting

- **Asked to sign in again after clearing browsing data:** expected. Restore with your recovery
  phrase or pair from another device.
- **"Unlock with Passkey" is missing or fails:** your browser or passkey doesn't support PRF. Use
  the master password, or add a passkey from your device's password manager or a PRF security key.
- **QR scanning doesn't start:** your browser has no built-in barcode detector. Paste the QR text
  instead.
- **A copied password stayed on the clipboard:** the auto-clear runs only while the tab is open.
  Lock the vault or copy something else.
- **The app feels slow:** your browser may be using the JavaScript fallback. Update it or try
  Chrome, Edge, Firefox or Safari 18.2+.

More in [Troubleshooting](/guide/troubleshooting).

## Related

- [Getting Started](/guide/getting-started)
- [Browser Extension](/guide/browser-extension)
- [Security Settings](/guide/security-settings)
- [Devices](/guide/devices)
