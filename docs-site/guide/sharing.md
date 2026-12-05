---
title: "Shared Vaults"
description: "Share a Liso vault with family or teammates by Liso ID, choose roles, verify Safety Numbers, and remove members or leave a vault safely."
---

# Shared Vaults

<img class="page-art" src="/img/sharing.webp" alt="" width="168" height="168" />

A shared vault lets several Liso users read and edit the same items. Everything stays end-to-end
encrypted: the vault key is sealed to each member's own keys, so the server stores the vault but
can never read it.

## Before you start

- Sharing needs a sync server: Liso Cloud or a self-hosted server. **This Device Only** vaults
  can't be shared.
- Everyone you invite needs a Liso account on the same server.
- You share a whole vault, not single items. Create a separate vault for what you want to share
  (**Settings → Vaults → New Vault**).

::: info Liso Cloud plans
On **Liso Cloud Free**, each vault you own can have one other person. Premium, Lifetime and
Families allow unlimited people per vault. Joining vaults others share is free on every plan.
See [Plans](/guide/plans).
:::

## Your Liso ID

Liso has no usernames or email addresses. People find each other by **Liso ID**, a short public
identifier of 16 characters in four groups (`XXXX-XXXX-XXXX-XXXX`) derived from your account's
public keys.

- **Phones:** **Settings**, top row.
- **Tablets and desktops:** the page shown when **Settings** opens.

Your Liso ID is not a secret. Share it any way you like. It identifies an account, but it is not
a security check: comparing Safety Numbers is.

## Invite someone

1. Open **Settings → Vaults** and choose the vault.
2. Tap **Invite Member**.
3. Enter the person's **Liso ID**.
4. **Choose a Role** (see below).
5. Liso confirms "Invite sent".

The person sees the invite under **Pending Invites** in their **Settings → Vaults**.

## Accept an invite

1. Open **Settings → Vaults**. Invites appear under **Pending Invites** ("Invite from ...").
2. Open the invite. Liso shows a **Safety Number**.
3. Compare it with the person who invited you, in person or on a call.
4. If it matches, tap **Accept**. If it doesn't, tap **Decline**.

## Roles

| Role | Read items | Add, edit and delete items | Invite, change roles, remove members | Rotate the vault key | Delete the vault |
| --- | --- | --- | --- | --- | --- |
| **Owner** | Yes | Yes | Yes | Yes | Yes |
| **Admin** | Yes | Yes | Yes (not the owner) | Yes | No |
| **Editor** | Yes | Yes | No | No | No |
| **Viewer** | Yes | No | No | No | No |

Each vault has one owner: the person who created it. To change someone's role, open the member's
menu and choose **Change Role**.

## Verify members with Safety Numbers

A **Safety Number** is 40 digits in groups of five, shown on two lines, computed from both
people's identity keys. You and the other person see the same number. If the numbers match,
nobody, including the server, has swapped a key in between.

To compare: open the vault, open a member's menu and choose **Safety Number**. Read the number
aloud in person or on a call. Don't compare over the same channel you're trying to secure.

Each member shows one of three states:

| State | Meaning | What to do |
| --- | --- | --- |
| **Unverified** | The default the first time Liso sees this person's key. | Compare the Safety Number, then tap **Mark as Verified**. |
| **Verified** | You compared the number and marked it. | Nothing. |
| **Safety Number changed** | This person's security key changed, for example after they restored their account. | Contact them directly and compare the new number before you tap **Mark as Verified**. |

::: warning When a Safety Number changes
Liso will not accept new shared vault keys from a person whose Safety Number changed until you
compare the new number and mark it verified. A change is normal after someone restores their
account, but it can also mean something is wrong. Always check with the person directly, in
person or on a call.
:::

### "New key from someone you haven't verified"

If a vault gets a new key from a member you haven't verified yet, Liso shows "A shared vault got
a new key from someone you haven't verified yet." The vault is marked **Unverified key** in the
list. The vault keeps working. Tap **Compare Safety Number**, compare it with that person, and
mark them verified to clear the warning.

## Nicknames

Members are listed by their full Liso ID. To recognize people more easily, open a member's menu
and choose **Set Nickname**. The nickname shows with the Liso ID underneath. Nicknames are only
for you; the other person doesn't see them.

## Remove a member

1. Open the vault and the member's menu.
2. Tap **Remove Member** and confirm.

The person loses access and Liso rotates the vault key, so they can't read anything added later.

::: warning
A removed member may still have copies of items they already saw. Change any passwords you're
worried about.
:::

## Rotate the vault key

Owners and admins can tap **Rotate Vault Key** in the vault. This creates a new key for the vault
and re-encrypts its items. Liso does this for you when you remove a member; do it yourself if you
think a key was exposed.

## Leave a shared vault

1. Open **Settings → Vaults** and choose the vault.
2. Tap **Leave Vault** and confirm.

You lose access to the vault and its items. Owners can't leave; they can delete the vault
instead.

## Delete a shared vault

Only the owner can delete a vault: **Danger Zone → Delete Vault**. This deletes the vault and
every item in it **for all members**, and can't be undone.

Deleting your account also deletes every shared vault you own for everyone in it. Liso warns you
first.

## Family vault

With [Liso Families](/guide/plans), the organizer can tap **Create a family vault** on the Family
page. Liso creates a normal shared vault called "Family" and invites every member as an editor.
Each member accepts it under **Settings → Vaults** after comparing the Safety Number. Removing
someone from the family doesn't remove them from shared vaults; remove them in the vault too.

## From the terminal

`liso vault member list|invite|role|remove` manages members from the CLI. See
[CLI reference](/guide/cli-reference).

## Troubleshooting

- **"Sharing a vault with more people needs Liso Cloud Premium."** You're on Liso Cloud Free and
  the vault already has one other person.
- **"This vault has as many members as the owner's plan allows."** You're an admin inviting into
  someone else's vault. The owner can upgrade to add more.
- **A member shows "Safety Number changed".** Compare the new number with them directly before
  marking them verified.
- **I can't edit items in a shared vault.** Your role is **Viewer**. Ask an owner or admin to
  change it.

## Related

- [Security and cryptography](/guide/security-and-crypto)
- [Emergency access](/guide/emergency-access)
- [Plans](/guide/plans)
- [Vault and items](/guide/vault-and-items)
