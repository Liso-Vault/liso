---
title: "Devices and Pairing"
description: "Add a phone, tablet or computer to your Liso account by QR pairing or recovery phrase, review signed-in devices, and revoke a lost one."
---

# Devices and Pairing

<img class="page-art" src="/img/devices.webp" alt="" width="168" height="168" />

Liso has no email or username sign-in. A new device joins your account in one of two ways: by
**pairing** with a device that's already signed in, or by entering your **recovery phrase**. This
page covers both, plus how to see and remove the devices on your account.

::: info Needs a sync server
Devices and pairing work with Liso Cloud or a self-hosted server. A **This Device Only** vault
lives on one device and can't pair ("Restoring and pairing need a sync server").
:::

## Add a device by pairing

Pairing is the fastest and recommended way: no phrase to type. You need the new device and a signed-in device in
front of you.

<PairingDiagram />

### On the new device

1. Open Liso and tap **I already have a vault**.
2. Tap **Pair with Another Device**. Liso shows a QR code: "Scan this code with your signed-in
   device".

On large screens, both options are listed under **I already have a vault** on the welcome screen.

### On the signed-in device

1. Open **Settings → Devices** and tap **Approve New Device**.
2. Confirm with your master password, biometrics (without device-passcode fallback), or a passkey.
3. Scan the QR code on the new device—or on desktop, paste the pairing code in **Enter Pairing Code** (or choose **Use Camera Instead**).
   - **Reverse QR pairing:** if the new device has the better camera (for example pairing a phone from a desktop), tap **Show QR code** on the signed-in device and scan it from the new device instead.
4. Check the device name, platform and approximate location shown ("[name] ([platform]) near
   [location]").
5. Tick **This device is in front of me**.
6. Liso shows a 6-digit code: "Type this code on the new device".

### Back on the new device

1. As soon as the signed-in device scans the QR code, the new device shows "Enter the 6-digit code
   shown on your other device" with the code box selected.
2. Type or paste the code. It's sent at the sixth digit; you don't need to tap **Confirm**.
3. Liso shows **Paired** and opens your vault.

::: danger Never approve a request someone sent you
Only approve a device you are holding. Someone who tricks you into scanning their QR code and
approving it gets a copy of your vault.
:::

### Pairing rules

- You have **3 attempts** at the 6-digit code. After a wrong code, the box empties for the next
  try ("Wrong code. N attempts left.").
- The pairing window lasts **2 minutes**. After that, or after 3 wrong codes, Liso says "Pairing
  ended. Try again." Start again from the new device.
- **Confirm** resends the code after a connection error.
- On phones, tap anywhere outside the code box to close the number pad.

The pairing exchange is end-to-end encrypted with post-quantum keys. The server relays it but
can't read it. See [Security and cryptography](/guide/security-and-crypto).

## Add a device with your recovery phrase

Use this when no other device is signed in, or it isn't nearby.

1. On the new device, tap **I already have a vault** → **Restore with Recovery Phrase**.
2. Enter your 24-word recovery phrase (older 12-word phrases also work).
3. Optional: turn on **Set a New Master Password** to replace your master password while
   restoring.
4. Liso restores your vault.

See [Recovery](/guide/recovery) for more.

## Other ways to add a device

- **Browser extension:** sign in with the recovery phrase, or pair with a signed-in device by QR
  code. See [Browser extension](/guide/browser-extension).
- **`liso` CLI:** `liso login` (recovery phrase) or `liso login --qr` (pairing). On a signed-in
  machine, `liso device approve` approves a new device from the terminal. See
  [CLI reference](/guide/cli-reference).
- **Web app:** sign in at [app.lisovault.com](https://app.lisovault.com) the same way. Clearing
  the site's data or using a private window removes the device. See [Web app](/guide/web-app).

## See your devices

**Settings → Devices** groups devices into **This Device**, **Other Devices**, and **Revoked Devices**.
On **Settings → Liso Cloud**, "N devices signed in" opens the same list.

Tap any device to open its details: model, OS, browser, app version, **First Sign-In** and **Latest
Connection** (approximate location, shortened IP, and ISP), **Enrollment Signature**, **Fingerprint**,
and **Rename** (stored end-to-end encrypted in your vault).

Each row shows the device name (or platform) and a status:

| Status | Meaning |
| --- | --- |
| **Verified** | The device's enrollment is signed by your account's identity key. |
| **Unverified** | Liso couldn't verify the device's enrollment with your identity key. Revoke it if you don't recognize it. |
| **Revoked** | The device was signed out. |

The icon shows the kind of device: phone, computer, browser (web app and extension) or terminal
(CLI).

## Revoke a device

Revoke a device you lost, sold, or no longer use.

1. Open **Settings → Devices** on any signed-in device.
2. Tap **Revoke** next to the device and confirm.

What happens:

- Its live connection ends at once, and every other request within at most 5 minutes.
- It wipes its local data the next time it connects, and shows "This device was signed out from
  another device."
- Your other devices see "A device was removed from your account".

Revoking **This Device** signs it out and deletes its local data.

::: warning If the device was stolen
Revoking ends the device's access to your account, but anyone who already unlocked it may have
seen items. If you think your recovery phrase was exposed too, rotate it in **Settings → Security
→ Rotate Recovery Phrase**. See [Recovery](/guide/recovery#lost-or-stolen-device).
:::

From the terminal: `liso device list` and `liso device revoke`.

## Troubleshooting

| Message | Cause | What to do |
| --- | --- | --- |
| "Pairing ended. Try again." | The 2-minute window expired, or 3 wrong codes. | Start pairing again on the new device. |
| "Wrong code. N attempts left." | Mistyped code. | Type the code shown on the signed-in device. |
| "This is not a Liso pairing code" | The QR code isn't from Liso pairing. | Scan the QR code on the new device's pairing screen. |
| "This pairing code is from an older version of Liso. Update Liso on the new device, then try again." | The new device runs an old version. | Update Liso on the new device. |
| "This server does not support device pairing" | Your self-hosted server doesn't support pairing. | Use the recovery phrase. |
| "Restoring and pairing need a sync server" | The vault is on **This Device Only**. | Local-only vaults can't add devices. |
| "This device was signed out from another device." | The device was revoked. | Set it up again by pairing or with the recovery phrase. |
| "Devices are available when you sync with a server." | **This Device Only** mode. | Move to a sync server first. See [Move to Liso Cloud](/guide/move-to-liso-cloud). |

## Related

- [Recovery](/guide/recovery)
- [Security settings](/guide/security-settings)
- [Getting started](/guide/getting-started)
- [Browser extension](/guide/browser-extension)
- [CLI reference](/guide/cli-reference)
