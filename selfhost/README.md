# Self-hosting the Liso sync server

The Liso sync server (`server/sync`, AGPL-3.0-only) runs on Cloudflare Workers with Durable
Objects and D1. It is zero-knowledge: it stores ciphertext, verifies Ed25519 signatures and
never sees vault keys or plaintext. A personal or family server fits the Workers Free plan.

| Path                                                                                               | For                                                                                                     |
| -------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| **Deploy to Cloudflare** button (coming soon)                                                      | One click, no clone, from a standalone `liso-sync` template repository that is not published yet.       |
| [`deploy.sh`](deploy.sh)                                                                           | People who cloned this monorepo. Provisions D1, migrates, deploys, prints the setup code and a QR code. |
| [`deploy-cloudflare.md`](deploy-cloudflare.md)                                                     | Step-by-step manual deploy, enabling files (R2), custom domains, upgrades.                              |
| `docker/`                                                                                          | (planned) workerd container for people who do not use Cloudflare.                                       |

## Quick start (monorepo)

```sh
pnpm install
pnpm --dir server/sync exec wrangler login
selfhost/deploy.sh                 # or: selfhost/deploy.sh --name my-liso --dry-run
```

The script prints your server URL, a one-time **setup code** and a QR code (when `qrencode` is
installed). In the Liso app choose **Self-hosted server**, scan the QR code (or type the URL and
setup code) and create your account: the first account becomes the server admin.

## Who can register

`REGISTRATION_MODE` in `wrangler.selfhost.jsonc`:

- `owner` (default): the setup code creates the admin; after that only invite codes minted by
  the admin (`POST /v1/registration-invites`) can register.
- `invite`: like `owner`, but every member can mint invite codes.
- `open`: anyone who knows the URL can register. Not recommended for a personal server.

## What the server stores

Account and vault ids, record ids and types, ciphertext sizes and timestamps, device platforms,
the membership graph and encrypted blobs. It never sees item contents, titles, file names or any
decryption key. See [server/sync](../server/sync/README.md#what-the-server-stores) and the
[crypto spec](../packages/crypto-spec/SPEC.md).

## Local development

```sh
cp server/sync/.dev.vars.example server/sync/.dev.vars   # fill in TOKEN_SECRET and SETUP_CODE
pnpm --dir server/sync migrate:local
pnpm --dir server/sync dev                                 # http://localhost:8787/v1/meta
```
