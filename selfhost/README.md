# Self-hosting the Liso sync server

The Liso sync server (`server/sync`, AGPL-3.0-only) is zero-knowledge: it stores ciphertext,
verifies Ed25519 signatures and never sees vault keys or plaintext. You can deploy it on
Cloudflare Workers, on any host with Docker Compose, or on Kubernetes with Helm.

| Path | Best for |
| --- | --- |
| **Cloudflare Workers** ([`deploy.sh`](deploy.sh) / [`deploy-cloudflare.md`](deploy-cloudflare.md)) | Serverless personal or family hosting. Fits on the Workers Free plan with D1 and Durable Objects. |
| **Docker Compose** ([`docker/`](docker/)) | Single-VPS or homelab hosting with `workerd`, persistent `/data` SQLite state, and optional automatic HTTPS via Caddy. |
| **Kubernetes Helm** ([`helm/liso-sync/`](helm/liso-sync/)) | Cluster deployments with a PVC, non-root read-only container, liveness/readiness probes, and Ingress TLS. |

---

## 1. Cloudflare Workers

```sh
pnpm install
pnpm --dir server/sync exec wrangler login
selfhost/deploy.sh                 # or: selfhost/deploy.sh --name my-liso --dry-run
```

The script provisions D1, applies migrations, deploys the Worker, and prints your server URL,
a one-time **setup code** and a QR code (when `qrencode` is installed). In the Liso app choose
**Self-hosted server**, scan the QR code (or enter the URL and setup code) and create your
account: the first account becomes the server admin.

For manual deployment, enabling R2 file attachments, custom domains, and upgrades, see
[`deploy-cloudflare.md`](deploy-cloudflare.md).

---

## 2. Docker Compose

`selfhost/docker/` runs `server/sync` inside a hardened Node 24 / `workerd` container with a
read-only root filesystem, a persistent `/data` volume, and an optional Caddy reverse proxy
for automatic Let's Encrypt HTTPS and WebSocket upgrades.

### Setup

1. Generate required secrets and export them in your shell (or load them from an untracked file
   based on [`docker/docker.env.example`](docker/docker.env.example)):

   ```sh
   export TOKEN_SECRET="$(openssl rand -base64 48)"
   export SETUP_CODE="$(openssl rand -hex 12)"
   export LISO_DOMAIN="sync.example.com"
   export CADDY_EMAIL="admin@example.com"
   ```

2. Build and start `liso-sync` alone (listening on `127.0.0.1:8787`):

   ```sh
   docker compose -f selfhost/docker/docker-compose.yml up -d --build
   curl -fsS http://127.0.0.1:8787/v1/meta
   ```

3. Or start with the bundled Caddy HTTPS reverse proxy:

   ```sh
   docker compose -f selfhost/docker/docker-compose.yml --profile proxy up -d --build
   curl -fsS "https://${LISO_DOMAIN}/health"
   ```

### Backup and restore

Use the provided scripts to back up and restore the persistent `/data` volume (SQLite D1 +
Durable Object state). Both scripts briefly stop `liso-sync` to guarantee a clean snapshot and
restart it automatically on exit.

```sh
# Create a timestamped .tar.gz archive in ./backups
./selfhost/docker/backup.sh ./backups

# Restore an archive into the persistent volume
./selfhost/docker/restore.sh ./backups/liso-sync-backup-20260101T000000Z.tar.gz
```

---

## 3. Kubernetes (Helm)

The Helm chart in [`helm/liso-sync/`](helm/liso-sync/) deploys `liso-sync` as a single-replica
`Recreate` Deployment backed by a PersistentVolumeClaim.

```sh
# Recommended: create the Kubernetes Secret ahead of time
kubectl create secret generic liso-sync-secret \
  --from-literal=TOKEN_SECRET="$(openssl rand -base64 48)" \
  --from-literal=SETUP_CODE="$(openssl rand -hex 12)"

# Install the chart
helm upgrade --install liso-sync ./selfhost/helm/liso-sync \
  --set secrets.existingSecret=liso-sync-secret \
  --set ingress.enabled=true \
  --set ingress.hosts[0].host=sync.example.com
```

See [`helm/liso-sync/values.yaml`](helm/liso-sync/values.yaml) for storage class, TLS, CORS,
resource limits, and security context options.

---

## Updating to server 0.2.0

Server 0.2.0 lets your users move their accounts to another server, such as Liso Cloud
("Move to Liso Cloud" in Liso 2.2). It adds:

