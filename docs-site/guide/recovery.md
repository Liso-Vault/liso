---
title: "Recovery"
description: "Keep your Liso recovery phrase and Emergency Kit safe, restore your vault on a new device, and recover from a forgotten password or a lost device."
---

# Recovery

Liso is zero-knowledge: the Liso team can't see your vault and can't reset anything. Your
**recovery phrase** is what gets you back in. This page explains how to keep it safe and what to do
when something goes wrong.

## Recovery phrase and master password

| | Recovery phrase | Master password |
| --- | --- | --- |
| What it is | 24 words shown once when you create the vault | A password you choose |
| Unlocks a device that's already set up | No | Yes |
| Restores the vault on a new device | Yes | No |
| Gets you back in if you forget the master password | Yes | No |
| Can Liso reset or recover it? | **No** | **No** |

Older 12-word phrases still work for recovery.

::: danger Liso can't recover your phrase
The Liso team cannot recover, reset or look up your recovery phrase, and cannot open a vault
without it. If you lose the phrase and can't unlock any device, nobody can recover the vault.
:::

## The Emergency Kit

The **Liso Emergency Kit** is a PDF with your recovery phrase, your Liso ID, your sync server and
the date. It's the recommended way to keep your phrase.

> Your recovery phrase restores your vault if you forget your master password or lose your
> devices. ... Liso cannot recover your account without this phrase. Keep it offline and private.

### Save it when you create your vault (or right after fast-start)

When you set up with a master password, Liso shows the 24 words, asks you to confirm some of them,
then offers the Emergency Kit with **Print** or **Save PDF**. If you used one-tap fast-start
(passwordless onboarding on iPhone, iPad, Android, or Mac), open the **Back up your recovery
phrase** prompt in the app to view and confirm your 24 words and save the Emergency Kit. In the web
app, use **Save PDF**, then print the PDF from your browser.

### Make a new Emergency Kit later

Liso never stores your phrase in readable form, so it can't show it to you again. Instead, it
checks the phrase you wrote down and builds a new kit from it.

1. Open **Settings → Security → Emergency Kit & Recovery Phrase**.
2. Enter your master password.
3. Type your recovery phrase.
4. If it matches, Liso saves `Liso-Emergency-Kit.pdf`. If not, it says "That recovery phrase does
   not match this account."

This is also a good way to check that your written copy is correct.

### Keep it safe

- Print it, or write the words down on paper, in order.
- Store it somewhere offline and private: a safe, a locked drawer, or with someone you trust.
- Don't keep it in a photo, cloud note, email or chat.
- Anyone with your recovery phrase can open your vault. Never type it into a website, and never
  share it with anyone claiming to be support. Liso support will never ask for it.

::: tip Liso closed before you confirmed your phrase?
If Liso closed during setup before you confirmed the phrase, the vault screen shows **Make a new
recovery phrase**. The first phrase was never confirmed and can't be shown again, so tap the
banner and write down the new one.
:::

## Restore your vault on a new device

You have two options. Both need a sync server (Liso Cloud or self-hosted).

