---
title: "Content Packs"
description: "Add item templates, importers, health checks, themes and more to Liso with Content Packs, and build, validate and share your own pack."
---

# Content packs

<img class="page-art" src="/img/packs.webp" alt="" width="168" height="168" />

A content pack adds things to Liso without an app update: item templates, starter folders,
importers, password rules, health checks, themes and `liso run` recipes. This page covers using
packs in the app and building your own.

Packs are **data only**: JSON, UTF-8 text and SVG, checked against a schema. Liso never runs code
from a pack.

## What a pack can contain

| Kind | Folder | What it adds |
| --- | --- | --- |
| Templates | `templates/` | Item types: an ordered list of fields, such as "Library Card" or "Database" |
| Blueprints | `blueprints/` | Starter folders, placeholder items (no values) and smart views |
| Domains | `domains/` | Sites that share a sign-in, app-to-site links, form hints, password-change pages, 2FA support |
| Policies | `policies/` | Generator rules for passwords, passphrases and PINs |
| Wordlists | `wordlists/` | Word lists for passphrases |
| Importers | `importers/` | CSV or JSON mappings from another manager's export |
| Audits | `audits/` | Checks shown in Password Health |
| Themes and icons | `looks/` | Color themes and SVG icons |
| CLI plugins | `cli-plugins/` | `liso run` recipes that pass item fields to a program |

