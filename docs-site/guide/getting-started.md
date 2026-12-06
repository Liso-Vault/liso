---
title: "Getting Started"
description: "Install Liso, choose Liso Cloud, a self-hosted server or This Device Only, create your vault, save your recovery phrase and add your first devices."
---

# Getting Started

<img class="page-art" src="/img/start.webp" alt="" width="168" height="168" />

This page takes you from nothing to a working vault on your first device, with your recovery
phrase stored safely and a second device paired. It takes about ten minutes.

Liso needs no email address and no username. Your account is created on your device, and your
vault is encrypted there before anything is synced.

## 1. Get Liso

Every platform and its status is on [lisovault.com/download](https://lisovault.com/download).

| Platform | Where to get it |
|---|---|
| iPhone, iPad | [App Store](https://apps.apple.com/app/id1621225567) |
| Mac | [Mac App Store](https://apps.apple.com/app/id1621225567) (same listing as iPhone and iPad) |
| Android | [Google Play](https://play.google.com/store/apps/details?id=com.liso.app) (or the open-source `foss` APK from [GitHub Releases](https://github.com/Liso-Vault/liso/releases)) |
| Windows, Linux | Native apps coming soon; use the web app today or build from source. See [lisovault.com/download](https://lisovault.com/download). |
| Web | [app.lisovault.com](https://app.lisovault.com), no install. See [Web App](/guide/web-app). |
| Chrome, Firefox extension | Store listings rolling out; build from source today. See [lisovault.com/download](https://lisovault.com/download) and [Browser Extension](/guide/browser-extension). |
| `liso` CLI (macOS, Linux, Windows) | Homebrew, npm, Scoop, or [GitHub Releases](https://github.com/Liso-Vault/liso/releases). See [CLI and MCP](/guide/cli-and-mcp). |

::: tip Start with an app, not the extension
Create your vault in the mobile, desktop or web app. The browser extension and the CLI sign in
to an existing vault; they can't create one.
:::

You can also build every app from source. The code is in the public repository:
[github.com/Liso-Vault/liso](https://github.com/Liso-Vault/liso).

## 2. Choose how you sync

During setup Liso asks you to **Choose Where to Sync**. Pick one of three options.

| | Liso Cloud | Self-hosted Server | This Device Only |
|---|---|---|---|
| Who runs the server | The Liso team | You (or someone you trust) | No server |
| Sync across devices | Yes, realtime | Yes, realtime | No |
| Works offline | Yes, syncs when back online | Yes, syncs when back online | Yes, always |
| Pair devices by QR code | Yes | Yes, if the server supports pairing | No |
| Shared vaults, emergency access | Yes | Yes | No |
| Encrypted files | With Premium | If the server owner enabled file storage | Yes (files stay on this device) |
| Plans and billing | Free, Premium, Lifetime, Families | None. Every feature is free. | None. Every feature is free. |
| If you lose this device | Restore from the recovery phrase | Restore from the recovery phrase | Gone, unless you exported a backup |

In every mode the server, if there is one, only stores encrypted data it can't read.

- **Liso Cloud** is the easiest choice. New accounts get a 14-day Premium trial and then move to
  Liso Cloud Free, which keeps syncing. See [Plans](/guide/plans).
- **Self-hosted Server** suits people who want to run their own sync server. You need the server
  address and a setup or invite code from whoever runs it. See [Self-Hosting](/guide/self-hosting).
- **This Device Only** keeps everything on one device and never connects to a server.

::: warning This Device Only has no safety net
Uninstalling Liso or signing out deletes a This Device Only vault. Make an encrypted backup
regularly in **Settings → Export Vault → Encrypted Backup (.liso)**.
:::

You can change your mind later. Accounts on This Device Only or a self-hosted server can move to
Liso Cloud and keep their recovery phrase, master password and items. See
[Move to Liso Cloud](/guide/move-to-liso-cloud).

## 3. Create your vault

1. Open Liso and tap **Create your vault**.
2. On **Choose Where to Sync**, pick **Liso Cloud**, **Self-hosted Server** or **This Device Only**.
   - For a self-hosted server, enter the server address and the code under
     **Setup or Invite Code**.
3. Choose how you want to unlock this device:
   - **Fast start (iPhone, iPad, Android, Mac):** create your vault with one tap using your
     device's biometrics, device lock, or a passkey—no master password required up front. You can
     add a master password anytime in **Settings → Security**, and Liso prompts you inside the app
     to back up your 24-word recovery phrase and Emergency Kit right away.
   - **Master password (web, desktop, or if you prefer a password):** set a strong master password
     (at least 8 characters, hard to guess), write down your **24-word recovery phrase**, confirm
     the requested words, and save your **Emergency Kit** PDF.
4. Tap **Open My Vault**.

If you haven't backed up your recovery phrase yet, Liso shows a reminder in the vault until you
save and confirm your 24 words (and optionally export your **Emergency Kit** PDF).

::: danger Nobody can recover your vault for you
The recovery phrase is the only way to restore your vault on a new device without another signed-in
device, and the only way back in if you forget your master password. The Liso team can't see it,
reset it or recover it. Keep the Emergency Kit somewhere safe and offline.
:::

### Master password vs recovery phrase

| | Master password | Recovery phrase |
|---|---|---|
| What it does | Unlocks Liso on a device that is already set up | Restores your vault on a new device, or after a forgotten password |
| Can you change it? | Yes, **Settings → Security → Change Password** | Yes, **Settings → Security → Rotate Recovery Phrase** |
| Signs in a new device by itself? | No | Yes |

If Liso closed before you confirmed the recovery phrase, the vault screen shows
**Make a new recovery phrase** until you tap it and write down a new phrase. The first phrase was
never confirmed and can't be shown again.

## 4. Add your first items

1. Tap **+** to open **Choose a template**.
2. Pick a type: **Login**, **Secure Note**, **Payment Card**, **Identity**, **Wi-Fi Network** or
   **Document**. More types are under **More Templates**.
3. Fill in the main fields. For a login that's Username, Password, Website and 2FA.
4. Save.

A login's **Website** is also the address the browser extension fills on. To bring in passwords
from another manager, use **Settings → Import Items**. See [Migration](/guide/migration).

More on items, folders and vaults: [Vault and Items](/guide/vault-and-items).

## 5. Set up quick unlock

Typing the master password every time gets old. In **Settings → Security** you can turn on:

- **Unlock with Biometrics** (iOS, Android, macOS).
- **Allow Device Passcode** (iOS, Android, macOS).
- **Unlock with PIN** (native apps; 6 to 12 digits, 8 to 12 on Windows and Linux).
- **Unlock with Passkey** (web app, iOS 18+, macOS 15+, Android, Windows).

Quick unlock works only on the device where you set it up. Liso still asks for the master password
once every 14 days. See [Security Settings](/guide/security-settings).

## 6. Add more devices

Your other devices join the same vault. They need a sync server, so this doesn't apply to This
Device Only.

### Pair with a device you already have (recommended)

1. On the new device, tap **I already have a vault** → **Pair with Another Device**. It shows a QR
   code.
2. On a signed-in device, open **Settings → Devices → Approve New Device** and enter your master
   password.
3. Scan the QR code on the new device.
4. Check the device name and location, then tick **This device is in front of me**.
5. Type the 6-digit code it shows into the new device. The code is sent as soon as you enter the
   sixth digit.

::: warning
Only approve a pairing you started yourself. Never approve a request someone sent you.
:::

The pairing window lasts 2 minutes and allows 3 attempts at the code. If it runs out, start again.

### Restore with your recovery phrase

On the new device, tap **I already have a vault** → **Restore with Recovery Phrase** and enter the
24 words. You can set a new master password while restoring.

### Browser extension and CLI

- The browser extension signs in with your recovery phrase or by pairing. See
  [Browser Extension](/guide/browser-extension).
- The CLI uses `liso login` (recovery phrase) or `liso login --qr` (pairing). See
  [CLI and MCP](/guide/cli-and-mcp).

## Next steps

- [Vault and Items](/guide/vault-and-items): folders, tags, templates and multiple vaults.
- [Authenticator](/guide/authenticator): add 2FA codes.
- [Browser Extension](/guide/browser-extension) and
  [Autofill and Passkeys](/guide/autofill-and-passkeys): fill logins where you use them.
- [Recovery](/guide/recovery): what to do if you lose a device, your password or your phrase.
- [Security and Cryptography](/guide/security-and-crypto): how Liso protects your data.

## Troubleshooting

- **"Invalid Seed Phrase" when restoring:** check each word and the order. A Liso v1 phrase doesn't
  open a Liso account; see [Migrate from v1](/guide/migrate-from-v1).
- **"Restoring and pairing need a sync server":** This Device Only vaults can't pair or restore
  from another device. Use an encrypted backup instead.
- **Wrong pairing code or "Pairing ended. Try again.":** the code was mistyped three times or the
  2-minute window expired. Start pairing again.

More in [Troubleshooting](/guide/troubleshooting).

## Related

- [Plans](/guide/plans)
- [Devices](/guide/devices)
- [Self-Hosting](/guide/self-hosting)
- [FAQ](/guide/faq)