- **Migration `0007_moved_accounts.sql`.** A D1 table that keeps a moved account's signed notice
  for one year, even after the account is deleted.
- **`POST` and `GET /v1/account/moved`.** A device records where the account went, signed by the
  account's identity keys. The account then becomes read-only on your server: new changes get
  409 `account_moved`, and its other devices learn where to go.
- **Capability `moved_notice: true`** in `/v1/meta`. Liso 2.2 checks it before it sends the
  notice. Older servers still work: the app then leaves only an encrypted note in the vault.
- **A Liso ID check at registration.** The server rejects a `liso_id` that doesn't match the
  identity keys (400 `validation_failed`). Existing accounts are not affected.

**Apply the migration before you deploy the new Worker.** Without the table, recording a move
fails part-way.

How to update:

- **`deploy.sh` (one-click):** pull the new version and run `selfhost/deploy.sh` again. It
  applies migrations, then deploys, and keeps your secrets.
- **Deploy button or a fork of the template:** sync your fork, then apply migrations by hand
  (`deploy-cloudflare.md` step 2) before or right after the new deploy. The Deploy button
  doesn't apply migrations.
- **By hand:** steps 2 and 4 in [`deploy-cloudflare.md`](deploy-cloudflare.md), in that order.
- **Docker Compose and Helm:** rebuild or pull the new image and restart. The entrypoint applies
  migrations on start.

Check it worked: `curl -fsS https://<your-server>/v1/meta` shows `"moved_notice": true`.

Your users can move their accounts whether or not you update. If you update, devices they
haven't switched yet find the move even after the old account is removed.

If everyone has moved off your server, you can shut it down: see "Removing" in
[`deploy-cloudflare.md`](deploy-cloudflare.md).

## Who can register

`REGISTRATION_MODE` controls account creation:

- `owner` (default): the setup code creates the admin; after that only invite codes minted by
  the admin (`POST /v1/registration-invites`) can register.
- `invite`: like `owner`, but every member can mint invite codes.
- `open`: anyone who knows the URL can register. Not recommended for a personal server.

## Agent approvals and push wake-ups

By default a self-hosted server delivers agent approval requests over live sockets only. The open
server has no APNs, FCM or Web Push sender of its own (`/v1/meta` reports
`capabilities.push = ["socket"]`), so a request reaches a phone, tablet or computer only while
Liso is running there with approvals turned on.

**Liso push relay (optional).** To wake closed apps too, forward wake-ups to the Liso push relay
with an installation key, much like Bitwarden's relay:

| Setting | Where | Meaning |
| --- | --- | --- |
| `PUSH_RELAY_URL` | variable | `https://api.lisovault.com` |
| `PUSH_RELAY_KEY` | secret | Your installation key (`lpr_...`), from the Liso team |
| `PUSH_RELAY_PROVIDERS` | variable, optional | Comma list to narrow `apns,fcm,webpush,unifiedpush` |

Cloudflare: add the URL to `vars` and run `wrangler secret put PUSH_RELAY_KEY`. Docker: set both
in your env file. Helm: `config.pushRelayUrl` and `secrets.pushRelayKey` (or `PUSH_RELAY_KEY` in
`secrets.existingSecret`). With both set, `capabilities.push` lists the relayed providers.

- **Content-free.** Each wake-up sends only the device's push address (APNs/FCM token or Web Push
  endpoint and keys), the APNs environment and `{t: "aa", id}`: "an approval is waiting" and its
  id. No account id, device id, vault data or request content. The device fetches and decrypts the
  request from your server after it unlocks. The relay stores no push addresses or payloads.
- **Official apps only.** APNs and FCM tokens belong to the official Liso apps (Liso's APNs topic
  and Firebase project), so wake-ups reach official App Store, Play and Liso-signed builds only.
  Apps you build yourself keep live sockets.
- A revoked or wrong key gets `401`; the relay rate-limits each key (120 wake-ups a minute).

## What the server stores

Account and vault ids, record ids and types, ciphertext sizes and timestamps, device platforms,
the membership graph and encrypted blobs, plus push registrations for devices with agent
approvals turned on. It never sees item contents, titles, file names or any
decryption key. See [server/sync](../server/sync/README.md#what-the-server-stores) and the
[crypto spec](../packages/crypto-spec/SPEC.md).

## Local development

```sh
cp server/sync/.dev.vars.example server/sync/.dev.vars   # fill in TOKEN_SECRET and SETUP_CODE
pnpm --dir server/sync migrate:local
pnpm --dir server/sync dev                                 # http://localhost:8787/v1/meta
```
