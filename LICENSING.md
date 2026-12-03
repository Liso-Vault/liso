# Licensing

> DRAFT for legal review.

Liso's client apps, browser extension, and self-hostable Cloudflare sync server (`server/sync`) are
open source under **AGPL-3.0-only**. The formal crypto specification, wire contracts, TypeScript
and Dart SDKs, `liso` CLI (including its `liso mcp` agent server), pack schemas &amp; validator, first-party content packs,
self-host templates, and docs are open source under **Apache-2.0**.

Liso Cloud (`api.lisovault.com`) runs on the proprietary **Liso Cloud Engine** (billing, quotas, legacy
v1 migration bridges, admin, and hosted sites), which is not open source and is not in this
repository.

## What is open

| Folder                                                                                          | License                                |
| ----------------------------------------------------------------------------------------------- | -------------------------------------- |
| `client/` (Flutter iOS, Android, macOS, Windows, Linux, web)                                    | [AGPL-3.0-only](LICENSES/AGPL-3.0.txt) |
| `apps/extension` (Chrome, Firefox, Safari MV3 browser extension)                                | AGPL-3.0-only                          |
| `server/sync` (self-hostable Cloudflare Workers + Durable Objects + D1 + R2 sync server)        | AGPL-3.0-only                          |
| `packages/crypto-spec`, `packages/contracts`, `packages/pack-formats`                           | [Apache-2.0](LICENSES/Apache-2.0.txt)  |
| `packages/pack-check`, `packages/liso-crypto-ts`, `packages/liso-sync-ts`                       | Apache-2.0                             |
| `dart/liso_crypto`, `dart/liso_contracts`, `dart/liso_packs`, `dart/liso_legacy_v1`, `dart/liso_sdk`, `dart/cli` | Apache-2.0              |
| `packs/`, `gallery/`, `examples/`, `agent-kit/`, `selfhost/`, `docs-site/`                      | Apache-2.0                             |
| `.github/actions/pack-check/`, `.claude-plugin/marketplace.json`                                | Apache-2.0                             |

Each folder has its own `LICENSE` file, and that file governs. Third-party software keeps its own
licenses ([THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).

## Self-hosting

Anyone can deploy `server/sync` to their own Cloudflare account (free or paid) with zero license
keys or artificial restrictions using the templates in [selfhost/](selfhost/).
If you modify `server/sync`, `client/`, or `apps/extension` and offer it to others (including over
a network), you must make your modified source available under AGPL-3.0-only and use your own
name and branding ([TRADEMARKS.md](TRADEMARKS.md)).

Official Liso app builds are compiled from the open `client/` and `apps/extension` source with
release configuration (public SDK keys and service URLs); they contain no closed code.

## Name and logo

"Liso", the diamond-labyrinth logo, icons, the `lisovault.com` and `liso.dev` domains, and `com.liso.app` identifiers are trademarks of
Stackwares. No open-source license here grants rights to them. See [TRADEMARKS.md](TRADEMARKS.md).

## Contributing

Every contribution requires the [CLA](CLA.md). See [CONTRIBUTING.md](CONTRIBUTING.md).

## Questions

Licensing or commercial inquiries: hello@lisovault.com.