- **Pair with another device:** if a signed-in device is nearby. No phrase needed. See
  [Devices and pairing](/guide/devices#add-a-device-by-pairing).
- **Restore with your recovery phrase:**
  1. Open Liso and tap **I already have a vault** → **Restore with Recovery Phrase**.
  2. Enter the words in order.
  3. Optional: **Set a New Master Password** to replace your master password while restoring.

Your synced items, folders, vaults and files come back.

## Forgot your master password

1. On the unlock screen, tap **Forgot Password?**
2. Liso signs out of this device.
3. Restore with your recovery phrase and set a new master password.

::: danger This Device Only vaults
A **This Device Only** vault exists only on that device. Without the master password, signing
out **deletes it**. Restoring needs an exported backup or a synced account. Liso warns you before
signing out. If you can't unlock it, don't sign out until you've checked for a backup.
:::

## Lost your recovery phrase

**If any device still unlocks:**

1. Open **Settings → Security → Rotate Recovery Phrase**.
2. Enter your master password.
3. Write down the new phrase and save a new Emergency Kit.

The old phrase stops working. While the new phrase is on screen, auto-lock waits, so you can't
lose it to a lock.

**If no device unlocks and the phrase is lost,** the vault can't be recovered by anyone,
including the Liso team.

## Rotate your recovery phrase

Rotate the phrase if someone may have seen it, or you lost your written copy.

1. Open **Settings → Security → Rotate Recovery Phrase** ("Make a new phrase if the old one was
   exposed").
2. Enter your current master password. Biometrics, PIN and passkey are not enough here.
3. Wait for "Making a new recovery phrase…" to finish.
4. Write down the **New Recovery Phrase**, save the Emergency Kit, and confirm.

Afterwards, quick unlock (PIN, passkeys, biometrics, screen lock) is turned off on that device.
Set it up again in [Security settings](/guide/security-settings).

## Lost or stolen device

1. On another signed-in device, open **Settings → Devices**.
2. Tap **Revoke** next to the lost device.

Its live connection ends at once, every other request within at most 5 minutes, and it wipes its
data the next time it connects. If the recovery phrase may also be exposed (for example, the
Emergency Kit was with the device), [rotate it](#rotate-your-recovery-phrase).

If the lost device was your only device, restore on a new one with your recovery phrase, then
revoke the old one.

## Backups

Your recovery phrase restores everything that syncs. A backup file is a second line of defense,
and the only one for **This Device Only** vaults.

- **Make one:** **Settings → Export Vault** → **Encrypted Backup (.liso)**. It's protected with a
  passphrase you choose. Keep the passphrase as safe as the file.
- **Restore one:** **Settings → Import Items** → **Restore a Backup**, then pick the `.liso` file.

See [Migration](/guide/migration) for other export formats.

## Undo smaller mistakes

- **Deleted an item:** it's in **Settings → Trash** for 30 days. See
  [Vault and items](/guide/vault-and-items#trash).
- **Overwrote an item:** open **Version History** in the item menu (synced accounts) and restore
  an earlier version.
- **Changed a password and need the old one:** check the item's **Password History**.

## What Liso can and can't recover

| Situation | Can you recover? |
| --- | --- |
| Forgot master password, have recovery phrase | Yes: **Forgot Password?** and restore |
| Lost all devices, have recovery phrase (synced account) | Yes: restore on a new device |
| Lost recovery phrase, one device still unlocks | Yes: rotate the phrase |
| Lost recovery phrase and can't unlock any device | **No** |
| **This Device Only**, device lost or reset, no backup | **No** |
| **This Device Only**, have an encrypted `.liso` backup and its passphrase | Yes: restore the backup |
| Deleted an item in the last 30 days | Yes: Trash |
| Encrypted backup, lost the backup passphrase | **No** |

Can the Liso team help? They can answer questions, but they can never reset a password, recover a
phrase, or read a vault. That's what zero-knowledge means.

## Troubleshooting

| Message | Cause | What to do |
| --- | --- | --- |
| "Invalid Seed Phrase" | A typo, wrong word order, or a Liso v1 phrase | Check each word and its order. |
| "That recovery phrase does not match this account." | The phrase belongs to another account, or a word is wrong | Check the words against your Emergency Kit. |
| "No Liso Vault Found for This Phrase" | You entered a Liso v1 phrase | See [Migrate from Liso v1](/guide/migrate-from-v1). |
| "Restoring and pairing need a sync server" | The vault was on **This Device Only** | Restore from a `.liso` backup instead. |

## Related

- [Security settings](/guide/security-settings)
- [Devices and pairing](/guide/devices)
- [Emergency access](/guide/emergency-access)
- [Security and cryptography](/guide/security-and-crypto)
- [Migrate from Liso v1](/guide/migrate-from-v1)
