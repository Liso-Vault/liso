---
title: "FAQ"
description: "Short answers to common Liso questions: zero-knowledge encryption, password resets, offline use, open source, where data lives, exports, deletion and plans."
---

# FAQ

Short answers to the questions people ask most. Each links to the full page.

## Security and privacy

### Can the Liso team see my passwords?

No. Your vault is encrypted on your device before it's synced. The server stores data it can't
read, and the Liso team can't see your passwords, notes, files or item titles. See
[Security and Cryptography](/guide/security-and-crypto).

### What can the server see?

Only what it needs to sync: account and vault IDs, record IDs and types, sizes, revision counts and
timestamps, file sizes, device names, platforms and last-seen times, and who shares which vault.
Never the contents.

### Can Liso reset my master password?

No. Nobody can. If you forget it, tap **Forgot Password?** on the unlock screen and restore with
your recovery phrase, then set a new password. See [Recovery](/guide/recovery).

### What if I lose my recovery phrase?

If any device still unlocks, create a new phrase in **Settings → Security → Rotate Recovery
Phrase**. The old one stops working. If no device unlocks and the phrase is lost, the vault can't
be recovered by anyone, including the Liso team.

### What's the difference between the master password and the recovery phrase?

The master password unlocks Liso on devices that are already set up. The 24-word recovery phrase
restores your vault on a new device and gets you back in if you forget the password. See
[Getting Started](/guide/getting-started#master-password-vs-recovery-phrase).

### Is Liso post-quantum?

Yes. Sharing, emergency access and device pairing use X-Wing (ML-KEM-768 with X25519), and
signatures use Ed25519 with ML-DSA-65. **Settings → Security** shows
"Post-quantum protection: On". See [Security and Cryptography](/guide/security-and-crypto).

### Does Liso collect analytics or show ads?

No. Liso has no analytics, crash reporting, ads or attribution SDKs. There's no consent switch
because nothing is collected.

### Does the breach check send my passwords anywhere?

No. Only the first 5 characters of each password's SHA-1 hash are sent to Have I Been Pwned, with
padding, and only when you tap **Check for Breaches**. See
[Generator and Health](/guide/generator-and-health).

### Is my Liso ID a secret?

No. It's a short public identifier others use to share vaults with you or add you to a family. It
doesn't give access to anything.

## Accounts and devices

### Do I need an email address?

No. Liso has no email, no username and no social sign-in. Your account is created on your device.

### How do I add a new device?

Pair it with a signed-in device by QR code, or restore with your recovery phrase. See
[Getting Started](/guide/getting-started#_6-add-more-devices) and [Devices](/guide/devices).

### What should I do if my phone is lost or stolen?

On another device, open **Settings → Devices**, pick the lost device and tap **Revoke**. Its access
ends and it wipes its data the next time it connects. If your recovery phrase may also be exposed,
rotate it. See [Recovery](/guide/recovery).

### Does Liso work offline?

Yes. Your vault is stored on each device, so you can unlock, search, copy and edit offline. Changes
sync when you're back online. **This Device Only** never needs a connection.

### Which platforms does Liso run on?

iPhone and iPad, Android, Mac, Windows, Linux, the [web app](/guide/web-app), a
[browser extension](/guide/browser-extension) for Chrome and Firefox, and the `liso`
[command-line tool](/guide/cli-and-mcp) for macOS, Linux and Windows.

### Is there a Safari extension?

Not yet. On a Mac, use Liso's [AutoFill](/guide/autofill-and-passkeys) in Safari, or the extension
in Chrome or Firefox.

### Does Liso autofill on my phone?

Yes, on iPhone, iPad and Android through the system's AutoFill, including website passkeys. Turn it
on in **Settings → AutoFill**. See [Autofill and Passkeys](/guide/autofill-and-passkeys).

### Can I use a passkey instead of my master password?

Yes, to unlock Liso on a device where you set it up: **Settings → Security → Unlock with Passkey**.
It doesn't replace the recovery phrase and can't sign in a new device. Liso still asks for the
master password every 14 days. See [Security Settings](/guide/security-settings).

## Sync and data

### Where is my data stored?

Your encrypted vault is on each of your devices. If you sync, an encrypted copy is on the server
you chose: Liso Cloud, your own [self-hosted server](/guide/self-hosting), or none with **This
Device Only**.

### Can I host my own server?

Yes. The sync server is open source and a personal or family server fits Cloudflare's free plan.
Self-hosted servers get every feature for free. See [Self-Hosting](/guide/self-hosting).

### Can I switch from This Device Only or self-hosting to Liso Cloud?

Yes, with **Account → Move to Liso Cloud** (Liso 2.2 or later). You keep your recovery phrase,
master password, Liso ID and items. See [Move to Liso Cloud](/guide/move-to-liso-cloud).

### How do I export my data?

**Settings → Export Vault** (or **Account → Export My Data**). Choose an **Encrypted Backup
(.liso)** protected by a passphrase, or **Unencrypted CSV** / **Unencrypted JSON**. Delete
unencrypted exports after use. From the CLI: `liso export --format liso|json|csv`.

### Can I import from another password manager?

Yes. **Settings → Import Items → Detect Automatically**, or pick Bitwarden, 1Password, LastPass,
KeePass, Chrome, Firefox, Apple, Dashlane, NordPass, Proton Pass or a generic CSV. A preview shows
counts before anything is imported. See [Migration](/guide/migration).

### What happens if I uninstall Liso?

Synced vaults come back on any device with your recovery phrase or by pairing. A **This Device
Only** vault is deleted, unless you exported a backup.

### How do I delete my account?

**Account** (on phones: **Settings → Account**) → **Delete Account**, type DELETE, and
authenticate. This permanently deletes your account, vaults and files from the server and the
device. Shared vaults you own are deleted for everyone. Cancel any store subscription first:
deleting the account doesn't cancel it.

### Are deleted items gone right away?

No. They go to **Settings → Trash** and are deleted forever after 30 days. **Empty Trash** deletes
them at once.

## Plans

### Is Liso free?

Yes. Liso Cloud Free gives unlimited items and devices with sync. Premium adds 2FA codes, Password
Health, encrypted files and more sharing. This Device Only and self-hosted servers get every feature
free. See [Plans](/guide/plans).

### How much does Premium cost?

See [lisovault.com/pricing](https://lisovault.com/pricing).

### Is there a free trial?

Yes. Every new Liso Cloud account gets 14 days of Premium. After that it moves to Liso Cloud Free;
your data stays and sync keeps working.

### What happens if my subscription ends?

You move to Liso Cloud Free. Nothing is deleted and nothing becomes read-only. If you're over a
Free limit, only new uploads, new vaults and new invites are refused. See
[Plans](/guide/plans#plan-limits-and-downgrades).

### How do I cancel?

**Settings → Liso Cloud → Manage Subscription**, which opens the App Store, Google Play or the web
checkout portal. See [Plans](/guide/plans#manage-or-cancel-a-subscription).

## Open source

### Is Liso open source?

Yes. The apps, browser extension and sync server are AGPL-3.0. The crypto spec, SDKs, CLI, packs
and these docs are Apache-2.0. The source is at
[github.com/Liso-Vault/liso](https://github.com/Liso-Vault/liso). The Liso Cloud service itself is
not open source.

### How do I report a security issue?

Email [security@lisovault.com](mailto:security@lisovault.com). Don't open a public issue for it.

### How do I get help?

Check [Troubleshooting](/guide/troubleshooting), then email
[hello@lisovault.com](mailto:hello@lisovault.com) with your app version, device, sync mode and the
exact error. Never send your recovery phrase or master password.

## Related

- [Getting Started](/guide/getting-started)
- [Troubleshooting](/guide/troubleshooting)
- [Security and Cryptography](/guide/security-and-crypto)
