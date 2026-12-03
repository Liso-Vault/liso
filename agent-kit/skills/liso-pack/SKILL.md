---

name: liso-pack
description: Build, check and publish a Liso Content Pack (templates, blueprints, domains, generator policies, importers, audits, themes, CLI recipes). Use when creating or editing anything under packs/, examples/ or a third-party pack repo.
---

# Building a Liso Content Pack

A pack is an Agent Plugins 1.0 folder with Liso's data in `dev.liso/`. It is plain JSON, text and
SVG: no code runs. The full format is `packages/pack-formats/FORMAT.md`; JSON Schemas are in
`packages/pack-formats/schemas/`. Start by copying `examples/hello-pack`.

```text
my-pack/
├── plugin.json            Agent Plugins envelope + extensions["dev.liso"] = {"pack": "dev.liso/pack.json"}
├── README.md
└── dev.liso/
    ├── pack.json          format "liso.pack", version 1, id, title, summary, icon, kinds
    ├── templates/*.json   item templates (typed fields)
    ├── blueprints/*.json  folders, placeholder items, checklists, smart views (never values)
    ├── domains/*.json     equivalences, app links, form hints, password-change URLs, 2FA flags
    ├── policies/*.json    password / passphrase / PIN generator rules
    ├── wordlists/*.txt    UTF-8, one word per line (EFF "11111<TAB>word" accepted)
    ├── importers/*.json   CSV/JSON column mappings with a fixed list of transforms
    ├── audits/*.json      health checks in the safe predicate language
    ├── looks/themes/*.json, looks/icons/*.svg
    └── cli-plugins/*.json `liso run` env and flag bindings
```

## Rules that fail a check

- `kinds` in `pack.json` must equal the file counts in each folder.
- Ids: pack ids are reverse-domain (`com.example.hello`); item ids use your own prefix
  (`com.example.hello.library-card`). `dev.liso.*` and `liso.*` are reserved for first-party packs.
  Refer to built-in templates such as `liso.login` freely.
- No secret-looking values anywhere (keys, tokens, private keys, otpauth secrets, seed phrases,
  high-entropy strings). Blueprints hold titles, templates and checklists only.
- Domain equivalences from third-party packs are suggestions only, and may not touch protected
  domains (banks, email, big platforms). Password-change URLs must be https and on the same
  registrable domain (eTLD+1) as their site. Form hints can only `select` or `label` a field.
- SVG icons: an allow list of shape elements and attributes, `#id` references only; no script,
  `foreignObject`, event handlers, external `href`/`url()`, DOCTYPE or entities.
- Validation regexes must compile and avoid nested quantifiers, backreferences and lookbehind.
- CLI recipes name a bare command and may not set `PATH`, `LD_*`, `DYLD_*`, `NODE_OPTIONS` and
  other blocked variables.
- Limits: 400 files, 10 MB, 2 MB per file; no symlinks, `..` or absolute paths.

## Check it

```sh
npx @liso/pack-check --strict my-pack          # third-party trust (default)
npx @liso/pack-check --strict --json my-pack   # machine-readable result
```

In this repo: `pnpm packs:check` checks every first-party pack together (cross-pack references are
resolved), and `dart test dart/liso_packs` runs the same rules in Dart. In CI, use the
`.github/actions/pack-check` action.

Importers: add a made-up sample export under `tests/importers/<name>/input.csv|json` and the
expected items in `expected.json`; the Dart test runs the engine over it.

Agent skills you ship inside a pack are never shown to `liso mcp` clients as tool descriptions.
