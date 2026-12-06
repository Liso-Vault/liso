---
title: "Troubleshooting"
description: "Fix common Liso problems with sync, unlocking, device pairing, autofill, the browser extension, purchases and the web app, sorted by the symptom you see."
---

# Troubleshooting

<img class="page-art" src="/img/help.webp" alt="" width="168" height="168" />

Find the symptom or the exact message you see, then follow the fix. Messages in quotes are what
Liso shows on screen.

::: danger Never share your recovery phrase or master password
Nobody from Liso will ever ask for them, and support can't use them anyway: the team can't see,
reset or recover your vault. Don't send export files to anyone either.
:::

## Unlocking

### "Incorrect Master Password"

**Cause:** a typo, or you changed the password on another device.
**Fix:** try your newest password. If you've forgotten it, tap **Forgot Password?** on the unlock
screen and restore with your recovery phrase. See [Recovery](/guide/recovery).

::: warning This Device Only
**Forgot Password?** signs this device out. On a This Device Only vault that **deletes** the vault
unless you have an exported backup.
:::

### "Biometric unlock failed. Enter your master password."

**Cause:** your fingerprints or face data changed, or the check failed.
**Fix:** unlock with your master password, then turn biometrics on again in
**Settings → Security**.

### Liso asks for the master password even though I set up a PIN, passkey or screen lock

**Cause:** this is expected in three cases:

- Every 14 days Liso asks for the master password once ("For your security, enter your master
  password…").
- After 5 wrong PINs the PIN is turned off.
- Changing the master password or rotating the recovery phrase turns quick unlock off on that
  device ("Quick unlock was turned off. Set it up again in Security.").

**Fix:** enter your master password. Set up PIN, passkey or biometrics again in
**Settings → Security** if they were turned off.

### "This passkey can't unlock Liso…"

**Cause:** the passkey doesn't support the PRF extension.
**Fix:** use a passkey from your device's password manager (iCloud Keychain, Google Password
Manager, Windows Hello) or a security key with PRF/hmac-secret. Passkey unlock isn't available on
Linux, on iOS before 18 or on macOS before 15.

### A short spinner when unlocking

**Cause:** Liso derives your key with Argon2id, which is slow on purpose.
**Fix:** none needed. It's normal.

## Recovery phrase

### "Invalid Seed Phrase"

**Cause:** a typo, the wrong word order, or a Liso v1 phrase used for a Liso account.
**Fix:** check each word and the order. A v1 phrase doesn't open a Liso account; see
[Migrate from v1](/guide/migrate-from-v1).

### I lost my recovery phrase

**Fix:** if any device still unlocks, open **Settings → Security → Rotate Recovery Phrase**, enter
your master password, and write down the new phrase. The old one stops working.

If no device unlocks and the phrase is lost, the vault can't be recovered by anyone, including the
Liso team.

### "Make a new recovery phrase" banner on the vault screen

**Cause:** Liso closed before you confirmed the phrase during setup.
**Fix:** tap it and write down the new phrase. The first one was never confirmed and can't be shown
again.

## Pairing and new devices

### Wrong 6-digit code, or "Pairing ended. Try again."

**Cause:** the code was mistyped 3 times, or the 2-minute pairing window expired.
**Fix:** start pairing again on both devices.

### "This pairing code is from an older version of Liso…"

**Cause:** the new device runs an older Liso.
**Fix:** update Liso on the new device, then try again.

### "This server does not support device pairing" or "Restoring and pairing need a sync server"

**Cause:** a self-hosted server without pairing, or a This Device Only vault.
**Fix:** use the recovery phrase. This Device Only vaults can't pair; use an encrypted backup to
move them.

### "This device was signed out from another device."

**Cause:** the device was revoked in **Settings → Devices**.
**Fix:** set it up again with pairing or the recovery phrase.

## Sync

### "Your session has expired. Please sign in again."

**Cause:** the session ended.
**Fix:** unlock again. If it keeps happening, check the device's clock and your connection.

### "This version of Liso is too old for the server. Please update the app."

**Fix:** update Liso from your app store. If you built it yourself, rebuild from the latest source.

### "A change was rejected by the server" (Liso Cloud)

**Cause:** your trial ended without a plan, or you reached a quota.
**Fix:** check **Settings → Liso Cloud**. Upgrade or **Restore Purchases**. See [Plans](/guide/plans).

### "You've reached today's sync limit"

**Cause:** Liso Cloud Free allows 10,000 changes and 64 MiB of item data a day.
**Fix:** wait until the limit resets at 00:00 UTC, or upgrade.

### "This item was edited on two devices. Both values were kept."

**Cause:** the same item changed on two devices before they synced.
**Fix:** open the item and keep the right value.

### "The server sent older data than expected. Your local data was kept."

**Cause:** the server returned stale data.
**Fix:** your local data is safe. If it repeats, contact support.

### "File storage is not available on this server"

**Cause:** a self-hosted server without file storage.
**Fix:** the server owner must enable R2 storage. See [Self-Hosting](/guide/self-hosting).

