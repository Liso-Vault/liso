---
title: "Self-Hosting"
description: "Run your own zero-knowledge Liso sync server on Cloudflare Workers, Docker Compose or Kubernetes, then connect the apps, CLI and browser extension to it."
---

# Self-hosting

<img class="page-art" src="/img/selfhost.webp" alt="" width="168" height="168" />

Run the Liso sync server yourself and keep your encrypted vault on infrastructure you control.
This page is for anyone setting up a personal, family or team server.

A self-hosted server is free and has every feature. No Liso Cloud plan is involved, and the apps
show no billing. The Liso team doesn't operate, see or back up self-hosted servers, so you are
responsible for keeping yours running and backed up.

## How it works

The sync server ([`server/sync`](https://github.com/Liso-Vault/liso/tree/main/server/sync),
AGPL-3.0-only) is the same code that runs Liso Cloud's sync. It is zero-knowledge: your devices
encrypt everything before upload, the server stores ciphertext and checks signatures, and it
never sees a vault key.

<SelfHostDiagram />

| Part | What it does |
| --- | --- |
| Worker (HTTP API under `/v1`) | Auth, account, vaults, files, pairing, emergency access, Sends |
| `AccountDO` (Durable Object) | One per account: devices, the encrypted account bundle, vault list, pending invites, and the realtime account WebSocket |
| `VaultDO` (Durable Object) | One per vault: encrypted records and revisions, members, key epochs and file metadata |
| `PairingDO` (Durable Object) | Short-lived QR device pairing sessions |
| D1 database (`DB`) | Account directory, vault and membership index, registration invites, server state |
| R2 bucket (`FILES`, optional) | Encrypted file chunks, uploaded in 8 MiB parts. Without it, file features are off. |
| Rate limits (`RL_*`) | Throttle sign-in, recovery login, pairing and registration |

Devices sign in by signing a server challenge with their device key. They get a 5-minute access
token and keep a WebSocket open for realtime sync.

**What the server stores:** account and vault IDs, record IDs and types, ciphertext sizes and
timestamps, revision counts, device names, platforms and last-seen times, public keys, who shares
which vault, and encrypted blobs. Item contents, titles, file names and every decryption key stay
on your devices. See [Security and cryptography](/guide/security-and-crypto).

## Choose a deployment

| Path | Best for | You need |
| --- | --- | --- |
| [Cloudflare Workers](#cloudflare-workers) | Personal and family servers with nothing to maintain. Fits the Workers Free plan. | A Cloudflare account, Node.js 24+, pnpm, git |
| [Docker Compose](#docker-compose) | A VPS or homelab | Docker with Compose, a domain name pointing at the host for HTTPS |
| [Kubernetes (Helm)](#kubernetes-helm) | An existing cluster | Helm, a container registry, a `ReadWriteOnce` storage class, an Ingress controller |

Docker and Helm run the same Worker code locally in `workerd`, with all state in SQLite files on
one volume.

Every path starts from a clone of the public repository:

```sh
git clone https://github.com/Liso-Vault/liso.git
cd liso
```

## Cloudflare Workers

### One command: `deploy.sh`

```sh
pnpm install
pnpm --dir server/sync exec wrangler login
selfhost/deploy.sh
```

`deploy.sh` does the whole setup:

1. Installs dependencies.
2. Finds or creates the D1 database.
3. Writes `selfhost/wrangler.generated.jsonc` (gitignored) from the template.
4. Applies the D1 migrations.
5. Creates `TOKEN_SECRET` and a one-time `SETUP_CODE` on the first run, then deploys the Worker.
6. Prints your server URL (`https://<name>.<subdomain>.workers.dev`), the setup code, and a
   QR code when `qrencode` is installed.

| Option | Effect |
| --- | --- |
| `--name <worker-name>` | Worker and D1 database name (default `liso-sync`). Lowercase letters, digits and dashes. |
| `--new-setup-code` | Replace the setup code on a later run |
| `--dry-run` | Print what would happen without changing anything |

Instead of `wrangler login`, you can set `CLOUDFLARE_API_TOKEN`. Running `deploy.sh` again keeps
your existing secrets.

::: warning Keep the setup code private
Whoever uses the setup code first becomes the server admin. Create your own account with it right
after deploying.
:::

### By hand

These are the steps `deploy.sh` automates. Run them from `server/sync`.

1. **Create the D1 database.**

   ```sh
   pnpm exec wrangler d1 create liso-sync
   ```

   Copy `selfhost/wrangler.selfhost.jsonc` to `selfhost/wrangler.generated.jsonc` and add the
   printed `database_id` to the `d1_databases` entry.

2. **Apply migrations.** Neither `wrangler deploy` nor the Deploy button applies them. Run this
   before every deploy that ships a new migration:

   ```sh
   pnpm exec wrangler d1 migrations apply DB --remote --config ../../selfhost/wrangler.generated.jsonc
   ```

3. **Create the secrets** in a JSON file outside the repository:

   ```sh
   umask 077
   node -e 'const c=require("node:crypto");console.log(JSON.stringify({TOKEN_SECRET:c.randomBytes(48).toString("base64"),SETUP_CODE:c.randomBytes(12).toString("hex")}))' > ~/liso-secrets.json
   ```

   Or set them after the first deploy with `wrangler secret put TOKEN_SECRET` and
   `wrangler secret put SETUP_CODE`.

4. **Deploy.**

   ```sh
   pnpm exec wrangler deploy --config ../../selfhost/wrangler.generated.jsonc --secrets-file ~/liso-secrets.json
   curl https://liso-sync.<subdomain>.workers.dev/v1/meta
   ```

   `/v1/meta` reports `"setup_required": true` until the admin account exists. Delete the
   secrets file once you have created your account.

### Turn on file storage (R2)

Files are off by default because R2 needs an "R2 subscription" checkout in the Cloudflare
dashboard, even on the free tier. Without R2 the apps hide file features and report "File
storage is not available on this server".

1. Enable R2 in the Cloudflare dashboard.
2. Create the bucket: `pnpm exec wrangler r2 bucket create liso-sync-files`.
3. Uncomment the `r2_buckets` block in your generated config:

   ```jsonc
   "r2_buckets": [{ "binding": "FILES", "bucket_name": "liso-sync-files" }],
   ```

4. Deploy again. `/v1/meta` now reports `"files": true`.

Uploads stream through the Worker in 8 MiB parts. Uploads that are never committed are deleted
after 24 hours (`STALE_UPLOAD_SECONDS`).

### Custom domain

Add a route to your generated config, then deploy:

```jsonc
"routes": [{ "pattern": "sync.example.com", "custom_domain": true }]
```

Cloudflare offers post-quantum TLS on custom domains and `*.workers.dev` with no setup. See
[Post-quantum TLS](#post-quantum-tls).

## Docker Compose

[`selfhost/docker/`](https://github.com/Liso-Vault/liso/tree/main/selfhost/docker) builds a
Node 24 image that runs the server in `workerd`:

- read-only root filesystem, all capabilities dropped, `no-new-privileges`, non-root user
- all state (database, Durable Objects and files) in the `/data` volume
- migrations applied automatically on every start
- optional Caddy reverse proxy with automatic HTTPS and WebSocket support

The image is built from your clone; there is no prebuilt image.

### 1. Create the secrets

Keep them in your shell or in an untracked env file based on
[`docker.env.example`](https://github.com/Liso-Vault/liso/blob/main/selfhost/docker/docker.env.example).
Never commit it.

```sh
export TOKEN_SECRET="$(openssl rand -base64 48)"
export SETUP_CODE="$(openssl rand -hex 12)"
export LISO_DOMAIN="sync.example.com"
export CADDY_EMAIL="admin@example.com"
```

### 2. Start the server

::: code-group

```sh [With HTTPS (Caddy)]
# Ports 80 and 443 must reach this host, and LISO_DOMAIN must point at it.
docker compose -f selfhost/docker/docker-compose.yml --profile proxy up -d --build
curl -fsS "https://${LISO_DOMAIN}/health"
```

```sh [Server only]
# Listens on 127.0.0.1:8787. Put your own TLS proxy in front of it.
docker compose -f selfhost/docker/docker-compose.yml up -d --build
curl -fsS http://127.0.0.1:8787/v1/meta
```

:::

Caddy gets a Let's Encrypt certificate for `LISO_DOMAIN`, adds HSTS and other security headers,
and passes WebSocket upgrades through. `/health` on the proxy returns the same JSON as
`/v1/meta`.

File storage is on in the Docker image: encrypted file chunks are stored in the `/data` volume
with everything else.

::: tip Using your own reverse proxy
Forward everything to `127.0.0.1:8787` and allow WebSocket upgrades: realtime sync and device
pairing use them. Pass the client address in `CF-Connecting-IP` and overwrite any value the client
sent, as the bundled Caddyfile does, so rate limits apply per client.
:::

## Kubernetes (Helm)

The chart in
[`selfhost/helm/liso-sync/`](https://github.com/Liso-Vault/liso/tree/main/selfhost/helm/liso-sync)
runs one replica with the `Recreate` strategy and a `ReadWriteOnce` PersistentVolumeClaim
(10 Gi by default). Liveness and readiness probes call `/v1/meta`. The container runs as a
non-root user with a read-only root filesystem.

### 1. Build and push the image

The chart's default image is `ghcr.io/liso-vault/liso-sync`. Build the image from your clone and
push it to a registry your cluster can pull from:

```sh
docker build -f selfhost/docker/Dockerfile -t registry.example.com/liso-sync:2.0.0 .
docker push registry.example.com/liso-sync:2.0.0
```

### 2. Create the secret

```sh
kubectl create secret generic liso-sync-secret \
  --from-literal=TOKEN_SECRET="$(openssl rand -base64 48)" \
  --from-literal=SETUP_CODE="$(openssl rand -hex 12)"
```

### 3. Install the chart

```sh
helm upgrade --install liso-sync ./selfhost/helm/liso-sync \
  --set image.repository=registry.example.com/liso-sync \
  --set image.tag=2.0.0 \
  --set secrets.existingSecret=liso-sync-secret \
  --set ingress.enabled=true \
  --set ingress.hosts[0].host=sync.example.com
```

Add TLS with `ingress.tls` and your certificate secret. Your Ingress controller must allow
WebSocket upgrades.

::: warning One replica only
Keep `replicaCount: 1` and the `Recreate` strategy. All state lives in SQLite files on one
`ReadWriteOnce` volume, so a second pod would corrupt it.
:::

### Chart values

| Value | Default | Meaning |
| --- | --- | --- |
| `image.repository`, `image.tag` | `ghcr.io/liso-vault/liso-sync`, `2.0.0` | Server image |
| `config.registrationMode` | `owner` | `REGISTRATION_MODE` |
| `config.minClientVersion` | `2.0.0` | `MIN_CLIENT_VERSION` |
| `config.corsOrigins` | empty | `CORS_ORIGINS` |
| `config.rateLimits` | `on` | `RATE_LIMITS` |
| `secrets.existingSecret` | empty | Secret holding `TOKEN_SECRET` and `SETUP_CODE` (recommended) |
| `secrets.tokenSecret`, `secrets.setupCode` | empty | Used only without `existingSecret` |
| `persistence.size` | `10Gi` | Volume size |
| `persistence.storageClassName` | cluster default | Storage class |
| `ingress.enabled`, `ingress.className`, `ingress.hosts`, `ingress.tls` | off | Ingress |
| `resources` | 100m / 256Mi requested, 500m / 512Mi limit | CPU and memory |

## Connect your apps

### Create the admin account

1. In the Liso app, on the welcome screen choose **Create your vault**.
2. Under **Choose Where to Sync**, pick **Self-hosted Server**.
3. Enter the **Server URL** and your setup code under **Setup or Invite Code**.
4. Finish creating the vault: master password, recovery phrase and Emergency Kit.

The first account created with the setup code becomes the server admin. After that the setup
code stops working.

### Add more people

On the admin's device, open **Settings → Account → Registration Invite**. It creates a one-time
code, valid for 7 days. Send it to the person, who enters it under **Setup or Invite Code** when
they create their vault.

Once they have an account, share vaults with them by Liso ID as usual. See
[Sharing](/guide/sharing).

### Add your other devices

Pair a new device with QR pairing or sign in with your recovery phrase, as on Liso Cloud. See
[Devices](/guide/devices).

### CLI

```sh
# New account on a fresh server (first account, with the setup code)
liso init --server https://sync.example.com --setup-code <code>

# New account with an invite code
liso init --server https://sync.example.com --invite-code <code>

# Existing account: recovery phrase, or --qr to pair with an unlocked device
liso login --server https://sync.example.com
liso login --server https://sync.example.com --qr

# Change the saved server
liso config server https://sync.example.com
```

See [CLI reference](/guide/cli-reference).

### Browser extension

In the extension, choose **Sync server → Self-hosted** and enter the **Server address**. It must
be `https://`, or `http://` on localhost. To change servers later, sign out of the extension
first. See [Browser extension](/guide/browser-extension).

### Web app

The web app calls your server from the browser, so the server must allow its origin. Add the web
app's origin, such as `https://app.lisovault.com` or the host where you serve your own copy, to
`CORS_ORIGINS`. Passkey unlock in a self-hosted copy of the web app is tied to that copy's host,
so those passkeys are separate from the ones on lisovault.com.

## Registration modes

`REGISTRATION_MODE` decides who can create an account.

| Mode | First account | Later accounts |
| --- | --- | --- |
| `owner` (default) | Setup code makes it the admin | Only with an invite code minted by the admin |
| `invite` | Setup code makes it the admin | With an invite code minted by any member |
| `open` | Anyone | Anyone who knows the URL |

Invite codes work once and expire after 7 days by default. In the app, **Registration Invite**
appears for the admin.

`open` is not recommended for a personal server: anyone who finds the URL can store data on it.

## Configuration reference

### Variables

Set them in the `vars` block of your Wrangler config (Cloudflare), as environment variables
(Docker), or in chart values (Helm).

| Variable | Default | Meaning |
| --- | --- | --- |
| `REGISTRATION_MODE` | `owner` | `owner`, `invite` or `open`. See [Registration modes](#registration-modes). Unknown values fall back to `owner`. |
| `MIN_CLIENT_VERSION` | `2.1.0` | Older apps are refused with HTTP 426 and asked to update. The Docker and Helm defaults set `2.0.0`. |
| `CORS_ORIGINS` | empty | Comma-separated browser origins allowed to call the API, such as the web app and the extension (`https://app.example.com,chrome-extension://<id>`). Native apps and the CLI don't need it. Never use `*`. |
| `RATE_LIMITS` | `on` | `off` disables rate limiting. Only on a trusted network. |
| `STALE_UPLOAD_SECONDS` | `86400` | Seconds before an uncommitted file upload is deleted |
| `PUSH_RELAY_URL` | empty | Liso push relay base URL (`https://api.lisovault.com`). With `PUSH_RELAY_KEY`, approval wake-ups go through the relay. See [Agent approvals](#agent-approvals). |
| `PUSH_RELAY_PROVIDERS` | all | Optional comma list narrowing the relayed providers: `apns`, `fcm`, `webpush`, `unifiedpush` |

### Secrets

| Secret | Meaning |
| --- | --- |
| `TOKEN_SECRET` | Required. At least 32 random characters (`openssl rand -base64 48`). Signs 5-minute access tokens and sign-in challenges. Changing it signs every device out; they sign in again automatically. |
| `SETUP_CODE` | One-time code. The first account created with it becomes the admin; after that it is ignored. Required in `owner` and `invite` mode. |
| `PUSH_RELAY_KEY` | Optional. Installation key (`lpr_...`) for the Liso push relay, from the Liso team. |

Store secrets with `wrangler secret put` or `--secrets-file`, in an untracked env file, or in a
Kubernetes Secret. Never put them in the Wrangler config or a committed file.

### Cloudflare bindings

| Binding | Type | Required |
| --- | --- | --- |
| `ACCOUNT`, `VAULT`, `PAIRING` | Durable Object namespaces (`AccountDO`, `VaultDO`, `PairingDO`, SQLite-backed) | Yes |
| `DB` | D1 database, migrations in `server/sync/migrations` | Yes |
| `FILES` | R2 bucket | No; without it file features are off |
| `RL_AUTH` | Rate limit: 60 requests per 60 s | No |
| `RL_RECOVERY` | Rate limit: 10 per 60 s | No |
| `RL_PAIRING` | Rate limit: 20 per 60 s | No |
| `RL_REGISTER` | Rate limit: 5 per 60 s | No |
| `RL_APPROVAL` | Rate limit: 30 agent approval requests per 60 s per account | No (the server also caps it exactly) |

### Docker-only settings

| Variable | Default | Meaning |
| --- | --- | --- |
| `LISO_DATA_DIR` | `/data` | Where the database, Durable Object state and files are kept |
| `LISO_PORT` | `8787` | Port inside the container |
| `LISO_DOMAIN` | `sync.example.com` | Caddy: the public host name |
| `CADDY_EMAIL` | `admin@example.com` | Caddy: the email for Let's Encrypt |
| `CONTAINER_NAME`, `VOLUME_NAME` | `liso-sync`, `docker_liso_data` | Used by the backup and restore scripts |

### `/v1/meta`

`GET /v1/meta` needs no sign-in and reports the server's version and settings:

```json
{
  "server": "liso-sync",
  "server_version": "0.2.0",
  "protocol": 1,
  "min_client_version": "2.1.0",
  "capabilities": {
    "files": true,
    "registration_mode": "owner",
    "setup_required": false,
    "pairing": true,
    "max_record_bytes": 262144,
    "file_part_bytes": 8388608,
    "max_mutations_per_batch": 100,
    "moved_notice": true,
    "agent_approvals": true,
    "push": ["socket"]
  },
  "time": 1764806400000
}
```

`setup_required` is `true` until the admin account exists, and also when the migrations haven't
been applied.

### Agent approvals

A self-hosted server relays agent approval requests (an AI agent asking for your OK through
`liso mcp`) **over live sockets** by default: `push` is `["socket"]`, because the open server has
no APNs, FCM or Web Push sender of its own. A request reaches a device only while Liso is running
there with approvals turned on. The request is end-to-end encrypted and the answer is signed by
the approving device, so the server can't read or forge either.

**Push wake-ups through the Liso push relay (optional).** To wake closed apps, set
`PUSH_RELAY_URL=https://api.lisovault.com` and the secret `PUSH_RELAY_KEY` (an installation key
the Liso team gives you). On Docker, put both in your env file; on Helm, set
`config.pushRelayUrl` and `secrets.pushRelayKey`. The server then posts each wake-up to
`POST /v1/push-relay/send`, and `capabilities.push` lists `apns`, `fcm`, `webpush` and
`unifiedpush` (or what `PUSH_RELAY_PROVIDERS` allows).

- Each wake-up carries only the device's push address (APNs or FCM token, or Web Push endpoint
  and keys), the APNs environment and `{t: "aa", id}`. It never carries your account, device ids
  or vault data, and the relay stores none of it. Devices fetch the request from your server.
- It works with the **official Liso apps only**. APNs and FCM tokens are tied to Liso's APNs
  topic and Firebase project, so apps you build yourself keep live sockets.
- Each key is rate-limited (120 wake-ups a minute). A revoked or wrong key gets `401`; devices that
  are online still get the request over their live socket.

## Backups

Your devices hold a full copy of every vault they sync, but they are not a backup of the server.
Back up both.

- **Docker Compose:** the scripts stop `liso-sync` briefly for a consistent snapshot and restart
  it when they finish.

  ```sh
  # Create a timestamped .tar.gz in ./backups
  ./selfhost/docker/backup.sh ./backups

  # Restore an archive into the volume (replaces what is there)
  ./selfhost/docker/restore.sh ./backups/liso-sync-backup-20260101T000000Z.tar.gz
  ```

- **Kubernetes:** back up the PersistentVolumeClaim with your cluster's volume snapshot tooling.
  Scale the deployment to 0 first for a consistent copy.
- **Cloudflare:** vault records live in Durable Object storage and the account directory in D1.
  The repository has no backup tool for this path.
- **Every user:** keep an Encrypted Backup (`.liso`) from **Settings → Export Vault**. It can be
  restored into any Liso account.

Backup archives hold only ciphertext and metadata, but treat them as sensitive anyway.

## Upgrades

Read the release notes, then:

- **Cloudflare with `deploy.sh`:** `git pull`, then run `selfhost/deploy.sh` again. It applies
  migrations, then deploys, and keeps your secrets.
- **Cloudflare by hand:** `git pull`, apply migrations (step 2), then deploy (step 4). Durable
  Object storage migrates itself on first use.
- **Docker Compose:** `git pull`, then
  `docker compose -f selfhost/docker/docker-compose.yml up -d --build` (add `--profile proxy` if
  you use Caddy). Migrations run on start.
- **Helm:** build and push the new image, then `helm upgrade` with the new `image.tag`.

Check `/v1/meta` afterwards for the new `server_version`.

## Updating to Server 0.2.0

Server 0.2.0 adds D1 migration `0007_moved_accounts.sql` and the `moved_notice` capability, so
your users can [move to Liso Cloud](/guide/move-to-liso-cloud) and their devices can follow. Apply the
migration before you deploy the new Worker:

- **`deploy.sh`:** run it again. It applies migrations, then deploys.
- **Deploy button or by hand:** apply migrations (`wrangler d1 migrations apply DB --remote`),
  then deploy. The Deploy button doesn't apply migrations.
- **Docker Compose and Helm:** pull or rebuild the image and restart. Migrations run on start.

Then check that `/v1/meta` reports `"moved_notice": true`.

Server 0.2.0 also rejects a new registration whose Liso ID doesn't match the account's keys.
Existing accounts are not affected. Your users can move whether or not you update.

## Post-quantum TLS

Liso encrypts your vault on your devices with post-quantum cryptography, so the server never sees
plaintext. TLS is a second layer that protects tokens, metadata and ciphertext in transit. To
keep it safe from "record now, decrypt later" attacks, your server should negotiate
**X25519MLKEM768** (X25519 combined with ML-KEM-768).

- **Cloudflare Workers:** nothing to configure. Cloudflare offers X25519MLKEM768 on
  `*.workers.dev` and custom domains.
- **nginx, HAProxy and other OpenSSL-based proxies:** build against OpenSSL 3.5 or later and
  allow the group:

  ```nginx
  ssl_protocols TLSv1.3 TLSv1.2;
  ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1;
  ```

- **Caddy and Traefik:** releases built with Go 1.24 or later enable it by default. The Compose
  file uses `caddy:2.9-alpine`; check it with the command below and move to a newer Caddy image if
  it doesn't negotiate the group.
- **Managed load balancers:** pick the provider's ML-KEM or "post-quantum" TLS policy.

Keep classical X25519 in the list so older clients can still connect.

**Check your server** with OpenSSL 3.5 or later (the macOS system `openssl` is LibreSSL and
can't do this; install OpenSSL from Homebrew):

```sh
openssl s_client -connect sync.example.com:443 -servername sync.example.com \
  -groups X25519MLKEM768 -brief </dev/null 2>&1 | grep -i 'group\|temp key'
```

A post-quantum server prints `Negotiated TLS1.3 group: X25519MLKEM768`. If the handshake fails
or shows another group, Liso still works and your vault stays end-to-end encrypted, but the
transport layer is classical only.

## Monitoring

- **Health check:** `GET /v1/meta` returns HTTP 200 with JSON. Behind the bundled Caddy,
  `/health` returns the same. `GET /` returns `liso-sync`.
- **Docker:** the container has a built-in health check on `/v1/meta` every 30 seconds.
  `docker compose -f selfhost/docker/docker-compose.yml ps` shows its state, and `docker logs
  liso-sync` shows startup and migration output.
- **Kubernetes:** liveness and readiness probes call `/v1/meta`.
- **Cloudflare:** Workers observability logs are on (invocation logs off). Use the dashboard or
  `wrangler tail` to watch errors.

Watch for `setup_required` turning `true` on a server that already has an admin: it means the
database migrations are missing.

## Removing a server

- **Cloudflare:** `wrangler delete --config <your generated config>` removes the Worker and its
  Durable Objects. Delete the D1 database (`wrangler d1 delete liso-sync`) and the R2 bucket
  separately.
- **Docker:** `docker compose -f selfhost/docker/docker-compose.yml down -v` stops the server and
  deletes its volumes.
- **Helm:** `helm uninstall liso-sync`, then delete the PersistentVolumeClaim.

Before you remove a server that people use, ask them to
[move to Liso Cloud](/guide/move-to-liso-cloud) or export their vaults.

## Local development

```sh
cp server/sync/.dev.vars.example server/sync/.dev.vars   # fill in TOKEN_SECRET and SETUP_CODE
pnpm --dir server/sync migrate:local
pnpm --dir server/sync dev                                 # http://localhost:8787/v1/meta
```

## Troubleshooting

| Symptom | Cause and fix |
| --- | --- |
| Error `server_misconfigured`: "TOKEN_SECRET is missing or shorter than 32 chars" | Set `TOKEN_SECRET` to at least 32 random characters. |
| Error `server_misconfigured`: "SETUP_CODE is not configured" | Set `SETUP_CODE`, then create the admin account. |
| "wrong setup code" | Check the code. With `deploy.sh`, `--new-setup-code` makes a new one. |
| "setup code already used" | An admin already exists. Ask the admin for an invite code. |
| "registration needs an invite code" | The server is in `owner` or `invite` mode. Get an invite code. |
| "invite code is invalid or used" | Codes work once and expire. Ask for a new one. |
| `setup_required` stays `true`, or every request fails after an update | Migrations weren't applied. Apply them, then deploy. |
| "File storage is not available on this server" | Turn on [R2](#turn-on-file-storage-r2) (Cloudflare). |
| "This version of Liso is too old for the server. Please update the app." | The app is older than `MIN_CLIENT_VERSION`. Update the app, or lower the setting. |
| The web app or extension can't connect, but phones can | Add the browser origin to `CORS_ORIGINS`. |
| Sync works but doesn't update live, or pairing never completes | Your proxy blocks WebSocket upgrades. Allow them. |
| Everyone was signed out | `TOKEN_SECRET` changed. Devices sign in again automatically. |

## Related

- [Getting started](/guide/getting-started)
- [Move to Liso Cloud](/guide/move-to-liso-cloud)
- [Devices](/guide/devices)
- [Security and cryptography](/guide/security-and-crypto)
- [CLI reference](/guide/cli-reference)
