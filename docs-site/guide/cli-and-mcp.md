---
title: "CLI and AI Agents"
description: "Install the liso command-line client, sign in, unlock a session, and run commands with vault secrets injected so they never land in .env files."
---

# CLI and AI Agents

<img class="page-art" src="/img/developers.webp" alt="" width="168" height="168" />

`liso` is the Liso command-line client for macOS, Linux and Windows. It reads and writes the same
end-to-end encrypted vault as the apps, syncs with Liso Cloud or a self-hosted server, and can give
AI agents a scoped, approval-gated view of your vault over MCP.

The CLI is open source (Apache-2.0) and lives in
[`dart/cli`](https://github.com/Liso-Vault/liso/tree/main/dart/cli). It uses the same engine as the
apps, so nothing is decrypted anywhere except on your machine.

## What you can do with it

| Task | Command | Page |
| --- | --- | --- |
| Read and edit items, folders and files from a shell | `liso list`, `liso get`, `liso create`, `liso edit` | [CLI reference](/guide/cli-reference) |
| Run a program with secrets in its environment | `liso run -- <command>` | [Below](#run-commands-with-secrets) |
| Fill secrets into a config template | `liso inject` | [CLI reference](/guide/cli-reference#inject) |
| Let an AI agent use the vault without seeing raw secrets | `liso mcp` | [MCP server](/guide/mcp-server) |
| A local REST API for scripts | `liso serve` | [CLI reference](/guide/cli-reference#serve-local-rest-api) |
| Use SSH keys stored in Liso | `liso ssh-agent` | [SSH agent](/guide/ssh-agent) |
| Share a secret by link | `liso send create` | [CLI reference](/guide/cli-reference#sends-signing-and-exchange) |

## Install

### Package managers

::: code-group

```sh [Homebrew (macOS & Linux)]
brew install liso-vault/tap/liso
```

```sh [npm (macOS, Linux & Windows)]
npm install -g @liso-vault/cli
# Or run MCP directly without a global install:
npx -y @liso-vault/cli mcp
```

```powershell [Scoop (Windows)]
scoop bucket add liso https://github.com/Liso-Vault/scoop-bucket
scoop install liso
```

```powershell [Winget (Windows)]
winget install LisoVault.Liso
```

:::

### GitHub Releases

Release builds are on the [GitHub releases page](https://github.com/Liso-Vault/liso/releases)
under `cli-v<version>` tags. Each release has one archive per platform, a `SHA256SUMS` file and a
Sigstore bundle (`<file>.sigstore.json`) for every file.

| Platform | Archive |
| --- | --- |
| macOS (Apple silicon, Intel) | `liso-<version>-macos-arm64.zip`, `liso-<version>-macos-x64.zip` |
| Linux (x64, arm64) | `liso-<version>-linux-x64.tar.gz`, `liso-<version>-linux-arm64.tar.gz` |
| Windows (x64) | `liso-<version>-windows-x64.zip` |

Each archive holds `bin/` (the executable) and `lib/` (libsodium and SQLite). Keep the two folders
together.

### Install script

The install scripts download a release, verify it and install it. They talk only to GitHub, need
no `sudo` or administrator rights, and send no telemetry. Download the script, read it, then run it.

::: code-group

```sh [macOS & Linux]
curl -fsSLO https://raw.githubusercontent.com/Liso-Vault/liso/main/dart/cli/install/install.sh
less install.sh
bash install.sh
```

```powershell [Windows]
Invoke-WebRequest https://raw.githubusercontent.com/Liso-Vault/liso/main/dart/cli/install/install.ps1 -OutFile install.ps1
notepad install.ps1
powershell -ExecutionPolicy Bypass -File install.ps1
```

:::

- **macOS and Linux** install into `~/.local/share/liso` (or `$XDG_DATA_HOME/liso`) with a
  `liso` symlink in `~/.local/bin`.
- **Windows** installs into `%LOCALAPPDATA%\Programs\liso` and adds its `bin` folder to your user
  `PATH`.

| `install.sh` | `install.ps1` | What it does |
| --- | --- | --- |
| `--version X.Y.Z` | `-Version X.Y.Z` | Install a specific release (default: the newest `cli-v*` release). |
| `--dir DIR` | `-InstallDir DIR` | Where the bundle goes. |
| `--bin-dir DIR` | | Where the `liso` symlink goes. |
| | `-NoPath` | Do not change the user `PATH`. |
| `--require-cosign` | `-RequireCosign` | Fail unless `cosign` is installed and the signature verifies. |
| `--no-cosign` | `-NoCosign` | Skip the Sigstore check (checksum only). |
| `--verify-only` | `-VerifyOnly` | Download and verify, then stop without installing. |
| `--yes` | `-Yes` | Replace an existing install without asking. |

### What the scripts verify

Both scripts check, in this order:

1. **Sigstore signature of `SHA256SUMS`**, made by the repository's release workflow for exactly
   that tag. This runs only when [`cosign`](https://docs.sigstore.dev/cosign/system_config/installation/)
   is on your `PATH`.
2. **The archive's SHA-256** against its line in `SHA256SUMS`.
3. **The archive's paths**: nothing may point outside its own top folder.
4. **The platform signature**: the macOS code signature, or the Windows Authenticode signature of
   `liso.exe` and every DLL (Windows builds are unsigned for now: a warning, not a failure).

::: warning Install cosign for a real authenticity check
Without `cosign`, steps 2 to 4 only prove the download is intact, not that it came from the Liso
repository. Install `cosign` and pass `--require-cosign` (`-RequireCosign`) to make the signature
check mandatory.
:::

### Verify a download by hand

Replace `0.1.0` and the archive name with the release you downloaded.

```sh
# 1. SHA256SUMS was signed by the release workflow for that tag (Sigstore keyless)
cosign verify-blob --bundle SHA256SUMS.sigstore.json \
  --certificate-identity "https://github.com/Liso-Vault/liso/.github/workflows/release-cli.yml@refs/tags/cli-v0.1.0" \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  SHA256SUMS

# 2. The archive matches SHA256SUMS (macOS: shasum -a 256 -c --ignore-missing SHA256SUMS)
sha256sum --check --ignore-missing SHA256SUMS

# 3. GitHub build provenance: which workflow run, commit and runner built it
gh attestation verify liso-0.1.0-linux-x64.tar.gz --repo Liso-Vault/liso
```

Every archive also has its own `.sigstore.json` bundle, which you can check the same way.

::: details Platform signatures
**macOS** builds are signed with a Developer ID Application certificate (hardened runtime, secure
timestamp) and notarized by Apple. A command-line binary cannot carry a stapled ticket, so
Gatekeeper checks notarization online:

```sh
codesign --verify --strict --verbose=2 bin/liso lib/*.dylib
spctl -a -vvv -t install bin/liso      # accepted, source=Notarized Developer ID
```

The only entitlement is `com.apple.security.cs.allow-unsigned-executable-memory`, which Dart's
compiled runtime needs.

**Windows** builds are not Authenticode-signed yet, so SmartScreen may warn; the Sigstore
signature, `SHA256SUMS` and the build attestation still prove where the files came from, and
`install.ps1` warns about unsigned files. Once a release is signed (RFC 3161 timestamp, `liso.exe`
and every DLL), check it with:

```powershell
Get-ChildItem bin\liso.exe, lib\*.dll | Get-AuthenticodeSignature | Format-List Path, Status, SignerCertificate, TimeStamperCertificate
```

`Status` must then be `Valid` (`NotSigned` on an unsigned release). **Linux** archives have no OS-level signature; use the Sigstore and
attestation checks.
:::

::: danger If a signature fails
Do not work around a failed signature check. Report it to security@lisovault.com. A release whose
notes say **UNSIGNED** for a platform was built without code signing; its checksums and Sigstore
signatures still apply.
:::

Check the install with `liso --version`. It prints the version and the commit it was built from,
for example `0.1.0 (1a2b3c4d5e6f)`.

::: details Build from source
The CLI needs a C toolchain (to build libsodium). `dart compile exe` does not run the native build
hooks, so use `dart build cli`:

```sh
cd dart/cli
dart build cli -o build/liso
./build/liso/bundle/bin/liso --help
```

Copy the whole `bundle/` folder and put `bundle/bin` on your `PATH`.
:::

## Sign in

Pick a server once. Liso Cloud is `https://api.lisovault.com`; a
[self-hosted](/guide/self-hosting) server uses its own URL. `local-only` keeps the vault on this
machine with no sync.

```sh
liso config server https://api.lisovault.com
```

Then sign in this machine as a new device, in one of two ways:

- **With your recovery phrase:** `liso login` asks for it at a hidden prompt (or pass
  `--phrase-stdin`).
- **By pairing with a device that is already signed in:** `liso login --qr` shows a QR code and
  asks for the 6-digit code. Scan it with a signed-in Liso app, or approve it from another CLI with
  `liso device approve`. Without a camera, paste the text printed under the QR code.

New to Liso? `liso init --server <url>` creates an account (or `liso init --local-only` for a
vault that never leaves this machine) and prints the recovery phrase once. Write it down.

## Unlock and sessions

Every shell needs a **session key**. `liso unlock` asks for your master password and prints a key
(`ls1....`) that you export as `LISO_SESSION`:

::: code-group

```sh [macOS & Linux]
export LISO_SESSION="$(liso unlock --raw)"
```

```powershell [Windows]
$env:LISO_SESSION = liso unlock --raw
```

:::

How sessions work:

- The vault key is stored on disk only wrapped under the session key, and the session key itself
  is never stored. Nothing on disk can decrypt the vault without your master password or the
  current session key.
- Sessions expire **12 hours** after `liso unlock`, or after **2 hours** without use. Change this
  with `liso config session --absolute 8h --idle 30m` (`0` turns a limit off).
- Each `liso unlock` replaces the previous session. `liso lock` ends every session key and every
  agent token on this machine.
- Prefer `LISO_SESSION`, `--session-file PATH` or `--session -` (stdin). Passing `--session KEY`
  works but prints a warning, because other local users can read it in the process list.

::: tip Session keys are for people
`liso mcp` and `liso serve` refuse session keys. AI agents and local services get their own
scoped, expiring **agent token** instead. See [MCP server](/guide/mcp-server#agent-tokens).
:::

## 5-minute quickstart

```sh
# 1. Point at your server and sign in (recovery phrase, or --qr to pair)
liso config server https://api.lisovault.com
liso login

# 2. Unlock this shell
export LISO_SESSION="$(liso unlock --raw)"

# 3. Find and read items
liso list items --search github
liso get password github
liso get item github --reveal

# 4. Create a login with a generated password
liso create item --title "Staging DB" --field username=app --generate password --url https://db.example.com

# 5. Run a command with a secret in its environment
liso run --item "Staging DB" --env PGPASSWORD=password -- psql -h db.example.com app

# 6. Done for the day
liso lock
```

Put `--json` before any command (`liso --json list items`) for machine-readable output. See [Output formats](/guide/cli-reference#output-formats).

## Run commands with secrets

`liso run` starts a program with secrets in its environment. The values exist only in the child
process: nothing is written to disk, the vault is locked before the child starts, and
`LISO_SESSION` and `LISO_AGENT_TOKEN` are removed from the child's environment. `liso run` exits
with the child's exit code.

### Map fields yourself

```sh
liso run --item "Prod DB" --env PGPASSWORD=password -- psql -h db.internal app
```

### Use secret references

A `liso://` reference names a field without containing its value:

```
liso://<vault>/<item>/<field>     # vault by name or id
liso://<item>/<field>             # any vault (ambiguous titles are refused)
```

- `<item>` is an id or an exact title. `<field>` is a template key or label, or one of
  `password`, `username`, `notes`, `uri` / `url` and `totp` (the current code, never the seed).
- Percent-encode special characters: `liso://Work%20Vault/GitHub%2FCI/token`.

```sh
liso run --env PGPASSWORD=liso://Personal/Prod%20DB/password -- psql -h db.internal app

# References in inherited variables resolve too
export GH_TOKEN=liso://GitHub/token
liso run -- gh repo list
```

References also work in `liso inject`, which fills <code v-pre>{{ liso://... }}</code> placeholders in a template
file (the output is written with mode 0600):

```sh
liso inject -i config.yml.tpl -o config.yml
```

### Recipes

Recipes from [content packs](/guide/content-packs) know which fields a tool needs. When you run
`liso run -- <command>` with no `--env` or `--item`, Liso picks the recipe for that command and the
only item made from its template (pass `--item` when there are several). `liso run --list` shows
them all. The Developer Kit pack includes:

| Command | Recipe | Item template | Sets |
| --- | --- | --- | --- |
| `gh` | `liso.cli.gh` | GitHub token | `GH_TOKEN` |
| `npm` | `liso.cli.npm` | npm token | `NPM_TOKEN` |
| `aws` | `liso.cli.aws` | AWS access key | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN`, `AWS_REGION` |
| `terraform` | `liso.cli.terraform-aws` | AWS access key | same as `aws` |
| `terraform` | `liso.cli.terraform-google` | GCP service account | `GOOGLE_CREDENTIALS`, `GOOGLE_PROJECT` |
| `wrangler` | `liso.cli.wrangler` | Cloudflare API token | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` |
| `kubectl` | `liso.cli.kubectl` | Kubernetes | `--server`, `--token`, `--namespace` flags |

Two recipes run `terraform`, so pass `--recipe terraform-aws` or `--recipe terraform-google`.

::: warning Flag recipes are visible to other users
Recipes that pass values as command-line flags (like `kubectl --token`) put the secret in the
child's arguments, which other local users can see in the process list. A recipe from a
third-party pack must be confirmed with `--allow-flags`. Prefer `--env` where the tool supports it.
:::

## Liso Cloud Free and Premium

On Liso Cloud **Free**, the CLI and agents can store 2FA secrets but not generate codes, and
breach checks and Password Health need Premium. That covers `liso get totp`, `totp` references,
`liso get exposed` and the matching agent tools. These commands exit with code 8 and the message
"2FA codes need Liso Premium (lisovault.com/pricing)". Device-only (`local-only`) accounts and
self-hosted servers are never limited, and when the plan can't be checked (for example offline),
nothing is blocked. See [Plans](/guide/plans) and [pricing](https://lisovault.com/pricing).

## Where the CLI keeps its data

The config directory is `$LISO_CONFIG_DIR`, else:

| OS | Default |
| --- | --- |
| macOS | `~/Library/Application Support/liso` |
| Linux | `$XDG_CONFIG_HOME/liso` or `~/.config/liso` |
| Windows | `%APPDATA%\liso` |

It is created with mode 0700 and holds the encrypted vault (`vault.db`, ciphertext only), settings
(`config.json`, no secrets), this device's signing key, agent token slots, the MCP audit log and
installed packs. Private files are written with mode 0600 (on Windows, an ACL that only you can
read). `liso logout` revokes this device on the server (when unlocked) and wipes local data.

## Troubleshooting

- **"vault is locked: run `liso unlock` and set LISO_SESSION"** (exit 4): the session key is
  missing, wrong or expired. Run `liso unlock` again and export the new key.
- **"session expired"**: sessions end after 12 hours, or 2 hours unused. Unlock again, or change
  the limits with `liso config session`.
- **"login needs a server"**: run `liso config server <url>` or pass `--server`.
- **"this account moved to another server"** (exit 10): your account was moved, for example to Liso
  Cloud. Run `liso account follow`. See [Move to Liso Cloud](/guide/move-to-liso-cloud).
- **A command refuses an agent token** (exit 8): agent tokens work only with `liso mcp` and
  `liso serve`. Use `liso unlock` for your own commands.
- **macOS blocks a release marked UNSIGNED**: right-click → **Open**, or remove the quarantine
  flag with `xattr -d com.apple.quarantine <file>`. Signed releases don't need this.

## Related

- [CLI reference](/guide/cli-reference)
- [MCP server](/guide/mcp-server)
- [SSH agent](/guide/ssh-agent)
- [Content packs](/guide/content-packs)
- [Devices](/guide/devices)
- [Self-hosting](/guide/self-hosting)
