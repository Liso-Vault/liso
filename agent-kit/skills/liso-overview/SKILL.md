---

name: liso-overview
description: What Liso v2 is and where everything lives in the Liso monorepo. Read first before working on any part of Liso.
---

# Liso v2 overview

Liso is a zero-knowledge, local-first password manager and encrypted file vault with realtime
sync. The server only ever stores ciphertext.

## Modes

- **Liso Cloud**: the paid hosted server at `api.lisovault.com`.
- **Self-hosted**: `server/sync` on the user's own Cloudflare account, free and unrestricted.
- **Local-only**: no network at all.

## Repository map (public tree)

| Path                                              | What                                                     | License       |
| ------------------------------------------------- | -------------------------------------------------------- | ------------- |
| `client/`                                         | Flutter app (iOS, Android, macOS, Windows, Linux, web)   | AGPL-3.0-only |
| `apps/extension/`                                 | Browser extension (WXT, MV3)                             | AGPL-3.0-only |
| `server/sync/`                                    | Cloudflare Worker + Durable Objects sync server          | AGPL-3.0-only |
| `packages/crypto-spec/`                           | `SPEC.md` and shared test vectors                        | Apache-2.0    |
| `packages/contracts/`                             | zod wire schemas (HTTP, WebSocket)                       | Apache-2.0    |
| `packages/pack-formats/`, `packages/pack-check/`  | Content Pack format and validator                        | Apache-2.0    |
| `dart/liso_crypto`, `dart/liso_packs`, `dart/cli` | Dart crypto, pack engine, `liso` CLI and `liso mcp`      | Apache-2.0    |
| `packs/`, `examples/`, `gallery/`, `agent-kit/`   | First-party packs, example pack, gallery index, this kit | Apache-2.0    |
| `selfhost/`                                       | Self-host deploy scripts and docs                        | Apache-2.0    |

## Principles

- Standard algorithms only, through libsodium. No custom ciphers.
- "Everything you add is a pack": templates, importers, audits, themes and more are declarative
  JSON checked by `pack-check`. The vault never runs third-party code.
- No analytics, ads or tracking SDKs in any client.
- Never log secrets, plaintext or keys.

## Agent access

`liso mcp` (stdio) exposes `list_items` (titles, tags and folders only), `get_secret`,
`save_secret`, `update_secret`, `generate_password`, `list_packs` and `check_pack`. Every secret read
or write needs the user's approval, and recovery phrases, master passwords and keysets are never
returned. Ask the user to approve; do not try to work around a denial. The `liso` CLI and
`liso mcp` setup are described in the `liso-cli` skill and `dart/cli/README.md`.

Related skills: `liso-cli`, `liso-pack`, `liso-crypto`, `liso-selfhost`, `liso-contribute`.
