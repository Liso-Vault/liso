---
title: "Pack Format"
description: "Reference for the Liso Content Pack format, version 1: the plugin.json and pack.json manifests and every content kind's fields, rules and examples."
---

# Pack format

This is the reference for Liso Content Pack format version 1. For a walkthrough, start with
[Content packs](/guide/content-packs).

The zod schemas in
[`packages/pack-formats`](https://github.com/Liso-Vault/liso/tree/main/packages/pack-formats)
are the source of truth. Their JSON Schema export (draft 2020-12) is in `schemas/`, and the
TypeScript checker (`@liso/pack-check`) and the Dart validator in the app apply the same rules
and report the same issue codes.

## Layout

```text
<pack>/
├── plugin.json                      Agent Plugins 1.0 envelope (required)
├── mcp.json, skills/<name>/SKILL.md optional, standard Agent Plugins parts
├── README.md, LICENSE, NOTICE, CHANGELOG.md
├── tests/                           anything (importer samples, ...); never installed
└── dev.liso/
    ├── pack.json                    pack manifest (required when dev.liso/ exists)
    ├── templates/<name>.json
    ├── blueprints/<name>.json
    ├── domains/<name>.json
    ├── policies/<name>.json
    ├── wordlists/<name>.txt
    ├── importers/<name>.json
    ├── audits/<name>.json
    ├── looks/themes/<name>.json
    ├── looks/icons/<name>.svg
    └── cli-plugins/<name>.json
```

- File names match `^[A-Za-z0-9][A-Za-z0-9._-]*$`.
- Any other file under `dev.liso/` is an error. Unknown files elsewhere are warnings (errors with
  `--strict`).
- A folder without `dev.liso/` is checked as a plain Agent Plugin (skills and `mcp.json` only).

## plugin.json

The [Agent Plugins](https://agent-plugins.org) 1.0 manifest. Liso's part lives in
`extensions["dev.liso"]`. Other apps ignore it and still use the pack's skills and MCP servers.

| Field | Required | Rules |
| --- | --- | --- |
| `$schema` | Yes | `https://agent-plugins.org/schemas/1.0.0/plugin.schema.json` |
| `name` | Yes | Lowercase letters, digits, dots and dashes; up to 64 characters |
| `version` | Yes | Semver |
| `description` | Yes | Up to 500 characters |
| `author` | Yes | `{ "name", "url" }` |
| `license` | Yes | SPDX identifier, up to 100 characters |
| `homepage`, `repository` | No | URLs |
| `keywords` | No | Up to 20 |
| `extensions["dev.liso"]` | For Liso packs | `{ "pack": "dev.liso/pack.json", "minAppVersion": "2.0.0" }` |

From the first-party importers pack:

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "liso-core-importers",
  "version": "2.0.0",
  "description": "Declarative importers for Bitwarden, 1Password, Apple Passwords, Chrome, Firefox, LastPass, NordPass, KeePassXC, Dashlane, Proton Pass and generic CSV.",
  "author": { "name": "Stackwares", "url": "https://lisovault.com" },
  "homepage": "https://lisovault.com",
  "repository": "https://github.com/Liso-Vault/liso",
  "license": "Apache-2.0",
  "keywords": ["liso", "liso-pack", "import", "migration"],
  "extensions": {
    "dev.liso": { "pack": "dev.liso/pack.json", "minAppVersion": "2.0.0" }
  }
}
```

## dev.liso/pack.json

| Field | Required | Rules |
| --- | --- | --- |
| `format` | Yes | `"liso.pack"` |
| `version` | Yes | `1` |
| `id` | Yes | Reverse-domain, lowercase, up to 96 characters. `dev.liso.*` is reserved for first-party packs. |
| `title` | Yes | Up to 80 characters |
| `summary` | Yes | Up to 500 characters |
| `icon` | Yes | A built-in icon name (`[a-z0-9-]+`) or `looks/icons/<file>.svg` inside the pack |
| `kinds` | Yes | File count per kind; must match the folders exactly |
| `requires` | No | Up to 20 pack ids whose wordlists this pack uses as `<pack-id>/<name>` |
| `highlights` | No | Up to 12 document ids to feature |

`kinds` keys: `templates`, `blueprints`, `domains`, `policies`, `wordlists`, `importers`,
`audits`, `themes`, `icons`, `cliPlugins`.

```json
{
  "format": "liso.pack",
  "version": 1,
  "id": "dev.liso.core-importers",
  "title": "Core importers",
  "summary": "Bring your passwords from another manager or browser.",
  "icon": "download",
  "kinds": { "importers": 18 },
  "requires": ["dev.liso.core-vault"],
  "highlights": [
    "liso.import.bitwarden-json",
    "liso.import.onepassword-1pux",
    "liso.import.chrome-csv"
  ]
}
```

## Ids and references

- Every document has an `id` matching `^[a-z0-9][a-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9_-]*)+$`, up to
  96 characters and unique within the pack.
- Every document has an integer `version`. Bump it when you change the document.
- Ids starting with `liso.` are first-party. Use your own prefix, ideally your pack id
  (`com.example.hello.library-card`).
- References to templates, policies and icons must resolve inside the pack, or point at the
  first-party catalog that ships with the app (`liso.*`, such as `liso.login`).
- When pack-check gets other packs as context (`--context <dir>`, or several folders at once),
  `liso.*` references must resolve there too, field keys included.

## templates

An item type: an ordered list of fields.

| Field | Required | Meaning |
| --- | --- | --- |
| `id`, `version`, `title` | Yes | Title up to 80 characters |
| `fields` | Yes | Up to 200 fields, in display order |
| `description` | No | Up to 500 characters |
| `icon` | No | Built-in icon name or pack icon |
| `category` | No | Up to 40 characters |
| `primaryField` | No | Field key shown under the item title |
| `legacy` | No | `{ "v1Category" }`: the Liso v1 category this template replaces |
| `schemaOnly` | No | `true`: can be displayed, not created yet |

### Fields

`section`, `divider` and `spacer` are layout fields and need no `key`. Every other field needs a
unique `key` matching `^[a-z][a-z0-9_]*$`.

| Property | Meaning |
| --- | --- |
| `type` | A field type (below) |
| `key` | Unique within the template |
| `label`, `hint` | Display text |
| `sensitive` | Masked, and kept out of previews, logs and search snippets |
| `masked` | Hidden until revealed (defaults to `sensitive`) |
| `copyable` | Show a copy button |
| `required` | Must be filled |
| `default` | Default value; scanned for secrets |
| `choices` | `[{ "label", "value" }]`; required for `choices` fields |
| `min`, `max`, `step` | For `slider` and `number` |
| `validation` | `{ "pattern", "message" }`: a regex up to 200 characters with no nested quantifiers, backreferences or lookbehind |
| `generator` | A policy id for generated values |
| `autofill` | Role hint (below) |
| `legacy` | `{ "identifier", "reserved" }`: the Liso v1 field this one maps from |

**Field types.** The 24 Liso v1 types: `section`, `mnemonicSeed`, `textField`, `textArea`,
`richText`, `address`, `date`, `time`, `datetime`, `phone`, `email`, `url`, `password`, `totp`,
`pin`, `choices`, `coordinates`, `divider`, `spacer`, `tags`, `number`, `passport`, `toggle`,
`slider`. Liso adds `passkey`, `sshKey`, `file`, `hotp`, `cardNumber`, `monthYear` and
`secretText`.

`sensitive` defaults to true for `mnemonicSeed`, `password`, `totp`, `pin`, `passkey`, `sshKey`,
`hotp`, `cardNumber` and `secretText`.

**Autofill roles:** `username`, `email`, `password`, `newPassword`, `totp`, `url`, `name`,
`givenName`, `familyName`, `phone`, `address`, `postalCode`, `country`, `cardholder`,
`cardNumber`, `cardExpiry`, `cardCvc`, `birthDate`.

From the test fixtures:

```json
{
  "id": "com.example.ssh",
  "version": 1,
  "title": "SSH key",
  "fields": [
    { "key": "private_key", "type": "sshKey", "label": "Private key", "sensitive": true },
    { "key": "host", "type": "textField", "label": "Host" },
    { "key": "user", "type": "textField", "label": "User" }
  ]
}
```

### First-party template keys

Importers and audits often target these first-party templates:

| Template | Field keys |
| --- | --- |
| `liso.login` | `username`, `password`, `website`, `totp`, `email`, `note` |
| `liso.secure-note` | `note` |
| `liso.card` | `cardholder`, `number`, `expiry`, `cvc`, `brand`, `pin`, `issuer`, `phone`, `website`, `note` |
| `liso.identity` | `first_name`, `middle_name`, `last_name`, `birth_date`, `email`, `phone`, `address`, `company`, `job_title`, `passport_number`, `license_number`, `national_id`, `username`, `note` |
| `liso.ssh-key` | `private_key`, `public_key`, `passphrase`, `key_type`, `fingerprint`, `host`, `port`, `username`, `note` |

The rest are in
[`packs/core-vault`](https://github.com/Liso-Vault/liso/tree/main/packs/core-vault/dev.liso/templates).

## blueprints

A setup without values.

| Field | Meaning |
| --- | --- |
| `id`, `version`, `title` | Required |
| `description`, `icon` | Optional |
| `folders` | Up to 50 nested folders: `{ "name", "children" }` |
| `items` | Up to 200 placeholders: `{ "title", "template", "folder", "tags", "checklist" }`. `folder` is a path like `Parent/Child`. |
| `smartViews` | Up to 50 views: `{ "id", "title", "icon", "where" }`, where `where` is a [predicate](#predicates) |

Items never carry field values. Checklists (up to 30 lines of 200 characters) are scanned for
secrets.

```json
{
  "id": "com.example.starter",
  "version": 1,
  "title": "Starter",
  "folders": [
    { "name": "Home", "children": [{ "name": "Wifi" }] },
    { "name": "Work" }
  ],
  "items": [
    {
      "title": "Router admin",
      "template": "com.example.login",
      "folder": "Home/Wifi",
      "checklist": ["Write down the admin URL", "Change the default password"]
    },
    { "title": "Bank", "template": "liso.login" }
  ],
  "smartViews": [
    {
      "id": "weak",
      "title": "Weak",
      "where": { "lt": [{ "strength": { "fieldType": "password" } }, { "value": 3 }] }
    }
  ]
}
```

## domains

| Part | Rule |
| --- | --- |
| `equivalences: [{ id, owner, domains }]` | Sites that share a sign-in. Each domain must be a registrable domain (eTLD+1) and appear once. |
| `apps: [{ platform, id, domain }]` | A native app id and the site it belongs to |
| `formHints: [{ domain, path, fields: [{ selector, action, role, label }] }]` | `action` is `select` or `label` only. Hints never change where values are sent. |
| `passwordChange: [{ domain, url }]` | An `https://` URL on the same registrable domain as `domain` |
| `twoFactor: [{ domain, methods, docs }]` | `methods` from `totp`, `webauthn`, `sms`, `email`, `push`, `hardware` |

