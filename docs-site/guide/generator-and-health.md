---
title: "Generator and Password Health"
description: "Generate strong passwords, passphrases and PINs in Liso, then find weak, reused, old and breached passwords with Password Health."
---

# Generator and Password Health

The **Password Generator** makes strong, random secrets. **Password Health** finds the weak,
reused, old and breached passwords already in your vault so you know what to change first.

## Password Generator

Open it from the sidebar on tablets and desktops, or **Settings → Password Generator** on phones.
In the item editor, the generator button on a password field opens the same generator and fills
the field when you tap **Use**.

Choose a mode at the top: **Password**, **Passphrase** or **PIN**. The result updates as you
change options, with an estimate such as "128 bits of entropy". Tap **Generate** for a new one and
**Copy** (or **Use** in the editor) to take it.

### Password

| Option | Range | Default |
| --- | --- | --- |
| **Length** | 8 to 64 characters | 20 |
| **Uppercase** | on / off | on |
| **Numbers** | on / off | on |
| **Symbols** | on / off | on |

Lowercase letters are always included. When a character type is on, at least one character of
that type is used. Look-alike characters (`I`, `l`, `1`, `O`, `0`, `o`) are left out so passwords
are easy to read and type.

### Passphrase

| Option | Range | Default |
| --- | --- | --- |
| **Words** | 3 to 12 | 6 |
| **Capitalize** | on / off | on |
| **Include a Number** | on / off | off |

Words are picked at random from a 2,048-word English list and joined with hyphens
(`Orbit-Velvet-Canyon-...`).

::: tip
Four or more random words make a strong password that's easy to remember. Use a passphrase for
secrets you type by hand, such as a computer login.
:::

### PIN

Digits only, 4 to 12 digits (default 6). Useful for door codes, card PINs and devices.

### Generator history

Every value you copy or use is saved in the generator's **History**, with when it was made and
which item it was used for. The history is encrypted and syncs like the rest of your vault. Tap
**Clear** to empty it.

Packs can add generator policies and word lists. See [Content packs](/guide/content-packs).

## Password Health <Badge type="tip" text="Premium on Liso Cloud" />

Open it from the **Health** tab on tablets and desktops, or **Settings → Password Health** on
phones.

Health shows a **score** from 0 to 100 (the share of checked items with no problems) and a list
of categories. On wide screens, the items in the selected category appear beside the list; click
one to open it in the vault.

### What it checks

| Category | What it finds |
| --- | --- |
| **Weak Passwords** | Passwords that are easy to guess, scored with the zxcvbn strength estimator. |
| **Reused Passwords** | The same password used in more than one item. |
| **Old Passwords** | Passwords not changed in more than a year. |
| **Missing 2FA** | Logins without a 2FA code on sites known to support two-factor sign-in. |
| **Insecure Websites (HTTP)** | Items whose website starts with `http://`. |
| **Pack Audits** | Extra checks from installed [content packs](/guide/content-packs). |
| **Breached Passwords** | Results of the Breach Scanner (below). |

All of these checks run on your device, against your unlocked vault. Nothing is sent anywhere.
When [Travel Mode](/guide/security-settings#travel-mode) is on, only travel-safe vaults are
checked.

### Fix a problem

1. Select a category.
2. Open an item from the list.
3. Change the password on the website, then save the new one in Liso. The generator button in the
   editor makes a strong replacement.

When Liso knows a site's password-change page, the item menu has **Change password on site**,
which opens it in your browser.

### Breach Scanner

The Breach Scanner checks whether your passwords appear in known data breaches, using the
Have I Been Pwned password database.

1. In Password Health, tap **Check for Breaches**.
2. Wait for the scan to finish.
3. Each hit says how often the password was seen, for example "Found in 2,266,677 breaches".

The scan runs only when you tap it. If you edit an item after a scan, its result is dropped;
scan again to recheck.

::: info How the breach check protects your passwords
Liso never sends a password, or even a full hash of one. For each password it computes the SHA-1
hash on your device and sends only the **first 5 characters** of that hash. The service answers
with every breached hash that starts with those 5 characters, padded with decoy entries so the
size of the answer gives nothing away. Liso then compares the full hash on your device.

The service learns only a 5-character prefix shared by hundreds of unrelated passwords. It can't
tell which password you have, or whether you have any match at all.
:::

From a terminal, `liso get exposed <item>` runs the same check for one item. See
[CLI reference](/guide/cli-reference).

## Plans

| | Liso Cloud Free | Premium, Lifetime, Families | Self-hosted | This Device Only |
| --- | --- | --- | --- | --- |
| Password Generator | Yes | Yes | Yes | Yes |
| Password Health | Locked | Yes | Yes | Yes |
| Breach Scanner | Locked | Yes | Yes | Yes |

On **Liso Cloud Free**, the Health page runs on-device and displays per-category counts ("N items
need attention") with the details locked and an **Upgrade to Premium** button. Upgrading unlocks
the item breakdown and Breach Scanner. The CLI and AI agent health and breach tools need Premium
too. See [Plans](/guide/plans) or [pricing](https://lisovault.com/pricing).

## Troubleshooting

- **A password I just changed still shows as breached.** Results are dropped for items edited
  after the scan. Tap **Check for Breaches** again.
- **Health counts look different on another device.** Each device checks its own copy. Let both
  finish syncing, and check that [Travel Mode](/guide/security-settings#travel-mode) is off on
  both.
- **The Breach Scanner fails.** It needs an internet connection. The other checks work offline.

## Related

- [Vault and items](/guide/vault-and-items)
- [Authenticator (2FA codes)](/guide/authenticator)
- [Security and cryptography](/guide/security-and-crypto)
- [Plans](/guide/plans)
