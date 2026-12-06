---
title: "CLI Reference"
description: "Every liso command and flag by task: account, items, files, shared vaults, sends, tools, the local REST API, environment variables and exit codes."
---

# CLI Reference

Every `liso` command and flag. For installation, sign-in and sessions, start with
[CLI and AI agents](/guide/cli-and-mcp). The MCP server has its own page:
[MCP server](/guide/mcp-server).

Run `liso <command> --help` for the same information in your terminal.

## Conventions

- `<item>` is an item id or search text. When several items match, the command exits with code 9
  and lists the candidates; use the id, or narrow with `--vault`.
- `<vault>` and `<folder>` accept an id or a name.
- `K=V` values accept `K=@file` (read from a file) and `K=@-` (read from stdin). This keeps
  secrets out of the process list and shell history.
- Durations are written like `30m`, `8h`, `7d`.
- Commands that read or change the vault need an unlocked session (`LISO_SESSION`). Commands
  marked "no login needed" work without one.

## Global flags

Put global flags before the command, for example `liso --json list items`.

| Flag | What it does |
| --- | --- |
| `--json` | Machine-readable JSON output. Errors become `{"error": {"exit_code", "message", "details"}}` on stdout. |
| `--raw` | Only the bare value (single-value commands), or compact JSON. `liso --raw create item ...` prints the new id. |
| `--pretty` | Indent JSON. (JSON is indented on a terminal and compact when piped.) |
| `-q`, `--quiet` | Only print results. |
| `--nointeraction` | Never prompt; fail instead. |
| `--session <key>` | Session key, or `-` to read it from stdin. A key given here is visible in the process list and prints a warning. |
| `--session-file <path>` | Read the session key from the first line of this file. |
| `--config-dir <dir>` | State directory (default `$LISO_CONFIG_DIR` or the platform config directory). |
| `--version` | Print the version and build commit. |

## Account and session

### `init`

Create a new account and unlock it. Prints the recovery phrase once, then a session key.

```sh
liso init --server https://sync.example.com
liso init --local-only
```

| Flag | What it does |
| --- | --- |
| `--server <url>` | Sync server URL (saved in the config). |
| `--local-only` | No server: keep the vault on this machine only. |
| `--setup-code <code>` | Owner setup code of a fresh self-hosted server. |
| `--invite-code <code>` | Registration invite code. |
| `--words 12\|24` | Recovery phrase length (default 24). |
| `--passwordenv VAR` / `--passwordfile PATH` | Read the new master password from a variable or file. |
| `--raw` | Print only the session key (the phrase goes to stderr). |

### `login`

Sign in on this machine with the recovery phrase, or by QR pairing with a signed-in device.

| Flag | What it does |
| --- | --- |
| `--server <url>` | Sync server URL (saved in the config). |
| `--phrase-stdin` | Read the recovery phrase from stdin. |
| `--qr` | Pair with an unlocked device instead (QR code and 6-digit code). |
| `--code-stdin` | With `--qr`: read the 6-digit code from stdin. |
| `--new-passwordenv VAR` | Also set a new master password from this variable (forgotten password). |
| `--raw` | Print only the session key. |

### `logout`

Sign out: revoke this device on the server (when unlocked) and wipe local data. If you are not
unlocked, the device stays listed on the server; revoke it from another device.

### `unlock`

Unlock with the master password and print a session key for `LISO_SESSION`.

| Flag | What it does |
| --- | --- |
| `--passwordenv VAR` / `--passwordfile PATH` | Read the master password from a variable or the first line of a file. |
| `--raw` | Print only the session key. |

### `lock`

End every session key and every agent token of this device.

### `sync`

Push local changes and pull the latest from the server.

### `status`

Print the login, lock and post-quantum key state. Always JSON.

### `account`

Move the account to another server and follow a move. See
[Move to Liso Cloud](/guide/move-to-liso-cloud).

| Command | What it does |
| --- | --- |
| `account move --to <url>` | Move the account (Liso Cloud: `https://api.lisovault.com`), keeping its id, keys, Liso ID, recovery phrase, password and device ids. Shows what moves, asks, reads the recovery phrase, then prints progress. Re-run to resume. |
| `account move --cancel` | Cancel an unfinished move: deletes the copy on the target. Nothing changes on this device. |
| `account follow` | Another device moved the account: switch this device to the new server. |
| `account move-status` | Show an unfinished or finished move, a move to follow, and devices that have not switched yet. |
| `account remove-old-copy` | After a move, delete the account on the old server. |

