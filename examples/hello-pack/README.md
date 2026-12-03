# hello-pack

A minimal [Liso Content Pack](../../packages/pack-formats/FORMAT.md) to copy when you start your
own. It is checked as a third-party pack:

```sh
npx @liso/pack-check --strict examples/hello-pack
```

- `plugin.json`: the Agent Plugins 1.0 envelope, with `extensions["dev.liso"]`.
- `dev.liso/pack.json`: the pack manifest (`kinds` must match the folders).
- `dev.liso/templates/library-card.json`: a template. Ids outside `liso.` are yours; use your own
  reverse-domain prefix.
- `dev.liso/policies/pin4.json`, `dev.liso/audits/...`, `dev.liso/looks/icons/hello.svg`.
