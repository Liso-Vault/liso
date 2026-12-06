---
title: "Security Settings"
description: "Configure how Liso unlocks and locks: master password, biometrics, device passcode, PIN, passkey unlock, auto-lock, clipboard clearing and Travel Mode."
---

# Security Settings

**Settings → Security** controls how Liso unlocks on each device, when it locks again, and how it
protects what you copy. Most settings apply to the device you change them on.

## Unlock methods at a glance

Your **master password** always works. The other methods are **quick unlock** options you turn
on per device.

| Method | iOS | Android | macOS | Windows | Linux | Web |
| --- | --- | --- | --- | --- | --- | --- |
| Master password | Yes | Yes | Yes | Yes | Yes | Yes |
| Biometrics (Face ID, Touch ID, fingerprint) | Yes | Yes | Yes | No | No | No |
| Device passcode / screen lock | Yes | Yes | Yes | No | No | No |
| PIN | Yes | Yes | Yes | Yes | Yes | No |
| Passkey | iOS 18+ | Yes | macOS 15+ | Yes | No | Yes |

On the unlock screen, Liso tries them in this order: biometrics or screen lock (asked
automatically), then **Unlock with Passkey**, then the PIN, then the master password.
**Use Master Password** is always there.

::: info The master password every 14 days
Even with PIN, passkey or screen lock on, Liso asks for your master password once every 14 days
("For your security, enter your master password. It's needed once every 14 days."). This keeps
you from forgetting it. Biometric-only unlock is not affected. The check uses the device clock.
:::

## Biometrics

**Unlock with Biometrics** uses Face ID, Touch ID or your fingerprint (iOS, Android, macOS).

1. Open **Settings → Security**.
2. Turn on **Unlock with Biometrics**.
3. Enter your master password to confirm.

If biometrics stop working ("Biometric unlock failed. Enter your master password."), unlock with
your password and turn biometrics on again. This happens when you change the fingerprints or face
enrolled on the device.

## Device passcode

**Allow Device Passcode** also unlocks Liso with the device passcode, PIN or pattern, not only
biometrics (iOS, Android, macOS, when the device has a passcode). On a device with a passcode but
no biometrics, it appears on its own, and the unlock button reads **Unlock with Screen Lock**.

## Windows Hello

**Unlock with Windows Hello** unlocks Liso on Windows with your face, fingerprint or Windows Hello
PIN. It needs Windows Hello set up (Windows Settings → Accounts → Sign-in options) and a TPM
security chip, which every Windows 11 PC has.

1. Open **Settings → Security**.
2. Turn on **Unlock with Windows Hello**.
3. Enter your master password, then confirm Windows Hello twice: once to create a key in the TPM
   chip, once to use it.

The key never leaves the chip, and Windows uses it only after a Windows Hello check. Windows Hello
always accepts its PIN as well as your face or fingerprint, so Liso still asks for your master
password every 14 days. If you reset Windows Hello, unlock with your master password and turn it
on again.

## PIN

**Unlock with PIN** sets a PIN for this device only (not on the web).

1. Turn on **Unlock with PIN**.
2. Enter a **New PIN** and confirm it.

Rules:

- 4 to 12 digits on every platform. On Windows and Linux the PIN is protected by the system
  keychain, not secure hardware, so a longer PIN is safer there.
- Too-simple PINs such as `1234` or `1111` are refused.
- After **5 wrong PINs**, PIN unlock turns off and Liso asks for the master password. You can set
  a new PIN afterwards.
- The PIN never syncs. Each device has its own. Use **Change PIN** to change it.

## Passkey unlock

**Unlock with Passkey** unlocks Liso with a passkey instead of typing your master password. It
works in the web app, on iOS 18+, macOS 15+, Android and Windows, and shows only where the device
supports passkeys.

### Add a passkey

1. Open **Settings → Security** and tap **Add Passkey**.
2. Enter your master password.
3. Complete the system passkey prompt: Face ID, Touch ID, fingerprint, Windows Hello, a phone, or
   a security key.

The list shows each passkey added on this device ("Added [date]"). You can add several, and
**Rename Passkey** or **Remove Passkey** any of them. Removing one only stops it unlocking Liso;
it stays in your password manager.

### Which passkeys work

Liso needs the passkey's **PRF** extension to derive an unlock key. Use a passkey saved in your
device's password manager (iCloud Keychain, Google Password Manager, Windows Hello) or a security
key that supports PRF / `hmac-secret`. Otherwise Liso says "This passkey can't unlock Liso" and
saves nothing.

::: warning Passkeys don't replace your recovery phrase
Passkey unlock works only on the device where you added it. The passkey itself may sync in your
password manager, but each device must add it in Liso. A passkey can't sign in on a new device;
use pairing or your recovery phrase.
:::

On the web, passkey unlock needs a browser with WebAuthn PRF (current Chrome, Edge, Safari 18+,
or Firefox with PRF support). The web app on lisovault.com and the native apps share passkeys. A
self-hosted web app uses its own host name, so its passkeys are separate. The browser extension
has its own **Unlock with Passkey**; see [Browser extension](/guide/browser-extension).

## Auto-lock

