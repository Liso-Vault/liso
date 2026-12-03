# Liso sync server

The open, self-hostable sync server for Liso 2: a Cloudflare Worker with SQLite-backed Durable
Objects, D1 and (optionally) R2. It is zero-knowledge: it stores ciphertext, verifies Ed25519
signatures and never sees vault keys or plaintext. The same code runs Liso Cloud's sync and your
self-hosted server.

License: AGPL-3.0-only. To run your own server, start with [selfhost/](../../selfhost/README.md).

## What runs where

| Part                          | Does                                                                                      |
| ----------------------------- | ----------------------------------------------------------------------------------------- |
| Worker (`src/routes`, Hono)   | HTTP API under `/v1`: auth, account, vaults, files, pairing. Request validation from `@liso/contracts`. |
| `AccountDO` (`src/durable`)   | One per account: devices, the encrypted account bundle, vault list, pending invites, and the realtime account socket (hibernated WebSockets). |
| `VaultDO`                     | One per vault: encrypted records and revisions, members, key epochs and file metadata.    |
| `PairingDO`                   | Short-lived QR device pairing sessions.                                                   |
| D1 (`migrations/`)            | Account directory, vault and membership index, registration invites, server state.        |
| R2 (`FILES`, optional)        | Encrypted file chunks, uploaded as 8 MiB multipart parts. Without R2, file features are off. |
| Rate limits (`RL_*`)          | Throttle auth, recovery login, pairing and registration.                                  |

Devices authenticate by signing a server challenge with their Ed25519 device key and get a
5-minute access token. `GET /v1/meta` reports the server version and capabilities (for example
whether files are enabled and whether setup is still required).

## What the server stores

Account and vault IDs, record IDs and types, ciphertext sizes and timestamps, revision counts,
device names, platforms and last-seen times, public keys, the membership graph and encrypted
blobs. Item contents, titles, file names and every decryption key stay on the clients. The byte
formats are in [packages/crypto-spec/SPEC.md](../../packages/crypto-spec/SPEC.md) (§15 covers the
wire encodings) and the payloads in [packages/contracts](../../packages/contracts/RECORDS.md).

## Configuration

`wrangler.jsonc` holds the bindings and these variables:

| Name                | Default | Meaning                                                                                 |
| ------------------- | ------- | --------------------------------------------------------------------------------------- |
| `REGISTRATION_MODE` | `owner` | `owner`: setup code creates the admin, then admin invites only. `invite`: every member can invite. `open`: anyone can register. |
| `MIN_CLIENT_VERSION`| `2.0.0` | Older apps are asked to update.                                                         |
| `CORS_ORIGINS`      | empty   | Comma-separated browser origins (web app, extension). Native apps don't need CORS. Never `*`. |
| `RATE_LIMITS`       | on      | Set to `off` only on a trusted network.                                                 |

Secrets (`wrangler secret put`, or `.dev.vars` locally):

| Secret         | Meaning                                                                                  |
| -------------- | ---------------------------------------------------------------------------------------- |
| `TOKEN_SECRET` | At least 32 random characters. Signs access tokens and challenges.                       |
| `SETUP_CODE`   | One-time code; the first account created with it becomes the admin.                      |

## Develop

From the repository root, after `pnpm install`:

```sh
cp server/sync/.dev.vars.example server/sync/.dev.vars   # fill in TOKEN_SECRET and SETUP_CODE
pnpm --dir server/sync migrate:local
pnpm --dir server/sync dev                                # http://localhost:8787/v1/meta
pnpm --filter @liso/sync-server typecheck
pnpm --filter @liso/sync-server test                      # Vitest inside the Workers runtime
```

The Flutter app's integration test (`client/test/integration/`) and the extension tests can run
two clients against this server with `wrangler dev`.

## Deploy

Use [selfhost/deploy.sh](../../selfhost/deploy.sh) or follow
[selfhost/deploy-cloudflare.md](../../selfhost/deploy-cloudflare.md). D1 migrations must be
applied before each deploy that adds one (`pnpm --dir server/sync run deploy` does both with the
default config).

## Security

Report vulnerabilities privately as described in [SECURITY.md](../../SECURITY.md).
