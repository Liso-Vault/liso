# Liso pack gallery

`packs.json` lists the Content Packs the Liso app shows in its pack directory. Today it holds the
first-party packs from `packs/`, which also ship inside the app (`"bundled": true`). The community
gallery opens in Liso 2.1.

## Entry format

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

`id`, `plugin`, `version`, `title`, `summary`, `icon` and `kinds` must match the pack's
`plugin.json` and `dev.liso/pack.json`. First-party entries leave `commit` null because they are
read from this repository at the release commit.

## Submitting a pack

1. Build it with the [pack format](../packages/pack-formats/FORMAT.md) (start from
   `examples/hello-pack`) and make `npx @liso/pack-check --strict <dir>` pass. The
   [GitHub Action](../.github/actions/pack-check/action.yml) runs the same check in your repo.
2. Open a pull request adding one entry to `packs.json`, pinned to the exact commit you want
   reviewed. Updates are new pull requests with a new commit.
3. Review checks the pack with `--trust reviewed`. Reviewed packs may provide domain equivalences
   that drive autofill; packs installed from a link without review stay `third-party`, so their
   equivalences are suggestions the user must confirm per item.

## Signing

Before the community gallery opens, each release publishes a `manifest.json` with the sha256 of
every file of every listed pack, signed with an offline Ed25519 key (docs/PLAN.md §7 rule 7).
The app refuses gallery packs whose files do not match the signed manifest.
