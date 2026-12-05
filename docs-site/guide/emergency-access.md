---
title: "Emergency Access"
description: "Name up to five trusted contacts who can view and export your Liso vaults after a wait you choose, unless you reject the request first."
---

# Emergency Access

Emergency access lets people you trust read and export your vaults if something happens to you.
They ask for access, and it opens only after a wait you choose. You can reject the request at any
time before then.

## How it works

- **View only.** A trusted contact can read and export the vaults you **own** (your personal
  vaults and shared vaults you own). They can never change, delete or add anything, take over
  your account, or reset your master password.
- **Items only.** Encrypted files and attachments are not included.
- **Up to 5 trusted contacts**, each with a Liso account on the same server as you.
- **You choose the wait**: 1 to 30 days (default 7). Access opens only if you don't reject the
  request during the wait.
- **End-to-end encrypted.** Your vault keys are sealed to the contact only after you both compare
  Safety Numbers. The server never sees your vaults.

## Requirements

| Where you sync | Add trusted contacts | Be someone's trusted contact |
| --- | --- | --- |
| Liso Cloud Free | No | Yes |
| Liso Cloud Premium, Lifetime, Families, trial | Yes | Yes |
| Self-hosted server | Yes | Yes |
| This Device Only | Not available | Not available |

Contacts you added before a downgrade to Free keep working. See [Plans](/guide/plans).

## Open Emergency Access

- **Phones:** **Settings → Account → Emergency Access**.
- **Tablets and desktops:** **Account → Emergency Access**.

The page has two lists: **Trusted Contacts** (people you named) and **Granted to Me** (people who
named you).

## Set up a trusted contact

The setup has three steps, split between you and your contact.

### 1. You invite them

1. Tap **Add Trusted Contact**.
2. Enter their **Liso ID**.
3. Choose a **Wait Period** (1 to 30 days).
4. Liso says "Invite sent. Your contact needs to accept it." Their card shows **Invite sent**.

### 2. They accept

1. Your contact opens **Emergency Access → Granted to Me**. Your invite shows "Wants you as a
   trusted contact".
2. They compare the **Safety Number** with you, in person or on a call.
3. If it matches, they tap **Accept**.

### 3. You confirm them

1. Their card now shows **Accepted, confirm them**.
2. Compare the Safety Number with them again from your side.
3. Tap **Confirm Contact**. The card shows **Confirmed**.

Only now are your vault keys sealed to the contact. They still can't read anything until they ask
and the wait ends.

::: tip Compare in person or on a call
A matching Safety Number proves the server didn't swap anyone's keys. Don't compare it over the
same app or channel you're trying to protect.
:::

## When there's an emergency

### Your contact asks for access

1. Your contact opens **Granted to Me** and taps **Request Access** on your card.
2. Their card shows "Access opens [date] unless they reject it".

### You get a banner

You see a red banner on the vault list and on Account:

> A trusted contact asked for emergency access. It opens [date] unless you reject it.

You can then:

- **Reject Request:** your contact loses access. They stay a trusted contact and can ask again
  later.
- **Approve Now:** your contact can read and export your vaults right away, without waiting.
- Do nothing: access opens when the wait ends.

::: warning No email or push notification
Liso tells you about a request only with the in-app banner and the Emergency Access list. If you
rarely open Liso, choose a longer wait period.
:::

### After the wait

When the wait ends without a rejection, your contact's card shows **Can view vaults**. They tap
**View Vaults** to read your vaults ("Viewing [Liso ID]'s vaults. Read only."). They can also
export an encrypted `.liso` backup of them. Nothing is saved to their own vault unless they export
it.

## Manage your contacts

On your **Trusted Contacts** list, each contact's card and menu offer:

| Action | What it does |
| --- | --- |
| **Stop Access** | On the card, once access is open: ends it. They stay a trusted contact. |
| **Change Wait Period** | Sets a new wait for future requests. |
| **Safety Number** | Shows the number to compare, with **Mark as Verified**. |
| **Set Nickname** | Shows a name you choose next to their Liso ID. |
| **Remove Contact** | They lose emergency access right away. |

### After a contact has viewed your vaults

If you remove a contact who already viewed your vaults, Liso offers **Change Keys**. This changes
the keys of every vault you own so old copies of the keys stop working.

::: danger Items they saw can't be taken back
Changing keys protects what you add later. Items your contact already saw or exported can't be
taken back. Change any important passwords too.
:::

## New vaults are added automatically

Vaults you create later, and new keys after a rotation, are added for confirmed contacts
automatically the next time your app loads the vault list or Emergency Access page while online.

## Stop being someone's contact

On **Granted to Me**, open their card and tap **Remove Myself**. You'll no longer be their trusted
contact.

## Safety Number changes

If either side's Safety Number changes (for example after one of you restores an account), the
vaults can't be opened until you compare the new number and mark it verified again.

## Troubleshooting

- **"Emergency access needs a sync server."** Your vault is on **This Device Only**. Emergency
  access needs Liso Cloud or a self-hosted server.
- **"Emergency access is part of Liso Cloud Premium."** Adding trusted contacts needs a paid plan
  on Liso Cloud. Accepting an invite works on Free.
- **My contact doesn't see the invite.** They need a Liso account on the same server, and must
  open **Emergency Access → Granted to Me**. Use **Refresh**.
- **"These vaults aren't available."** The Safety Number of either side changed, or access was
  stopped. Compare Safety Numbers again.
- **"N records couldn't be read."** Some records in the vault couldn't be decrypted for the
  contact. The rest can still be read.

## Related

- [Shared vaults](/guide/sharing)
- [Recovery](/guide/recovery)
- [Security and cryptography](/guide/security-and-crypto)
- [Plans](/guide/plans)