Registrable domains come from a pinned snapshot of the full Public Suffix List (ICANN and
PRIVATE sections). Nothing fetches the list at runtime.

Packs that are not first-party or gallery-reviewed get **suggestions only** for `equivalences`
and `apps`: the user confirms each one per item before it autofills. They may not include any
protected domain (high-value sites plus every core-domains entry).

```json
{
  "id": "com.example.domains",
  "version": 1,
  "equivalences": [
    { "id": "example", "owner": "Example Org", "domains": ["example.com", "example.net", "example.co.uk"] }
  ],
  "apps": [{ "platform": "android", "id": "com.example.app", "domain": "example.com" }],
  "formHints": [
    {
      "domain": "example.com",
      "path": "/login",
      "fields": [
        { "selector": "#user", "action": "select", "role": "username" },
        { "selector": "input[name='pw']", "action": "label", "label": "Password" }
      ]
    }
  ],
  "passwordChange": [
    { "domain": "example.com", "url": "https://accounts.example.com/change-password" }
  ],
  "twoFactor": [
    { "domain": "example.com", "methods": ["totp", "webauthn"], "docs": "https://example.com/help/2fa" }
  ]
}
```

## policies

Generator rules. `kind` is `password`, `passphrase` or `pin`. Every range needs
`min <= default <= max`, with `max` at most 1024.

