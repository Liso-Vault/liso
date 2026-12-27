# liso: command-line client and MCP server

[![Indexed on TensorBlock MCP Index](https://mcp-index.tensorblock.co/v1/servers/github-liso-vault-liso-b22191b2/badge.svg)](https://www.tensorblock.co/mcp/servers/github-liso-vault-liso-b22191b2)

`liso` is the Liso command-line client. It uses the same engine as the apps
(`dart/liso_sdk`), so it reads and writes the same end-to-end encrypted vault, syncs with Liso
Cloud or a self-hosted `server/sync`, or runs fully local. `liso mcp` gives AI agents a scoped,
approval-gated view of the vault over the Model Context Protocol.

License: Apache-2.0.

## Install

Release builds are on the [releases page](https://github.com/Liso-Vault/liso/releases) under
`cli-v<version>` tags: one archive per platform (`liso-<version>-<os>-<arch>`, `.tar.gz` for
Linux x64/arm64, `.zip` for macOS arm64/x64 and Windows x64), `SHA256SUMS`, and a Sigstore bundle
(`<file>.sigstore.json`) for each of them. Each archive holds `bin/` (the executable) and `lib/`
(libsodium and SQLite); keep them together.

The install scripts download a release, check it and install it. They talk only to GitHub and
send no telemetry. Package managers and direct installers:

```sh
# Homebrew (macOS and Linux)
brew install liso-vault/tap/liso

# npm / npx (macOS, Linux, Windows — wraps the signed native binary)
npm install -g @liso-vault/cli
# or run MCP directly: npx -y @liso-vault/cli mcp

# macOS and Linux direct script (installs into ~/.local/share/liso with a symlink in ~/.local/bin)
curl -fsSLO https://lisovault.com/install.sh
less install.sh
bash install.sh                    # newest release; or --version 0.1.0, --dir, --bin-dir
```

```powershell
# Windows (Winget, Scoop, or direct PowerShell script)
winget install LisoVault.Liso
scoop bucket add liso https://github.com/Liso-Vault/scoop-bucket && scoop install liso

# Or direct script (installs into %LOCALAPPDATA%\Programs\liso and adds bin to your user PATH)
Invoke-WebRequest https://lisovault.com/install.ps1 -OutFile install.ps1
notepad install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1   # or -Version 0.1.0, -InstallDir, -NoPath
```

Both scripts check, in order: the Sigstore signature of `SHA256SUMS` (only when
[`cosign`](https://docs.sigstore.dev/cosign/system_config/installation/) is installed; pass
`--require-cosign` / `-RequireCosign` to insist on it), the archive's SHA-256, that the archive
has no paths outside its folder, and the platform signature (macOS code signature, Windows
Authenticode when the release is signed; Windows builds are unsigned for now). Without cosign the checksum only proves the download is intact, not that it came
from this repository. `--verify-only` / `-VerifyOnly` stops before installing.

`liso --version` prints the version and the commit it was built from, e.g. `0.1.0 (1a2b3c4d5e6f)`.

### Verify a download

Every release is built and signed by
[`.github/workflows/release-cli.yml`](../../.github/workflows/release-cli.yml) on a `cli-v*` tag.
To check files by hand (replace `0.1.0` and the archive name):

```sh
# 1. SHA256SUMS was signed by this repository's release workflow for that tag (Sigstore keyless)
cosign verify-blob --bundle SHA256SUMS.sigstore.json \
  --certificate-identity "https://github.com/Liso-Vault/liso/.github/workflows/release-cli.yml@refs/tags/cli-v0.1.0" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  SHA256SUMS
# (any release: --certificate-identity-regexp '^https://github\.com/Liso-Vault/liso/\.github/workflows/release-cli\.yml@refs/tags/cli-v')

# 2. the archive matches SHA256SUMS (macOS: shasum -a 256 -c --ignore-missing SHA256SUMS)
sha256sum --check --ignore-missing SHA256SUMS

# each archive also has its own bundle
cosign verify-blob --bundle liso-0.1.0-linux-x64.tar.gz.sigstore.json \
  --certificate-identity "https://github.com/Liso-Vault/liso/.github/workflows/release-cli.yml@refs/tags/cli-v0.1.0" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  liso-0.1.0-linux-x64.tar.gz

# 3. GitHub build provenance (which workflow run, commit and runner built it)
gh attestation verify liso-0.1.0-linux-x64.tar.gz --repo Liso-Vault/liso
```

macOS builds are signed with a Developer ID Application certificate (hardened runtime, secure
timestamp) and notarized by Apple. A command-line binary cannot carry a stapled ticket, so
Gatekeeper checks the notarization online:

```sh
codesign --verify --strict --verbose=2 bin/liso lib/*.dylib
codesign -dv --verbose=4 bin/liso      # Authority=Developer ID Application: ..., flags=0x10000(runtime), Timestamp=
spctl -a -vvv -t install bin/liso      # accepted, source=Notarized Developer ID
```

(`spctl -t open --context context:primary-signature` is for signed disk images and installer
packages; the release `.zip` itself carries no signature, the code inside it does.)

The only entitlement is `com.apple.security.cs.allow-unsigned-executable-memory`: Dart's AOT
runtime maps its compiled code as executable memory, and the hardened runtime stops the process
without it. (`codesign -d --entitlements - bin/liso` shows it.)

Windows builds are not Authenticode-signed yet (releases so far say UNSIGNED for Windows), so
SmartScreen may warn; rely on the Sigstore signature, `SHA256SUMS` and the build attestation.
`install.ps1` warns about unsigned files and stops on any other non-`Valid` status. Once a release
is signed (Azure Artifact Signing, with an RFC 3161 timestamp, for `liso.exe` and every DLL),
check it with:

```powershell
Get-ChildItem bin\liso.exe, lib\*.dll | Get-AuthenticodeSignature | Format-List Path, Status, SignerCertificate, TimeStamperCertificate
```

`Status` must then be `Valid` (`NotSigned` on an unsigned release). Linux archives have no OS-level signature; use the Sigstore and
attestation checks. A release whose notes say **UNSIGNED** for a platform was built before code
signing was set up (or from a fork); its checksums and Sigstore signatures still apply.

### Build from source

The CLI depends on `sodium` and `sqlite3`, which build native libraries through Dart build
hooks. `dart compile exe` does not run build hooks, so build with `dart build cli`, which
produces a bundle with the executable and its libraries:

```sh
cd dart/cli
dart build cli -o build/liso
./build/liso/bundle/bin/liso --help
```

Keep `bundle/bin` and `bundle/lib` together (copy the whole `bundle/` folder and put
`bundle/bin` on your `PATH`). You need a C toolchain to build libsodium. During development,
run `dart run cli/bin/liso.dart <args>` from `dart/`.

First-party packs (templates, importers, generator policies, `liso run` recipes) are embedded in
the binary. After changing `packs/`, regenerate them with
`cd dart && dart run cli/tool/bundle_packs.dart` (a test fails while the copy is stale).

## Quick start

```sh
# pick a server once (or --server on login/init); `local-only` keeps everything on this machine
liso config server https://sync.example.com

# sign in on this machine with your recovery phrase (hidden prompt; or --phrase-stdin)
liso login
# ... or pair with an unlocked device: shows a QR code and asks for the 6-digit code
liso login --qr

# every later shell: unlock, then export the printed session key
liso unlock
export LISO_SESSION="ls1...."

liso list items --search github
liso get password github
liso run -- gh repo list          # GH_TOKEN comes from your GitHub Token item
liso lock                          # ends every session key and agent token
```

`liso init` creates a new account (`--server <url> [--setup-code ...]` or `--local-only`) and
prints the recovery phrase once.

## Commands

| Command                                                                                                                                                    | What it does                                                                                                                                                                      |
| ---------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `init`                                                                                                                                                     | Create an account; prints the recovery phrase once and a session key.                                                                                                             |
| `login [--server] [--phrase-stdin \| --qr]`                                                                                                                | Sign in with the recovery phrase, or by QR pairing as the new device. `--new-passwordenv VAR` also sets a new master password.                                        |
| `logout`                                                                                                                                                   | Revoke this device on the server (when unlocked) and wipe local data.                                                                                                             |
| `unlock [--passwordenv VAR \| --passwordfile PATH] [--raw]`                                                                                                | Unlock with the master password; prints a session key (expires: see Sessions).                                                                                                    |
| `lock`                                                                                                                                                     | End every session key and every agent token of this device.                                                                                                                       |
| `sync`                                                                                                                                                     | Push local changes, pull remote ones.                                                                                                                                             |
| `status`                                                                                                                                                   | Login and lock state (always JSON).                                                                                                                                               |
| `account move --to <url> [--no-keep-shared-copies] [--skip-vault <id>...] [--phrase-stdin] [--yes]` | Move the account to another server (Liso Cloud: `https://api.lisovault.com`), keeping its id, keys, Liso ID, recovery phrase, password and device ids. Shows what moves, asks, reads the recovery phrase (hidden), then prints progress to stderr. Re-run to resume. |
| `account move --cancel` | Cancel an unfinished move: deletes the copy on the target; nothing changes on this device. |
| `account follow [--yes]` | Another device moved the account: shows where and switches this device there (same device id and key; the vault is downloaded again). A server `account_moved` error also points here. |
| `account move-status` | Unfinished or finished move, a move to follow, and devices that have not switched yet. |
| `account remove-old-copy [--delete-shared-vaults] [--yes]` | After a move, delete the account on the old server. Shared vaults you own with other members there need `--delete-shared-vaults`. |
| `config server <url\|local-only>`, `config session [--absolute 12h] [--idle 2h]`, `config show`                                                            | Settings (no secrets in the config file).                                                                                                                                         |
| `list items [--search --folder --vault --tag --template --url --[no-]favorite --trash]`                                                                    | Items without secret values.                                                                                                                                                      |
| `list trash`                                                                                                                                               | Trashed items (same filters).                                                                                                                                                     |
| `list folders\|vaults\|templates`                                                                                                                          |                                                                                                                                                                                   |
| `get item\|password\|username\|totp\|notes\|uri <id\|search>`                                                                                              | `get item` masks secrets in the table view unless `--reveal`; `--json` includes them.                                                                                             |
| `get field <item> <field>`, `get template <id>`                                                                                                            | One value by key or label; a JSON skeleton for `create item --json`.                                                                                                              |
| `get exposed <id\|search>`                                                                                                                                 | How often the password appears in known breaches (Have I Been Pwned range API: only the first 5 hex characters of its SHA-1 leave the machine).                                   |
| `create item [--template] --title [--field k=v] [--secret k=v] [--generate field] [--tag] [--folder] [--url] [--notes] [--[no-]favorite] [--json FILE\|-]` | `k=@file` and `k=@-` read values from a file or stdin, which keeps them out of the process list. Any template (`list templates`): logins, cards, identities, notes, SSH keys, ... An address takes parts: `--field address.city=Lisbon` (street1, street2, city, state, zip, country) or a JSON object. |
| `create folder <name> [--parent]`                                                                                                                          |                                                                                                                                                                                   |
| `edit item <id\|search> [...]`                                                                                                                             | Same flags plus `--add-tag`, `--remove-tag`, `--folder none`. Replaced secrets go to the password history.                                                                        |
| `edit folder <id\|name> [--name] [--parent <folder\|none>]`                                                                                                | Rename or move a folder (cycles are refused).                                                                                                                                     |
| `move item <id\|search> [--folder <folder\|none>] [--to-vault <vault>] [--yes]`                                                                            | Move to another folder or vault (moving into a shared vault asks first).                                                                                                          |
| `delete item <id\|search> [--permanent --yes]`, `delete folder`                                                                                            | Default moves to the trash.                                                                                                                                                       |
| `restore [item] <id\|search>`                                                                                                                              | Restore from the trash.                                                                                                                                                           |
| `file list [--vault --folder --search]`                                                                                                                    | Encrypted files: names, sizes, folders.                                                                                                                                           |
| `file get <id\|name> [-o PATH\|-] [--force]`                                                                                                               | Download and decrypt (written with mode 0600; `-` writes to stdout).                                                                                                              |
| `file upload <path\|-> [--name --vault --folder --mime --item]`                                                                                            | Encrypt and upload; `--item` also attaches it to an item.                                                                                                                         |
| `file rename <file> <name>`, `file move <file> --folder <folder\|none>`, `file delete <file> [--yes]`                                                      |                                                                                                                                                                                   |
| `vault member list\|invite\|role\|remove <vault> ...`                                                                                                      | Shared vault members (needs a sync server; owners and admins manage). `invite <vault> <liso-id> [--role viewer\|editor\|admin]`; `remove` rotates the vault key.                  |
| `generate [-u -l -n -s] [--length] [--passphrase --words --separator --capitalize --include-number] [--pin] [--policy id]`                                 | No login needed.                                                                                                                                                                  |
| `encode [--url] [--decode]`                                                                                                                                | Base64 (or base64url) of stdin, like `bw encode`.                                                                                                                                 |
| `inject [-i FILE] [-o FILE] [--force]`                                                                                                                     | Replaces `{{ liso://... }}` references in a template with values (output file mode 0600).                                                                                         |
| `export [--format liso\|json\|csv] [--output FILE]`                                                                                                        | `.liso` is encrypted with a passphrase (Argon2id). JSON and CSV are plaintext and need `--yes`. Files are written with mode 0600.                                                 |
| `import <format\|auto\|liso> <file\|->`                                                                                                                    | Pack importers (`--list-formats`): Bitwarden, 1Password, LastPass, KeePass, Chrome, Firefox, Apple, Dashlane, NordPass, Proton Pass, generic CSV. `--dry-run`.                    |
| `pack list\|check <dir>\|install <dir>\|remove <id>`                                                                                                       | Installed packs are validated as third-party and cannot replace first-party ones.                                                                                                 |
| `run [--recipe id] [--item id] [--env NAME=field\|NAME=liso://...] -- <cmd> [args]`                                                                        | Runs `<cmd>` with secrets in its environment (see below). `--list` shows recipes.                                                                                                 |
| `device list\|revoke <id>\|approve <qr-text\|->`                                                                                                           | `approve` is the approving side of QR pairing: it asks for the master password again, shows the new device and a warning, then shows the 6-digit code.                            |
| `mcp [--profile] [--token-file] [--approve-for] [--http --port --host]`                                                                                    | MCP server, stdio or Streamable HTTP (below).                                                                                                                                     |
| `mcp profile ...`, `mcp token create\|list\|revoke`, `mcp link-app`, `mcp audit verify\|tail`                                                              | Profiles, agent tokens, desktop-app pairing, audit log.                                                                                                                           |
| `mcp profile set <name> --remote-approve none\|reads\|writes\|all` | Change which requests your other devices may approve (agent tokens keep working). |
| `approvals test [--timeout 120]` | Send a harmless test request ("Test approval from liso CLI") to your approver devices and report which device answered. Needs a session. |
| `mcp connect [--client <name\|auto>] [--yes]` | One-command setup: auto-detects installed AI apps, unlocks inline if needed, creates a read+write `agent` profile (`first-use` approval) with a `0600` token file, prepares desktop-app pairing, and writes client configs. |
| `mcp setup --client <name> [--write]`, `mcp doctor`                                                                                                        | Configure an MCP client; check the whole chain.                                                                                                                                   |
| `serve [--port 8087] [--hostname 127.0.0.1]`                                                                                                               | Local REST API on the same engine as `liso mcp` (like `bw serve`, but with an agent token, scope and approvals).                                                                  |
| `ssh-agent [--socket PATH]`                                                                                                                                | Run a local SSH agent backed by SSH keys stored in your Liso vault.                                                                                                               |
| `send create\|list\|revoke ...`                                                                                                                            | Create, list, or revoke end-to-end encrypted Liso Send sharing links.                                                                                                             |
| `sign`, `verify`                                                                                                                                           | Sign payloads with your account key or verify a Liso signature.                                                                                                                   |
| `cxf export\|import ...`                                                                                                                                   | Export or import vaults in the FIDO Credential Exchange Format (CXF v1).                                                                                                          |
| `native-host install\|run`                                                                                                                                 | Native Messaging host so the browser extension can request unlock from the desktop app.                                                                                           |

Global flags: `--json` (machine-readable output everywhere; errors become
`{"error": {"exit_code", "message", "details"}}` on stdout), `--quiet`, `--nointeraction`
(never prompt), `--session-file <path>`, `--session -` (read the key from stdin),
`--session <key>` (prints a warning: argv is visible to other local users in the process list;
prefer `LISO_SESSION` or `--session-file`), `--config-dir <dir>`, `--version`, `--raw` (bare
values without a trailing label: `liso --raw get password X`, `liso --raw create item ...` prints
the id), `--pretty` (indented JSON; JSON is indented on a terminal and compact when piped).

### Exit codes

| Code | Meaning                                                                |
| ---- | ---------------------------------------------------------------------- |
| 0    | success                                                                |
| 1    | error                                                                  |
| 2    | usage error                                                            |
| 3    | not logged in                                                          |
| 4    | locked: no, invalid or expired session key                             |
| 5    | not found                                                              |
| 6    | wrong password, recovery phrase or passphrase                          |
| 7    | network or server error                                                |
| 8    | denied or not confirmed (also: an agent token used with a CLI command, or a Premium feature on Liso Cloud Free) |
| 9    | ambiguous: several items match (the candidates are listed)             |
| 10   | conflict                                                               |
| 127  | `run`: the command could not be started                                |

`liso run` exits with the child's exit code. Error messages never contain secret values.

## Sessions (`LISO_SESSION`)

Like Bitwarden's `BW_SESSION`. Nothing on disk can decrypt the vault without either the master
password or the current session key.

1. `liso unlock` opens the password slot (Argon2id) and adds a device-local `biometric` slot as
   defined in `packages/crypto-spec/SPEC.md` §4.2: the Account Master Key wrapped
   (XChaCha20-Poly1305 WrappedKey, kid `bkek:<device_id>`, scope = account id) under a fresh
   random 32-byte key.
2. The wrapped AMK is stored in `vault.db`. The random key is not stored: it is printed once as
   the session key `ls1.<base64url>`.
3. Later commands read the key from `LISO_SESSION` (or `--session-file`, `--session -`), unwrap
   the AMK in memory and drop it when the command ends.
4. `liso lock` deletes the wrapped AMK, so every session key stops working. Each `liso unlock`
   replaces it, which also ends older sessions.
5. Sessions expire: by default 12 hours after `liso unlock` (absolute) or after 2 hours without
   use (idle). `liso config session --absolute 8h --idle 30m` changes this; `0` turns a limit
   off. `session.json` records when the current slot was issued and last used (a fingerprint
   of the slot, no key material). Any `liso` run that finds the session past a limit deletes
   the wrapped AMK, so the key stops working outside `liso` too.
6. Session keys are for people. `liso mcp` refuses them and runs only on an agent token (below),
   and CLI commands refuse agent tokens.

No new cryptography is involved: the session slot is the spec's `biometric` slot with a key the
user holds instead of a hardware keystore.

## Local storage

The config directory is `$LISO_CONFIG_DIR`, else `~/Library/Application Support/liso` (macOS),
`$XDG_CONFIG_HOME/liso` or `~/.config/liso` (Linux), `%APPDATA%\liso` (Windows). It is created
with mode 0700.

| File                | Contents                                                                                                                           |
| ------------------- | ---------------------------------------------------------------------------------------------------------------------------------- |
| `config.json`       | Server URL or local-only, MCP profiles, approval and session settings. No secrets.                                                 |
| `vault.db`          | SQLite: the account bundle (wrapped keys), vault records (ciphertext only), sync state, the session slot (wrapped AMK). Mode 0600. |
| `device-keys.json`  | This device's Ed25519 signing seed, mode 0600. It authenticates the device to the sync server; it cannot decrypt the vault.        |
| `session.json`      | When the current session key was issued and last used (no key material). Mode 0600.                                                |
| `agents.json`       | Agent slots for `liso mcp`: the AMK wrapped under each agent token's key, with profile and expiry. No tokens. Mode 0600.           |
| `approval-link.key` | Pairing key shared with the desktop app for IPC approvals (`liso mcp link-app`). Mode 0600.                                        |
| `audit.jsonl`       | MCP audit log (below).                                                                                                             |
| `packs/`            | Packs installed with `liso pack install`.                                                                                          |
| `run/approval.sock` | Where the desktop app listens for approval requests (when it runs).                                                                |

## `liso run`: secrets as environment variables

Recipes come from packs (`dev.liso/cli-plugins`, for example `packs/developer-kit`): a recipe
names a command, a template, and which template fields go into which environment variables
(or flags). `liso run -- gh ...` picks the recipe whose command is `gh` and the only item made
from its template (pass `--item` when there are several). Without a recipe, map fields yourself:

```sh
liso run --item "Prod DB" --env PGPASSWORD=password -- psql -h db.internal app
```

### Secret references (`liso://`)

`liso run`, `liso inject` and the MCP tool `run_with_secrets` accept references instead of
values:

```
liso://<vault>/<item>/<field>     # vault by name or id
liso://<item>/<field>             # any vault in scope (ambiguous titles are refused)
```

Parts are percent-encoded (`liso://Work%20Vault/GitHub%2FCI/token`). `<item>` is an id or an
exact title; `<field>` is a template key or label, or one of `password`, `username`, `notes`,
`uri`/`url` and `totp` (the current code, never the seed).

```sh
liso run --env PGPASSWORD=liso://Personal/Prod%20DB/password -- psql -h db.internal app
export GH_TOKEN=liso://GitHub/token && liso run -- gh repo list   # inherited references resolve too
liso inject -i config.yml.tpl -o config.yml   # {{ liso://Prod DB/password }} in the template
```

The values exist only in the child's environment: nothing is written to disk (no `.env` files),
the vault is locked before the child starts, and `LISO_SESSION` and `LISO_AGENT_TOKEN` are
removed from the child's environment. Flag recipes (like `kubectl --token`) put the value in the child's argv, which
other local users can see in the process list; the recipe says so.

## `liso mcp`: agent access

`liso mcp` is an MCP server (JSON-RPC 2.0; protocol revisions 2025-11-25, 2025-06-18,
2025-03-26 and 2024-11-05) over stdio (one message per line) or, with `--http`, over Streamable
HTTP on 127.0.0.1 (below). It runs only on an **agent token**: start it with `LISO_AGENT_TOKEN`
in its environment (or `--token-file <path>`). Without a valid token (including when only a
`liso unlock` session key is present) the stdio server still starts, and every vault tool
returns a "locked" error.

Quick setup:

```sh
liso mcp connect --client codex
liso mcp doctor --client codex
```

Restart Codex and ask it to check your Liso status. Liso prompts for your master password
locally if setup needs to unlock the vault. The client uses the agent token file for future
requests. Omit `--client` to detect installed clients, or use `--client claude-code` for Claude Code.

### Tools

Every tool carries MCP annotations (`readOnlyHint`, `destructiveHint`, `idempotentHint`,
`openWorldHint`) and a fixed description that says item content is untrusted user data. Pack
content, including agent skills inside packs, never becomes a tool description. "Category"
decides when an approval is asked (see [Approval modes](#approval-modes)); "Needs" lists the
profile flags beyond the default read access.

| Tool | Category | Needs | What it does |
| --- | --- | --- | --- |
| `status` | - | - | Lock state, profile, scope, permissions, approval mode, token expiry. |
| `sync` | - | - | Push and pull (server vaults). |
| `list_items` | - | - | Metadata only: id, title, template, vault, folder, tags, favorite, safe URLs (no query strings), updated time. Filters `query`, `vault`, `folder`, `tag`, `template`, `url`, `favorite`, `trash`; `limit`/`offset` paging. `query` matches non-secret field values and notes only when reads are free (mode `writes` or `none`). |
| `get_item` | read (with `include_secrets`) | - | An item's fields; values only with `include_secrets` (non-secret values are shown when reads are free). TOTP fields show the current code. |
| `get_secret` | read | - | One field value (default: the password). |
| `get_totp` | read | - | Current TOTP code and seconds remaining (never the seed). Premium on Liso Cloud (see [Free and Premium](#liso-cloud-free-and-premium)). |
| `list_templates`, `get_template` | - | - | Every item type and its fields, so the agent can create any kind of item. |
| `create_item` | create | `--write` | Any template; `fields`, `custom_fields` (text/secret/...), `urls` with match types, `totp` (otpauth URI or seed), tags, favorite, folder, `generate_password`. Returns the id, not values. (`save_secret` still works.) |
| `update_item` | write | `--write` | Change fields, title, folder, tags (`add_tags`/`remove_tags`), URLs, favorite. Old secrets go to the password history. (`update_secret` still works.) |
| `trash_item` | destructive | `--write` | Move to the trash. |
| `restore_item` | write | `--write` | Restore from the trash. |
| `delete_item_permanently` | destructive | `--write --delete` | Delete for good. |
| `move_item` | write (share when the target vault is shared) | `--write` (+ `--share` into a shared vault) | Another folder and/or vault in scope. |
| `list_folders`, `list_vaults` | - | - | Folders and vaults in scope. |
| `create_folder` | create | `--write` | Not allowed for folder-restricted profiles. |
| `rename_folder` | write | `--write` | Not allowed for folder-restricted profiles. |
| `delete_folder` | destructive | `--write` | Not allowed for folder-restricted profiles. |
| `list_files` | - | `--files` | Names, sizes, folders; optional `item` filter for attached files. Profiles restricted by tags see no files. |
| `get_file` | read | `--files` | Text or base64 inline up to 1 MiB, or `save_to` a path inside the profile's `--file-dir` (mode 0600; `..` and symlinks out of it are refused). File content is checked by the hard blocks. |
| `upload_file` | create | `--files --write` | From `text`/`content_base64` (1 MiB) or a `path` inside `--file-dir` (50 MiB); pass `item` to attach to an item in the same vault. |
| `attach_file`, `detach_file` | write | `--files --write` | Attach or detach an encrypted file from an item in the same vault (detaching keeps the file). |
| `rename_file`, `move_file` | write | `--files --write` | |
| `delete_file` | destructive | `--files --write --delete` | Delete for good. |
| `list_members` | - | `--share` | Members of a shared vault. |
| `invite_member` | share | `--share --write` | Invite a Liso ID as viewer, editor or admin (never owner). |
| `change_role` | share | `--share --write` | Not for yourself; owners and admins only. |
| `remove_member` | destructive | `--share --write --delete` | Removes and rotates the vault key. |
| `list_devices` | - | - | This account's devices. Approving or revoking devices is not available to agents. |
| `health_report` | report | - | Weak, reused, old, missing-2FA, insecure-URL and pack audit findings for items in scope (reuse is computed within the scope only). Never values. Premium on Liso Cloud. |
| `check_breach` | external | - | Have I Been Pwned range lookups for up to 20 items (k-anonymity: 5 hex characters of the SHA-1 leave the machine). Premium on Liso Cloud. |
| `run_with_secrets` | read (shown as "run a command with") | `--exec` | Runs `command` (argv, no shell) with `env` values from `liso://` references; returns exit code and stdout/stderr (256 KiB each) with every secret value, and its base64, URL, JSON and hex forms, replaced by `[redacted]`. The agent never sees the values. `LISO_*` variables are never passed or set; timeout 1-600 s (default 60). |
| `http_with_secrets` | external | `--exec --read` | Performs an HTTPS request with `{{liso://...}}` placeholders in headers/body, enforcing item URL host matching, disabling redirects, and redacting secrets from the response. |
| `inject_secrets` | read | `--exec --files --read` | Renders `{{ liso://... }}` placeholders from a template file (or inline template) into `output_path` (mode 0600) strictly inside `--file-dir`, without returning secret values. |
| `list_tags` | - | - | Tags used by items in scope with item counts. |
| `list_item_history` | - | - | Timestamps and field ids of previous secret values saved on an item (never the values). |
| `restore_item_version` | write | `--write` | Restores a history entry (by index from `list_item_history`) into the item without exposing the secret to the agent; current value is archived in history. |
| `list_ssh_keys` | - | - | Public keys and SHA-256 fingerprints of SSH key items in scope (never private keys). |
| `sign_data` | external | `--exec` | Signs UTF-8 text with the account's hybrid Ed25519 + ML-DSA-65 identity keys (`LISO SIGNED MESSAGE`); private keys never leave Liso. |
| `verify_signature` | - | - | Verifies an armored `LISO SIGNED MESSAGE` block (offline, no vault secrets). |
| `list_contacts` | - | `--share` | Encrypted contact nicknames and Liso IDs for shared-vault invitations. |
| `email_alias_status` | - | - | Shows whether SimpleLogin, addy.io or Fastmail alias generation is configured (never returns the API key). |
| `create_email_alias` | external | `--write` | Generates a fresh masked email alias via the configured provider without exposing the provider API key. |
| `encrypt_text`, `decrypt_text` | read (decrypt) | `--read` | Cipher Tool `LISO2T` text encryption/decryption (account key or passphrase); `decrypt_text` requires approval and runs the hard key-material block. |
| `generate_password` | - | - | Password, passphrase or PIN (not stored). |
| `list_packs`, `check_pack` | - | - | Loaded packs; pack-check of a local folder. |

Not available to agents, by design: Send, device approval or revocation, export, account,
master password, recovery phrase and key operations.

### Agent tokens

An agent token (`la1.<id>.<key>`) is a credential just for `liso mcp`, bound to one profile:

```sh
liso unlock && export LISO_SESSION=...          # a person's session is needed to make tokens
liso mcp profile add dev --folder Development --tag agent --write   # also prints a token
liso mcp token create --profile dev --ttl 7d    # another token (default 30d, max 365d)
liso mcp token list                             # ids, profiles, expiry (never the tokens)
liso mcp token revoke <id> | --profile dev | --all
```

- Each token is a separate SPEC §4.2 `biometric` slot in `agents.json`: the AMK wrapped
  (XChaCha20-Poly1305 WrappedKey, scope = account id) under the token's random 32-byte key,
  with kid `agent:<id>:<expiry>:<profile policy hash>`. The kid is authenticated, so editing the
  expiry or the profile binding in the file breaks the unwrap. The token itself is never stored.
- The token works only with `liso mcp`, only with its profile, and only until it expires.
  `liso get`, `list`, `export`, `run` and every other command refuse it (exit 8), so a token
  copied out of an MCP client config cannot read secrets without an approval.
- The profile's settings (scope, read/write, TTL, `--elicitation`, `--approve-for-max`) are
  hashed into the token. Changing the profile in `config.json`, `profile add --force` or
  `profile remove` ends its tokens, so the token holder cannot widen the scope or turn on weaker
  approvals.
- `liso lock` ends every agent token; a new `liso unlock` does not. A running `liso mcp` checks
  its token on every vault call and locks itself once the token is revoked or expired.
- Making a token needs a person's session (`LISO_SESSION`); an agent token cannot make one.

### Client configuration

`liso mcp setup --client <claude-code|claude-desktop|cursor|vscode|windsurf|codex>` prints the
entry for that client (with `--create-token` it makes the profile and token first; with
`--token-file PATH` the client runs `liso mcp --token-file PATH`, so the token is not in the
client's config). `--write` merges it into the client's user config after a confirmation
(`--yes` skips it): other servers and settings are kept, a backup is written next to it
(`*.liso-backup-<time>`), and a file that holds a token is written with mode 0600. Paths:
`~/.claude.json`, `claude_desktop_config.json`, `~/.cursor/mcp.json`,
`~/.codeium/windsurf/mcp_config.json`, VS Code's user `mcp.json` (`servers` key) and
`~/.codex/config.toml` (`[mcp_servers.liso]`). `--config-path` writes elsewhere.

On Windows `~` is `%USERPROFILE%` (a `HOME` set by Git Bash or MSYS is ignored), Claude Desktop
uses `%APPDATA%\Claude\claude_desktop_config.json` (the Microsoft Store build:
`%LOCALAPPDATA%\Packages\Claude_*\LocalCache\Roaming\Claude\claude_desktop_config.json` when
only that one exists), VS Code `%APPDATA%\Code\User\mcp.json`, Codex `%CODEX_HOME%` or
`%USERPROFILE%\.codex`, and a file that holds a token is made private to you by ACL. The printed
`claude mcp add-json` command is quoted for PowerShell there.

When `setup` creates a profile it asks for the approval mode (default `first-use`; `writes` for
read-heavy automation).

`liso mcp doctor [--client NAME]` checks the account, the session, the agent token (valid, not
expired, its profile), whether an approver is available (desktop app linked and running, system
dialog) and every client config that mentions liso; it exits 1 when a check fails.

By hand, Claude Code:

```sh
claude mcp add liso --env LISO_AGENT_TOKEN="la1...." -- liso mcp
```

Claude Desktop (`claude_desktop_config.json`) and Cursor (`~/.cursor/mcp.json` or
`.cursor/mcp.json`) use the same shape:

```json
{
  "mcpServers": {
    "liso": {
      "command": "/path/to/liso",
      "args": ["mcp"],
      "env": { "LISO_AGENT_TOKEN": "la1...." }
    }
  }
}
```

An agent token in a config file is still a secret: anyone who can read it and this config
directory can unwrap the AMK with their own code until the token expires or is revoked. What it
does not give is approval-free access through `liso`. Use a narrow profile and a short token
lifetime. `agent-kit/mcp.json` has the same entry for agent plugin hosts (set `LISO_AGENT_TOKEN`
in its environment).

### Profiles

```sh
liso mcp profile add dev --folder Development --tag agent --write --ttl 8h
liso mcp profile add ops --vault Ops --write --delete --files --file-dir ~/agent-files --exec
liso mcp profile add ci --vault CI --tag ci --approval writes   # read only (the default)
liso mcp profile set dev --remote-approve reads                 # see Remote approvals
liso mcp profile list | show <name> | remove <name>             # remove also revokes its tokens
LISO_AGENT_TOKEN=la1.... liso mcp                               # the token picks the profile
```

A profile limits vaults (id or name), folders (id or name) and tags (an item needs at least one
of them) and sets what the agent may do:

| Flag | Allows |
| --- | --- |
| (default) `--read` | listing, metadata, and secret values after approval |
| `--write` | create, update, trash, restore, move, folders |
| `--delete` | permanent deletes (items, files) and removing members; needs `--write` |
| `--files` | file tools (`--file-dir DIR` is the only folder `get_file`/`upload_file` may touch on disk) |
| `--share` | member tools and moving items into shared vaults |
| `--exec` | `run_with_secrets` |
| `--approval MODE` | `each`, `first-use` (default for new profiles), `writes` or `none` |
| `--remote-approve SCOPE` | which requests your other devices may approve: `none`, `reads`, `writes` (default for new profiles) or `all` ([Remote approvals](#remote-approvals)) |
| `--ttl` | the server drops its keys after this long |

`liso mcp token create` without `--profile` uses the built-in `default` profile: every vault,
read only. `--profile` on `liso mcp` is optional and must match the token's profile. Scope is
checked on every call: items outside it are reported exactly like missing ones (so ids or titles
from another vault or folder reveal nothing), `create_item` puts new items inside the scope, and
`update_item`/`move_item` refuse changes that would move an item out of it.

The new flags are stored only when they differ from the defaults, so profiles and agent tokens
made by older versions stay valid. A profile saved before approval modes existed behaves as
`each`, and one saved before remote approvals existed behaves as `--remote-approve none`.

### Approval modes

| Mode | Asks for |
| --- | --- |
| `each` | every secret read and every change (profiles saved before modes existed) |
| `first-use` | the first read of each item in a session (one OK covers its fields), the first change of each item, the first health report; creates, destructive actions, sharing and online checks every time |
| `writes` | changes only (create, write, destructive, share, external); reads and reports are free |
| `none` | nothing ("trusted mode"; `liso mcp` and `liso serve` print a warning) |

A session is one `liso mcp` process (or one `liso serve`). Scope, permission flags and hard
blocks apply in every mode, including `none`. Calls that need no prompt are still audited, with
`"approver":"policy:<mode>"`. Every prompt shows the client name, the tool, the item (title,
vault, folder, field), any detail (such as the command for `run_with_secrets`) and the agent's
`reason`, quoted.

### Approvals

Approvals race (`ApprovalRace`): the **local** approver and the **remote** approver ask at the
same time, the first decision wins, and the other one is cancelled (the IPC socket is closed,
the dialog process is killed, the remote request is withdrawn with
`DELETE /v1/approvals/:id`). A denial from either side is final. A dialog that gives up or an
app that times out without an answer does not end the race while the other side is still asking.

- **Local**: the first available of
  1. **Desktop app over local IPC**: the Liso desktop app (macOS, Windows, Linux) shows the
     request with Approve, Approve for 15 min (reads and changes only) and Deny, after a
     biometric or password check. It is skipped until the app is linked (`liso mcp link-app`,
     then Link on its AI Agents page) and while the app is closed. See
     [Desktop app approval protocol](#desktop-app-approval-protocol).
  2. **Native OS dialog**, used only when the desktop app is unreachable (so the two never prompt
     at once). macOS: a native alert (`NSAlert` drawn by `osascript -l JavaScript`, no helper
     app) with the Liso icon, a headline ("Claude Code wants to read the "password" field of
     "GitHub""), the details, a menu for how long (Just this once, For 15 minutes for reads and
     changes, Trust this agent for 1/8/24 hours when the request offers trust), the buttons
     Approve / Deny / Deny and pause for 1 hour, and a countdown; Return does nothing and Escape
     denies. Linux: `zenity` or `kdialog` (needs `DISPLAY` or `WAYLAND_DISPLAY`). Windows: a
     native message box (`MessageBoxTimeoutW` from user32 through FFI; no PowerShell; Yes =
     approve, No = deny). The request text is passed as data (one JSON argument, argv or a
     native string), never spliced into script code, item titles are flattened to one quoted
     line, and the macOS answer is checked against the choices it offered. The dialog defaults
     to Deny and gives up after 60 seconds.
     A Windows message box cannot be closed early; when the other side wins first, its answer is
     ignored. Set `LISO_APPROVAL_NATIVE=0` on headless machines.
- **Remote**: your phone, tablet or other computers running Liso, when the profile allows it
  ([Remote approvals](#remote-approvals)).
- **MCP elicitation**, only when neither local nor remote is available, only for profiles made
  with `--elicitation`, and only when the client advertised the `elicitation` capability. It is
  off by default: the MCP client draws that form, so a compromised or headless client with an
  auto-accept handler would approve its own requests. `liso mcp` prints a warning when a profile
  allows it. (An old global `mcp.approvals.elicitation` key in `config.json` is ignored.)

`desktop_app` and `native_dialog` under `mcp.approvals` in `config.json` turn those approvers off.
When nothing is available or nobody answers, the request is denied. `liso mcp --approve-for 5m`
lets an approved read or update of the same item and field repeat without asking until the
grant expires; it is refused unless the profile was made with `--approve-for-max <duration>` (at
most 8h), and it can only be shorter than that. An approval from the Windows or Linux dialog or MCP
elicitation (which have no grant choice) gets the full `--approve-for` grant. The desktop app, the
macOS alert and remote devices let you choose: "Approve" stays once, and "Approve for 15 min" is honored up to
`--approve-for` (15 minutes without it). Grants never cover creates, deletes, sharing or online
checks.

### Remote approvals

An agent request can reach your other devices: a Liso app on your phone, tablet or another
computer shows the same approval sheet, and you approve with Face ID, a PIN or your password.
The sync server only relays; it cannot read the request or forge an answer (crypto-spec §15.11).

- **Turn it on per device**: "Approve agent requests on this device" in a Liso app (Settings >
  Security > Agent approvals). That writes the device into the encrypted settings-record pref
  `agents.approver_devices`, which the server cannot read or change. No device approves until
  you turn it on.
- **Per profile**: `--remote-approve` on `liso mcp profile add` (default `writes` for new
  profiles) or `liso mcp profile set <name> --remote-approve ...`. Profiles saved without it
  stay `none` (local approvers only). Changing it keeps the profile's agent tokens; restart a
  running `liso mcp` to apply it.

  | Scope | Remote devices may approve |
  | --- | --- |
  | `none` | nothing (local approvers only) |
  | `reads` | secret reads |
  | `writes` | reads and changes to existing items; creates, deletes, sharing, `run_with_secrets` and online checks stay local |
  | `all` | every request |
- **When it is used**: the server reports `agent_approvals` in `GET /v1/meta`, the approver set is
  not empty (re-read after a sync at most every 60 s), and the profile's scope covers the action.
  Old servers lack the flag, so the CLI stays local-only.
- **The request** is canonical JSON with the client, tool, profile, item (title, vault, folder),
  field, the agent's reason, Liso's detail text, this machine's hostname, whether a grant is
  allowed and the longest grant (`--approve-for`, else 15 minutes). It is sealed with
  XChaCha20-Poly1305 under `HKDF(AMK, "liso/v2/agent-approval")`, bound to the account, the
  request id, this device and the expiry (120 s), and posted to `POST /v1/approvals`. The CLI then
  long-polls `GET /v1/approvals/:id/wait`.
- **The answer** is a statement signed with the approver device's Ed25519 and ML-DSA-65 keys
  (purpose `agent_approval`) over the request id, SHA-256 of the exact request, the decision,
  `grant_seconds`, `pause_seconds` and an optional `trust_seconds` (see "Trusting an agent";
  the request carries `max_trust_seconds`). The CLI accepts it only when the ids and the request hash
  match, it was decided before the expiry (30 s skew), the approver is in the signed device list
  (identity signatures check out), is not revoked, is not a CLI, is in
  `agents.approver_devices`, and both signatures verify. An answer that fails a check is
  ignored: it is logged in the audit log (`remote_answer_rejected`), and the local approver keeps
  asking (deny by default when nobody else answers). If posting the request fails (rate limit,
  server error), the remote side counts as asked with no answer: the request is denied unless a
  local approver answers, and MCP elicitation is not used instead.
- **Deny and pause**: a device can answer "Deny and pause this agent for 1 hour". The profile's
  requests are then denied without asking until the pause ends ("paused by the user on
  <device>"). The pause is kept in `agents.json`, so a restarted `liso mcp` keeps it.
- **Audit**: the approver is recorded as `remote:<device_id>`.
- **Check it**: `liso mcp doctor` shows server support, your approver devices and the profile's
  scope; `liso approvals test` sends a harmless request ("Test approval from liso CLI") and
  reports which device answered.

Limits: a server can drop or delay requests (they expire and are denied, and the local approvers
still race) and could hide a device's revocation; removing the device from the approver set (in
Settings, or by revoking it from another device) stops it without trusting the server.

### Desktop app approval protocol

The Liso desktop app is the server side (`client/lib/features/agents`); the CLI is the client.
macOS and Linux use a Unix domain socket; Windows, where dart:io has no Unix sockets, uses
loopback TCP behind a private endpoint file and a key-proof hello. The request and response
lines are the same on every platform.

- **Pairing.** `liso mcp link-app` writes a random 32-byte key, base64url without padding, to
  `<config dir>/approval-link.key` (mode 0600; `--rotate` replaces it, `--print` prints it for an
  app that cannot read that directory, such as a sandboxed build). On Windows with the default
  config directory the key goes to `%LOCALAPPDATA%\Liso\approval-link.key` instead (per machine,
  not roaming), and the folder and file get this user as owner and a protected DACL that grants
  only this user access (the equivalent of 0700/0600; every private file the CLI writes on
  Windows gets the same ACL). The app reads or is given this key once and keeps it in its own
  keychain. The CLI ignores a key file with group or other permission bits, or on Windows one
  owned by someone else or with an allow entry for anyone besides this user, SYSTEM and
  Administrators.
- **Socket.** A Unix domain socket at `$LISO_APPROVAL_SOCKET`, else
  `$XDG_RUNTIME_DIR/liso/approval.sock` (Linux), else `<config dir>/run/approval.sock`. The app
  creates the directory with mode 0700 and the socket with mode 0600. Before connecting, the
  CLI checks that both are owned by its own uid (`getuid()` against `stat -f %u` on macOS,
  `stat -c %u` on Linux) and have no group or other permission bits; otherwise the approver is
  skipped.
- **Sandboxed Mac app.** The App Sandbox never lets the app bind a Unix socket outside its
  container, even in a folder the user picked. When the bind is refused (EPERM/EACCES), the app
  uses the Windows-style loopback endpoint instead and writes `approval-endpoint.json` beside the
  socket path (`<config dir>/run/approval-endpoint.json`; file 0600, folder 0700). On macOS and
  Linux the CLI tries the socket first, then that file, with the owner and mode checks above and
  the hello below.
- **Windows endpoint.** The app listens on `127.0.0.1` at a random port and writes
  `{"v":1,"port":N,"pid":P}` to `$LISO_APPROVAL_SOCKET`, else
  `%LOCALAPPDATA%\Liso\run\approval-endpoint.json` (`<config dir>\run\approval-endpoint.json`
  with a custom config directory), through a temp file that is made private (owner and DACL as
  above) before the rename; the `run` folder is private too. The app removes the file when it
  locks or quits. Before connecting, the CLI checks the owner and DACL of the file and folder as
  for the key. Other local users can reach a loopback port, so after connecting the CLI sends
  `{"v":1,"type":"liso.approval.hello","challenge"}` (base64url of 32 random bytes) and the app
  must answer `{"v":1,"type":"liso.approval.hello","mac"}` with
  `mac = base64url(HMAC-SHA256(key, "liso.approval.hello.v1\n" + challenge))`. Only then does the
  CLI send the request, so a process that grabbed a stale port sees no item titles or reasons
  and cannot answer. A missing or untrusted endpoint, a refused connection or a failed hello
  makes the approver unavailable (next approver). The app drops connections whose first line
  is not a valid hello.
- **Request** (one per connection, one UTF-8 JSON line ending in `\n`):
  `{"v":1,"type":"liso.approval.request","request_id","nonce","action":"read|write|create|delete|share|exec|external","tool","profile","client":{"name","version"},"item":{"id","title","vault_id","vault","folder"},"field","reason","detail","requested_at","timeout_ms","max_trust_seconds"?,"mac"}`.
  `max_trust_seconds` (1 to 86400) is present only for `read`, `write` and `create` when the
  CLI can store a trust (unlocked with an agent token); it is not MACed, because the CLI checks
  any trust it gets back against its own limit.
  `request_id` and `nonce` are base64url of 16 random bytes.
  `mac = base64url(HMAC-SHA256(key, "liso.approval.request.v1\n" + request_id + "\n" + nonce + "\n" + action + "\n" + (item.id or "") + "\n" + (field or "")))`.
  The app drops requests with a bad MAC. Titles, reasons, details and client names are
  untrusted text: the app strips control and bidi characters and shows them quoted.
- **Response** (one line): `{"v":1,"type":"liso.approval.response","request_id","nonce","decision":"approve|deny","grant_seconds":0,"mac"}`
  with `request_id` and `nonce` echoed, `grant_seconds` an integer from 0 to 28800 (honored
  for `read` and `write` only, and capped at 15 minutes unless `--approve-for` allows more), and
  `mac = base64url(HMAC-SHA256(key, "liso.approval.response.v1\n" + request_id + "\n" + nonce + "\n" + decision + "\n" + grant_seconds))`
  (`grant_seconds` in decimal). A "Trust this agent" answer adds `"trust_seconds"` (1 to the
  request's `max_trust_seconds`, `decision` `approve`, `grant_seconds` 0) and MACs
  `"liso.approval.response.v2\n" + request_id + "\n" + nonce + "\n" + decision + "\n" + grant_seconds + "\n" + trust_seconds`
  instead. The CLI rejects a trust above the limit, on a deny, with a grant, or for any other
  action.
- **Outcomes.** No key, no socket, wrong owner or mode, or connection refused: the next approver
  decides. A wrong `request_id`/`nonce`, a missing or wrong MAC, a malformed answer or no answer
  within the timeout (120 s) is a denial.
- **Sandbox.** The sandboxed macOS app cannot open the CLI folder by itself: the AI Agents page
  asks the user to choose it once and keeps a security-scoped bookmark, so access survives
  restarts; it can also take the pasted key from `liso mcp link-app --print`. When the app is not
  running, the CLI starts it in the background (`open -g -j`) and waits up to 8 s for the socket
  before falling back to the next approver.
- **Limit.** The key file is protected only by file permissions: a process running as the same
  user that can read `approval-link.key` can still forge answers. The MAC stops processes that
  can reach the socket path but not that file, and other users entirely.

### Trusting an agent

On the approval sheet (desktop app or another device) the user can pick **Trust agent** for
1 hour, 8 hours or 24 hours instead of approving one request. For that time, reads, edits and
creates by the same profile are approved without asking; deletes, sharing, `run_with_secrets`,
online checks and hard blocks still ask or stay blocked. Trust is per profile, not per item.

- **Where it lives:** `agents.json` (`meta.trusts.<profile>` = `until`, `by`, `mac`), so it survives
  restarts. The MAC is HMAC-SHA256 under `HKDF(AMK, "liso/v2/agent-trust")` over the account id,
  profile, the profile's policy hash and `until` (SPEC §15.12): editing the file, copying it to
  another account, or changing the profile's permissions voids the trust.
- **Limits:** at most 24 h; an `until` more than 24 h ahead is ignored. Burst checks still ask
  when a trusted agent reads more than 25 different items or creates more than 10 within
  5 minutes.
- **Revoke:** `liso mcp trust list`, `liso mcp trust revoke <profile> | --all`, the Revoke button
  on the app's AI Agents page, or `liso lock` (which revokes agent tokens). The CLI re-reads the
  file on every request, so revoking takes effect at once.
- **Audit:** trusted approvals are logged with approver `trust`.

### Hard blocks

Whatever the profile or approval, `liso mcp` never returns the recovery phrase, the master
password, the account keyset, the AMK, vault keys or session keys:

- Tool arguments that name them (`recovery phrase`, `master password`, `keyset`, `amk`,
  `vault key`, `agent token`, ...) are refused before anything is looked up.
- `get_secret`, `get_item`, `get_file` and `run_with_secrets` ask for approval first (when the
  mode asks) and check after, so a blocked item looks like any other item until then (an agent
  cannot probe which item holds the phrase). `run_with_secrets` checks every value before the
  command starts; a blocked value never reaches the child.
- Field labels that contain these names ("Recovery phrase (backup)") and titles that name Liso's
  own secrets ("My Liso master password") are blocked.
- The recovery phrase is found anywhere in the item: text is folded first (lowercase, fullwidth
  and accented letters to ASCII, zero-width characters removed), BIP-39 words may be separated
  by any punctuation or numbering, run together, or abbreviated to their first four letters,
  and every 12/15/18/21/24-word window is checksum-checked, derived and compared with this
  account's recovery auth key. The check covers the title, every field, URLs and notes together,
  so a phrase split across fields is caught, and hex or base64 forms (of the phrase text or of
  its entropy, nested up to twice) are decoded and checked. The phrase itself is never stored.
  A part of the phrase (fewer than 12 words) cannot be recognised without keeping
  phrase-derived data on disk, which would let anyone with the file brute-force the phrase, so
  it is not detected.
- The returned value is tried against the password slot as is, trimmed, without a `label:`
  prefix, line by line, and base64-decoded (each try costs one Argon2id).
- Text encodings of every key in memory are searched for, also hex with separators or in upper
  case, base64 split over lines, and base64 of hex.
- Every tool result is scanned for key material, session keys and agent tokens before it is
  sent; `list_items` replaces a title or tag that carries the phrase with `[hidden by Liso]`.
- No tool exposes internal records (vault metadata, settings, keysets): only items.

### Audit log

`<config dir>/audit.jsonl` is an append-only JSONL log of MCP activity: server start and stop,
client name and version, and for every tool call the tool, profile, item and vault ids, field
names, the approver and the outcome (`ok`, `denied`, `blocked`, `error`). It never contains
secret values. Each line carries `seq`, `prev` (the previous line's hash) and
`hash = SHA-256(canonical JSON of the line without "hash")`, so editing, removing or reordering
lines is detected:

```sh
liso mcp audit verify
liso mcp audit tail 50
```

Writers take an exclusive file lock, so several `liso mcp` processes can share the log.
Truncating the end of the file is not detectable from the chain alone.

## Liso Cloud Free and Premium

Like Bitwarden (where `bw get totp` needs Premium), Liso Cloud **Free** accounts can store TOTP
secrets but not generate codes, and Password Health and exposed-password checks are Premium:

- `liso get totp`, `get_totp`, TOTP codes in `get_secret`/`get_item`, `totp` references in
  `liso run`, `liso inject` and `run_with_secrets`: "2FA codes need Liso Premium
  (lisovault.com/pricing)" (exit code 8; MCP error code `premium_required`; HTTP 402 from
  `liso serve`). `get_item` shows the TOTP field with `value_hidden` instead of a code, and
  `liso get field <item> totp` prints the stored `otpauth://` secret instead of a code.
- `liso get exposed`, `health_report` and `check_breach` refuse the same way, before anything
  is sent to Have I Been Pwned.

The plan comes from `GET /cloud/v1/entitlements` on the account's server (cached for five
minutes): `free` (or `none`) is gated; `trial`, `pro` and `lifetime` are not. Device-only
accounts and self-hosted servers (no such endpoint) are never gated, and when the plan cannot be
fetched (offline, unexpected answer) nothing is gated.

## Streamable HTTP (`liso mcp --http`)

```sh
LISO_AGENT_TOKEN=la1.... liso mcp --http --port 8788
```

Serves MCP Streamable HTTP at `http://127.0.0.1:8788/mcp`, for clients that do not spawn
processes. Every request needs `Authorization: Bearer <agent token>` (compared in constant
time); the `Host` header must name the loopback address and port (421 otherwise, against DNS
rebinding) and requests with an `Origin` header are refused (403) unless `--allow-origin` lists
it. `initialize` returns an `Mcp-Session-Id`, which later requests must send (400 without it,
404 for an unknown or ended one; `DELETE /mcp` ends it). Batches are accepted; there is no
server-to-client stream (GET is 405), so elicitation is stdio-only. `--host` must be a loopback
address unless `--allow-remote` is given (plain HTTP: not recommended). Same tools, scope,
approvals and audit log as stdio.

## Local REST API (`liso serve`)

```sh
LISO_AGENT_TOKEN=la1.... liso serve --port 8087
curl -H "Authorization: Bearer $LISO_AGENT_TOKEN" http://127.0.0.1:8087/list/items?folder=Deploy
```

Like `bw serve`, but it runs on an agent token (`liso unlock` session keys are refused, exit 4),
with the profile's scope and approvals, the same Host/Origin checks as `--http`, and the audit
log. Responses are `{"success": true, "data": ...}` or
`{"success": false, "error": {"code", "message", "details"}}` with 400 (invalid arguments, file
exists, too large), 401, 403 (blocked, scope, approval denied, bad origin), 404, 409 (ambiguous),
402 (Liso Premium needed), 413 (request body over 4 MiB), 421 (bad Host), 423 (locked, expired), 501 (unsupported, such as
members on a local-only vault) or 502 (network).

| Method and path | Tool |
| --- | --- |
| `GET /status`, `POST /sync`, `GET /generate`, `GET /health` | `status`, `sync`, `generate_password`, `health_report` |
| `GET /list/items\|trash\|folders\|vaults\|templates\|files\|members\|devices\|tags\|ssh-keys\|contacts\|packs` | the `list_*` tools (query parameters are arguments) |
| `GET /object/item\|secret\|totp\|exposed\|template\|file/<id>`, `GET /object/item/<id>/history` | `get_item`, `get_secret`, `get_totp`, `check_breach`, `get_template`, `get_file`, `list_item_history` |
| `POST /object/item`, `PUT /object/item/<id>`, `DELETE /object/item/<id>[/permanent\|?permanent=true]` | `create_item`, `update_item`, `trash_item`, `delete_item_permanently` |
| `POST /restore/item/<id>`, `POST /restore/item/<id>/history`, `POST /move/item/<id>` | `restore_item`, `restore_item_version`, `move_item` |
| `POST /object/folder`, `PUT\|DELETE /object/folder/<id>` | folder tools |
| `POST /object/file`, `POST /attach\|detach/file`, `PUT\|DELETE /object/file/<id>`, `POST /move/file/<id>` | file tools |
| `POST /object/member`, `PUT\|DELETE /object/member/<account-id>` | member tools |
| `POST /run`, `POST /http`, `POST /inject` | `run_with_secrets`, `http_with_secrets`, `inject_secrets` |
| `POST /sign`, `POST /verify`, `POST /pack/check` | `sign_data`, `verify_signature`, `check_pack` |
| `GET /alias/status`, `POST /alias`, `POST /cipher/encrypt\|decrypt` | `email_alias_status`, `create_email_alias`, `encrypt_text`, `decrypt_text` |
| `GET /tools`, `POST /tools/<name>` | every tool by name (JSON body = arguments) |

## Security model

- **Agent tokens, not sessions.** `liso mcp` and `liso serve` run only on agent tokens bound to
  one profile; every other command refuses them. Tokens expire, `liso lock` ends them, and
  editing the profile invalidates them.
- **Scope first.** Items, folders and files outside the profile are indistinguishable from
  missing ones. Permission flags gate every write, delete, file, sharing and exec tool.
- **Approvals by mode**, from the desktop app, the system dialog or (opt-in) elicitation. A
  denial is final; tool descriptions tell agents not to retry.
- **Hard blocks** keep the recovery phrase, master password and keys out of every result,
  file and command, in every mode.
- **No secrets in transit to the agent when avoidable:** `run_with_secrets` and `liso run`
  inject values into a child process and redact them from its output.
- **Audit log** with a hash chain for every call, including the ones the mode let through.
- **Local transports only:** stdio, or HTTP on 127.0.0.1 with a bearer token and Host/Origin
  checks. No telemetry.
- **Untrusted content:** item titles, notes, file names and command output are data; the tool
  descriptions and server instructions say so.

## Compared with Bitwarden

| | Bitwarden (`bw` + `@bitwarden/mcp-server`) | Liso (`liso` + `liso mcp`) |
| --- | --- | --- |
| Items: list, get, create, edit, delete, restore, move | yes | yes (any template, custom fields, URLs with match types, TOTP) |
| TOTP | `get totp` | `get totp`, `get_totp` (code only, never the seed) |
| Folders | yes | yes |
| Attachments / files | attachments | encrypted files: list, get, upload, rename, move, delete |
| Organizations / sharing | org members, groups, collections, policies (admin API) | shared vault members: list, invite, role, remove |
| Breach check | `get exposed` | `get exposed`, `check_breach` (k-anonymity) |
| Vault health report | no (web reports) | `health_report` |
| Generate | yes | yes |
| Send | yes | no (by design) |
| Device approvals | admin tools in MCP | `list_devices` only; approving and revoking stay with the user |
| Local API | `bw serve` (no auth, any local process) | `liso serve` (bearer agent token, Host/Origin checks, scope, approvals) |
| MCP transport | stdio | stdio and Streamable HTTP (loopback) |
| Agent credential | `BW_SESSION` (full vault, no expiry until lock) | scoped agent token with expiry and revocation |
| Scope limits | no | vaults, folders, tags; permission flags |
| Per-call approvals | no | `each`, `first-use`, `writes`, `none` |
| Secrets without showing them to the agent | no | `run_with_secrets`, `liso run`, `liso inject` with `liso://` references and output redaction |
| Recovery phrase / master password protection | n/a | hard-blocked in every result |
| Audit log | no (org event logs on paid plans) | local hash-chained log of every call |
| Client setup | manual | `liso mcp setup --write`, `liso mcp doctor` |

### Planned: remote MCP

A hosted MCP endpoint (Liso Cloud) is a design item, not built: it would need OAuth for the
client, per-agent keys that never leave the user's devices (the server cannot decrypt), and
approvals routed to the user's app. Until then, run `liso mcp` locally.

## Limits and notes

- `device-keys.json` holds the device signing seed in a 0600 file rather than the OS keychain.
- Installed packs live only in this CLI's config directory; they do not sync as
  `installed_pack` records yet.
- `liso login --qr` and `liso device approve` exchange the QR payload as text when no camera is
  available: paste the text printed under the QR code.
- Creating shared vaults and accepting invites happen in the app; the CLI manages members of
  existing shared vaults.

## Tests

```sh
cd dart
dart analyze --fatal-infos
dart test cli                        # unit, MCP and integration tests
LISO_SKIP_INTEGRATION=1 dart test cli  # skip the wrangler dev tests
```

The integration tests start `server/sync` with `wrangler dev` (needs `pnpm install` and
`server/sync/.dev.vars`) and skip themselves when it is not available.
