---
title: "Browser Extension"
description: "Install the Liso extension for Chrome or Firefox, sign in, and fill logins, cards, identities, 2FA codes and passkeys safely on the sites you use."
---

# Browser Extension

<img class="page-art" src="/img/devices.webp" alt="" width="168" height="168" />

The Liso extension fills logins, cards and identities in Chrome and Firefox, offers to save new
logins, fills 2FA codes, and can act as your passkey provider. It syncs with your vault in
realtime while unlocked.

## Requirements

| Browser | Minimum version |
|---|---|
| Chrome (and other Chromium browsers that install Chrome extensions) | 116 |
| Firefox | 128 |
| Safari | Not available yet |

You need an existing Liso account on Liso Cloud or a self-hosted server. The extension can't
create a vault, and it doesn't work with a This Device Only vault. Create your vault first in the
app; see [Getting Started](/guide/getting-started).

## Install

Get the extension from the links on [lisovault.com](https://lisovault.com). You can also build it
from source; the code and build steps are in
[`apps/extension`](https://github.com/Liso-Vault/liso/tree/main/apps/extension).

After installing, pin Liso to the toolbar so the popup is one click away.

::: info Why does the browser say "access to all websites"?
The extension looks for login forms on every page you open, so the browser shows a broad access
warning. Liso only reads a page to find form fields, and only fills when you ask on a matching site.
:::

## Sign in

Open the Liso popup. Choose your **Sync server**: **Liso Cloud** or **Self-hosted**. For a
self-hosted server, enter the **Server address**; the browser then asks permission for the
extension to reach that server.

Then pick one of two ways in.

### Pair with a device (recommended)

1. In the popup, choose **Pair with a device**. It shows a QR code.
2. On a signed-in Liso app, open **Settings → Devices → Approve New Device** and enter your master
   password.
3. Scan the QR code, check the details, and tick **This device is in front of me**.
4. Type the **6-digit code** shown on your other device into the extension.

Only continue if you started the pairing yourself.

### Use your recovery phrase

1. Choose **Use recovery phrase**.
2. Enter your 12 or 24 recovery words.
3. Optionally set a **New master password**. Leave it empty to keep your current one.

Once signed in, the popup shows your Liso ID and "Post-quantum protection: on".

## Unlock

The extension has its own lock. Unlock it from the popup with any of these:

- **Master password.**
- **Unlock with Passkey**, after you add a passkey in the extension's settings (see below).
- **Unlock with Liso Desktop**, when the desktop bridge is set up (see below).

The extension locks:

- After 15 minutes of inactivity by default (change it in settings).
- When your computer's screen locks or goes to sleep.
- When the browser restarts.

### Unlock with Passkey

1. Unlock the extension and open **Settings** from the popup.
2. Under **Unlock with Passkey**, choose **Add passkey** and enter your master password.
3. Confirm with **Passkey on this device** or **Security key or phone**.

The passkey must support the PRF extension. Passkeys are kept on this browser only, and Liso
still asks for your master password if it hasn't been used on this device for 14 days. This is
separate from passkey unlock in the Liso app; add one in each place where you want it.

### Unlock with Liso Desktop

The extension can also unlock through the browser's native messaging, using the desktop bridge
installed with the `liso` CLI (`liso native-host install`). The first time, the browser asks you to
allow the extension to talk to native apps. If it can't connect, the popup says "Liso Desktop is
not available. Make sure the desktop app is installed and running." Your master password always
works instead.

## Fill logins

You can fill in four ways:

- **Inline menu.** Click or tap into a login field and pick an item from the Liso menu that
  appears. It lists **Logins**, **Cards**, **Identities** and **Suggestions**.
- **Keyboard shortcut.** Press **Ctrl+Shift+L** (**Cmd+Shift+L** on Mac) to fill the login for the
  current site.
- **Right-click menu.** **Fill login with Liso**, **Generate password and fill**, or
  **Lock Liso**.
- **Popup.** The **This site** tab lists logins for the page you're on. Choose **Fill**, or copy
  the **User**, **Password** or **Code**.

The popup also has **All items** to search your whole vault and **Generator** for new passwords,
which uses your generator settings from Liso.

### Where Liso fills, and where it refuses

Liso decides every fill itself, from the address the browser reports. It fills only on the
matching website: the same registrable domain, using the full Public Suffix List. So
`a.duckdns.org` and `b.duckdns.org` count as different sites. IP addresses and local names need
the exact host and port.

It refuses to fill:

- While the vault is locked.
- On pages that aren't http or https.
- Into forms embedded from another site (cross-origin frames).
- Into hidden or covered fields.
- With an item whose website doesn't match the page.

It asks first:

- On plain-http pages: "This page is not secure (http)…"
- On addresses with look-alike characters, which may be phishing.
- Before using a **suggestion** from a related site. Confirming adds the site to the item.

The inline menu opens only after you really click, tap or type in a field, not when a page moves
focus by script. A click on the menu counts only after it has been visible and uncovered for a
moment. If a click does nothing right after the menu appears, click again.

A login's **Website** field is the address the extension fills on. Add more addresses under
**More Options → Other Websites** in the app's editor.

### Cards and identities

The first time you use a card or identity on a site, Liso asks: **Use "item" on site?** Choose
**Use here** only if this is the site you meant to pay or sign up on. Liso then adds the site to
the item. A card's security code is never filled into an embedded frame.

## Save and update logins

When you sign in or sign up with a password Liso doesn't know, a bar asks
**Save this login for site?**. When you change a password, it asks
**Update the password for "item"?**.

Choose **Save** or **Update**, **Not now**, or **Never for this site**. Manage the never list in
settings under **Never offer to save on**, and empty it with **Clear list**.

## 2FA codes

After filling a login that has a 2FA code, Liso copies the one-time code to your clipboard so you
can paste it on the next screen. Turn this off with
**Copy the one-time code after filling a login**. You can also copy a code from the popup with
**Code**.

On Liso Cloud Free, 2FA codes are Premium. The extension shows
"Premium: upgrade in the Liso app to see codes". See [Plans](/guide/plans).

## Passkeys on websites

With **Use Liso as passkey provider** on (the default), Liso handles passkey requests on websites:

- **Create a passkey:** when a site offers to create one, Liso asks
  **Save new Liso Passkey for site?** and stores it in your vault.
- **Sign in with a passkey:** Liso asks **Sign in with Liso Passkey for site?**.

If Liso is locked, the setting is off, you cancel, or you have no matching passkey, the request goes
to your browser's own passkey handling as usual. Passkeys stored in your vault sync to your other
devices; see [Autofill and Passkeys](/guide/autofill-and-passkeys).

## Settings

Open the popup and choose **Settings**.

| Section | Setting | Default |
|---|---|---|
| Security | **Lock after inactivity**: 1, 5, 15, 30, 60 or 240 minutes, or **When the browser closes** | 15 minutes |
| Security | **Clear copied secrets after**: 15, 30 or 60 seconds, or **Never** | 30 seconds |
| Autofill | **Show suggestions in login fields** (the inline menu) | On |
| Autofill | **Offer to save and update logins** | On |
| Autofill | **Copy the one-time code after filling a login** | On |
| Autofill | **Use Liso as passkey provider** | On |
| Autofill | **Never offer to save on** (list of sites) | Empty |
| Appearance | **Theme**: System, Light or Dark | System |
| Unlock with Passkey | Add or remove passkeys for this browser | None |
| Account | **Have a Code?** (redeem a gift code), **Sign out of this browser** | |
| Support | **Options → Support** (help links and version info) | |

**Sign out of this browser** removes the encrypted vault copy and this browser's device key. Your
account and other devices aren't affected. To switch to another server, sign out first.

## Sync

While unlocked and active, the extension keeps a live connection and the popup shows
**Live sync on**. Otherwise it catches up every minute (**Syncing every minute**) and whenever you
open the popup.

If your account moved to Liso Cloud from another device, the popup shows
**Your vault moved to Liso Cloud** with **Switch this browser**. See
[Move to Liso Cloud](/guide/move-to-liso-cloud).

## Permissions

| Permission | Why Liso needs it |
|---|---|
| Storage | Settings, and while unlocked the session key, pending saves and clipboard state |
| Alarms | Catch-up sync every minute, auto-lock, clipboard clearing |
| Idle | Locks the vault when your computer locks or sleeps |
| Active tab | Fills the current tab from the popup, shortcut or right-click menu |
| Context menus | The right-click menu entries |
| Clipboard write | Copying, and clearing what Liso copied |
| Offscreen (Chrome only) | Clipboard writes from the background |
| Access to `api.lisovault.com` | Liso Cloud |
| Optional: access to your server | Asked only when you enter a self-hosted server address |
| Optional: native messaging | Asked only when you use **Unlock with Liso Desktop** |

The extension can't read your clipboard. That's why the auto-clear may also clear something you
copied in another app after Liso's copy.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Nothing fills | Locked, the item's website doesn't match, or the field is hidden or in an embedded frame | Unlock. Check the item's **Website**. Fill from the popup and confirm the site if asked. |
| "This item is not for this site." | The page's domain doesn't match the item | Add the address under **Other Websites**, or use a suggestion and confirm it |
| "Liso does not fill forms embedded from another site." | The form is in a cross-origin frame | Copy and paste from the popup |
| "This form has hidden fields. Liso did not fill it." | Fields are invisible or covered | Expected protection. Copy and paste if you trust the site. |
| Asked "Use … on site?" for a card or identity | The item was never used on this site | Confirm only if it's the site you meant |
| "Liso needs permission to reach this server." | Permission for the self-hosted server was denied | Sign in again and allow access when asked |
| "Cannot reach the server. Check your connection." | Offline or server down | Reconnect; for self-hosted, check the server |
| "This browser was removed from your account." | The browser was revoked from another device | Sign in again |
| "Liso Desktop is not available." | The desktop bridge isn't installed or running | Use your master password or passkey |
| "This passkey can't unlock Liso." | The passkey doesn't support PRF | Try another passkey or a security key |
| "Could not switch this browser…" after a move | Network, or the new server refused this device | Retry, or **Set up again** and sign in with your recovery phrase |
| Something you copied elsewhere vanished | The auto-clear can't check the clipboard | Set **Clear copied secrets after** to a longer time or **Never** |

More in [Troubleshooting](/guide/troubleshooting).

## Related

- [Autofill and Passkeys](/guide/autofill-and-passkeys)
- [Authenticator](/guide/authenticator)
- [Desktop Quick Panel](/guide/desktop-quick-panel)
- [Devices](/guide/devices)
- [Security and Cryptography](/guide/security-and-crypto)
