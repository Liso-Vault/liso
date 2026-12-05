# Liso Content Pack format, version 1

A Content Pack adds templates, folder plans, domain knowledge, generator rules, importers, health
checks, themes and `liso run` recipes to Liso. It is data only: JSON, UTF-8 text and SVG. The vault
never runs code from a pack.

The zod schemas in `src/` are the source of truth; `schemas/*.schema.json` are their JSON Schema
(draft 2020-12) export, which the Dart validator also uses. `@liso/pack-check` (TypeScript) and
`dart/liso_packs` apply the same rules and report the same issue codes (`src/codes.ts`); both are
tested against `fixtures/`.

## Layout

```text
<pack>/
├── plugin.json                  Agent Plugins 1.0 envelope (required)
├── mcp.json, skills/<name>/SKILL.md   optional, standard Agent Plugins parts
├── README.md, LICENSE, NOTICE, CHANGELOG.md
├── tests/                       anything (importer samples, ...); never installed
└── dev.liso/
    ├── pack.json                pack manifest (required when dev.liso/ exists)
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

File names match `^[A-Za-z0-9][A-Za-z0-9._-]*$`. Any other file under `dev.liso/` is an error;
unknown files elsewhere are warnings (errors with `--strict`).

## plugin.json

The [Agent Plugins](https://agent-plugins.org) 1.0 manifest. Liso's object lives in
`extensions["dev.liso"]`; other apps ignore it and still use the pack's skills and MCP servers.

```json
{
  "$schema": "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json",
  "name": "hello-pack",
  "version": "1.0.0",
  "description": "A minimal example pack.",
  "author": { "name": "Example Author", "url": "https://example.com" },
  "license": "Apache-2.0",
  "extensions": { "dev.liso": { "pack": "dev.liso/pack.json", "minAppVersion": "2.0.0" } }
}
```

`name` is lowercase letters, digits, dots and dashes; `version` is semver. A folder without
`dev.liso/` is checked as a plain Agent Plugin (skills and `mcp.json` only).

## dev.liso/pack.json

```json
{
  "format": "liso.pack",
  "version": 1,
  "id": "com.example.hello",
  "title": "Hello pack",
  "summary": "A library card template to copy from.",
  "icon": "looks/icons/hello.svg",
  "kinds": { "templates": 1, "policies": 1, "audits": 1, "icons": 1 },
  "requires": ["dev.liso.core-wordlists"],
  "highlights": ["com.example.hello.library-card"]
}
```

- `id`: reverse-domain, lowercase. `dev.liso.*` is reserved for first-party packs.
- `icon`: a built-in icon name (`[a-z0-9-]+`) or `looks/icons/<file>.svg` inside the pack.
- `kinds`: file counts per kind (`templates`, `blueprints`, `domains`, `policies`, `wordlists`,
  `importers`, `audits`, `themes`, `icons`, `cliPlugins`); must match the folders exactly.
- `requires`: packs whose wordlists this pack refers to as `<pack-id>/<name>`.

## Ids and references

Every document has an `id` (`^[a-z0-9][a-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9_-]*)+$`) unique within the
pack, and a `version` (integer, bump on change). Ids starting with `liso.` are first-party. Use your
own prefix, ideally your pack id (`com.example.hello.library-card`).

References to templates, policies and icons must resolve inside the pack, or point at the
first-party catalog that ships with the app (`liso.*`, for example `liso.login`). When pack-check is
given other packs as context (`--context <dir>`, or several folders at once), `liso.*` references
must resolve there too, field keys included.

## Kinds

### templates

An item type: an ordered list of fields. `section`, `divider` and `spacer` are layout fields and
need no `key`; every other field needs a unique `key` (`^[a-z][a-z0-9_]*$`).

| Property             | Meaning                                                                                                                                                                                                                                                                                                                                                                               |
| -------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `type`               | One of the 24 Liso v1 types (`section`, `mnemonicSeed`, `textField`, `textArea`, `richText`, `address`, `date`, `time`, `datetime`, `phone`, `email`, `url`, `password`, `totp`, `pin`, `choices`, `coordinates`, `divider`, `spacer`, `tags`, `number`, `passport`, `toggle`, `slider`) or a v2 type (`passkey`, `sshKey`, `file`, `hotp`, `cardNumber`, `monthYear`, `secretText`). |
| `label`, `hint`      | Display text.                                                                                                                                                                                                                                                                                                                                                                         |
| `sensitive`          | Masked, excluded from previews, logs and search snippets. Defaults to true for `mnemonicSeed`, `password`, `totp`, `pin`, `passkey`, `sshKey`, `hotp`, `cardNumber`, `secretText`.                                                                                                                                                                                                    |
| `masked`             | Hidden until revealed (defaults to `sensitive`).                                                                                                                                                                                                                                                                                                                                      |
| `copyable`           | Show a copy button.                                                                                                                                                                                                                                                                                                                                                                   |
| `required`           | Must be filled.                                                                                                                                                                                                                                                                                                                                                                       |
| `default`            | Default value; scanned for secrets.                                                                                                                                                                                                                                                                                                                                                   |
| `choices`            | `[{label, value}]`, required for `choices`.                                                                                                                                                                                                                                                                                                                                           |
| `min`, `max`, `step` | For `slider` and `number`.                                                                                                                                                                                                                                                                                                                                                            |
| `validation`         | `{pattern, message}`: a regex, at most 200 characters, no nested quantifiers, backreferences or lookbehind.                                                                                                                                                                                                                                                                           |
| `generator`          | A policy id for generated values.                                                                                                                                                                                                                                                                                                                                                     |
| `autofill`           | Role hint: `username`, `email`, `password`, `newPassword`, `totp`, `url`, `name`, `givenName`, `familyName`, `phone`, `address`, `postalCode`, `country`, `cardholder`, `cardNumber`, `cardExpiry`, `cardCvc`, `birthDate`.                                                                                                                                                           |
| `legacy`             | `{identifier, reserved}`: the Liso v1 field this one maps from.                                                                                                                                                                                                                                                                                                                       |

Template-level: `title`, `description`, `icon`, `category`, `primaryField` (shown under the title),
`legacy: {v1Category}`, `schemaOnly` (can be displayed, not created yet).

### blueprints

A setup without values: `folders` (nested, by name), placeholder `items`
(`{title, template, folder, tags, checklist}`, folder as `Parent/Child`) and `smartViews`
(`{id, title, icon, where}` with a predicate). Items can never carry field values; checklists are
scanned for secrets.

### domains

| Part                                                                     | Rule                                                                                                                                                                                                                                                                                                                   |
| ------------------------------------------------------------------------ | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `equivalences: [{id, owner, domains}]`                                   | Each domain must be a registrable domain (eTLD+1) and appear once. Packs that are not first-party or gallery-reviewed get **suggestions only** (the user confirms per item before autofill), and may not include any protected domain (`data/protected-domains.json`: high-value sites plus every core-domains entry). |
| `apps: [{platform, id, domain}]`                                         | Native app id to site. Same protected-domain rule.                                                                                                                                                                                                                                                                     |
| `formHints: [{domain, path, fields: [{selector, action, role, label}]}]` | `action` is `select` or `label` only. Hints never change where values are sent.                                                                                                                                                                                                                                        |
| `passwordChange: [{domain, url}]`                                        | `https://` URL on the same registrable domain as `domain`.                                                                                                                                                                                                                                                             |
| `twoFactor: [{domain, methods, docs}]`                                   | `methods` from `totp`, `webauthn`, `sms`, `email`, `push`, `hardware`.                                                                                                                                                                                                                                                 |

