<p align="center">
  <img src="media/liso-icon.png" width="112" height="112" alt="Liso logo">
</p>

<h1 align="center">Liso</h1>

<p align="center">
  <strong>The open-source, zero-knowledge password manager and encrypted file vault.</strong><br>
  Encrypted on your device. Synced through Liso Cloud, your own server, or not at all.
</p>

<p align="center">
  <a href="LICENSING.md"><img alt="License: AGPL-3.0 and Apache-2.0" src="https://img.shields.io/badge/license-AGPL--3.0%20%7C%20Apache--2.0-00A465"></a>
  <a href="https://github.com/Liso-Vault/liso/actions/workflows/ci.yml"><img alt="CI" src="https://github.com/Liso-Vault/liso/actions/workflows/ci.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Liso-Vault/liso/actions/workflows/codeql.yml"><img alt="CodeQL" src="https://github.com/Liso-Vault/liso/actions/workflows/codeql.yml/badge.svg?branch=main"></a>
  <a href="https://github.com/Liso-Vault/liso/releases"><img alt="Latest release" src="https://img.shields.io/github/v/release/Liso-Vault/liso?filter=v2*&include_prereleases&sort=semver&label=release&color=00A465"></a>
  <a href="https://lisovault.com/download"><img alt="Get Liso" src="https://img.shields.io/badge/get%20liso-iPhone%20%C2%B7%20Android%20%C2%B7%20Mac%20%C2%B7%20Web-02F297"></a>
  <a href="https://github.com/Liso-Vault/liso/stargazers"><img alt="GitHub stars" src="https://img.shields.io/github/stars/Liso-Vault/liso?style=flat&color=00A465"></a>
  <a href="https://www.tensorblock.co/mcp/servers/github-liso-vault-liso-b22191b2"><img src="https://mcp-index.tensorblock.co/v1/servers/github-liso-vault-liso-b22191b2/badge.svg" alt="Indexed on TensorBlock MCP Index" /></a>
</p>

<p align="center">
  <a href="https://lisovault.com/download"><b>Get Liso</b></a> ·
  <a href="https://lisovault.com"><b>Website</b></a> ·
  <a href="https://docs.lisovault.com"><b>Docs</b></a> ·
  <a href="https://app.lisovault.com"><b>Web app</b></a> ·
  <a href="https://lisovault.com/pricing"><b>Pricing</b></a> ·
  <a href="https://lisovault.com/cli-mcp"><b>CLI &amp; MCP</b></a> ·
  <a href="https://lisovault.com/self-host"><b>Self-host</b></a> ·
  <a href="https://lisovault.com/compare"><b>Compare</b></a> ·
  <a href="https://lisovault.com/cryptography"><b>Security</b></a> ·
  <a href="https://lisovault.com/llms.txt"><b>llms.txt</b></a>
</p>

