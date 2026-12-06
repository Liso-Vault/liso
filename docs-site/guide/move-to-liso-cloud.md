---
title: "Move to Liso Cloud"
description: "Move your Liso account from This Device Only or a self-hosted server to Liso Cloud. You keep your recovery phrase, master password, Liso ID and items, and your other devices follow."
---

# Move to Liso Cloud

You can move your Liso account to Liso Cloud from inside the app. You keep your recovery phrase,
master password, Liso ID, Safety Numbers, items, folders, vaults and files. Your vault is still
end-to-end encrypted: it is encrypted on your device before it leaves, and Liso Cloud can't read
it.

This needs Liso 2.2 or later.

## Who it's for

- **This Device Only.** Your vault lives on one device. After the move it syncs to all your
  devices through Liso Cloud.
- **Self-hosted.** Your vault syncs through your own server. After the move it syncs through
  Liso Cloud, and your server can keep running for anyone else who uses it.

If you already use Liso Cloud, there is nothing to move.

## What moves and what doesn't

| Thing | What happens |
| --- | --- |
| Items, folders, templates, Trash, passkeys, SSH keys, 2FA secrets, custom fields | Move. Encrypted again on your device. |
| Vault settings (email aliases, Travel Mode settings, safe vaults) | Move. |
| Files | Move, as long as they fit Liso Cloud's limits. Files that aren't on this device are downloaded from your server first, so it must be reachable. |
| Vaults you own | Move, with the same IDs where possible. |
| Recovery phrase, master password, Liso ID, Safety Numbers | Stay the same. |
| Face ID, Touch ID, fingerprint, device passcode or PIN unlock on this device | Stay the same. |
| Passkey unlock set up on a self-hosted web address | Set it up again on Liso Cloud. |
| Your other devices | Follow with one tap (Liso 2.2 or later, and the browser extension via **Switch this browser**). Older apps need setting up again. |
| Item history | Doesn't move. It stays on your old server until you remove the old copy. |
| Vaults someone shared with you | You can keep a copy. The copy becomes a vault you own on Liso Cloud. |
| Members of your shared vaults | Don't move. Invite them again once they are on Liso Cloud. Their Safety Numbers don't change. |
| Emergency contacts | Don't move. Add them again on Liso Cloud. |
| Liso Send links | Don't move. They keep working until you remove the old copy. |
| Pending vault invites and registration invites | Don't move. |

New Liso Cloud accounts start with a free Premium trial. After the trial, Liso Cloud Free limits
apply. Your data stays either way, and you can choose Premium after the move.

## Before you start

- **Your recovery phrase.** Liso Cloud checks that you still have it. The phrase never leaves your
  device. If you can't find it, you can make a new one during the move. The old phrase then stops
  working, so save the new one.
- **Your master password.** Liso asks for it before the move starts.
- **Travel Mode must be off.** Liso asks you to turn it off if it's on.
- **Self-hosted:** your server should be reachable, so Liso can send your latest changes and
  download files that aren't on this device.
- A Wi-Fi connection helps if you have many files.

## Move your account

1. Open **Settings → Account** and tap **Move to Liso Cloud**.
2. Read what stays the same and what changes, then let Liso check your vault.
3. Make any choices Liso asks for, such as which shared vaults to keep a copy of, or files over
   the limits.
4. Enter your recovery phrase.
5. Review the summary and tap **Move my vault**. Enter your master password.
6. Wait while Liso copies your vault. Liso checks every item on Liso Cloud against your device
   before it switches. If anything doesn't match, it copies it again.
7. When it's done, save your new Emergency Kit. The server changed, but your phrase didn't.

Nothing changes on your device until Liso Cloud holds a checked copy. If the move fails or you
cancel it, your account stays as it was, and the copy on Liso Cloud is deleted.

## Your other devices

After a move from a self-hosted server, your other devices show **Your vault moved to Liso
Cloud**. Tap **Switch this device**. Unlock first if the device is locked. You don't need your
recovery phrase or a pairing code.

The device checks that the move was signed by your account's keys before it switches. Changes it
made that never reached your old server are carried over.

After a move from This Device Only, add your other devices by pairing them as usual.

## Remove the old copy

Your data stays on your old server until you remove it. When all your devices have switched,
remove it from **Settings → Account**:

- Your vaults, item history and Send links on the old server are deleted.
- Devices that haven't switched are signed out there. Once the server knows about the move, they
  can still find where the account went.
- If you own a shared vault that other people still use there, choose **Delete for everyone**, or
  keep your old account for now.

If you run the server yourself, it keeps running for anyone else using it. To shut it down,
delete the Worker in Cloudflare (or stop your Docker/Helm deployment). See [Self-Hosting](/guide/self-hosting).

From the command line, `liso account move`, `liso account follow`, `liso account move-status`, and
`liso account remove-old-copy` run the same workflow.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| "This recovery phrase doesn't belong to the account" | Check the words and their order. If you can't find the phrase, make a new one in the flow. |
| "Turn off Travel Mode" | Turn off Travel Mode in Settings, then try again. |
| "This account's ID is taken on Liso Cloud" | Another account uses your account ID on Liso Cloud. The move can't continue. Contact support. |
| The move stopped because of a plan limit | Leave large files or extra vaults behind, or try again later if it was a daily limit. |
| "The copy didn't match" | Check your connection and try again. Nothing changed on your device. |
| Your self-hosted server can't be reached | Try again when it's back. You can move without it, but files that aren't on this device, and changes from other devices since the last sync, won't move. |
| Another device doesn't show the prompt | Update it to Liso 2.2 or later, open it and let it sync (in the browser extension, click **Switch this browser**). Older apps need setting up again: sign in with your recovery phrase. |
| You closed the app during the move | Open it again. The move continues from where it stopped. |

## How it works

Your device copies the account to Liso Cloud with the same account ID and keys. It encrypts every
record again under new vault keys and copies file contents as they are, still encrypted. On a
self-hosted server, Liso then writes an encrypted note in your vault saying where the account
went. If the server runs Liso server 0.2.0 or later, Liso also sends it a notice signed by your
account's keys. The server then refuses new changes to the old copy and keeps the notice for a
year, even after you remove the old copy. Details: crypto spec §15.10.