**Auto-lock** locks the vault after a period without activity: **1 min**, **5 min** (default),
**15 min**, **1 hour** or **Never**. A new setting applies right away. Taps, keys, scrolling and
typing (including on a phone's on-screen keyboard) count as activity.

**Lock When the App Is in the Background** locks Liso as soon as you switch away.

Liso doesn't lock while a sheet it opened is on screen (a file picker, save or print dialog, a
biometric or passkey prompt, a store purchase sheet), and time spent there doesn't count toward
auto-lock.

To lock right away: the lock button at the top right on tablets and desktops, or **Settings →
Lock Vault** on phones.

## Clipboard

**Clear Clipboard After** removes copied secrets after **15 seconds**, **30 seconds** (default),
**60 seconds** or **Never**. Copied secrets are also cleared when the vault locks.

| Platform | Behavior |
| --- | --- |
| Android | Hidden from the clipboard preview (Android 13+) and cleared even while Liso is in the background. |
| iOS | Not shared to your other devices (no Universal Clipboard), and removed by iOS at the set time, even in the background. |
| macOS | Marked concealed so clipboard managers skip it. Cleared only if the clipboard still holds Liso's copy. |
| Windows, Linux | Cleared only while Liso is running and the clipboard still holds the copy. |
| Web | Cleared only while the tab is open. |

::: details Android: something I copied in another app vanished
Android 10 and later block apps from reading the clipboard in the background. If Liso's timer
fires while it's in the background, it can't check what's there and may clear something you
copied in another app afterwards. If that's a problem, set **Clear Clipboard After** to **Never**.
:::

## Block Screenshots

On Android, **Block Screenshots** hides Liso in screenshots, screen recordings and the app
switcher.

## Travel Mode

**Travel Mode** hides every vault that isn't marked safe for travel, across the app, AutoFill,
the `liso` CLI and AI agents. Use it when crossing a border or lending a device.

1. Open **Settings → Security → Travel-Safe Vaults** and pick the vaults that stay visible.
2. Turn on **Travel Mode**.

Turning Travel Mode off asks you to authenticate ("Authenticate to turn off Travel Mode").

## Master password

### Change your master password

1. Open **Settings → Security → Change Password**.
2. Enter your current master password. Biometrics, PIN and passkey are not enough here.
3. Enter the **New Master Password** and confirm it.
4. Wait for "Changing your master password…" to finish.

Your other devices pick up the new password when they sync. If you forgot the current password,
use **Forgot Password?** on the unlock screen with your recovery phrase instead. See
[Recovery](/guide/recovery#forgot-your-master-password).

::: warning Quick unlock turns off
Changing the master password or rotating the recovery phrase turns quick unlock off on that
device: PIN, passkeys, biometrics and screen lock are removed, and Liso says "Quick unlock was
turned off. Set it up again in Security." Signing out, **Forgot Password?**, device revocation
and deleting the account also remove them.
:::

## Recovery phrase

These rows are covered in detail on the [Recovery](/guide/recovery) page:

- **Emergency Kit & Recovery Phrase:** check your written phrase and save a new Emergency Kit
  PDF.
- **Rotate Recovery Phrase:** make a new phrase if the old one was exposed.

## Post-quantum protection

**Post-quantum protection: On** confirms that sharing, emergency access and device pairing use
X-Wing (ML-KEM-768 + X25519), and signatures use Ed25519 + ML-DSA-65. There is nothing to
configure. See [Security and cryptography](/guide/security-and-crypto).

## Desktop settings

On macOS, Windows and Linux, **Settings → Security → Desktop** adds menu bar / system tray, open
at login, the quick panel shortcut, and an optional Touch ID or Windows Hello check before the
quick panel copies a password. See [Desktop quick panel](/guide/desktop-quick-panel).

## Master password re-check & Agent Approvals

- **Ask for master password every** (7, 14, or 30 days): controls how often Liso asks for your master
  password when using quick unlock (default: 14 days). Passwordless accounts (created via fast-start
  without a master password) can add a master password anytime from **Settings → Security**.
- **Agent Approvals** (**Settings → Security → Agent Approvals**): enable **Approve agent requests on
  this device** so AI agent requests from `liso mcp` can be approved on this phone, tablet, or desktop.
  See [MCP server](/guide/mcp-server#remote-approvals-and-notifications).

## Actions that require extra verification

Sensitive actions prompt for verification even when the vault is already unlocked:

- **Accepts master password, biometrics (no device-passcode fallback), or passkey:** turning on
  biometric unlock, adding a passkey, approving a new device.
- **Requires master password** (when set): changing the master password, rotating the recovery
  phrase, saving a new Emergency Kit.

## Troubleshooting

- **"Incorrect Master Password".** Try your newest password; it may have changed on another
  device. If you forgot it, see [Recovery](/guide/recovery#forgot-your-master-password).
- **"Too many wrong PINs. PIN unlock was turned off."** Unlock with your master password, then set
  a new PIN.
- **"That passkey isn't set up to unlock Liso on this device."** Passkeys work only on the device
  where you added them. Use your master password, then add the passkey on this device.
- **Biometrics disappeared after changing my password.** Expected: quick unlock turns off. Set it
  up again in **Settings → Security**.
- **No passkey option on Linux.** Linux has no platform authenticator, so passkey unlock isn't
  available there.

## Related

- [Recovery](/guide/recovery)
- [Devices and pairing](/guide/devices)
- [Desktop quick panel](/guide/desktop-quick-panel)
- [Security and cryptography](/guide/security-and-crypto)