| Kind | Fields |
| --- | --- |
| `password` | `length`, `lower`, `upper`, `digits`, `symbols`, `symbolSet`, `excludeAmbiguous`, `minEach` |
| `passphrase` | `wordlist`, `words`, `separator` (up to 3 characters), `capitalize`, `includeNumber` |
| `pin` | `length` |

```json
{
  "id": "liso.policy.password",
  "version": 1,
  "title": "Strong password",
  "kind": "password",
  "length": { "min": 12, "max": 128, "default": 20 },
  "lower": true,
  "upper": true,
  "digits": true,
  "symbols": true,
  "symbolSet": "!@#$%^&*-_=+?",
  "excludeAmbiguous": true,
  "minEach": 1
}
```

```json
{
  "id": "com.example.words",
  "version": 1,
  "title": "Words",
  "kind": "passphrase",
  "wordlist": "fixture-words",
  "words": { "min": 4, "max": 10, "default": 6 },
  "separator": "-",
  "capitalize": true
}
```

A `wordlist` reference is a local name (`wordlists/<name>.txt`) or `<pack-id>/<name>` for a
pack listed in `requires`.

## wordlists

Plain UTF-8 text in `wordlists/<name>.txt`, one word per line. EFF dice format
(`11111<TAB>abacus`) also works. Words must be unique. A list needs at least 1,024 words and at
most 1 MB.

