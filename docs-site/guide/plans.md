---
title: "Plans"
description: "Compare Liso Cloud Free, Premium, Lifetime and Families, see what self-hosting includes, and manage, cancel or restore your Liso purchases."
---

# Plans

Plans apply only to **Liso Cloud**, the sync service run by the Liso team. If you use
**This Device Only** or a **self-hosted server**, every feature is free and there's nothing to buy.

For current prices, see [lisovault.com/pricing](https://lisovault.com/pricing).

## Which plans exist

| Plan | Who it's for |
|---|---|
| **Liso Cloud Free** | Unlimited passwords and devices with sync, for one person |
| **Premium** | Adds 2FA codes, Password Health, encrypted files, more vaults and sharing. Monthly or annual. |
| **Lifetime** | Premium features with a one-time purchase and a smaller file allowance |
| **Liso Families** | Up to 6 accounts, each with full Premium on their own account. Monthly or annual. |

## Feature comparison

| | Free | Premium | Lifetime | Families |
|---|---|---|---|---|
| Accounts covered | 1 | 1 | 1 | Up to 6 (organizer + 5) |
| Items, devices, sync | Unlimited | Unlimited | Unlimited | Unlimited |
| Password generator, import and export, browser extension | Yes | Yes | Yes | Yes |
| Passkey, PIN and biometric unlock | Yes | Yes | Yes | Yes |
| Packs, Encryption Tool, CLI and MCP item read/write | Yes | Yes | Yes | Yes |
| 2FA codes (app, extension, quick panel, CLI) | Secrets stored, codes locked | Yes | Yes | Yes, every member |
| Password Health and breach check | Locked | Yes | Yes | Yes, every member |
| Encrypted files | None | 10 GiB, 2 GiB per file | 5 GiB, 800 MiB per file | 10 GiB, 2 GiB per file, each member |
| Vaults you own | 2 | 100 | 50 | 100 each |
| People per vault you own (besides you) | 1 | Unlimited | Unlimited | Unlimited |
| Join vaults others share | Yes | Yes | Yes | Yes |
| Emergency access: add trusted contacts | No (you can accept invites) | Yes | Yes | Yes, every member |
| Priority email support | No | Yes | Yes | Yes |

Sync is never a paid feature. Liso Cloud Free syncs across all your devices.

::: info Self-hosted and This Device Only
Device-only vaults and self-hosted servers get every feature above, with no plan and no limits
from Liso: 2FA codes, Password Health, the breach check and files included. The app shows no
billing at all. (A self-hosted server needs file storage turned on by its owner for encrypted
files.)
:::

## What Free looks like

Liso Cloud Free is never read-only. You can add, edit and sync items on every device.

- **2FA codes** show **Upgrade to see codes** with a lock. You can still add 2FA entries, rename
  them, use **Show QR Code** to move them to another app, and export them.
- **Password Health** runs on-device and shows per-category item counts ("N items need attention")
  with a lock; upgrading unlocks the full item list and Breach Scanner.
- Free accounts also have daily limits against abuse: 10,000 changes and 64 MiB of item data a day,
  reset at 00:00 UTC. Hitting one shows "You've reached today's sync limit".

If Liso can't reach the server, it uses the last plan it saw on that device. If it has never seen
one, codes stay visible, so nobody gets locked out of a login while offline.

## Free trial

Every new Liso Cloud account gets **14 days of Premium**, starting when the account is created. You
don't need to enter payment details.

- The paywall shows **N days left in your free trial** during the trial.
- When 3 days or fewer are left, the vault list shows a banner, once a day:
  "Your Liso Cloud trial ends in N days".
- The trial is individual Premium, even if you later join a family.

When the trial ends without a purchase, the account moves to **Liso Cloud Free**. Your data stays
and sync keeps working.

If an app store offers its own free trial on a subscription, the purchase button says so and the
paywall shows how that trial works.

## Upgrade

1. Open **Settings → Liso Cloud** (on tablets and desktops: **Account → Liso Cloud**).
2. Tap **See Plans** or **Upgrade to Premium**.
3. Choose **Premium** or **Families** (the switch above the plans), then a billing period.
4. Tap the button. It names the exact action, for example **Subscribe** or **Buy Lifetime**.

How you pay depends on the platform:

| Platform | Payment |
|---|---|
| iPhone, iPad, Mac | App Store |
| Android (Google Play) | Google Play |
| Android (FOSS APK), Windows, Linux, web app | Browser checkout (Dodo Payments) |

### Gift codes

Have a gift code (`LISO-XXXXX-XXXXX`)? Open **Settings → Liso Cloud → Have a Code?** on the web app,
browser extension, Windows, Linux, or FOSS Android build (or visit `https://lisovault.com/g/<code>`).
Gift codes unlock a stated Liso Cloud plan without payment and do not auto-renew.

### Browser checkout (Windows, Linux, web)

1. Tap **Continue to Checkout**. The checkout page opens in your browser.
2. Pay there. Prices are shown on the checkout page, not in the app.
3. Come back to Liso. It shows **Finish checkout in your browser** and updates your plan once the
   payment is confirmed.

If Liso says "We haven't received the payment yet", wait a minute and tap
**I've Completed Payment**. **Open Checkout Again** reopens the page.

After a purchase you see **Welcome to Liso Cloud**.

## Plan limits and downgrades

When you reach a limit, Liso shows a message with **See Plans**. For example:

- "Encrypted files are part of Liso Cloud Premium" (uploading on Free)
- "You're out of file storage"
- "This file is larger than your plan allows"
- "You've reached your plan's vault limit"
- "Sharing a vault with more people needs Liso Cloud Premium"
- "Emergency access is part of Liso Cloud Premium"

If a paid plan ends and you're over a Free limit (for example 3 GB of files or 5 owned vaults),
**nothing is deleted**:

- Existing files stay downloadable and deletable.
- Existing vaults stay readable and keep syncing.
- People already in your vaults keep their access.
- Trusted contacts you added before the downgrade keep working.

Only **new** uploads, new vaults and new invites are refused until you're back under the limit or
upgrade.

## Liso Families

One subscription covers up to **6 accounts**: the organizer who buys it plus 5 people. Each member
gets full Premium on **their own account**. Everyone keeps a private vault. The organizer can't see
members' items, and joining a family shares nothing by itself.

### Open the Family page

**Settings → Account → Family** on phones, **Account → Family** on tablets, desktop and web.

### Invite people (organizer)

- **Invite by Liso ID**: for someone who already has a Liso Cloud account. The invite appears on
  their Family page under **Invites for you**.
- **Share an invite code**: a code like `FAM-XXXXX-XXXXX-XXXXX` you send any way you like. The
  person signs up if needed, then uses **Family → Join with a code**.

There are no email invites. Codes work once and expire after **14 days**. A pending invite holds a
seat until it's accepted, declined or withdrawn.

### Join, leave and end

- **Accept** an invite or **Join with a code**. An account can be in one family at a time.
- Members can **Leave family**. The organizer can remove a member or **End family**.
- A member who already pays for Premium keeps it. A Lifetime owner gets Families' 10 GiB while in
  the family and goes back to Lifetime when they leave.
- When someone leaves, is removed, or the subscription lapses, they go back to their own plan or
  Free at once. Nothing is deleted and nothing becomes read-only.

### Family vault (optional)

The organizer can tap **Create a family vault**. Liso creates a normal shared vault named "Family"
and invites every member as an editor. Members accept it under **Settings → Vaults** after
comparing the Safety Number. Removing someone from the family doesn't remove them from shared
vaults; remove them in the vault too. See [Sharing](/guide/sharing).

## Manage or cancel a subscription

Open **Settings → Liso Cloud → Manage Subscription**. It opens the right place for how you paid:

| You paid with | Where to cancel |
|---|---|
| Apple (iPhone, iPad, Mac) | Settings → your name → Subscriptions |
| Google Play | Google Play → Payments & subscriptions → Subscriptions |
| Browser checkout | The customer portal link in your purchase receipt email |

::: warning Deleting your account doesn't cancel a subscription
Cancel in the App Store, Google Play or the checkout portal first, then delete your account.
:::

Refunds are handled by Apple, Google, or the checkout provider for web purchases. Liso support
can't issue store refunds.

## Restore purchases

1. Sign in to the same Apple ID or Google account you bought with.
2. Open **Settings → Liso Cloud → Restore Purchases**.

It can take a moment for the plan to appear. **Restore Purchases** also carries over Liso v1 Pro
purchases made in the App Store or Google Play; see [Migrate from v1](/guide/migrate-from-v1).

## The Liso Cloud page

**Settings → Liso Cloud** shows:

- Your plan, with **Renews on** or **Expires on**, the days left in a trial, or **Liso Cloud Free**
  with how many of your 2 vaults you use.
- A **File Storage** bar on plans with storage.
- **Upgrade to Premium**, **See Plans** or **Manage Subscription**.
- **Restore Purchases**.
- How many devices are signed in.

## Troubleshooting

- **"A change was rejected by the server"** on Liso Cloud: the trial ended without a plan, or you
  hit a quota. Check **Settings → Liso Cloud**, upgrade, or restore purchases.
- **Plan didn't appear after paying in the browser:** wait a minute, then tap
  **I've Completed Payment**.
- **"Plans couldn't load" or "You're offline":** tap **Retry** once you're connected.
- **Purchase not restored:** make sure the device is signed in to the store account you bought with.

## Related

- [Getting Started](/guide/getting-started)
- [Move to Liso Cloud](/guide/move-to-liso-cloud)
- [Self-Hosting](/guide/self-hosting)
- [Emergency Access](/guide/emergency-access)
- [FAQ](/guide/faq)
