# Deploying to Cloudflare by hand

These steps are what `selfhost/deploy.sh` automates. Run commands from `server/sync` (or pass
`--config`). You need Node 24+, pnpm and a Cloudflare account (`wrangler login`).

## 1. Create the D1 database

```sh
pnpm exec wrangler d1 create liso-sync
```

Copy `selfhost/wrangler.selfhost.jsonc` to `selfhost/wrangler.generated.jsonc` (gitignored) and add
the printed `database_id` to the `d1_databases` entry.

## 2. Apply migrations

D1 migrations are not applied by `wrangler deploy` or by the Deploy button. Apply them before every
deploy that ships a new migration:

```sh
pnpm exec wrangler d1 migrations apply DB --remote --config ../../selfhost/wrangler.generated.jsonc
```

## 3. Secrets

| Secret         | Value                                                                                                                                                                                   |
| -------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `TOKEN_SECRET` | At least 32 random characters, e.g. `openssl rand -base64 48`. Signs 5-minute access tokens and auth challenges. Changing it signs every device out (they sign in again automatically). |
| `SETUP_CODE`   | A one-time code. The first account created with it becomes the admin; after that it is ignored.                                                                                         |

Put them in a JSON file outside the repo and deploy with `--secrets-file`, or use
`wrangler secret put TOKEN_SECRET` after the first deploy.

## 4. Deploy

```sh
pnpm exec wrangler deploy --config ../../selfhost/wrangler.generated.jsonc --secrets-file /path/to/secrets.json
curl https://liso-sync.<subdomain>.workers.dev/v1/meta
```

`/v1/meta` reports `capabilities.setup_required: true` until the admin account exists.

## Enabling files (R2)

R2 requires an "R2 subscription" checkout in the Cloudflare dashboard, even on the free tier, so
files are off by default and the apps hide file features (`capabilities.files: false`).

1. Enable R2 in the dashboard, then `pnpm exec wrangler r2 bucket create liso-sync-files`.
2. Uncomment the `r2_buckets` block in your generated config.
3. Deploy again. Uploads stream through the Worker as 8 MiB multipart parts; uncommitted uploads
   are deleted after 24 hours (`STALE_UPLOAD_SECONDS`).

## Custom domain and CORS

Add a `routes` entry (`{ "pattern": "sync.example.com", "custom_domain": true }`) to the config.
Native apps do not need CORS; for the web app or the browser extension, list their origins in
`CORS_ORIGINS` (comma-separated, e.g. `https://app.example.com,chrome-extension://<id>`).

Cloudflare negotiates post-quantum TLS (X25519MLKEM768) on custom domains automatically. To check
it, or to set it up behind your own proxy, see [Post-quantum TLS](tls-pqc.md).

## Rate limits

The `ratelimits` bindings (Workers Rate Limiting) throttle auth, recovery login, pairing and
registration per key. Set `RATE_LIMITS=off` only on a trusted network.

## Upgrading

Pull the new version, then apply migrations and deploy (steps 2 and 4), or re-run
`selfhost/deploy.sh` (it keeps existing secrets unless you pass `--new-setup-code`).
Durable Object storage migrates itself on first use.

Server 0.2.0 ships migration `0007_moved_accounts.sql` (moved-account notices). Apply it before
you deploy the 0.2.0 Worker. Check `/v1/meta` afterwards: it should report
`capabilities.moved_notice: true`. See "Updating to server 0.2.0" in [`README.md`](README.md).

## Removing

`wrangler delete --config ...` removes the Worker and its Durable Objects. Delete the D1
database (`wrangler d1 delete liso-sync`) and the R2 bucket separately.
