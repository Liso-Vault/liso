---

name: liso-selfhost
description: Deploy and run your own Liso sync server on Cloudflare (Deploy button or selfhost/deploy.sh), including registration modes and optional R2 file storage. Use when a user wants to self-host Liso.
---

# Self-hosting Liso

The self-hosted server is `server/sync`: a Cloudflare Worker with Durable Objects (one per account
and per vault) and D1 for indexes. It stores only ciphertext. Self-hosting is free and has no
feature limits.

## Ways to deploy

1. **Deploy to Cloudflare button** from the public `Liso-Vault/liso-sync` repository (a bundled
   copy of `server/sync`). Its `deploy` script applies D1 migrations
   (`wrangler d1 migrations apply DB --remote`) before `wrangler deploy`, because the button does
   not run migrations itself.
2. **From the monorepo**: `selfhost/deploy.sh` provisions D1 and Durable Objects, migrates,
   deploys, then prints a one-time setup code and a QR code the Liso app scans to connect.

Follow `selfhost/README.md` for the exact steps; it is kept current with the scripts.

## After deploying

- Registration is controlled by `REGISTRATION_MODE`: `owner` (default; the first account created
  with the setup code becomes admin), `invite` (admin-minted codes) or `open`. Never leave a
  personal server on `open`.
- In the app, choose the self-hosted server mode and scan the QR code or enter the URL.

## Files (optional)

The default template ships without R2, so file attachments are off (the server reports
`files: false` and the apps hide file features). R2 needs an "R2 subscription" checkout in the
Cloudflare dashboard even on the free plan; then add the R2 binding as `selfhost/` describes and
redeploy.

## Limits worth knowing

Workers Free allows 100k requests a day, enough for personal use. Request bodies are capped at
100 MB on Free and Pro, which is why uploads stream as 8 MiB multipart parts.