> [!NOTE]
> **Liso is out on iPhone, iPad, Android, Mac, Windows, Linux, the web, and the `liso` CLI & MCP server: [get it here](https://lisovault.com/download).**
> This repository holds the complete rewrite: apps, browser extension, sync server, crypto spec,
> SDKs, docs, and CLI. Anything marked _coming soon_ below (browser extension store listings)
> is still in review (build from source today). Looking for Liso v1? See the
> [`v1` branch](https://github.com/Liso-Vault/liso/tree/v1).

## Why Liso

- **Zero-knowledge.** Your vault is encrypted on your device with standard, published algorithms
  (XChaCha20-Poly1305, Argon2id, X-Wing hybrid KEM, Ed25519 + ML-DSA-65 via libsodium & NIST
  post-quantum standards). The server stores ciphertext it cannot read, and nobody at Liso can
  reset your password or open your vault.
- **Open source, top to bottom.** The apps, the browser extension, the sync server, the
  [byte-level crypto spec](packages/crypto-spec/SPEC.md) and its test vectors are all in this
  repository. Official builds are compiled from this source.
- **Your choice of sync.** Use **Liso Cloud** (paid, run by the Liso team), **self-host** the
  sync server on your own Cloudflare account (free, no limits from us), or keep everything on
  **this device only**, fully offline.
- **Every platform.** Web, iOS, Android, macOS, Windows, Linux, Chrome, Firefox, and the `liso`
  command line with an MCP server for AI agents.
- **No ads, no analytics, no tracking.** No analytics, crash-reporting, ad or attribution SDKs in
  any app, so there is nothing to opt out of. No email address or username needed.

<p align="center">
  <img src="media/screenshot.png" width="100%" alt="Liso on desktop — zero-knowledge vault, 2FA, encrypted files, and post-quantum security">
</p>

## Features

<details open>
<summary><b>Vault and items</b></summary>

- Templates for logins, cards, secure notes, identities, bank accounts, Wi-Fi, software licenses
  and more, plus your own custom templates.
- Multiple vaults, folders, tags, favorites, sorting, multi-select and fast search, with a
  command palette (Cmd/Ctrl+K) on desktop and tablets.
- **Protected items** ask for authentication every time they are opened.
- Trash with 30-day retention, password generator (passwords and passphrases, with history),
  encrypted `.liso` backups, CSV, JSON and FIDO CXF v1 export, **Liso Send** (encrypted sharing
  links), **Email Aliases** (SimpleLogin, addy.io, Fastmail), **Emergency Access** (trusted
  contacts), **Desktop Quick Panel** (`⌘⇧Space` / `Ctrl+Shift+Space`), and an Encryption Tool for
  text and files.
</details>

<details open>
<summary><b>2FA codes</b></summary>

- Built-in authenticator: scan a QR code, paste an `otpauth://` link or type the setup key, and
  check the live code before saving. 6 or 8 digits, custom intervals and algorithms.
- Attach 2FA to a login, or keep standalone entries in the 2FA tab.
- Move codes to another authenticator app with a QR code.
</details>

<details open>
<summary><b>Encrypted files</b></summary>

- Files are encrypted on your device before upload (chunked XChaCha20-Poly1305) and organized in
  folders with grid and list views.
- On-device previews for images, PDF, video and audio, Markdown, JSON, CSV, Office and
  OpenDocument text, sheets and slides, archives, calendars, contacts, email, source code and
  more. No file content or name is sent anywhere to preview it, and decrypted media is never
  written to disk.
- Needs a server with file storage: Liso Cloud, or a self-hosted server with Cloudflare R2.
</details>

<details open>
<summary><b>Sharing</b></summary>

- Shared vaults: invite another Liso user by their Liso ID, with Owner, Admin, Editor and Viewer
  roles.
- **Safety Numbers** to verify each member in person or on a call; Liso refuses new keys from a
  member whose key changed until you verify them again.
- Removing a member rotates the vault key.
</details>

<details open>
<summary><b>Unlock and devices</b></summary>

- Master password (Argon2id) and a 24-word BIP-39 recovery phrase (12-word phrases also accepted
  on recovery) with a printable Emergency Kit.
- Quick unlock per device: **biometrics** (iOS, Android, macOS), device passcode, **PIN**
  (6–12 digits, off after 5 wrong tries; native apps only) and **passkeys** with the WebAuthn PRF
  extension (web app, iOS 18+, macOS 15+, Android, Windows). The master password is still asked
  for every 14 days.
- Add devices by scanning a QR code from a signed-in device, see every signed-in device, and
  revoke a lost one remotely.
- Auto-lock, lock in the background, clipboard auto-clear and screenshot blocking.
</details>

<details open>
<summary><b>Password health and breach check</b></summary>

- Health score for weak, reused and old passwords, missing 2FA, insecure (HTTP) sites, and audit
  rules from packs.
- Breach check against Have I Been Pwned with k-anonymity: only the first 5 characters of each
  password's SHA-1 hash leave the device, with padding, and only when you ask.
</details>

<details open>
<summary><b>Browser extension</b></summary>

- Chrome 116+, Firefox 128+, and Safari 15.4+ (source-available): autofill, an inline menu,
  password generator, save and update prompts, 2FA codes, realtime sync and passkey unlock.
- Strict fill rules: same registrable domain using the full Public Suffix List, never in hidden
  fields or cross-origin frames, and a prompt first on plain-HTTP and look-alike domains.
- Set up with your recovery phrase or by pairing with a signed-in device. See
  [apps/extension](apps/extension/README.md).
</details>

<details open>
<summary><b>CLI and MCP for AI agents</b></summary>

- `liso` for macOS, Linux and Windows works on the same encrypted vault: sign in, search and read
  items, create and edit them, import and export, manage devices, inject secrets into a command's
  environment with `liso run`, serve SSH keys with `liso ssh-agent`, create encrypted sharing links
  with `liso send`, and expose a scoped local REST API with `liso serve`.
- `liso mcp` gives AI agents (Claude Code, Cursor, Codex and other MCP clients) a scoped,
  approval-gated view of the vault with 51 tools: separate agent tokens, profiles that limit what
  an agent can reach, native desktop/phone/Live Activity approval prompts (with optional timed
  trust), and a hash-chained audit log. It never returns your recovery phrase or master password.
- Full reference: [dart/cli](dart/cli/README.md).
</details>

<details open>
<summary><b>Packs</b></summary>

- Everything you add is a **pack**: item templates, starter vaults, domain rules, importers,
  health audits, password policies and wordlists, themes and `liso run` recipes.
- Packs are declarative data, validated against a schema, and never run code. Each one shows a
  trust label: Official, Reviewed or Third-party.
- Nine first-party packs ship in the apps; build your own with the
  [pack format](packages/pack-formats/FORMAT.md) and the `pack-check` validator. See
  [packs](packs/README.md).
</details>

<details open>
<summary><b>Importers and migration</b></summary>

- Import from Bitwarden, 1Password, LastPass, KeePass, Chrome, Edge, Brave, Firefox, Apple Passwords,
  Dashlane, NordPass, Proton Pass and generic CSV, with automatic detection and a preview before
  anything is written.
- Move from Liso v1 on the same device or from a v1 file. Every v1 user gets a new recovery
  phrase in the new Liso.
</details>

<details open>
<summary><b>34 languages</b></summary>

Arabic, Catalan, Chinese (Simplified and Traditional), Croatian, Czech, Danish, Dutch, English,
Finnish, French, German, Greek, Hebrew, Hungarian, Indonesian, Italian, Japanese, Korean, Malay,
Norwegian, Polish, Portuguese (Brazil and Portugal), Romanian, Russian, Slovak, Spanish (Spain and
Mexico), Swedish, Thai, Turkish, Ukrainian and Vietnamese. The app follows your device language.
</details>

## Download

Get Liso for your device at **[lisovault.com/download](https://lisovault.com/download)**.

<!--
  To flip a row when it goes live: replace "Coming soon" with the store badge or link.
-->

| Platform           | Status                    | Get it                                                                 |
| ------------------ | ------------------------- | ---------------------------------------------------------------------- |
| iOS and iPadOS     | Available                 | [App Store](https://apps.apple.com/app/id1621225567)                   |
| Android            | Available                 | [Google Play](https://play.google.com/store/apps/details?id=com.liso.app) · [FOSS APK (GitHub)](https://github.com/Liso-Vault/liso/releases/latest) |
| macOS              | Available                 | [Mac App Store](https://apps.apple.com/app/id1621225567) · [Direct DMG (GitHub)](https://github.com/Liso-Vault/liso/releases/latest) |
| Web                | Available                 | [app.lisovault.com](https://app.lisovault.com)                         |
| Windows            | Available                 | [GitHub Releases (x64 zip)](https://github.com/Liso-Vault/liso/releases/latest) · Microsoft Store pending |
| Linux              | Available                 | [GitHub Releases (x64 tar.gz)](https://github.com/Liso-Vault/liso/releases/latest) · [Build from source](#flutter-app) |
| Chrome             | Coming soon               | Chrome Web Store · [build from source](#browser-extension)             |
| Firefox            | Coming soon               | Firefox Add-ons · [build from source](#browser-extension)              |
| `liso` CLI and MCP | Available                 | Homebrew (`brew install liso-vault/tap/liso`) · npm (`@liso-vault/cli`) · Scoop · [GitHub Releases](https://github.com/Liso-Vault/liso/releases) |

The web app supports current Chrome, Edge and Firefox, and Safari 18.2+. Native autofill and
website passkeys on iOS, Android and macOS arrived in Liso 2.1 (Settings → AutoFill).

## Security

Liso is built so that a compromised server, or the Liso team, cannot read your vault. Every byte
the clients write is defined in [`packages/crypto-spec/SPEC.md`](packages/crypto-spec/SPEC.md),
and the Dart and TypeScript implementations must pass the same
[shared test vectors](packages/crypto-spec/vectors).

```mermaid
flowchart TD
  subgraph you["Only you have"]
    RP["Recovery phrase<br/>24 BIP-39 words"]
    MP["Master password"]
    QU["Quick unlock on one device<br/>biometrics · PIN · passkey"]
  end

  RP -->|"PBKDF2 + HKDF-SHA256"| RK["Recovery key"]
  MP -->|"Argon2id, 64 MiB"| PK["Password key"]
  QU -->|"secure hardware · Argon2id · WebAuthn PRF"| DK["Device-local key<br/>never synced"]

  RK -->|wraps| AMK
  PK -->|wraps| AMK
  DK -->|wraps| AMK

  AMK["Account Master Key<br/>random 256-bit"] -->|wraps| KS["Account keyset<br/>Ed25519 + ML-DSA-65 · X-Wing sharing"]
  AMK -->|wraps| VK["Vault keys<br/>one per key epoch"]
  KS -->|"opens sealed, signed invites"| SVK["Shared vault keys"]
  SVK --> VK

  VK -->|HKDF| REC["Items<br/>XChaCha20-Poly1305<br/>bound to vault, item, type, revision"]
  VK -->|"HKDF, wraps a key per file"| FIL["Files<br/>chunked XChaCha20-Poly1305"]

  REC -. ciphertext only .-> SRV[("Sync server")]
  FIL -. ciphertext only .-> SRV
```

- **Random keys, wrapped many ways.** The Account Master Key is random. The recovery phrase,
  the master password and each device's quick unlock only wrap it, so you can change your
  password or rotate your phrase without re-encrypting the vault or changing your identity.
- **Tamper-evident records.** Each item's ciphertext is bound to its vault, item ID, type, key
  epoch and revision, so the server cannot swap items or replay an older version.
- **Signed devices.** Each device has its own hybrid Ed25519 + ML-DSA-65 keys, enrolled with
  your identity keys, and signs a server challenge for a 5-minute access token. Revoked devices wipe
  their data on the next connection.
- **Verified sharing.** Vault keys are shared as X-Wing (`SealPQ`) post-quantum sealed boxes inside
  signed invites, and members compare Safety Numbers to rule out a key swap.

**What the server can see:** account and vault IDs, item IDs and types, sizes, revision counts
and timestamps, file sizes, device names, platforms and last-seen times, and who shares which
vault. **What it never sees:** item titles or contents, passwords, notes, 2FA secrets, file names
or contents, your master password, your recovery phrase, or any key that decrypts them.

**Audit status.** Liso has been reviewed internally (crypto, device pairing, autofill, MCP,
server authorization and client hardening). It has **not yet had an independent external
audit**; a focused review of the crypto spec and the sync server is planned, and its report will
be published here.

**Found a vulnerability?** Please report it privately: see [SECURITY.md](SECURITY.md), email
security@lisovault.com, or use
[GitHub private vulnerability reporting](https://github.com/Liso-Vault/liso/security/advisories/new).

## Self-hosting

The sync server ([`server/sync`](server/sync/README.md)) runs on **Cloudflare Workers** (Durable
Objects, D1, optional R2 for files), **Docker Compose** (`ghcr.io/liso-vault/liso-sync` via
`workerd` + Caddy), or **Kubernetes Helm** (`selfhost/helm/`). A personal or family server fits the
Cloudflare Workers Free plan, and self-hosted servers are free and unrestricted: no license key, no
billing.

Deploy to Cloudflare from a clone (Node 24+, pnpm and a Cloudflare account):

```sh
git clone https://github.com/Liso-Vault/liso.git && cd liso
pnpm install
pnpm --dir server/sync exec wrangler login
selfhost/deploy.sh                 # or: selfhost/deploy.sh --name my-liso --dry-run
```

The script creates the D1 database, applies migrations, deploys, and prints your server URL, a
one-time **setup code** and a QR code. In the Liso app choose **Self-hosted Server**, enter the
URL and setup code, and create your account: the first account becomes the server admin, who can
invite others. Docker Compose, Helm, file storage (R2), custom domains and upgrades:
[selfhost/](selfhost/README.md) · [docs.lisovault.com/guide/self-hosting](https://docs.lisovault.com/guide/self-hosting).

## Documentation

| Topic                       | Where                                                                                         |
| --------------------------- | --------------------------------------------------------------------------------------------- |
| Website & AI-readable docs  | [lisovault.com](https://lisovault.com/) · [llms.txt](https://lisovault.com/llms.txt) · [pricing.md](https://lisovault.com/pricing.md) · [SKILL.md](https://lisovault.com/SKILL.md) |
| Documentation site          | [docs.lisovault.com](https://docs.lisovault.com) · [Getting Started](https://docs.lisovault.com/guide/getting-started) · [Security](https://docs.lisovault.com/guide/security-and-crypto) · [source](docs-site/index.md) |
| Pricing & plans             | [lisovault.com/pricing](https://lisovault.com/pricing) · [compare managers](https://lisovault.com/compare) |
| Crypto specification        | [packages/crypto-spec/SPEC.md](packages/crypto-spec/SPEC.md) · [architecture overview](https://lisovault.com/cryptography) |
| Record payloads and merging | [packages/contracts/RECORDS.md](packages/contracts/RECORDS.md)                                |
| Self-hosting                | [selfhost/README.md](selfhost/README.md) · [manual deploy](selfhost/deploy-cloudflare.md) · [guide](https://lisovault.com/self-host) |
| Sync server                 | [server/sync/README.md](server/sync/README.md)                                                |
| CLI and MCP server          | [dart/cli/README.md](dart/cli/README.md) · [CLI & MCP guide](https://lisovault.com/cli-mcp)   |
| Migration & importers       | [migration guide](https://lisovault.com/migrate)                                              |
| Browser extension           | [apps/extension/README.md](apps/extension/README.md)                                          |
| Flutter app                 | [client/README.md](client/README.md)                                                          |
| Pack format and validator   | [packages/pack-formats/FORMAT.md](packages/pack-formats/FORMAT.md) · [packs/](packs/README.md) |
| Dart and TypeScript SDKs    | [dart/liso_sdk](dart/liso_sdk/README.md) · [liso_crypto](dart/liso_crypto/README.md) · [@liso/crypto-ts](packages/liso-crypto-ts/README.md) |
| Agent Kit (AI skills)       | [agent-kit/README.md](agent-kit/README.md)                                                    |
| Support & help              | [lisovault.com/support](https://lisovault.com/support) · [SUPPORT](.github/SUPPORT.md)        |

## Repository layout

```text
client/              Flutter app: iOS, Android, macOS, Windows, Linux and web      AGPL-3.0
apps/extension/      Browser extension for Chrome and Firefox (MV3, WXT)            AGPL-3.0
server/sync/         Self-hostable sync server (Cloudflare Workers, DOs, D1, R2)    AGPL-3.0
packages/
  crypto-spec/       Byte-level crypto spec and shared test vectors                 Apache-2.0
  contracts/         Wire and record schemas (zod), JSON Schema, Dart codegen       Apache-2.0
  liso-crypto-ts/    TypeScript crypto (@liso/crypto-ts)                            Apache-2.0
  liso-sync-ts/      TypeScript sync engine (@liso/sync-ts)                         Apache-2.0
  pack-formats/      Pack schemas and format reference                              Apache-2.0
  pack-check/        Pack validator (@liso/pack-check)                              Apache-2.0
dart/
  liso_crypto/       Dart crypto                                                    Apache-2.0
  liso_contracts/    Dart wire contracts                                            Apache-2.0
  liso_packs/        Pack parser, importer engine, audits, SVG sanitizer            Apache-2.0
  liso_sdk/          Vault engine shared by the app and the CLI                     Apache-2.0
  liso_legacy_v1/    Read-only Liso v1 decoder for migration                        Apache-2.0
  cli/               The liso CLI and its MCP server                                Apache-2.0
packs/               First-party content packs                                      Apache-2.0
gallery/             Pack directory listing                                         Apache-2.0
examples/            Example pack to start from                                     Apache-2.0
agent-kit/           Skills and MCP config for AI coding agents                     Apache-2.0
docs-site/           Public documentation site (VitePress, docs.lisovault.com)      Apache-2.0
selfhost/            Self-hosting scripts, Docker Compose, Helm and guides          Apache-2.0
LICENSES/            Full license texts (AGPL-3.0, Apache-2.0)                      —
.github/actions/     pack-check GitHub Action                                       Apache-2.0
```

## Build from source

You need Node.js 24+ and pnpm 12 for the TypeScript side, Dart 3.14+ for the packages and CLI,
Flutter 3.50+ for the app, and a C toolchain (libsodium is built from source by a Dart build
hook). Run `pnpm install` once at the repository root.

### Flutter app

```sh
cd client
cp dart_defines/liso.debug.example.json dart_defines/liso.debug.json
flutter pub get
flutter run --dart-define-from-file=dart_defines/liso.debug.json
flutter analyze && flutter test
```

On Android add `--flavor foss` (open source build, UnifiedPush) or `--flavor play` (Google Play,
FCM): `flutter run --flavor foss --dart-define-from-file=dart_defines/liso.debug.json`.
Release builds use `dart_defines/liso.release.json` (from `liso.release.example.json`). Web:
`bash tool/build_web.sh debug && python3 tool/serve_web.py`. Self-built apps never show billing.
Details: [client/README.md](client/README.md).

### Browser extension

```sh
pnpm --filter @liso/extension dev            # Chrome with live reload (dev:firefox for Firefox)
pnpm --filter @liso/extension build          # .output/chrome-mv3 and .output/firefox-mv3
pnpm --filter @liso/extension test
```

Then load the unpacked build from `chrome://extensions` or `about:debugging`. Details:
[apps/extension/README.md](apps/extension/README.md).

### CLI

```sh
cd dart/cli
dart build cli -o build/liso
./build/liso/bundle/bin/liso --help
```

Keep `bundle/bin` and `bundle/lib` together. Details: [dart/cli/README.md](dart/cli/README.md).

### Sync server

```sh
cp server/sync/.dev.vars.example server/sync/.dev.vars   # fill in TOKEN_SECRET and SETUP_CODE
pnpm --dir server/sync migrate:local
pnpm --dir server/sync dev                                # http://localhost:8787/v1/meta
pnpm --filter @liso/sync-server test
```

### Packages and tests

```sh
pnpm typecheck && pnpm test                               # all TypeScript packages
(cd dart && dart pub get && dart analyze --fatal-infos)
for pkg in liso_crypto liso_contracts liso_packs liso_legacy_v1 liso_sdk cli; do
  (cd "dart/$pkg" && dart test)
done
```

## Contributing

Bug reports, fixes, packs, docs and translations are welcome. Start with
[CONTRIBUTING.md](CONTRIBUTING.md); every pull request needs the one-time [CLA](CLA.md)
comment. Please follow the [Code of Conduct](CODE_OF_CONDUCT.md).

- **Questions and ideas:** [GitHub Discussions](https://github.com/Liso-Vault/liso/discussions).
- **Bugs and feature requests:** [issues](https://github.com/Liso-Vault/liso/issues/new/choose).
- **Translations** are done by people, never by machine-translation services. Corrections from
  native speakers are very welcome; see [CONTRIBUTING.md](CONTRIBUTING.md#translations).
- **Packs:** share templates, importers and audits; see [packs](packs/README.md) and
  [gallery](gallery/README.md).
- **Help with the app:** [lisovault.com](https://lisovault.com) or hello@lisovault.com. See
  [SUPPORT](.github/SUPPORT.md).

## License

Liso uses a split license; each folder's `LICENSE` file governs. Summary
([LICENSING.md](LICENSING.md)):

- **AGPL-3.0-only:** the Flutter app (`client/`), the browser extension (`apps/extension`) and the
  sync server (`server/sync`).
- **Apache-2.0:** the crypto spec, contracts, Dart and TypeScript SDKs, the `liso` CLI and MCP
  server, pack formats and validator, first-party packs, the Agent Kit and the self-host
  templates.
- The hosted Liso Cloud service runs on a proprietary engine (billing, quotas, v1 migration
  bridge) that is not in this repository. Official app builds contain no closed code.
- "Liso", the diamond-labyrinth logo and the `com.liso.app` identifiers are trademarks of
  Stackwares. Forks are welcome under their own name: see [TRADEMARKS.md](TRADEMARKS.md).

Third-party notices: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) · [NOTICE](NOTICE).

## Liso v1

Looking for Liso v1? Its code is on the [`v1` branch](https://github.com/Liso-Vault/liso/tree/v1)
(final state tagged [`v1-final`](https://github.com/Liso-Vault/liso/tree/v1-final)). Liso
can import your v1 vault; see [Importers and migration](#features).
