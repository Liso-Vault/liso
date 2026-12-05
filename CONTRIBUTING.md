# Contributing to Liso

Thanks for helping build Liso. Bug reports, fixes, tests, documentation, translations and Content
Packs are welcome in every folder of this repository. Each folder's `LICENSE` file says which
license your contribution is published under ([LICENSING.md](LICENSING.md)).

- **Found a bug or want a feature?** [Open an issue](https://github.com/Liso-Vault/liso/issues/new/choose).
  Search first; add a thumbs-up to an existing issue instead of a duplicate.
- **Have a question or an idea to discuss?** Use
  [Discussions](https://github.com/Liso-Vault/liso/discussions).
- **Found a security issue?** Do **not** open an issue or discussion. Follow
  [SECURITY.md](SECURITY.md).

For anything larger than a small fix, please open an issue or discussion first so we can agree on
the approach before you spend time on it.

## How pull requests work

This repository is published from Liso's private development repository, one sync commit at a
time. Pull requests are reviewed here as usual, but they are merged through that repository:

1. Fork `Liso-Vault/liso` and open a pull request against `main`.
2. Sign the [CLA](CLA.md) once by commenting on your pull request:
   "I have read the Liso CLA (CLA.md) and I agree to it."
3. CI runs on your pull request (see [Checks](#checks)). A maintainer reviews it.
4. When it is accepted, the maintainer imports your commits, keeps you as the author or
   `Co-authored-by`, runs the full test suite, and publishes it in the next sync. Your pull
   request is then closed with a link to the sync commit.

## Development setup

| Tool            | Version            | Used for                                                       |
| --------------- | ------------------ | -------------------------------------------------------------- |
| Node.js         | 24+ (`.nvmrc`)     | TypeScript packages, browser extension, sync server, Wrangler  |
| pnpm            | 12                 | JavaScript workspace                                           |
| Dart            | 3.14+ (stable)     | `dart/` packages and the `liso` CLI                            |
| Flutter         | 3.50+ (stable)     | The app in `client/`                                           |
| C toolchain     | any recent         | libsodium and SQLite are built from source by Dart build hooks |

```sh
git clone https://github.com/<you>/liso.git && cd liso
npm install -g pnpm@12   # if you don't have pnpm yet
pnpm install
```

### TypeScript packages (`packages/*`)

```sh
pnpm typecheck
pnpm test
pnpm --filter @liso/crypto-ts test     # one package
pnpm exec biome check --write <files>  # lint and format the files you changed
```

### Browser extension (`apps/extension`)

```sh
pnpm --filter @liso/extension dev      # Chrome with reload; dev:firefox for Firefox
pnpm --filter @liso/extension typecheck
pnpm --filter @liso/extension test
pnpm --filter @liso/extension build
```

See [apps/extension/README.md](apps/extension/README.md) for loading the unpacked build.

### Sync server (`server/sync`)

```sh
cp server/sync/.dev.vars.example server/sync/.dev.vars   # fill in TOKEN_SECRET and SETUP_CODE
pnpm --dir server/sync migrate:local
pnpm --dir server/sync dev                                # http://localhost:8787/v1/meta
pnpm --filter @liso/sync-server typecheck
pnpm --filter @liso/sync-server test                      # Workers runtime via Miniflare
```

### Dart packages and CLI (`dart/`)

`dart/` is a pub workspace. Run commands from `dart/`:

```sh
cd dart
dart pub get
dart analyze --fatal-infos
(cd liso_crypto && dart test)          # each package from its own folder: liso_crypto,
                                       # liso_contracts, liso_packs, liso_legacy_v1, liso_sdk, cli
dart run cli/bin/liso.dart --help      # run the CLI from source
```

The first test run compiles libsodium (about 30 seconds). See
[dart/cli/README.md](dart/cli/README.md) for building a CLI bundle.

### Flutter app (`client/`)

```sh
cd client
cp dart_defines/liso.debug.example.json dart_defines/liso.debug.json
flutter pub get
flutter run --dart-define-from-file=dart_defines/liso.debug.json
flutter analyze
flutter test
```

On Android add `--flavor foss` (open source build, UnifiedPush) or `--flavor play` (Google Play,
FCM): `flutter run --flavor foss --dart-define-from-file=dart_defines/liso.debug.json`.

The `dart_defines/*.json` files are gitignored; never commit them. The integration test in
`test/integration/` starts the local sync server with Wrangler and is skipped when Wrangler or
`server/sync/.dev.vars` is missing (or with `LISO_SKIP_INTEGRATION=1`). See
[client/README.md](client/README.md) for the web build.

### Content Packs (`packs/`, `examples/`, `agent-kit/`)

```sh
pnpm --filter @liso/pack-check build
node packages/pack-check/scripts/check-repo.mjs                    # every pack in this repo
node packages/pack-check/dist/src/cli.js --strict path/to/my-pack  # one pack, third-party trust
```

After changing a first-party pack, regenerate the copies bundled in the app and the CLI (tests fail
while they are stale):

```sh
(cd client && dart run tool/bundle_packs.dart)
(cd dart && dart run cli/tool/bundle_packs.dart)
```

The pack format is documented in [packages/pack-formats/FORMAT.md](packages/pack-formats/FORMAT.md);
start from [examples/hello-pack](examples/hello-pack).

## Checks

CI runs on every pull request, only for the parts you changed:

| Job          | Runs                                                                 |
| ------------ | -------------------------------------------------------------------- |
| TypeScript   | `pnpm -r typecheck` and `pnpm -r test` (packages and extension)      |
| Sync server  | typecheck and Vitest in the Workers runtime                          |
| Dart         | `dart analyze --fatal-infos` and `dart test` for every package       |
| Flutter      | `flutter analyze` and `flutter test` in `client/`                    |
| Packs        | `pack-check --strict` on every pack                                  |
| CodeQL       | JavaScript/TypeScript and GitHub Actions analysis                    |

Run the matching commands above before you push.

## Code style

- **Dart and Flutter:** `dart format` on the files you touch, and no analyzer warnings or infos
  (`dart analyze --fatal-infos`, `flutter analyze`). The lint sets live in
  `analysis_options.yaml`.
- **TypeScript and JSON:** Biome (`pnpm exec biome check --write <files>`): two-space indent and
  100-column lines.
- **Format only what you change.** Don't mix reformatting of unrelated code into a pull request.
- **User-facing text:** sentence-case messages, title-case buttons, and every new app string goes
  into `client/assets/translations/en.json` (extension: `apps/extension/public/_locales/en`).
- **No new dependencies without a reason.** Say why in the pull request. The open client must
  build from this repository alone: no private or git dependencies on other repositories.

## Commits

- Small, focused commits, each with the tests that cover it.
- Message: a short summary in the imperative, optionally prefixed with the area, then a blank line
  and the why. For example: `extension: refuse fills in cross-origin frames`.
- Areas: `client`, `extension`, `sync`, `crypto`, `contracts`, `sdk`, `cli`, `packs`, `selfhost`,
  `docs`, `ci`.
- Reference issues with `Fixes #123` in the pull request description.
- Signing off (`git commit -s`, Developer Certificate of Origin) is welcome but does not replace
  the [CLA](CLA.md).

## Security rules for every change

These are not negotiable, because Liso holds people's passwords and recovery phrases.

1. **Crypto follows the spec.** Only the constructions in
   [packages/crypto-spec/SPEC.md](packages/crypto-spec/SPEC.md), through libsodium (`sodium` in
   Dart, `libsodium-wrappers-sumo` in TypeScript). No new algorithms and no custom ciphers.
2. **A format change is three changes in one pull request:** the spec text, regenerated vectors
   (`pnpm --filter @liso/crypto-spec gen-vectors`), and both implementations passing them
   (`pnpm --filter @liso/crypto-ts test` and `cd dart/liso_crypto && dart test`). Wire changes do the same
   in `packages/contracts` (`pnpm --filter @liso/contracts gen`).
3. **No tracking.** No analytics, crash reporting, ads or attribution SDKs in any client.
4. **No secrets in logs, errors or files.** Never log plaintext, keys, passwords, recovery phrases
   or session tokens, and never commit keys or `dart_defines/*.json` / `.dev.vars` files.
5. **Nothing decrypted on disk.** Previews and media stay in memory.
6. **Packs stay data.** The vault core never runs code from a pack.
7. **`dart/liso_legacy_v1` is read-only.** It decodes Liso v1 data for migration and must never
   write or modify a v1 file.

## Translations

The app is translated into 34 languages, and the browser extension into the same set.

- **Translate by hand.** Do not paste output from machine-translation services or AI translation
  tools. Pull requests that look machine-translated may be closed.
- **Never fill a missing string with English** or another language. Leave it for a native
  speaker; tests check that every locale has every key.
- **Keep placeholders and markup exactly as they are** (`{name}`, `$1`, plural forms).
- **Where:** app strings in `client/assets/translations/<code>.json` (source: `en.json`; parity
  test `client/test/l10n_keys_test.dart`); extension strings in
  `apps/extension/public/_locales/<code>/messages.json` (source: `en`).
- Report a wrong or awkward translation with the
  [translation issue form](https://github.com/Liso-Vault/liso/issues/new?template=translation.yml),
  or open a pull request with the fix and a short note on why.

## Recognition

Contributors are credited in the commit history (as author or `Co-authored-by`) and in release
notes. Security reporters are credited in advisories unless they prefer to stay anonymous.

## Code of Conduct

Everyone taking part follows the [Code of Conduct](CODE_OF_CONDUCT.md).