`account move` flags: `--no-keep-shared-copies` (don't copy vaults others shared with you),
`--skip-vault <id>` (repeatable), `--allow-unreachable-source` (move what this device holds even if
the old server is down), `--phrase-stdin`, `-y`/`--yes`. `account follow` takes `--yes`.
`account remove-old-copy` takes `--delete-shared-vaults` (needed when shared vaults you own still
have other members there) and `--yes`.

### `config`

| Command | What it does |
| --- | --- |
| `config server <url\|local-only>` | Set the sync server, or keep everything on this machine. |
| `config session [--absolute 12h] [--idle 2h]` | Show or set how long session keys last (`0` = no limit). |
| `config show` | Print the configuration (no secrets). |

### `device`

| Command | What it does |
| --- | --- |
| `device list` | This account's devices. |
| `device revoke <device-id> [--yes]` | Revoke a device. Revoking this device signs out. |
| `device approve <qr-text\|->` | Approve a pairing request from a new device (`liso login --qr` or a new app). Asks for the master password, shows the new device and a warning, then the 6-digit code. |

`device approve` flags: `--passwordenv` / `--passwordfile`, `--yes` (skip the "is the device in
front of you" question), `--timeout <seconds>` (default 120). See [Devices](/guide/devices).

## Items

### `list`

| Command | What it does |
| --- | --- |
| `list items` | Items, without secret values. |
| `list trash` | Trashed items (same as `list items --trash`). |
| `list folders [--vault]` | Folders. |
| `list vaults` | Vaults. |
| `list templates` | Item templates from installed packs. |

`list items` filters:

| Flag | What it does |
| --- | --- |
| `-s`, `--search <text>` | Search titles, tags, URLs, notes and non-secret fields. |
| `--folder`, `--vault` | Limit to a folder or vault. |
| `--tag <tag>` | Only items with this tag. |
| `--template <id>` | Only items made from this template, for example `liso.login`. |
| `--url <url>` | Only items for this site (domain and sub-domains). |
| `--favorite` / `--no-favorite` | Only favorites, or only the others. |
| `--trash` | List trashed items instead. |

### `get`

| Command | What it prints |
| --- | --- |
| `get item <item> [--reveal]` | The item with its fields. Secrets are masked in the table unless `--reveal`; `--json` includes them. |
| `get password <item>` | The password (or secret, PIN, seed). |
| `get username <item>` | The username or email. |
| `get totp <item>` | The current 2FA code. <Badge type="tip" text="Premium on Liso Cloud" /> |
| `get notes <item>` | The notes. |
| `get uri <item>` | The first URL. |
| `get field <item> <field>` | One field by key or label. Address parts work too: `address.city`. |
| `get template <template-id>` | A JSON skeleton for `create item --json`. |
| `get exposed <item>` | How often the password appears in known breaches. <Badge type="tip" text="Premium on Liso Cloud" /> |

Every `get` command that takes an item accepts `--vault`. `get exposed` uses the Have I Been Pwned
range API: only the first 5 hex characters of the password's SHA-1 leave your machine.

```sh
liso --raw get password "Prod DB" | pbcopy
```

### `create`

`create item` makes an item from any template (`liso list templates`): logins, cards, identities,
notes, API credentials, and more.

```sh
liso create item --title GitHub --field username=me --generate password --url https://github.com
liso create item --template liso.api-credential --title "Stripe" --field service=Stripe --field secret=@-
liso create item --template liso.identity --title Me --field first_name=Ana --field address.city=Lisbon
liso get template liso.card > card.json && liso create item --json card.json
```

| Flag | What it does |
| --- | --- |
| `-t`, `--template <id>` | Template id (default `liso.login`). |
| `--title <text>` | Title. |
| `--field K=V` | Set a field by template key or label (repeatable). Address parts: `address.street1`, `street2`, `city`, `state`, `zip`, `country`, or a JSON object. |
| `--secret K=V` | Like `--field`; an unknown key becomes a hidden custom field. |
| `--generate <field>` | Generate a password for this field. |
| `--url <url>` | Add a URL (repeatable). |
| `--notes <text>` | Notes. |
| `--tag <tag>` | Add a tag (repeatable). |
| `--folder <folder>` | Folder. |
| `--vault <vault>` | Vault (default: personal vault). |
| `--favorite` / `--no-favorite` | Mark or unmark as a favorite. |
| `--json <file\|->` | Item JSON from a file or stdin (see `get template`). |

`create folder <name>` takes `--vault` and `--parent <folder>`.

::: info
SSH key, passkey, file and a few other field types can't be set from text on the command line.
Add SSH keys in the app (see [SSH agent](/guide/ssh-agent#store-an-ssh-key-in-liso)).
:::

### `edit`

`edit item <item>` takes the same flags as `create item` (except `--template` and `--tag`), plus:

| Flag | What it does |
| --- | --- |
| `--add-tag <tag>` / `--remove-tag <tag>` | Change tags (repeatable). |
| `--folder none` | Remove the item from its folder. |
| `--vault <vault>` | Only look for the item in this vault. |

Replaced secrets go to the item's password history.

`edit folder <folder>` renames or moves a folder: `--name <new>`, `--parent <folder|none>`,
`--vault`. Cycles are refused.

### `move`, `delete`, `restore`

| Command | What it does |
| --- | --- |
| `move item <item> [--folder <folder\|none>] [--to-vault <vault>]` | Move to another folder or vault. The item gets a new id in the new vault. Moving into a shared vault asks first (`--yes` skips). |
| `delete item <item>` | Move to the trash. `--permanent` deletes for good; `--yes` skips the confirmation. |
| `delete folder <folder>` | Delete a folder; its items move to the parent folder. |
| `restore [item] <item>` | Restore from the trash. |

All take `--vault` to limit the lookup.

## Files

Encrypted files in your vault. See [Files](/guide/files).

| Command | What it does |
| --- | --- |
| `file list` | Names, sizes, folders. Filters: `--vault`, `--folder <folder\|none>`, `-s`/`--search`. |
| `file get <file>` | Download and decrypt. `-o`/`--output <path\|->` (default: the file name in the current folder; `-` for stdout), `--force` to overwrite. Written with mode 0600. |
| `file upload <path\|->` | Encrypt and upload. `--name`, `--vault`, `--folder`, `--mime`, and `--item <item>` to also attach it to an item. |
| `file rename <file> <new-name>` | Rename. |
| `file move <file> --folder <folder\|none>` | Move to another folder of its vault (`none`: the vault root). |
| `file delete <file> [--yes]` | Delete for good. |

`get`, `rename`, `move` and `delete` accept `--vault`.

## Shared vaults

Manage members of an existing shared vault (needs a sync server; owners and admins manage).
Creating shared vaults and accepting invites happen in the app. See [Sharing](/guide/sharing).

| Command | What it does |
| --- | --- |
| `vault member list <vault>` | Members, roles and status. |
| `vault member invite <vault> <liso-id> [--role viewer\|editor\|admin]` | Invite a Liso ID (default `viewer`). They accept in their app; compare Safety Numbers. Only the owner can invite admins. |
| `vault member role <vault> <account-id> <admin\|editor\|viewer>` | Change a member's role. |
| `vault member remove <vault> <account-id> [--yes]` | Remove a member and rotate the vault key. |

## Sends, signing and exchange

### `send`

Liso Sends are end-to-end encrypted, expiring links. The key is in the link's `#k=` fragment and
is never sent to the server.

| Command | What it does |
| --- | --- |
| `send create` | Encrypt and upload a Send; prints the link. |
| `send list` | Active Sends: views, maximum views, whether a password is set. |
| `send open <url>` | Fetch and decrypt a Send link. No login needed. |
| `send delete <id>` | Revoke and delete a Send now. |

`send create` flags:

| Flag | What it does |
| --- | --- |
| `--text <text>` | Text to encrypt (reads stdin if omitted). |
| `--title <text>` | Title inside the encrypted payload (default "Shared Secret"). |
| `--notes <text>` | Notes inside the encrypted payload. |
| `--password-env VAR` | Recipient passphrase from a variable. (`--password` also works but is visible in the process list.) |
| `--max-views <n>` | Views before it burns (default 1). |
| `--ttl-hours <n>` | Expiry in hours, 1 to 720 (default 24). |

`send open` takes `--password-env` or `--password` for a protected Send.

```sh
printf '%s' "$DB_PASSWORD" | liso send create --title "DB password" --ttl-hours 2
```

### `sign` and `verify`

Sign text with your account's post-quantum identity keys (Ed25519 + ML-DSA-65), and verify a
signed message.

| Command | What it does |
| --- | --- |
| `sign [-m <message>]` | Sign a message (or stdin). Prints an armored signed message. |
| `verify [file]` | Verify an armored message from a file or stdin. No login needed. `--pubkey` and `--pq-pubkey` pin the expected signer keys (base64url). |

### `cxf`

FIDO Credential Exchange Format (CXF v1) JSON for the personal vault.

| Command | What it does |
| --- | --- |
| `cxf export [-o <file>]` | Export as CXF JSON (default: stdout). |
| `cxf import <file>` | Import a CXF JSON file. |

## Import, export and packs

### `export`

| Flag | What it does |
| --- | --- |
| `--format liso\|json\|csv` | `liso` (default) is encrypted with a passphrase. `json` and `csv` are plaintext. (`liso2` is an alias of `liso`.) |
| `-o`, `--output <file>` | File to write (mode 0600). Required for `liso` on a terminal. |
| `--vault <vault>` | Only these vaults (repeatable). |
| `-y`, `--yes` | Confirm a plaintext export. |
| `--force` | Overwrite the output file. |
| `--passphraseenv VAR` / `--passphrasefile PATH` | Read the export passphrase. |

### `import`

```sh
liso import --list-formats
liso import auto export.csv --dry-run
liso import auto 1PasswordExport.1pux
liso import liso backup.liso
```

`import <format|auto|liso> <file|->` uses pack importers: Bitwarden, 1Password, LastPass, KeePass,
Chrome, Firefox, Apple, Dashlane, NordPass, Proton Pass and generic CSV. Zip exports (1Password
`.1pux`, Proton Pass and Dashlane `.zip`) are opened directly. A named format also reads files
from the same app (`dashlane-csv` reads `securenotes.csv`). Files it can't read (wrong format,
`.kdbx`, encrypted exports) exit with code 2 and the reason. Flags: `--vault` (target, default
personal), `--dry-run`, `--list-formats`, `--passphraseenv` / `--passphrasefile` (for `.liso`
files). See [Migration](/guide/migration).

### `pack`

| Command | What it does |
| --- | --- |
| `pack list` | Loaded packs (built-in first-party and installed). |
| `pack check <dir>` | Validate a pack folder. `--strict` treats warnings as errors; `--trust third-party\|reviewed\|first-party` (default `third-party`). |
| `pack install <dir> [--force]` | Validate and install a pack for this CLI, as third-party. Installed packs cannot replace first-party ones. |
| `pack remove <pack-id>` | Remove an installed pack. |

See [Content packs](/guide/content-packs) and [Pack format](/guide/pack-format).

## Tools

### `run`

Run a command with secrets in its environment. See
[Run commands with secrets](/guide/cli-and-mcp#run-commands-with-secrets).

```sh
liso run [--recipe <id>] [--item <item>] [--env NAME=field|NAME=liso://...] -- <command> [args...]
```

| Flag | What it does |
| --- | --- |
| `-r`, `--recipe <id>` | Recipe id (default: matched by command name). `gh` is short for `liso.cli.gh`. |
| `-i`, `--item <item>` | Item to read (default: the only item of the recipe's template). |
| `-e`, `--env NAME=FIELD\|REF` | A field of the item, or a `liso://` reference (repeatable). |
| `--vault <vault>` | Only look in this vault. |
| `--allow-flags` | Confirm that a third-party recipe may pass fields as command-line flags. |
| `--list` | List the available recipes. |

Environment variables whose value is a `liso://` reference are resolved too. `liso run` exits with
the child's exit code, or 127 when the command can't be started.

### `inject`

Fill <code v-pre>{{ liso://&lt;vault&gt;/&lt;item&gt;/&lt;field&gt; }}</code> references in a template.

| Flag | What it does |
| --- | --- |
| `-i`, `--in-file <path>` | Template file (default: stdin). |
| `-o`, `--out-file <path>` | Output file, written with mode 0600 (default: stdout). |
| `-f`, `--force` | Overwrite the output file. |

### `generate`

Generate a password, passphrase or PIN. No login needed.

| Flag | What it does |
| --- | --- |
| `-u`, `-l`, `-n`, `-s` | Include uppercase, lowercase, numbers, symbols. |
| `--length <n>` | Password length (default 20) or PIN length (default 6). |
| `-p`, `--passphrase` | Words from the EFF large wordlist. |
| `--words <n>` | Passphrase word count (default 6). |
| `--separator <s>` | Passphrase separator (default `-`). |
| `--capitalize`, `--include-number` | Passphrase options. |
| `--pin` | Digits only. |
| `--policy <id>` | Use a pack generator policy, for example `liso.policy.passphrase`. |

### `encode`

Base64-encode stdin, like `bw encode`. No login needed. `--url` gives base64url without padding;
`-d`/`--decode` decodes.

### `ssh-agent`

Serve Ed25519 SSH keys from the vault to `ssh` and Git (macOS and Linux). `-s`/`--socket <path>`,
`--vault <vault>`. See [SSH agent](/guide/ssh-agent).

### `native-host`

The Native Messaging host for the [browser extension](/guide/browser-extension), which lets the
extension ask the desktop app to unlock it.

| Command | What it does |
| --- | --- |
| `native-host install` | Register the host for Chrome, Chromium, Brave, Edge and Firefox. `--chrome-id <id>` (repeatable), `--firefox-id <id>`, `--binary <path>`, `--dry-run`, `--uninstall`. |
| `native-host run` | The host itself. The browser starts it; you don't run it by hand. |

## MCP and agent access

`liso mcp` and its subcommands (`connect`, `setup`, `doctor`, `profile`, `token`, `trust`, `link-app`, `audit`),
plus `liso approvals test` and `liso mcp profile set --remote-approve`, are documented on the
[MCP server](/guide/mcp-server) page.

## `serve`: local REST API

A local REST API on the same engine as `liso mcp`, like `bw serve` but behind an agent token, a
profile's scope and its approvals.

```sh
LISO_AGENT_TOKEN=la1.... liso serve --port 8087
curl -H "Authorization: Bearer $LISO_AGENT_TOKEN" "http://127.0.0.1:8087/list/items?folder=Deploy"
```

| Flag | What it does |
| --- | --- |
| `--port <n>` | Port (default 8087; `0` picks a free one). |
| `--hostname <addr>` | Address to bind (default `127.0.0.1`; loopback only unless `--allow-remote`). |
| `--allow-remote` | Allow a non-loopback address. Not recommended: plain HTTP. |
| `--allow-origin <origin>` | Accept requests from this web origin (repeatable; default none). |
| `--profile <name>` | Must match the token's profile (default: the token's profile). |
| `--token-file <path>` | Read the agent token from this file (default `$LISO_AGENT_TOKEN`). |
| `--approve-for <duration>` | Like `liso mcp --approve-for`. |

Session keys from `liso unlock` are refused (exit 4). Every request needs
`Authorization: Bearer <agent token>`. The `Host` header must name the loopback address and port,
and requests with an `Origin` header are refused unless `--allow-origin` lists it.

Responses are `{"success": true, "data": ...}` or
`{"success": false, "error": {"code", "message", "details"}}`.

| Method and path | Tool |
| --- | --- |
| `GET /status`, `POST /sync`, `GET /generate`, `GET /health` | `status`, `sync`, `generate_password`, `health_report` |
| `GET /list/items`, `/list/trash`, `/list/folders`, `/list/vaults`, `/list/templates`, `/list/files`, `/list/members`, `/list/devices`, `/list/tags`, `/list/ssh-keys`, `/list/contacts`, `/list/packs` | the `list_*` tools (query parameters are arguments) |
| `GET /object/item/<id>`, `/object/item/<id>/history`, `/object/secret/<id>`, `/object/totp/<id>`, `/object/exposed/<id>`, `/object/template/<id>`, `/object/file/<id>` | `get_item`, `list_item_history`, `get_secret`, `get_totp`, `check_breach`, `get_template`, `get_file` |
| `POST /object/item`, `PUT /object/item/<id>`, `DELETE /object/item/<id>[?permanent=true]` | `create_item`, `update_item`, `trash_item` (`delete_item_permanently`) |
| `POST /restore/item/<id>`, `POST /restore/item/<id>/history`, `POST /move/item/<id>` | `restore_item`, `restore_item_version`, `move_item` |
| `POST /object/folder`, `PUT /object/folder/<id>`, `DELETE /object/folder/<id>` | folder tools |
| `POST /object/file`, `PUT /object/file/<id>`, `DELETE /object/file/<id>`, `POST /move/file/<id>`, `POST /attach/file`, `POST /detach/file` | file & attachment tools |
| `POST /object/member`, `PUT /object/member/<account-id>`, `DELETE /object/member/<account-id>` | member tools |
| `POST /run`, `POST /http`, `POST /inject` | `run_with_secrets`, `http_with_secrets`, `inject_secrets` |
| `POST /sign`, `POST /verify`, `POST /pack/check` | `sign_data`, `verify_signature`, `check_pack` |
| `GET /alias/status`, `POST /alias`, `POST /cipher/encrypt`, `POST /cipher/decrypt` | `email_alias_status`, `create_email_alias`, `encrypt_text`, `decrypt_text` |
| `GET /tools`, `POST /tools/<name>` | every tool by name (JSON body = arguments) |

| Status | Meaning |
| --- | --- |
| 400 | Invalid arguments, file exists, too large |
| 401 | Missing or wrong bearer token |
| 402 | Liso Premium needed |
| 403 | Blocked, out of scope, approval denied, or bad origin |
| 404 | Not found |
| 409 | Ambiguous |
| 413 | Request body over 4 MiB |
| 421 | Bad `Host` header |
| 423 | Locked or expired |
| 501 | Unsupported (for example members on a local-only vault) |
| 502 | Network error |

## Environment variables

| Variable | What it does |
| --- | --- |
| `LISO_SESSION` | Session key from `liso unlock`. |
| `LISO_AGENT_TOKEN` | Agent token for `liso mcp` and `liso serve`. Refused by every other command. |
| `LISO_CONFIG_DIR` | Config directory (same as `--config-dir`). |
| `LISO_APPROVAL_SOCKET` | Where to reach the desktop app for agent approvals (overrides the default socket or Windows endpoint file). |
| `LISO_APPROVAL_NATIVE` | Set to `0` to turn off the system approval dialog, for example on headless machines. |
| `LISO_DEBUG` | Set to `1` for more detail in error messages. |

`liso run` removes `LISO_SESSION` and `LISO_AGENT_TOKEN` from the child's environment.

## Output formats

- **Human output** (default): tables and short messages. Secret values in `get item` are masked
  unless you pass `--reveal`.
- **`--json`**: structured output for every command. Indented on a terminal, compact when piped;
  `--pretty` forces indentation. Errors are `{"error": {"exit_code", "message", "details"}}` on
  stdout, so scripts can always parse stdout.
- **`--raw`**: only the value, with no label or trailing message. Good for pipes:
  `liso --raw get password X`. On `create item` it prints the new id.

Error messages never contain secret values.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Error |
| 2 | Usage error |
| 3 | Not logged in |
| 4 | Locked: no, invalid or expired session key |
| 5 | Not found |
| 6 | Wrong password, recovery phrase or passphrase |
| 7 | Network or server error |
| 8 | Denied or not confirmed (also: an agent token used with a CLI command, or a Premium feature on Liso Cloud Free) |
| 9 | Ambiguous: several items match (the candidates are listed) |
| 10 | Conflict (also: the account moved; run `liso account follow`) |
| 127 | `run`: the command could not be started |

`liso run` otherwise exits with the child's exit code.

## Related

- [CLI and AI agents](/guide/cli-and-mcp)
- [MCP server](/guide/mcp-server)
- [SSH agent](/guide/ssh-agent)
- [Content packs](/guide/content-packs)
