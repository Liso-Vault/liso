# @liso/pack-formats

The Liso Content Pack format: zod schemas (the source of truth, in `src/`), their JSON Schema
export (`schemas/*.schema.json`, also used by the Dart validator), and shared rule data in `data/`
(the Public Suffix List used for autofill, and the protected-domain list).

- **Format reference:** [FORMAT.md](FORMAT.md): layout, `plugin.json` and `dev.liso/pack.json`,
  every kind (templates, blueprints, domains, policies and wordlists, importers, audits, looks,
  CLI plugins), security checks and trust levels.
- **Validator:** [@liso/pack-check](../pack-check/README.md).
- **Example:** [examples/hello-pack](../../examples/hello-pack).

```sh
pnpm --filter @liso/pack-formats gen         # rebuild, regenerate JSON Schemas and protected domains
pnpm --filter @liso/pack-formats typecheck
pnpm --filter @liso/pack-formats test        # runs the shared fixtures
```

`data/psl.json` is generated from the pinned Public Suffix List (https://publicsuffix.org,
Mozilla Public License 2.0) next to it.

License: Apache-2.0.
