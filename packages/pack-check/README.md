# @liso/pack-check

Validates Liso Content Packs with the same rules the Liso app, the `liso` CLI and the pack gallery
apply. The Dart validator in `dart/liso_packs` reports the same issue codes.

```sh
pack-check [--strict] [--json] [--trust first-party|reviewed|third-party] [--context <dir>]... <dir>...
```

- `--strict` turns warnings into errors (use it in CI).
- `--trust` defaults to `third-party`; only packs in this repository are `first-party`, and
  gallery entries are checked as `reviewed`.
- `--context <dir>` resolves template and wordlist references against other packs; several folders
  given at once are checked together.
- `--json` prints a machine-readable report. The exit code is 0 when every pack passes.

## Use it

The npm package is coming soon. Until then, run it from a clone of this repository:

```sh
pnpm install
pnpm --filter @liso/pack-check build
node packages/pack-check/dist/src/cli.js --strict path/to/your-pack
node packages/pack-check/scripts/check-repo.mjs     # every pack in this repository
```

In GitHub Actions, see [`.github/actions/pack-check`](../../.github/actions/pack-check/action.yml).
The format itself is documented in [@liso/pack-formats](../pack-formats/FORMAT.md).

## Develop

```sh
pnpm --filter @liso/pack-check typecheck
pnpm --filter @liso/pack-check test
```

License: Apache-2.0.
