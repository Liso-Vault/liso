# Liso sync server

The open, self-hostable sync server for Liso: a Cloudflare Worker with SQLite-backed Durable
Objects, D1 and (optionally) R2. It is zero-knowledge: it stores ciphertext, verifies Ed25519
signatures and never sees vault keys or plaintext. The same code runs Liso Cloud's sync and your
self-hosted server.

License: AGPL-3.0-only. To run your own server, start with [selfhost/](../../selfhost/README.md).

## What runs where

| Part                          | Does                                                                                      |
| ----------------------------- | ----------------------------------------------------------------------------------------- |
| Worker (`src/routes`, Hono)   | HTTP API under `/v1`: auth, account, vaults, files, pairing. Request validation from `@liso/contracts`. |
| `AccountDO` (`src/durable`)   | One per account: devices, the encrypted account bundle, vault list, pending invites, agent approval requests and push registrations, and the realtime account socket (hibernated WebSockets). |
| `VaultDO`                     | One per vault: encrypted records and revisions, members, key epochs and file metadata.    |
| `PairingDO`                   | Short-lived QR device pairing sessions.                                                   |
| D1 (`migrations/`)            | Account directory, vault and membership index, registration invites, server state.        |
| R2 (`FILES`, optional)        | Encrypted file chunks, uploaded as 8 MiB multipart parts. Without R2, file features are off. |
| Rate limits (`RL_*`)          | Throttle auth, recovery login, pairing, registration and agent approval requests.         |

Devices authenticate by signing a server challenge with their Ed25519 device key and get a
5-minute access token. `GET /v1/meta` reports the server version and capabilities (for example
whether files are enabled and whether setup is still required).

## Agent approvals

When `liso mcp` needs the user's OK, it can ask the account's other devices through the server
(crypto-spec §15.11). The server only relays: the request is encrypted under a key derived from the account
master key, and the answer is hybrid-signed by the approving device. `GET /v1/meta` reports
`capabilities.agent_approvals` and `capabilities.push` (the providers this server can wake
devices through).

| Endpoint | Who | Result |
| --- | --- | --- |
| `POST /v1/approvals` | requesting device | 201 `ApprovalResponse`. 400 for a bad body or an `expires_at` in the past or more than 120 s (+30 s skew) away, 409 for a reused `approval_id`, 429 over 5 pending or 30 per minute per account. |
| `GET /v1/approvals?state=pending` | active non-CLI devices (403 for CLI and revoked devices) | 200 `{approvals: [...]}`: the account's pending, unexpired requests with their ciphertext, oldest first (at most 5). Lets an approver catch up on requests made while it was closed, locked or offline. 400 for any other `state`. |
| `GET /v1/approvals/:id` | any active device of the account | 200 with the ciphertext (null once closed) and `state`: `pending`, `answered`, `cancelled` or `expired`. 404 if unknown (or another account's). |
| `POST /v1/approvals/:id/answer` | the signing device | 200 when the hybrid signature (purpose `agent_approval`) verifies. 401 bad signature, 403 a revoked device, a `cli` device or a statement signed for another device, 400 a statement for another approval, account or requester, 409 once the request is closed (the first valid answer wins). The ciphertext is deleted. |
| `GET /v1/approvals/:id/wait?timeout=25` | requester only (403 otherwise) | Long-poll: returns `{state, answer?}` when the request closes, at its expiry, or after `timeout` seconds (max 25) with `state: "pending"`. |
| `DELETE /v1/approvals/:id` | requester only | 200 `{ok: true}`, also for an already cancelled request; 409 if answered or expired. |
| `PUT /v1/devices/:id/push` | that device (403 otherwise; CLI devices are refused) | Registers the device for approvals: `{provider: "socket"}`, or APNs/FCM `token`, UnifiedPush `endpoint` (optional `keys`), Web Push `endpoint` and `keys`. |
| `DELETE /v1/devices/:id/push` | that device | Stops approvals on this device. |

Registered devices with an open account socket get `approval_requested`; registered devices
without one get a content-free push (`{t: "aa", id}`) through the deployment's `PushHook`, at
most one per device every 10 s (later requests are coalesced). Every close (answer, cancel,
expiry) sends `approval_closed`, plus a silent `{t: "ac", id}` push to the devices that were
pushed for that request and have no open socket, so their notification goes away. An alarm expires requests at their deadline and drops the rows
10 minutes later. Revoking a device deletes its push registration and cancels its pending
requests.

**The open server sends no pushes** (`SocketOnlyPushHook`, `capabilities.push = ["socket"]`), so
a self-hosted server delivers approvals over live sockets only: a device must have Liso running
to see a request. A deployment adds push by passing a `PushHookFactory` to
`createSyncApp({ push })` and overriding `AccountDO.pushHook()` in a subclass.

## What the server stores

Account and vault IDs, record IDs and types, ciphertext sizes and timestamps, revision counts,
device names, platforms and last-seen times, public keys, the membership graph and encrypted
blobs. Devices that turn on agent approvals also store a push registration (a push token or
endpoint) until they turn it off or are revoked, and approval requests are kept as ciphertext
until they close, then as state and timestamps for 10 minutes after expiry. Item contents, titles, file names and every decryption key stay on the clients. The byte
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
