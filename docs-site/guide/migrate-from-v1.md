---
title: "Migrate from Liso v1"
description: "Move your Liso 1.x vault into the new Liso on the same device, from Liso v1 Cloud, or from a v1 backup file, and carry over a v1 Pro purchase."
---

# Migrate from Liso v1

The new Liso is a separate app with a new account format. This page shows how to bring a Liso 1.x vault
into it, and what changes on the way.

Your v1 data is copied first and never modified. Nothing is written to your Liso vault until
you confirm the preview.

## Before you start

- **You get a new recovery phrase.** Liso creates a new 24-word phrase and a new master
  password. Your v1 phrase is not reused and does not open a Liso account.
- **Your v1 phrase is kept, encrypted.** The migration stores the v1 wallet and its recovery
  phrase in one protected item named **"Liso v1 wallet (legacy)"**. Liso has no crypto wallet.
  If that v1 phrase controls funds, move them to a new wallet.
- **Keep your v1 recovery phrase at hand.** Most paths need it.
- **Write down the new phrase** and save the Emergency Kit when you create the Liso vault. See
  [Recovery](/guide/recovery).

## Choose a path

| Your situation | Path |
| --- | --- |
| Liso 1.x is installed on this device and you updated it from the app store | [Same device](#upgrade-on-the-same-device) |
| Your v1 vault was synced to Liso v1 Cloud | [Liso v1 Cloud](#restore-from-liso-v1-cloud) |
| You have a v1 `.liso` vault file or JSON export, or you use the web app or a self-built app | [v1 file](#import-a-v1-file) |
| You bought Liso v1 Pro or Lifetime | [Pro carry-over](#carry-over-a-v1-pro-purchase) |

All paths start from **Settings → Migrate from Liso v1**. You can also reach it from
**Settings → Import Items → Migrate from Liso v1**.

## Upgrade on the same device

For official store builds that update an existing Liso 1.x install.

1. Update Liso. The welcome screen shows **Liso v1 Data Found**.
2. Create your Liso vault: choose where to sync, set a master password, write down the new
   recovery phrase and save the Emergency Kit. Your old v1 password is not needed.
3. Setup continues with **Import Your Liso v1 Vault**. Liso reads the v1 vault on this device and
   shows what it will copy.
4. Tap **Import Now**. Or tap **Skip for Now** and import later from **Settings → Migrate from
   Liso v1 → Import Liso v1 from This Device**.
5. If Liso can't read the v1 data by itself, it asks for your **Liso v1 Recovery Phrase**.
6. Check the preview and tap **Import**.

The preview reads: "Import _N_ items (_N_ in trash), _N_ folders and _N_ templates? _N_
attachments could not be found."

::: warning Import once
Importing the same device's v1 vault again creates duplicate items. Liso warns you: "You already
imported this device's Liso v1 vault. Importing again will create duplicate items."
:::

### Free up space

When every item has arrived, open **Settings → Migrate from Liso v1** and tap **Remove Liso v1
Data**. It deletes the v1 files from this device. Your migrated items stay in the new Liso.

This button appears only after an in-place import on this device.

## Restore from Liso v1 Cloud

For vaults that were synced to Liso v1's cloud.

1. Create your Liso vault first, or sign in to it.
2. Open **Settings → Migrate from Liso v1 → Restore from Liso v1 Cloud**.
3. Enter your **Liso v1 Recovery Phrase** and tap **Restore**.
4. If there is more than one copy, choose one under **Choose a v1 Vault to Restore**: the
   **Current v1 Vault (vault.liso)** or a dated backup.
5. Liso downloads and decrypts the vault and its attachments on your device. It reports how many
   attachments it moved and how many it skipped.
6. Check the preview and tap **Import**.

If nothing is found, Liso says "No Liso v1 cloud vault was found for this recovery phrase." Check
the words and their order.

New users can also start this restore during setup, from **Import Your Liso v1 Vault**.

## Import a v1 file

Works on every platform, offline, including the web app and self-built apps.

1. Open **Settings → Migrate from Liso v1 → Import a Liso v1 File**.
2. Pick the file. Liso detects what kind it is:

| File | What Liso asks for |
| --- | --- |
| Encrypted `.liso` vault file | Your Liso v1 recovery phrase |
| `.wallet.json` keystore | Then the matching `.liso` vault file, then the **Wallet Password** |
| Plain v1 JSON export | Nothing, it imports directly |
| Text encrypted with the v1 Encryption Tool | Not a vault: open it in the Encryption Tool instead |

3. Check the preview and tap **Import**.

::: tip `.liso` files from v1 and v2
Both versions use the `.liso` extension. If you pick a v1 file under **Settings → Import Items →
Restore a Backup**, Liso says "This is a Liso v1 backup. Import it here with your v1 recovery
phrase." and opens this screen for you.
:::

## Carry over a v1 Pro purchase

- **App Store or Google Play purchase:** open **Liso Cloud** (Settings → Liso Cloud on phones;
  Account → Liso Cloud on tablets and computers) and tap **Restore Purchases**, signed in with the
  same store account you used for v1.
- **Gumroad licence or a purchase linked to your v1 wallet:** sign in to Liso Cloud, then open
  **Settings → Migrate from Liso v1 → Claim v1 Pro / Lifetime**. Enter your v1 recovery phrase,
  and your **Gumroad License Key** if you have one (leave it blank if the purchase is linked to
  your v1 wallet). Tap **Claim**.

Liso confirms with "Carried over Liso _plan_". Premium features unlock right away. If the
carry-over is already active, Liso says so.

The carry-over applies to Liso Cloud accounts. Self-hosted and This Device Only vaults have every
feature anyway. See [Plans](/guide/plans).

## What comes across

- Every item, including items in the v1 trash.
- Folders and your custom templates. Every v1 category has a matching Liso template.
- Attachments, when Liso can find them. The preview counts any it can't.
- Items from v1 shared vaults arrive as normal items.
- The v1 wallet and its recovery phrase, in the protected "Liso v1 wallet (legacy)" item.

After the import, Liso shows **About Your v1 Wallet** if it created that item.

## Platform notes

| Path | Where it works |
| --- | --- |
| Same device (in place) | Official store builds that update an installed Liso 1.x. Not the web app or self-built apps. |
| Liso v1 Cloud | Every platform, including the web app |
| v1 file | Every platform, including the web app and self-built apps |

The web app can't see an installed Liso 1.x, so use a v1 file or Liso v1 Cloud there.

## Troubleshooting

| Message or symptom | What to do |
| --- | --- |
| "Invalid Seed Phrase" when signing in to Liso | A v1 phrase doesn't open a Liso account. Use the new phrase from your Liso Emergency Kit. |
| Liso asks for "Enter your Liso v1 recovery phrase" | It couldn't read the v1 data on its own. Enter the v1 phrase (12 or 24 words, in order). |
| "This is a v1 keystore. Pick the .liso vault file first." | You picked the `.wallet.json` file. Liso then asks for the `.liso` vault file and the wallet password. |
| "Incorrect File Format" | The file isn't a v1 vault, keystore or JSON export. |
| "_N_ attachments could not be found" | Some very old v1 attachments are missing. The items still import. |
| "Sign in to Liso Cloud to claim a v1 Pro carry-over." | The claim needs a Liso Cloud account. |
| Duplicate items | The v1 vault was imported twice. Delete the duplicates. |

## Related

- [Getting started](/guide/getting-started)
- [Recovery](/guide/recovery)
- [Import from another manager](/guide/migration)
- [Plans](/guide/plans)
- [FAQ](/guide/faq)
