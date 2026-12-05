# Liso first-party Content Packs

Everything you add to Liso is a **pack**: item templates, starter vaults, domain rules, password
policies and wordlists, importers, health audits, themes and `liso run` recipes. Packs are data
only (JSON, UTF-8 text and SVG), validated against a schema, and the vault never runs code from a
pack.

These first-party packs ship inside the Liso app and the `liso` CLI, and each one shows the
**Official** trust label.

| Pack                                     | Id                            | What it adds                                                                                       |
| ---------------------------------------- | ----------------------------- | -------------------------------------------------------------------------------------------------- |
| [core-vault](core-vault)                 | `dev.liso.core-vault`         | 39 templates (every Liso v1 category plus modern 2.0 types) and the default folders and views      |
| [core-domains](core-domains)             | `dev.liso.core-domains`       | Which sites share a sign-in, where to change passwords, and which sites offer 2FA                  |
| [core-importers](core-importers)         | `dev.liso.core-importers`     | 18 importers: Bitwarden, 1Password, LastPass, KeePass, Chrome/Edge/Brave, Firefox, Apple Passwords, Dashlane, NordPass, Proton Pass, generic CSV |
| [core-audits](core-audits)               | `dev.liso.core-audits`        | The checks behind Password Health                                                                  |
| [core-wordlists](core-wordlists)         | `dev.liso.core-wordlists`     | Generator policies: strong passwords, EFF passphrases and PINs                                     |
| [developer-kit](developer-kit)           | `dev.liso.developer-kit`      | Cloud keys, tokens, clusters and CI secrets, with `liso run` bindings and rotation audits          |
| [family-emergency](family-emergency)     | `dev.liso.family-emergency`   | Medical profiles, insurance, legal papers and contacts for the people who would need them          |
| [web3-kit](web3-kit)                     | `dev.liso.web3-kit`           | Cold-storage hardware wallets, multisig safes, exchange API keys, staking, domains, and addresses  |
| [themes-collection](themes-collection)   | `dev.liso.themes-collection`  | Obsidian Mint, Nord, Catppuccin, OLED Black, Paper Light and more                                  |

## Build your own

1. Copy [examples/hello-pack](../examples/hello-pack) and read the
   [pack format](../packages/pack-formats/FORMAT.md). Use your own reverse-domain id prefix
   (`com.example.*`); `dev.liso.*` and `liso.*` are reserved.
2. Validate it with the same rules the app, the CLI and the gallery use:

   ```sh
   pnpm install
   pnpm --filter @liso/pack-check build
   node packages/pack-check/dist/src/cli.js --strict path/to/your-pack
   ```

   In your own repository, the [pack-check GitHub Action](../.github/actions/pack-check/action.yml)
   runs the same check. The `@liso/pack-check` npm package is coming soon.
3. Try it: `liso pack check <dir>` and `liso pack install <dir>` in the CLI, or Settings → Packs in
   the app. Packs you install yourself are labeled **Third-party** and cannot replace first-party
   ones.
4. Share it in the [gallery](../gallery/README.md) (the community gallery opens in Liso 2.1).

## Changing a first-party pack

Edit the files here, then check them and regenerate the copies bundled in the app and the CLI
(tests fail while they are stale):

```sh
pnpm --filter @liso/pack-check build && node packages/pack-check/scripts/check-repo.mjs
(cd client && dart run tool/bundle_packs.dart)
(cd dart && dart run cli/tool/bundle_packs.dart)
```

Changes to `core-domains` also regenerate the protected-domain list with
`pnpm --filter @liso/pack-formats gen` (see [core-domains](core-domains/README.md)).

License: Apache-2.0.