### "A shared vault got a new key from someone you haven't verified yet."

**Cause:** a member's key is new or changed.
**Fix:** compare the Safety Number with that person in person or on a call, then tap
**Mark as Verified**. See [Sharing](/guide/sharing).

## Autofill (iPhone, iPad, Android, Mac)

### Liso isn't offered as an AutoFill option

**Fix:** open **Settings → AutoFill → Enable AutoFill** and select Liso in your system settings.
Then unlock Liso and check the page says "Liso AutoFill is active".

### AutoFill shows no logins, or old ones

**Cause:** the AutoFill copy updates only when you unlock Liso on that device.
**Fix:** open and unlock Liso, or tap **Sync Now** in **Settings → AutoFill**. With Travel Mode on,
only travel-safe vaults are offered.

See [Autofill and Passkeys](/guide/autofill-and-passkeys).

## Browser extension

### The extension doesn't fill

**Cause:** it's locked, the page's domain doesn't match the item, or the field is hidden or inside a
form embedded from another site.
**Fix:** unlock the extension. Check the item's **Website** and **Other Websites**. Fill from the
popup and confirm the site if asked.

### The extension asks "Use … on site?" for a card or identity

**Cause:** that item was never used on this site.
**Fix:** confirm only if it's the site you meant to pay or sign up on.

### A click on the inline menu does nothing

**Cause:** the menu ignores clicks until it has been visible and uncovered for a moment. This
protects against clickjacking.
**Fix:** click again.

### "Liso needs permission to reach this server."

**Cause:** you denied the browser's permission prompt for your self-hosted server.
**Fix:** sign in again and allow access.

### "Could not switch this browser…"

**Cause:** after your account moved servers, the network failed or the new server refused this
browser.
**Fix:** retry, or choose **Set up again** and sign in with your recovery phrase.

See [Browser Extension](/guide/browser-extension).

## Desktop quick panel

### "That shortcut is taken by another app or the system."

**Fix:** pick another combination in **Settings → Security → Desktop → Quick Panel Shortcut**.

### No tray icon on Linux

**Cause:** stock GNOME has no system tray.
**Fix:** install the AppIndicator extension, or use the shortcut or the **Quick Panel** launcher
action. On Wayland, add a desktop keyboard shortcut that runs `liso --quick-panel`.

See [Desktop Quick Panel](/guide/desktop-quick-panel).

## Clipboard

### A copied password wasn't cleared

**Cause:** on Windows and Linux the timer runs only while Liso is open. In the web app it runs only
while the tab is open.
**Fix:** copy something else or clear it yourself. Locking the vault also clears Liso's copies.

### Something I copied in another app disappeared (Android, browser extension)

**Cause:** Android 10 and later block background clipboard reads, and the extension has no
permission to read the clipboard. So Liso's auto-clear can't check what's there and may clear a
newer copy.
**Fix:** set **Clear Clipboard After** (app) or **Clear copied secrets after** (extension) to a
longer time or **Never**.

## Purchases

### My plan didn't appear after paying in the browser

**Fix:** wait a minute, then tap **I've Completed Payment**. **Open Checkout Again** reopens the
checkout page.

### My purchase isn't restored on a new device

**Fix:** sign in to the same Apple ID or Google account you bought with, then
**Settings → Liso Cloud → Restore Purchases**. It can take a moment.

### I deleted my account but I'm still being charged

**Cause:** deleting the account doesn't cancel a store subscription.
**Fix:** cancel in App Store or Google Play subscriptions, or through the link in your web receipt
email. Refunds come from Apple, Google or the web checkout provider. See [Plans](/guide/plans).

## Web app

### I have to sign in again after clearing browsing data

**Cause:** the web app stores this device's encrypted data and key in the browser. Clearing site data
or using a private window removes it.
**Fix:** restore with your recovery phrase or pair from another device.

### QR scanning doesn't work in the web app

**Cause:** your browser has no built-in barcode detector.
**Fix:** paste the QR text instead. Scanning works in Chrome, Edge and Safari.

See [Web App](/guide/web-app).

## Still stuck?

- **Before signing in:** tap the **(?)** help icon on the sign-in or welcome screen to open **Contact Support** with your app version pre-filled.
- **Inside the app:** open **Settings → Diagnostics** to generate a redacted diagnostic report (no secrets, passwords, or vault contents) and email it to support.
- **Email directly:** [hello@lisovault.com](mailto:hello@lisovault.com) with:

- Your app version (bottom of Settings, for example "Version 2.2.0 (76)").
- Your device and operating system.
- Your sync mode: Liso Cloud, self-hosted, or This Device Only.
- The exact error text.

Never include your recovery phrase, master password, session keys or vault contents. For
self-hosted servers, contact whoever runs the server; the Liso team can't see or operate it. Report
security issues to [security@lisovault.com](mailto:security@lisovault.com).

## Related

- [Recovery](/guide/recovery)
- [FAQ](/guide/faq)
- [Devices](/guide/devices)
