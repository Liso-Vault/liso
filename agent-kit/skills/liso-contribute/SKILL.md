---

name: liso-contribute
description: How to contribute to the public Liso repository (licenses, CLA, tests to run, packs and translations). Use before opening a pull request against Liso-Vault/liso.
---

# Contributing to Liso

## Licenses

- Apps, extension and `server/sync`: AGPL-3.0-only.
- Specs, SDKs, contracts, CLI, `liso_packs`, packs, the agent kit, self-host files and docs:
  Apache-2.0.
- Read `LICENSING.md`, `CONTRIBUTING.md` and sign the CLA when the bot asks.

## Before a pull request

| You changed                                    | Run                                                                                  |
| ---------------------------------------------- | ------------------------------------------------------------------------------------ |
| TypeScript packages                            | `pnpm install`, `pnpm typecheck`, `pnpm test`, `pnpm lint`                           |
| A pack, example or the pack format             | `pnpm packs:check` and `dart test dart/liso_packs`                                   |
| Pack schemas or `packages/pack-formats/data/*` | `pnpm --filter @liso/pack-formats gen`, commit the regenerated schemas and Dart file |
| Dart packages                                  | `cd dart && dart analyze --fatal-infos && dart test <package>`                       |
| Crypto                                         | SPEC.md and the shared vectors in the same change; Dart and TypeScript both pass     |
| The Flutter app                                | `flutter analyze` and the app's tests                                                |

## Rules

- No analytics, ads, crash-reporting or tracking SDKs.
- Never log secrets, plaintext or keys; never commit real credentials (sample data must be made up).
- The open client must not depend on anything outside the public repository.
- Translations are reviewed by people or the project's coding agent; never fill a missing locale
  with English.
- Packs: follow the `liso-pack` skill. Gallery submissions add one entry to `gallery/packs.json`
  pinned to a reviewed commit.

Security issues go to the address in `SECURITY.md`, not to public issues.
