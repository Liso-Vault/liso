---
title: "Autofill and Passkeys"
description: "Turn on Liso AutoFill on iPhone, iPad, Android and Mac, fill logins in apps and browsers, and create and use website passkeys stored in your vault."
---

# Autofill and Passkeys

Liso can fill your logins and passkeys in other apps and browsers through your operating system's
own AutoFill. On computers, the [browser extension](/guide/browser-extension) fills in Chrome and
Firefox. This page covers both, plus how website passkeys work in Liso.

::: info Two different "passkey" features
- **Website passkeys** (this page): passkeys you use to sign in to websites and apps, stored in your
  Liso vault.
- **Unlock with Passkey**: using a passkey to unlock Liso itself instead of typing your master
  password. See [Security Settings](/guide/security-settings).
:::

## Availability

| Feature | iOS / iPadOS | Android | macOS | Windows | Linux | Web |
|---|---|---|---|---|---|---|
| OS AutoFill for passwords | Yes | Yes | Yes | No | No | No |
| Website passkeys through the OS | iOS 17+ | Android 14+ | macOS 14+ | No | No | No |
| Browser extension (passwords, cards, identities, passkeys) | No | No | Chrome, Firefox | Chrome, Firefox | Chrome, Firefox | n/a |
| Copy from the [quick panel](/guide/desktop-quick-panel) | No | No | Yes | Yes | Yes | No |

On Windows, Linux and in the web app, **Settings → AutoFill** shows "Not available on this platform"
and points you to the browser extension.

## How OS AutoFill works

When you unlock Liso, it hands your logins and passkeys to the system's AutoFill store on that
device: the Keychain on iPhone, iPad and Mac, and an encrypted store on Android. The system then
offers them in apps and browsers.

- Filling asks for your device's Face ID, Touch ID, fingerprint or passcode first.
- The copy is refreshed every time you unlock Liso, so changes on other devices reach AutoFill
  after you next open and unlock Liso on this device.
- With **Travel Mode** on, only logins from travel-safe vaults are handed to AutoFill.
- **Clear Cache** in **Settings → AutoFill** removes the AutoFill copy from the device.

A login matches by its **Website** (and **Other Websites**). On Android, a login can also match an
app by its package name.

## Turn on AutoFill

Start in Liso: open **Settings → AutoFill** and tap **Enable AutoFill**. Liso opens the right
system screen. Then select Liso there.

::: code-group

```text [iPhone and iPad]
1. Liso: Settings → AutoFill → Enable AutoFill.
2. In iOS Settings, open the AutoFill & Passwords options
   (General → AutoFill & Passwords on recent iOS versions).
3. Turn on Liso.
4. Go back to Liso. The page shows "Liso AutoFill is active".
```

```text [Android]
1. Liso: Settings → AutoFill → Enable AutoFill.
2. In Android settings, choose Liso as your autofill service.
   On Android 14 and later, also turn on Liso under passwords,
   passkeys and accounts so it can provide passkeys.
3. Go back to Liso. The page shows "Liso AutoFill is active".
```

```text [Mac]
1. Liso: Settings → AutoFill → Enable AutoFill.
2. In System Settings, open the AutoFill & Passwords options
   and turn on Liso.
3. Go back to Liso. The page shows "Liso AutoFill is active".
```

:::

The exact names of the system screens differ by OS version. If **Enable AutoFill** doesn't take you
there, search your system settings for "AutoFill" or "Passwords".

Once active, the page shows how many logins and passkeys are synced to AutoFill, with
**AutoFill settings**, **Sync Now** and **Clear Cache** buttons.

### Test it

**Settings → AutoFill** has a **Test AutoFill** form. Tap a field to check that Liso suggests your
saved logins, then **Submit Test Form**.

## Fill a login

1. Tap a username or password field in an app or browser.
2. Pick the Liso suggestion above the keyboard (iOS, Android) or in the AutoFill menu (Mac). To
   search all logins, open Liso's list from the AutoFill menu.
3. Confirm with Face ID, Touch ID, fingerprint or passcode.

If the list is empty, it says "No synced logins. Open Liso and unlock your vault to sync
credentials."

## Save new logins (Android)

When you sign in or sign up in an Android app, the system may offer to save the login to Liso.
Saved logins wait under **Pending saves from AutoFill** in **Settings → AutoFill** until you open
Liso. Tap **Save** to add each one to your vault, or dismiss it.

## Website passkeys

Liso can create and store passkeys for websites and apps. A passkey lives in your vault as an item,
so it's end-to-end encrypted and syncs to your other devices like any other item.

### Create a passkey

When a website or app offers to create a passkey:

- **iPhone, iPad, Mac:** choose Liso as the place to save it, then confirm with Face ID, Touch ID or
  your passcode.
- **Android 14+:** pick Liso in the system sheet and confirm ("Create Liso Passkey").
- **Chrome and Firefox with the extension:** Liso asks **Save new Liso Passkey for site?**.

On iPhone, iPad, Mac and Android, the new passkey is added to your vault the next time you open and
unlock Liso.

### Sign in with a passkey

When a site asks for a passkey, choose your Liso passkey in the system sheet or the extension's
prompt (**Sign in with Liso Passkey for site?**) and confirm.

In the browser extension, if Liso is locked, **Use Liso as passkey provider** is off, you cancel, or
you have no matching passkey, the request goes to your browser's own passkey handling.

### Limits

- Liso passkeys use the ES256 algorithm. A site that accepts only other algorithms can't save a
  passkey in Liso.
- OS passkey support needs iOS 17, macOS 14 or Android 14 or later.
- Windows, Linux and the web app have no OS passkey provider. Use the browser extension on
  Windows and Linux.
- Passkeys in your vault are included when you move or export your vault (Credential Exchange
  Format export covers logins, passkeys, 2FA and SSH keys).

## Browser extension

On computers, the extension fills logins, cards and identities in Chrome and Firefox, offers to save
new logins, fills 2FA codes and handles website passkeys. See
[Browser Extension](/guide/browser-extension).

## Troubleshooting

- **Liso doesn't appear as an AutoFill option:** turn it on in your system settings (see above).
  Then open Liso, unlock it, and check that **Settings → AutoFill** says
  "Liso AutoFill is active".
- **AutoFill shows no logins or old logins:** open Liso and unlock it, or tap **Sync Now** in
  **Settings → AutoFill**. AutoFill only updates after an unlock.
- **A login doesn't match a site or app:** check the item's **Website**, and add more addresses
  under **More Options → Other Websites**.
- **Logins from some vaults are missing:** Travel Mode is on; only travel-safe vaults are offered.
- **You want to remove Liso's AutoFill data from a device:** **Settings → AutoFill → Clear Cache**,
  or turn Liso off in your system's AutoFill settings.
- **A site won't save its passkey in Liso:** it may require an algorithm Liso doesn't support, or
  your OS is older than iOS 17, macOS 14 or Android 14.

More in [Troubleshooting](/guide/troubleshooting).

## Related

- [Browser Extension](/guide/browser-extension)
- [Desktop Quick Panel](/guide/desktop-quick-panel)
- [Vault and Items](/guide/vault-and-items)
- [Security Settings](/guide/security-settings)