A pack can also carry agent skills and an `mcp.json`, because every pack is an
[Agent Plugins](https://agent-plugins.org) 1.0 plugin. Other apps that read Agent Plugins ignore
the Liso parts and still use the skills.

The full field reference is in [Pack format](/guide/pack-format).

## Packs that ship with Liso

These first-party packs are built into the app and the `liso` CLI and carry the **Official**
label. Their source is in
[`packs/`](https://github.com/Liso-Vault/liso/tree/main/packs).

| Pack | What it adds |
| --- | --- |
| Core vault | 39 templates (every Liso v1 category plus newer types) and the default folders and views |
| Core domains | Which sites share a sign-in, where to change passwords, which sites offer 2FA |
| Core importers | 18 importers: Bitwarden, 1Password, LastPass, KeePass, Chrome/Edge/Brave, Firefox, Apple Passwords, Dashlane, NordPass, Proton Pass, generic CSV |
| Core audits | The checks behind Password Health |
| Core wordlists | Generator policies: strong passwords, EFF passphrases and PINs |
| Themes collection | Obsidian Mint, Nord, Catppuccin, OLED Black, Paper Light and more |
| Developer kit | Cloud keys, tokens, clusters and CI secrets, with `liso run` bindings and rotation audits |
| Family emergency | Medical profiles, insurance, legal papers and contacts |
| Web3 kit | Hardware wallets, multisig safes, exchange API keys, staking, domains and addresses |

Core vault, core domains, core importers, core audits, core wordlists and the themes collection
are always on. The developer kit, family emergency and web3 kit packs can be turned off.

## Manage packs in the app

Open **Settings → Packs**.

- **Installed Packs** lists every loaded pack with its trust label. Core packs show **Core pack
  (always on)**. Turn an optional pack off with its switch; it shows **Disabled**. Changes take
  effect the next time you open Liso.
- **Remove** uninstalls a pack you added. Its templates, audits and other content stop working
  on this device. Items you already created stay in your vault.
- **Community Gallery** lists packs from the gallery index. Search with **Search packs** and
  filter by trust level. **Gallery Source** changes which index the app reads.
- **Install from URL** previews and installs a pack bundle from an `https://` URL.
- **Check a Pack** validates a pack bundle file and lists any errors and warnings.
- **Share Setup as Pack** saves your folders and custom templates as
  `liso-setup.lisopack.json`, so you can share your setup without any item values.

Installed packs sync to your other devices with the rest of your encrypted data.

### Trust labels

| Label | Who | Domain rules |
| --- | --- | --- |
| **Official** | First-party packs from the Liso repository | Drive autofill |
| **Reviewed** | Gallery packs pinned to a commit that passed maintainer review | Drive autofill |
| **Third-party** | Anything else, such as a pack installed from a URL | Suggestions only |

Domain rules decide which sites share a sign-in, so a bad rule could send a password to the
wrong site. When a non-first-party pack has domain rules, Liso shows a **Domain Equivalence
Safety Warning** before installing it. Those rules stay suggestions: they never autofill until
you confirm each one per item.

Packs you install yourself can't replace first-party packs, and can't use the reserved
`dev.liso.*` and `liso.*` ids.

### Packs in the CLI

```sh
liso pack list                    # embedded first-party packs and installed ones
liso pack check ./my-pack         # validate a pack folder (same rules as pack-check)
liso pack install ./my-pack       # validate and install it for this CLI, as third-party
liso pack install ./my-pack --force   # replace an installed pack with the same id
liso pack remove com.example.my-pack
```

## Build your own pack

You need a text editor and, to validate, Node.js 24 or later.

### 1. Lay out the folder

```text
my-pack/
├── plugin.json            Agent Plugins envelope (required)
├── README.md, LICENSE
└── dev.liso/
    ├── pack.json          pack manifest (required)
    ├── templates/library-card.json
    ├── policies/pin4.json
    ├── audits/library-card-expired-soon.json
    └── looks/icons/hello.svg
```

File names must match `^[A-Za-z0-9][A-Za-z0-9._-]*$`. Any other file under `dev.liso/` is an
error. Put sample data in `tests/`; it is never installed.

The quickest start is to copy
[`examples/hello-pack`](https://github.com/Liso-Vault/liso/tree/main/examples/hello-pack). The
files below are that pack.

### 2. Write `plugin.json`

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "hello-pack",
  "version": "1.0.0",
  "description": "A minimal example Liso Content Pack: one template, a PIN policy, an audit and an icon.",
  "author": { "name": "Example Author", "url": "https://example.com" },
  "license": "Apache-2.0",
  "keywords": ["liso", "liso-pack"],
  "extensions": {
    "dev.liso": { "pack": "dev.liso/pack.json", "minAppVersion": "2.0.0" }
  }
}
```

`name` uses lowercase letters, digits, dots and dashes. `version` is semver.

### 3. Write `dev.liso/pack.json`

```json
{
  "format": "liso.pack",
  "version": 1,
  "id": "com.example.hello",
  "title": "Hello pack",
  "summary": "A library card template to copy from.",
  "icon": "looks/icons/hello.svg",
  "kinds": { "templates": 1, "policies": 1, "audits": 1, "icons": 1 }
}
```

- `id` is reverse-domain and lowercase. Use a domain you control.
- `kinds` must count the files in each folder exactly.

### 4. Add content

A template (`dev.liso/templates/library-card.json`):

```json
{
  "id": "com.example.hello.library-card",
  "version": 1,
  "title": "Library Card",
  "description": "A public library membership.",
  "icon": "book",
  "primaryField": "library",
  "fields": [
    { "key": "library", "type": "textField", "label": "Library", "copyable": true },
    {
      "key": "card_number",
      "type": "textField",
      "label": "Card number",
      "copyable": true,
      "sensitive": true,
      "validation": { "pattern": "^[0-9]{6,14}$", "message": "6 to 14 digits" }
    },
    {
      "key": "pin",
      "type": "pin",
      "label": "PIN",
      "sensitive": true,
      "copyable": true,
      "generator": "com.example.hello.pin4"
    },
    { "key": "website", "type": "url", "label": "Catalog website", "copyable": true, "autofill": "url" },
    { "key": "expiration_date", "type": "date", "label": "Expires", "copyable": true },
    { "key": "note", "type": "textArea", "label": "Notes", "copyable": true }
  ]
}
```

The PIN policy it refers to (`dev.liso/policies/pin4.json`):

```json
{
  "id": "com.example.hello.pin4",
  "version": 1,
  "title": "4-digit PIN",
  "kind": "pin",
  "length": { "min": 4, "max": 4, "default": 4 }
}
```

A health check (`dev.liso/audits/library-card-expired-soon.json`):

```json
{
  "id": "com.example.hello.card-not-renewed",
  "version": 1,
  "title": "Library card not updated in a year",
  "description": "Library cards usually need renewing every year.",
  "severity": "info",
  "fix": "Check the expiry date with your library.",
  "templates": ["com.example.hello.library-card"],
  "where": { "gt": [{ "age": "updatedAt" }, { "value": 365 }] }
}
```

Every document needs an `id` unique within the pack and an integer `version`. Bump `version`
when you change a document. Start ids with your pack id.

### 5. Validate

Run the same checks the app, the CLI and the gallery run. Until `@liso/pack-check` is published
to npm, run it from a clone of the repository:

```sh
git clone https://github.com/Liso-Vault/liso.git && cd liso
pnpm install
pnpm --filter @liso/pack-check build
node packages/pack-check/dist/src/cli.js --strict path/to/my-pack
```

Or, with the `liso` CLI installed: `liso pack check path/to/my-pack`.

| Option | Effect |
| --- | --- |
| `--strict` | Treat warnings as errors. Use it in CI. |
| `--trust first-party\|reviewed\|third-party` | Trust level to check against. Default `third-party`. Gallery reviews use `reviewed`. |
| `--context <dir>` | Resolve template and wordlist references against other packs. Repeatable. |
| `--json` | Print a machine-readable report. |

The exit code is 0 when every pack passes. Several folders can be checked in one run.

### 6. Try it

- **CLI:** `liso pack install path/to/my-pack`, then `liso pack list`.
- **App:** host a pack bundle on an `https://` URL and use **Settings → Packs → Install from
  URL**. The pack is labeled **Third-party**.

A pack bundle is one JSON file listing the pack's files, each with its path relative to the pack
folder and its bytes in base64:

```json
{
  "files": [
    { "path": "plugin.json", "b64": "ewogICIkc2NoZW1hIjog..." },
    { "path": "dev.liso/pack.json", "b64": "ewogICJmb3JtYXQiOi..." }
  ]
}
```

**Check a Pack** in the app reads the same file and shows each issue code.

## Validate in GitHub Actions

The repository ships a composite action that runs `pack-check` on your pack repository:

```yaml
# .github/workflows/pack-check.yml
name: pack-check
on: [push, pull_request]
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: Liso-Vault/liso/.github/actions/pack-check@main
        with:
          path: .            # pack folders; spaces, new lines and globs such as packs/* work
          strict: "true"     # default
          trust: third-party # default
```

| Input | Default | Meaning |
| --- | --- | --- |
| `path` | `.` | Pack folder(s) to check |
| `strict` | `true` | Treat warnings as errors |
| `trust` | `third-party` | `first-party`, `reviewed` or `third-party` |
| `version` | `latest` | `@liso/pack-check` version |
| `node-version` | `24` | Node.js version |

The action's `result` output is the path of the JSON report.

::: info
The action installs `@liso/pack-check` from npm. Until the package is published, run the checker
from a clone as shown above.
:::

## Share it in the gallery

The gallery index is
[`gallery/packs.json`](https://github.com/Liso-Vault/liso/blob/main/gallery/packs.json) in the
Liso repository. Today it lists the first-party packs. Community submissions open with the
community gallery.

1. Make `pack-check --strict` pass.
2. Push your pack to a public repository and note the exact 40-character commit you want
   reviewed.
3. Open a pull request that adds one entry to `gallery/packs.json`:

   ```json
   {
     "id": "com.example.hello",
     "plugin": "hello-pack",
     "version": "1.0.0",
     "title": "Hello pack",
     "summary": "A library card template to copy from.",
     "icon": "looks/icons/hello.svg",
     "kinds": { "templates": 1, "policies": 1, "audits": 1, "icons": 1 },
     "trust": "reviewed",
     "source": {
       "repository": "https://github.com/example/hello-pack",
       "path": ".",
       "commit": "<40-character commit sha>"
     },
     "license": "Apache-2.0"
   }
   ```

   `id`, `plugin`, `version`, `title`, `summary`, `icon` and `kinds` must match your
   `plugin.json` and `pack.json`. The entry must follow
   [`gallery.schema.json`](https://github.com/Liso-Vault/liso/blob/main/gallery/gallery.schema.json).
4. One pack per pull request. Each update is a new pull request with a new commit and version.

Reviewers check the pack with `--trust reviewed` and read every domain rule by hand. A domain
rule needs public proof that the sites share an owner.

Before the community gallery opens, each gallery release publishes a manifest with the SHA-256
of every file of every listed pack, signed with an offline Ed25519 key. The app refuses gallery
packs whose files don't match it.

## Rules every pack must pass

- At most 400 files, 10 MB in total and 2 MB per file.
- No absolute paths, `..`, backslashes, control characters, symlinks or case-only duplicate
  names.
- No secrets: cloud keys, tokens, private keys, JWTs, 2FA secrets, credentials in URLs, seed
  phrases or long random strings, anywhere in the pack's data.
- SVG icons from a strict allow list: no scripts, `foreignObject`, `style` elements, event
  handlers or external references.
- Domain rules use registrable domains (eTLD+1). Third-party packs can't touch protected
  high-value domains.
- Regular expressions are short and safe: no nested quantifiers, backreferences or lookbehind.

See [Pack format](/guide/pack-format#validation-codes) for the issue codes.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| `kinds` mismatch | Count the files in each `dev.liso/` folder and update `pack.json`. |
| `id.reserved` | Ids starting with `dev.liso.` or `liso.` are first-party only. Use your own prefix. |
| `secret.literal` | Remove the value. Templates and blueprints can never carry real data. |
| `domain.suggestion-only` | A notice, not an error: third-party domain rules are suggestions. |
| A disabled pack still shows its content | Restart Liso. Pack changes apply the next time it opens. |
| "Enter a valid HTTPS URL." | **Install from URL** and **Gallery Source** accept `https://` URLs only. |

## Related

- [Pack format](/guide/pack-format)
- [Import from another manager](/guide/migration)
- [Generator and health](/guide/generator-and-health)
- [CLI and MCP](/guide/cli-and-mcp)