## importers

A declarative mapping from a CSV or JSON export to items.

| Field | Required | Meaning |
| --- | --- | --- |
| `id`, `version`, `title` | Yes | The app shows `title` on the import card. "Name (Format)" puts the format on its own line. |
| `source` | Yes | Product name, up to 60 characters |
| `format` | Yes | `csv` or `json` |
| `rules` | Yes | Up to 30 rules, tried in order |
| `description` | No | Up to 500 characters |
| `detect` | No | `{ "columns": [...] }` (CSV, up to 30) or `{ "paths": [...] }` (JSON, up to 10) used by automatic detection |
| `csv` | No | `{ "delimiter": "," \| ";" \| "\t" \| "\|", "caseInsensitive": true }` |
| `json` | For JSON | `{ "root": "$.items[*]" }`: where the records are |
| `container` | No | `{ "type": "zip", "entry": "export.data" }`: the file inside a zip to read, by full path or by file name in any folder. Importers with the same `source` can share one zip (Dashlane's CSVs). |

### Rules

| Field | Meaning |
| --- | --- |
| `when` | Condition: `eq`, `in`, `exists`, `startsWith`, `and`, `or`, `not`. A rule without `when` matches everything. |
| `skip` | `true` drops matching records |
| `template` | Template id for the new item (required) |
| `title` | Value source for the item title (required) |
| `fields` | Map of template field key to value source (required) |
| `folder`, `favorite`, `tags` | Value sources |
| `createdAt`, `updatedAt` | Value sources, usually with `isoDate` or an epoch transform |
| `customFields` | `{ "from", "name", "value", "when", "sensitive" }` maps an array of name/value objects (JSON, or a CSV cell holding JSON). `when` keeps only matching objects; `sensitive` stores matching ones masked. |
| `unmapped` | `customFields` or `drop`: what happens to CSV columns no rule reads |

### Paths and values

- **Paths** are CSV column names, or JSON paths relative to the record: `a.b`, `a[0]`, `a[*]`,
  `*` (every value of an object), `a[?key=value]`. Paths starting with `$` read from the
  document root, and `^` from the enclosing object (`^.name` is the vault an item sits in). A
  CSV cell that holds JSON is read as `column[*]` or `column.key`.
- **URLs:** a URL field may hold several URLs, one per line. Each becomes an item URL; the first
  fills the field.
- **Value sources:**
  - `{ "from", "transforms", "default" }`. `from` may list alternatives; the first non-empty one
    wins.
  - `{ "const": "..." }`
  - `{ "concat": [...], "sep": ", " }`
  - `{ "lookup": { "from", "in", "key", "value" } }`
- **Transforms** (a fixed list): `trim`, `lower`, `upper`, `firstLine`, `nullIfEmpty`,
  `boolean`, `number`, `epochSecondsToIso`, `epochMillisToIso`, `isoDate`, `first`, `lines`,
  `host`, `httpsIfMissing`, `otpauthSecret`, `monthYear`. With an `arg`: `join`, `split`,
  `stripPrefix`, `afterFirst` (text after the first `arg`), written as
  `{ "name": "split", "arg": "," }`.

A CSV importer, from the core pack:

```json
{
  "id": "liso.import.lastpass-csv",
  "version": 1,
  "title": "LastPass (CSV)",
  "source": "LastPass",
  "format": "csv",
  "description": "LastPass's CSV export. Secure notes (url http://sn) become notes.",
  "detect": { "columns": ["url", "username", "password", "extra", "name", "grouping", "fav"] },
  "rules": [
    {
      "when": { "eq": { "path": "url", "value": "http://sn" } },
      "template": "liso.secure-note",
      "title": { "from": "name" },
      "folder": { "from": "grouping" },
      "favorite": { "from": "fav", "transforms": ["boolean"] },
      "fields": { "note": { "from": "extra" } },
      "unmapped": "drop"
    },
    {
      "template": "liso.login",
      "title": { "from": "name" },
      "folder": { "from": "grouping" },
      "favorite": { "from": "fav", "transforms": ["boolean"] },
      "fields": {
        "username": { "from": "username" },
        "password": { "from": "password" },
        "website": { "from": "url" },
        "totp": { "from": "totp" },
        "note": { "from": "extra" }
      },
      "unmapped": "drop"
    }
  ]
}
```

A JSON importer uses `json.root`, nested paths and lookups. An excerpt from
`liso.import.bitwarden-json`:

```json
{
  "format": "json",
  "json": { "root": "$.items[*]" },
  "detect": { "paths": ["$.items", "$.encrypted"] },
  "rules": [
    {
      "when": { "eq": { "path": "type", "value": "1" } },
      "template": "liso.login",
      "title": { "from": "name" },
      "folder": {
        "lookup": { "from": "folderId", "in": "$.folders[*]", "key": "id", "value": "name" }
      },
      "favorite": { "from": "favorite", "transforms": ["boolean"] },
      "fields": {
        "username": { "from": "login.username" },
        "password": { "from": "login.password" },
        "website": { "from": "login.uris[*].uri", "transforms": ["first"] },
        "totp": { "from": "login.totp" },
        "note": { "from": "notes" }
      },
      "customFields": { "from": "fields", "name": "name", "value": "value" }
    }
  ]
}
```

### Testing an importer

Put a small made-up export and the items it must produce in
`tests/importers/<name>/` (`input.csv` or `input.json`, plus `expected.json`). The first-party
importers are tested this way in
[`packs/core-importers/tests`](https://github.com/Liso-Vault/liso/tree/main/packs/core-importers/tests).
Never use real data.

When a product changes its export, add the new column names as `from` alternatives rather than
replacing the old ones, so older files keep working.

## audits

Health checks shown in Password Health.

| Field | Required | Meaning |
| --- | --- | --- |
| `id`, `version`, `title` | Yes | |
| `description` | Yes | Up to 500 characters |
| `severity` | Yes | `critical`, `high`, `medium`, `low` or `info` |
| `where` | Yes | A [predicate](#predicates) |
| `fix` | No | What to do, up to 500 characters |
| `templates` | No | Up to 100 template ids the audit applies to |

```json
{
  "id": "liso.audit.old-password",
  "version": 1,
  "title": "Old password",
  "description": "The password has not changed for more than a year.",
  "severity": "medium",
  "fix": "Change it.",
  "templates": ["liso.login"],
  "where": {
    "and": [
      { "exists": { "fieldType": "password" } },
      { "gt": [{ "age": "passwordUpdatedAt" }, { "value": 365 }] }
    ]
  }
}
```

### Predicates

Audits and smart views share one predicate language. It has no regular expressions and no code,
and allows at most 16 levels and 256 nodes.

- **Logic:** `and`, `or`, `not`, `const`.
- **Comparisons** on two operands: `eq`, `neq`, `lt`, `lte`, `gt`, `gte`, `startsWith`,
  `endsWith`, `contains` (case-insensitive for text). When an operand has several values (all
  password fields, all URLs), the comparison is true if any pair matches.
- **Other tests:** `exists: <operand>`, `in: { left, values }`, `hasTag`, `template: [ids]`.
- **Operands:**

| Operand | Value |
| --- | --- |
| `{ "field": "<key>" }` | A field by key |
| `{ "fieldType": "<type>" }` | Every field of a type |
| `{ "meta": "..." }` | `title`, `template`, `folder`, `tags`, `urls`, `favorite`, `protected`, `createdAt`, `updatedAt`, `passwordUpdatedAt` |
| `{ "age": "..." }` | Days since `createdAt`, `updatedAt` or `passwordUpdatedAt` |
| `{ "strength": <field ref> }` | Password strength, 0 to 4 |
| `{ "reuseCount": <field ref> }` | Other items with the same value |
| `{ "length": <field ref> }` | Length of the value |
| `{ "domainFlag": "..." }` | `twoFactor`, `twoFactor.totp`, `twoFactor.webauthn`, `twoFactor.sms`, `passwordChange` |
| `{ "value": ... }` | A string, number or boolean |

## looks: themes and icons

### Themes

| Field | Required | Meaning |
| --- | --- | --- |
| `id`, `version`, `title` | Yes | |
| `brightness` | Yes | `dark` or `light` |
| `tokens` | Yes | Colors as `#RRGGBB` or `#RRGGBBAA` |
| `pair` | No | The theme id of the other brightness |
| `default` | No | `true` for one theme at most |
| `radius` | No | Corner radius, 0 to 32 |
| `description` | No | Up to 500 characters |

Required tokens: `background`, `surface`, `primary`, `onPrimary`, `text`, `textMuted`,
`border`, `danger`, `warning`, `success`. Optional: `surfaceVariant`, `primaryVariant`,
`secondary`, `gradientStart`, `gradientEnd`.

Contrast is checked against WCAG: `text` on `background` and `surface`, and `onPrimary` on
`primary`, need at least 4.5:1; `primary` on `background` at least 3:1. Failures are warnings
(`theme.contrast`).

```json
{
  "id": "com.example.dark",
  "version": 1,
  "title": "Dark",
  "brightness": "dark",
  "pair": "com.example.light",
  "tokens": {
    "background": "#141414",
    "surface": "#1E1E1E",
    "primary": "#02F297",
    "onPrimary": "#062A1C",
    "text": "#F2F2F2",
    "textMuted": "#A0A0A0",
    "border": "#2A2A2A",
    "danger": "#FF5C5C",
    "warning": "#FFC145",
    "success": "#02F297"
  }
}
```

### Icons

SVG files up to 64 KB in `looks/icons/`, drawn only as images and never inlined into a page.

- **Allowed:** shape, group, gradient, clip and mask elements with presentation attributes.
  `href` and `url()` may only point at `#id`.
- **Rejected:** `script`, `foreignObject`, `style` elements, `image`, `a`, animation elements,
  any `on*` attribute, external references, `javascript:` and `data:` values, DOCTYPE, entities
  other than the five XML ones, CDATA and processing instructions.

```xml
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><title>Hello</title><rect x="3" y="4" width="18" height="16" rx="2" fill="none" stroke="#02F297" stroke-width="2"/><path d="M7 9h10M7 13h6" stroke="#02F297" stroke-width="2" stroke-linecap="round"/></svg>
```

## cli-plugins

`liso run` recipes that pass an item's fields to a program.

| Field | Required | Meaning |
| --- | --- | --- |
| `id`, `version`, `title` | Yes | |
| `command` | Yes | A bare program name, up to 64 characters |
| `template` | Yes | The template whose items this recipe runs with |
| `env` | No | Up to 30: `{ "name", "field", "optional" }`. `name` matches `^[A-Z_][A-Z0-9_]*$`. |
| `flags` | No | Up to 30: `{ "flag", "field", "optional" }`. `flag` matches `^--?[A-Za-z0-9][A-Za-z0-9-]*$`. |
| `description`, `docs` | No | Text and a docs URL |

Values go into the child's environment or arguments directly, never through a shell and never
into files. Blocked variable names include `PATH`, `HOME`, `SHELL`, `LD_*`, `DYLD_*`,
`NODE_OPTIONS`, `PYTHONPATH`, `GIT_SSH_COMMAND` and `LISO_*` (`cli.env-blocked`).

```json
{
  "id": "com.example.cli-ssh",
  "version": 1,
  "title": "SSH",
  "command": "ssh",
  "template": "com.example.ssh",
  "env": [{ "name": "EXAMPLE_USER", "field": "user" }],
  "flags": [{ "flag": "-l", "field": "user", "optional": true }]
}
```

## Trust levels

| Trust | Who | Effect |
| --- | --- | --- |
| `first-party` | Packs in the Liso repository | May use `dev.liso.*` and `liso.*`; equivalences drive autofill |
| `reviewed` | Gallery entries pinned to a reviewed commit | Equivalences drive autofill; protected domains allowed |
| `third-party` | Anything else (default) | Equivalences are suggestions only; protected domains rejected |

## Limits and security checks

| Check | Codes |
| --- | --- |
| At most 400 files, 10 MB in total, 2 MB per file | `file.too-many`, `file.too-large`, `file.size` |
| No absolute paths, `..`, backslashes or control characters; no symlinks; no case-only duplicates | `path.unsafe`, `path.symlink`, `path.duplicate` |
| No secret-like values (cloud keys, tokens, private keys, JWTs, otpauth secrets, credentials in URLs, seed phrases, long high-entropy or hex strings) in templates, blueprints, policies, importers, audits, CLI recipes or `pack.json` | `secret.literal` |
| SVG allow list | `svg.unsafe`, `svg.invalid` |
| Domain trust and eTLD+1 rules | `domain.hijack`, `domain.not-registrable`, `domain.duplicate`, `domain.change-url-mismatch`, `domain.suggestion-only` (notice) |
| Reserved namespaces | `id.reserved` |
| Regex safety | `regex.invalid`, `regex.unsafe` |

## Validation codes

Every code pack-check and the app can report:

| Area | Codes |
| --- | --- |
| Files and paths | `file.too-many`, `file.too-large`, `file.size`, `path.unsafe`, `path.symlink`, `path.duplicate`, `path.unknown` |
| Manifests | `json.invalid`, `plugin.missing`, `plugin.schema`, `plugin.unknown-field`, `plugin.extension-missing`, `pack.missing`, `pack.schema`, `pack.kinds-mismatch` |
| Documents | `schema.invalid`, `id.duplicate`, `id.reserved`, `ref.unresolved`, `range.invalid` |
| Templates | `template.key-missing`, `template.key-duplicate`, `template.primary-field`, `template.choices-missing` |
| Safety | `regex.invalid`, `regex.unsafe`, `secret.literal`, `svg.unsafe`, `svg.invalid` |
| Domains | `domain.not-registrable`, `domain.hijack`, `domain.duplicate`, `domain.suggestion-only`, `domain.change-url-mismatch` |
| Other kinds | `wordlist.invalid`, `predicate.limits`, `importer.config`, `cli.env-blocked`, `cli.duplicate`, `theme.contrast`, `theme.default-multiple` |
| Agent Plugins parts | `skill.invalid`, `mcp.schema` |

Each issue has a severity (`error`, `warning` or `info`), a message and, when it belongs to one,
the file's path inside the pack.

## Checking

```sh
pack-check [--strict] [--json] [--trust first-party|reviewed|third-party] [--context <dir>]... <dir>...
```

The exit code is 0 when every pack passes. See
[Content packs](/guide/content-packs#_5-validate) for how to run it today.

## Related

- [Content packs](/guide/content-packs)
- [Import from another manager](/guide/migration)
- [Generator and health](/guide/generator-and-health)
- [CLI reference](/guide/cli-reference)