Registrable domains come from the full Public Suffix List (ICANN and PRIVATE sections, with
wildcard `*.` and exception `!` rules; unknown TLDs use the PSL default rule `*`). The pinned
snapshot is `data/public_suffix_list.dat`; `scripts/gen-psl.mjs` turns it into `data/psl.json`
(`{"icann": [rule...], "private": [rule...], "sha256": <of the .dat>, ...}`, rules in PSL syntax,
lowercase IDNA A-labels, sorted). The matcher is `src/psl.ts`; the shared cases are
`fixtures/vectors.json` → `registrable`. Nothing fetches the list at runtime: to update it,
replace the `.dat` with a newer copy of `https://publicsuffix.org/list/public_suffix_list.dat`
and rerun the script (`pnpm --filter @liso/pack-formats gen` also re-embeds it for Dart
`liso_packs`).

The Public Suffix List is © its contributors and is distributed under the Mozilla Public License
2.0 (https://mozilla.org/MPL/2.0/); `data/public_suffix_list.dat` keeps its original notice and
`data/psl.json` is derived from it unmodified apart from the IDNA conversion.

### policies and wordlists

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

`kind` is `password`, `passphrase` (`wordlist`, `words`, `separator`, `capitalize`,
`includeNumber`) or `pin` (`length`). Ranges need `min <= default <= max`. A wordlist ref is a local
name (`wordlists/<name>.txt`) or `<pack-id>/<name>` for a pack in `requires`. Wordlists are UTF-8,
one word per line, optionally EFF dice format (`11111<TAB>abacus`), unique, at least 1,024 words and
at most 1 MB.

### importers

A declarative mapping from a CSV or JSON export to items.

```json
{
  "id": "liso.import.chrome-csv",
  "version": 1,
  "title": "Chrome (CSV)",
  "source": "Google Chrome",
  "format": "csv",
  "csv": { "delimiter": ",", "caseInsensitive": false },
  "detect": { "columns": ["name", "url", "username", "password"] },
  "rules": [
    {
      "template": "liso.login",
      "title": { "from": ["name", "url"], "transforms": ["host"] },
      "fields": {
        "username": { "from": "username" },
        "password": { "from": "password" },
        "website": { "from": "url" }
      },
      "unmapped": "drop"
    }
  ]
}
```

- JSON importers set `json.root` (for example `$.items[*]`); `container: {type: "zip", entry}` names
  the file the app reads from a zip (1PUX, Proton Pass, Dashlane), by full path or by file name in
  any folder. Several importers from the same `source` can share one zip.
- Paths: CSV column names, or JSON paths relative to the record: `a.b`, `a[0]`, `a[*]`, `*` (every
  value of an object), `a[?key=value]`. Paths starting with `$` read from the document root; `^`
  reads from the enclosing object (`^.name`, `^^.attrs`). A CSV cell holding JSON is read as
  `column[*]` or `column.key`.
- Several URLs in a URL field (newline-separated) all become item URLs; the first fills the field.
- Value sources: `{from, transforms, default}` (`from` may list alternatives; the first non-empty
  wins), `{const}`, `{concat: [...], sep}`, `{lookup: {from, in, key, value}}`.
- Transforms, a fixed list: `trim`, `lower`, `upper`, `firstLine`, `nullIfEmpty`, `boolean`,
  `number`, `epochSecondsToIso`, `epochMillisToIso`, `isoDate`, `first`, `lines`, `host`,
  `httpsIfMissing`, `otpauthSecret`, `monthYear`, and with an `arg`: `join`, `split`,
  `stripPrefix`, `afterFirst`.
- Rules are tried in order; `when` conditions use `eq`, `in`, `exists`, `startsWith`, `and`, `or`,
  `not`. `skip: true` drops matching records. CSV columns no rule reads become custom fields unless
  `unmapped` is `drop`; `customFields: {from, name, value, when, sensitive}` maps arrays of
  name/value objects (`when` keeps matching objects, `sensitive` masks them).

### audits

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

The predicate language (also used by smart views):

- Logic: `and`, `or`, `not`, `const`.
- Comparisons on two operands: `eq`, `neq`, `lt`, `lte`, `gt`, `gte`, `startsWith`, `endsWith`,
  `contains` (case-insensitive for text). When an operand has several values (all password fields,
  all URLs) the comparison is true if any pair matches.
- `exists: <operand>`, `in: {left, values}`, `hasTag`, `template: [ids]`.
- Operands: `{field}`, `{fieldType}`, `{meta: title|template|folder|tags|urls|favorite|protected|createdAt|updatedAt|passwordUpdatedAt}`,
  `{age: createdAt|updatedAt|passwordUpdatedAt}` (days), `{strength: <field ref>}` (0 to 4),
  `{reuseCount: <field ref>}` (other items with the same value), `{length: <field ref>}`,
  `{domainFlag: twoFactor|twoFactor.totp|twoFactor.webauthn|twoFactor.sms|passwordChange}`,
  `{value: <string|number|boolean>}`.
- No regular expressions, no code. At most 16 levels and 256 nodes.

### looks

Themes: `brightness` (`dark` or `light`), optional `default`, `pair` (the other-brightness theme)
and `radius`, and `tokens` as `#RRGGBB` or `#RRGGBBAA`: `background`, `surface`, `primary`,
`onPrimary`, `text`, `textMuted`, `border`, `danger`, `warning`, `success` (required),
`surfaceVariant`, `primaryVariant`, `secondary`, `gradientStart`, `gradientEnd` (optional).
Contrast is checked (WCAG): `text` on `background` and `surface` and `onPrimary` on `primary` at
least 4.5:1, `primary` on `background` at least 3:1; failures are warnings.

Icons: SVG up to 64 KB, drawn only as images (never inlined into a DOM). Allowed: shape, group,
gradient, clip and mask elements with presentation attributes; `href` and `url()` only to `#id`.
Rejected: `script`, `foreignObject`, `style` elements, `image`, `a`, animation elements, any `on*`
attribute, external references, `javascript:`/`data:` values, DOCTYPE, entities other than the five
XML ones, CDATA and processing instructions.

### cli-plugins

`liso run` recipes: `command` (a bare program name), `template`, `env: [{name, field, optional}]`
and `flags: [{flag, field, optional}]`. Values go into the child's environment or argv directly,
never through a shell, and never into files. Blocked variables include `PATH`, `HOME`, `SHELL`,
`LD_*`, `DYLD_*`, `NODE_OPTIONS`, `PYTHONPATH`, `GIT_SSH_COMMAND` and `LISO_*`
(`data/rules.json`).

## Security checks

| Check                                                                                                                                                                                                                                | Code                                                                                                                           |
| ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------ |
| At most 400 files, 10 MB in total, 2 MB per file                                                                                                                                                                                     | `file.too-many`, `file.too-large`, `file.size`                                                                                 |
| No absolute paths, `..`, backslashes or control characters; no symlinks; no case-only duplicates                                                                                                                                     | `path.unsafe`, `path.symlink`, `path.duplicate`                                                                                |
| No secret-like values (cloud keys, tokens, private keys, JWTs, otpauth secrets, credentials in URLs, seed phrases, long high-entropy or hex strings) in templates, blueprints, policies, importers, audits, CLI recipes or pack.json | `secret.literal`                                                                                                               |
| SVG allow list                                                                                                                                                                                                                       | `svg.unsafe`, `svg.invalid`                                                                                                    |
| Domain trust and eTLD+1 rules                                                                                                                                                                                                        | `domain.hijack`, `domain.not-registrable`, `domain.duplicate`, `domain.change-url-mismatch`, `domain.suggestion-only` (notice) |
| Reserved namespaces                                                                                                                                                                                                                  | `id.reserved`                                                                                                                  |
| Regex safety                                                                                                                                                                                                                         | `regex.invalid`, `regex.unsafe`                                                                                                |

## Trust levels

| Trust         | Who                                         | Effect                                                         |
| ------------- | ------------------------------------------- | -------------------------------------------------------------- |
| `first-party` | Packs in this repository                    | May use `dev.liso.*` / `liso.*`; equivalences drive autofill.  |
| `reviewed`    | Gallery entries pinned to a reviewed commit | Equivalences drive autofill; protected domains allowed.        |
| `third-party` | Anything else (default)                     | Equivalences are suggestions only; protected domains rejected. |

## Checking

```sh
npx @liso/pack-check [--strict] [--json] [--trust first-party|reviewed|third-party] [--context <dir>]... <dir>...
```

Exit code 0 when every pack passes. In Dart: `PackValidator.checkDirectory(dir, strict: true)`, or
`PackRegistry().loadDirectory(dir)` to validate and load.

## Changing the format

Edit the zod schemas or `data/*.json`, then run `pnpm --filter @liso/pack-formats gen` to rewrite
`schemas/`, `data/protected-domains.json` and the Dart copy
(`dart/liso_packs/lib/src/generated/shared_data.g.dart`). Add a fixture under `fixtures/` with its
expected codes in `fixtures/expectations.json`; both test suites must agree.
