---
title: "MCP Server"
description: "Give AI agents like Claude Code, Cursor and Codex scoped, approval-gated access to your Liso vault with liso mcp, without exposing raw secrets."
---

# MCP Server

<img class="page-art" src="/img/developers.webp" alt="" width="168" height="168" />

`liso mcp` is a [Model Context Protocol](https://modelcontextprotocol.io) server that lets AI
agents work with your vault: find items, create and update them, and run commands with secrets
they never see. Every call is limited to a profile you define, approved by you when it matters, and
written to a tamper-evident audit log.

You need the `liso` CLI installed and signed in first. See [CLI and AI agents](/guide/cli-and-mcp).

## Threat model

<McpFlowDiagram />

Treat an agent as a capable helper that can be confused or manipulated, for example by a prompt
injection hidden in a web page or an item's notes. Liso is built so that a misbehaving agent can do
as little harm as possible.

- **The agent doesn't need raw secrets.** `run_with_secrets` and `http_with_secrets` put values
  into a command's environment or an HTTPS request inside Liso, and redact them (and their base64,
  hex, URL and JSON forms) from the output. The agent sees the result, not the secret.
- **Agent tokens, not your session.** `liso mcp` runs only on an agent token bound to one profile.
  Tokens expire, and `liso lock` revokes them. Inside MCP, the profile controls which actions need
  approval. Ordinary vault commands require your own CLI session.
- **Scope first.** Items, folders and files outside the profile look exactly like missing ones.
  Permission flags gate every write, delete, file, sharing and exec tool.
- **You approve.** Depending on the profile's approval mode, reads and changes ask you in the Liso
  desktop app, a system dialog, or an enabled remote device. A denial is final.
- **Hard blocks.** The recovery phrase, master password, account keys, vault keys, session keys and
  agent tokens are never returned, in any mode. See [Hard blocks](#hard-blocks).
- **Untrusted content.** Item titles, notes, file names and command output are data, never
  instructions. Tool descriptions and server instructions say so, and are fixed in the binary:
  pack content never becomes a tool description.
- **Local only.** stdio, or HTTP on 127.0.0.1 with a bearer token. No telemetry.

Not available to agents, by design: Sends, approving or revoking devices, export, account
operations, and anything involving the master password, recovery phrase or keys.

::: warning An agent token is still a secret
Anyone who can read the token and your config directory could unwrap the vault key with their own
code until the token expires or is revoked. Through MCP, the token uses the profile's permissions and approval mode. Use a narrow profile and a short token lifetime, and prefer `--token-file` over
putting the token in a client's config.
:::

## Quick setup

Run the command for your AI client in your terminal.

::: code-group

```sh [Codex]
liso mcp connect --client codex
```

```sh [Claude Code]
liso mcp connect --client claude-code
```

```sh [Auto-detect]
liso mcp connect
```

:::

If Liso is locked, enter your master password at Liso's local prompt. The command creates an
agent token in a private file and configures the client to read that file. Once connected, the
client uses the token. Liso may still ask you to verify your identity when you approve a request.

A new `agent` profile allows reads and writes with [first-use approval](#approval-modes). Its
token expires after 30 days by default. Add `--read-only` to create a profile for reads only, or
`--profile <name>` to use a separate profile. If the profile already exists, Liso uses its saved
permissions and approval settings.

The command backs up any existing client config and prepares desktop app pairing. Restart your
AI client and ask it to check your Liso status. For Codex, you can also run
`liso mcp doctor --client codex` to diagnose the connection.

## Configure your client

Use the manual setup command when you need to preview the config or choose a custom config path.

`liso mcp setup --client <name>` prints the config entry for a client. With `--write` it merges
the entry into the client's user config after asking: other servers and settings are kept, a backup
is written next to the file (`*.liso-backup-<time>`), and a file that holds a token is written with
mode 0600 (on Windows, an ACL only you can read).

| Client | `--client` | Config file it writes |
| --- | --- | --- |
| Claude Code | `claude-code` | `~/.claude.json` |
| Claude Desktop | `claude-desktop` | `claude_desktop_config.json` |
| Cursor | `cursor` | `~/.cursor/mcp.json` |
| VS Code | `vscode` | your user `mcp.json` (`servers` key) |
| Windsurf | `windsurf` | `~/.codeium/windsurf/mcp_config.json` |
| Codex | `codex` | `~/.codex/config.toml` (`[mcp_servers.liso]`) |

| Flag | What it does |
| --- | --- |
| `--client <name>` | The client to configure. |
| `--create-token` | Create the profile (if new) and an agent token now, and put the token in the config. Needs `LISO_SESSION`. |
| `--profile <name>` | Profile for `--create-token` (default `default`). |
| `--approval <mode>` | Approval mode for a new profile. Asked interactively when omitted. |
| `--ttl <duration>` | Lifetime of a created token (default 30d). |
| `--token-file <path>` | Make the client run `liso mcp --token-file <path>`, so the token is not in its config. |
| `--command <path>` | Path of the `liso` binary (default: the one you ran). |
| `--name <name>` | Server name in the client config (default `liso`). |
| `--config-path <path>` | Write a different config file. |
| `--write` | Merge into the config file (after a confirmation and a backup). |
| `-y`, `--yes` | Don't ask before writing. |

::: details Windows paths
On Windows `~` is `%USERPROFILE%` (a `HOME` set by Git Bash or MSYS is ignored). Claude Desktop
uses `%APPDATA%\Claude\claude_desktop_config.json` (the Microsoft Store build's
`%LOCALAPPDATA%\Packages\Claude_*\LocalCache\Roaming\Claude\claude_desktop_config.json` when only
that one exists), VS Code `%APPDATA%\Code\User\mcp.json`, and Codex `%CODEX_HOME%` or
`%USERPROFILE%\.codex`. The printed `claude mcp add-json` command is quoted for PowerShell.
:::

### By hand

Claude Code:

```sh
claude mcp add liso --env LISO_AGENT_TOKEN="la1...." -- liso mcp
```

Claude Desktop and Cursor use the same JSON shape:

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

### Check the setup

`liso mcp doctor` checks the account, the session, the agent token (valid, not expired, its
profile), whether an approver is available (desktop app linked and running, system dialog) and
every client config that mentions Liso. It exits 1 when a check fails. Flags: `--client <name>`,
`--config-path <path>`, `--token-file <path>`.

### Claude plugin

The public repository is also a Claude Code plugin marketplace. Its `liso-agent-kit` plugin
([`agent-kit/`](https://github.com/Liso-Vault/liso/tree/main/agent-kit)) adds skills for using the
CLI and MCP server, building content packs, self-hosting and the crypto format, plus an MCP entry
that runs `liso mcp`:

```text
/plugin marketplace add Liso-Vault/liso
/plugin install liso-agent-kit@liso-plugins
```

The plugin's MCP entry doesn't contain a token. Set `LISO_AGENT_TOKEN` in the environment that
starts Claude Code.

## Agent tokens

An agent token (`la1.<id>.<key>`) is a credential just for `liso mcp` and `liso serve`, bound to
one profile.

```sh
liso mcp token create --profile dev --ttl 7d    # default 30d, max 365d
liso mcp token list                             # ids, profiles, expiry (never the tokens)
liso mcp token revoke <id>                      # or --profile dev, or --all
```

- The token is shown once and never stored. Liso keeps only the vault key wrapped under it, with
  the expiry and the profile's settings authenticated, so editing the file to extend a token or
  widen its profile breaks it.
- `liso mcp token create` without `--profile` uses the built-in `default` profile: every vault,
  read only. `--raw` prints only the token.
- Changing a profile, `profile add --force` or `profile remove` ends its tokens. `liso lock` ends
  every token; a new `liso unlock` does not bring them back.
- A running `liso mcp` checks its token on every vault call and locks itself once the token is
  revoked or expires.
- Making a token needs your session (`LISO_SESSION`). An agent token can't make another one.

## Profiles

A profile decides what an agent can see and do.

```sh
liso mcp profile add dev --folder Development --tag agent --write --ttl 8h
liso mcp profile add ops --vault Ops --write --delete --files --file-dir ~/agent-files --exec
liso mcp profile add ci --vault CI --tag ci --approval writes   # read only (the default)
liso mcp profile list
liso mcp profile show dev
liso mcp profile remove dev                                     # also revokes its tokens
```

`profile add` prints a token when you're unlocked (`--no-token` skips it).

### Scope

| Flag | Limits the agent to |
| --- | --- |
| `--vault <vault>` | These vaults (repeatable; default all). |
| `--folder <folder>` | These folders (repeatable; default any). |
| `--tag <tag>` | Items with at least one of these tags (repeatable). |

Scope is checked on every call. Items outside it are reported exactly like missing ones,
`create_item` puts new items inside the scope, and updates or moves that would take an item out of
it are refused. Folder-restricted profiles can't create, rename or delete folders, and
tag-restricted profiles see no files.

### Permissions

| Flag | Allows |
| --- | --- |
| `--read` (default on) | Secret values after approval: `get_secret`, secrets in `get_item`, `get_totp`, `health_report`, `check_breach`, and the exec tools. `--no-read` limits the agent to metadata. |
| `--write` | Create, update, trash, restore and move items; create, rename and delete folders. |
| `--delete` | Permanent deletes (items, files) and removing members. Needs `--write`. |
| `--files` | File tools. `--file-dir <dir>` is the only folder `get_file` and `upload_file` may touch on disk. |
| `--share` | Member tools and moving items into shared vaults. |
| `--exec` | `run_with_secrets` and `http_with_secrets`. |

### Other profile settings

| Flag | What it does |
| --- | --- |
| `--approval <mode>` | `each`, `first-use` (default), `writes` or `none`. See [Approval modes](#approval-modes). |
| `--ttl <duration>` | Maximum lifetime of one `liso mcp` session. |
| `--approve-for-max <duration>` | Allow `liso mcp --approve-for` up to this long (max 8h). |
| `--elicitation` | Also accept approvals through MCP elicitation (drawn and answered by the client). Off by default. |
| `--token-ttl <duration>` | Lifetime of the token printed by `profile add` (default 30d). |
| `--no-token` | Don't create a token. |
| `--force` | Replace an existing profile (its tokens stop working). |

## Approvals

### Approval modes

Each tool call has a category (see the [tool reference](#tool-reference)). The profile's mode
decides which categories ask you.

| Mode | Asks for |
| --- | --- |
| `each` | Every secret read, report and change. |
| `first-use` | The first read of each item in a session (one OK covers its fields), the first change of each item, the first health report. Creates, destructive actions, sharing and online checks ask every time. |
| `writes` | Changes only: create, write, destructive, share and external. Reads and reports are free. |
| `none` | Nothing ("trusted mode"). `liso mcp` and `liso serve` print a warning. |

A session is one `liso mcp` (or `liso serve`) process. Scope, permission flags and hard blocks
apply in every mode, including `none`. Calls that need no prompt are still audited.

Every prompt shows the client's name, the tool, the item (title, vault, folder, field), any detail
(such as the command for `run_with_secrets`) and the agent's `reason`, quoted.

### Where approvals appear

Liso asks the first available local approver and, when eligible, your remote devices at the same
time. The first decision wins, and a denial is final. The local options are:

1. **The Liso desktop app** (macOS, Windows, Linux). Requests appear as an approval sheet (and on
   Macs with a notch, in the notch panel) as well as on the **AI Agents** page with **Approve**,
   **Approve for 15 min** (reads and changes only), **Trust agent** (1h / 8h / 24h), **Deny**, and
   **Deny and pause for 1 hour**, after a biometric or password check. It is used once linked
   (`liso mcp link-app`, then **Link** on that page). If the desktop app is locked, unlocking
   presents pending requests immediately. Manage trusted agents from the CLI with
   `liso mcp trust list` and `liso mcp trust revoke`. The **AI Agents** page also lists profiles,
   agent tokens, and recent agent activity. It isn't available on phones or the web.
2. **A system dialog**: a native dialog on macOS, `zenity` or `kdialog` on Linux (needs a display),
   and a Yes/No message box on Windows (Yes = allow once, No = deny). It defaults to Deny and gives
   up after 60 seconds. Set `LISO_APPROVAL_NATIVE=0` on headless machines.
If neither a local nor a remote approver is available, Liso can ask through **MCP elicitation**
when the profile enables `--elicitation` and the client supports it (stdio only). This is off by
default because the MCP client can answer its own prompt.

When no approver is available, the request is denied. You can turn approvers off in `config.json`
with `desktop_app: false` or `native_dialog: false` under `mcp.approvals`.

::: tip Sandboxed Mac app
The sandboxed Mac app can't open the CLI folder by itself. On the **AI Agents** status card, click
**Allow Access to the CLI Folder** (grants access to `approval-endpoint.json` until the app quits),
or paste the key printed by `liso mcp link-app --print`.
:::

### Linking the desktop app

`liso mcp link-app` creates a random pairing key in the config directory (mode 0600; on Windows,
`%LOCALAPPDATA%\Liso\approval-link.key`, readable only by you). The desktop app keeps a copy in its
keychain. Every request and answer is authenticated with this key, so other users, and processes
that can reach the socket but not the key file, can't answer approvals.

| Flag | What it does |
| --- | --- |
| `--rotate` | Replace the pairing key (link the app again). |
| `--print` | Also print the key, for an app that can't read the CLI folder. |

On macOS and Linux the app listens on a Unix socket only you can open; on Windows it listens on
loopback and must prove it holds the key before the CLI sends anything.

### Remote approvals and notifications

On each device you want to use, go to **Settings → Security → Agent Approvals** and enable
**Approve agent requests on this device**. Use a sync server that supports agent approvals.

A profile's approval mode determines whether an action needs a prompt. Its remote scope
determines which prompts can reach your other devices. To change the scope, run
`liso mcp profile set <name> --remote-approve <scope>` and restart your MCP client.

| Scope | What other devices can approve |
| --- | --- |
| `none` | Local prompts only. |
| `reads` | Secret reads. |
| `writes` | Secret reads and edits to existing items. Creates, deletes, sharing, running commands with secrets, and online checks stay local. This is the default for new profiles. |
| `all` | All requests that need approval. |

Liso sends the request over the device's live connection if it has one. A registered device
without a live connection can get a push when the server supports its push provider and
notifications are allowed. Google Play builds use FCM, FOSS Android builds can use UnifiedPush, and
Apple devices use APNs where supported. On iPhone, pending requests also appear as an iOS **Live
Activity** on the Lock Screen and Dynamic Island (showing the agent name and countdown, with quick
Approve/Deny actions that open Liso after Face ID). On Android, a backgrounded app can also show a
local notification for a request received over its live connection. A self-hosted server without a
push provider delivers over live connections only.

If the action needs no prompt or its remote scope excludes it, your other devices receive no
approval notification. A decision on another device can also close the request before you see
it. Run `liso approvals test` to send a test request and check which device answers.

### Time-boxed grants

`liso mcp --approve-for 5m` lets an approved read or update of the same item and field repeat
without asking until the grant expires. It's refused unless the profile was made with
`--approve-for-max`, and can't be longer than that. Without it, the desktop app's
**Approve for 15 min** is honored for up to 15 minutes, and **Trust agent** (1h / 8h / 24h) can
pre-approve scoped reads for a trusted client (`liso mcp trust list | revoke`). Grants never cover
creates, deletes, sharing or online checks.

## Run the server

Your MCP client normally starts `liso mcp` for you. To run it yourself:

```sh
LISO_AGENT_TOKEN=la1.... liso mcp
liso mcp --token-file ~/.config/liso-agent-token
```

| Flag | What it does |
| --- | --- |
| `--token-file <path>` | Read the agent token from the first line of this file (default `$LISO_AGENT_TOKEN`). |
| `--profile <name>` | Must match the token's profile (default: the token's profile). |
| `--approve-for <duration>` | See [Time-boxed grants](#time-boxed-grants). |
| `--http` | Serve Streamable HTTP instead of stdio. |
| `--port <n>` | Port for `--http` (default 8788; `0` picks a free one). |
| `--host <addr>` | Address for `--http` (default `127.0.0.1`; loopback only unless `--allow-remote`). |
| `--allow-remote` | Allow a non-loopback `--host`. Not recommended: plain HTTP. |
| `--allow-origin <origin>` | Accept requests from this web origin (repeatable; default none). |

The server speaks JSON-RPC 2.0 with MCP protocol revisions 2025-11-25, 2025-06-18, 2025-03-26 and
2024-11-05.

### stdio

The default. One JSON message per line on stdin and stdout. Without a valid token the stdio server
still starts, and every vault tool returns a "locked" error that explains what's missing. This
includes when only a `liso unlock` session key is present.

### Streamable HTTP

For clients that don't spawn processes:

```sh
LISO_AGENT_TOKEN=la1.... liso mcp --http --port 8788
```

This serves `http://127.0.0.1:8788/mcp`. It needs a valid token to start.

- Every request needs `Authorization: Bearer <agent token>`.
- The `Host` header must name the loopback address and port (421 otherwise), which blocks DNS
  rebinding. Requests with an `Origin` header are refused (403) unless `--allow-origin` lists it.
- `initialize` returns an `Mcp-Session-Id`, which later requests must send. `DELETE /mcp` ends the
  session.
- Batches are accepted. There's no server-to-client stream (`GET` returns 405), so elicitation is
  stdio only.

Tools, scope, approvals and the audit log are the same as stdio. For a plain REST API on the same
engine, see [`liso serve`](/guide/cli-reference#serve-local-rest-api).

## Tool reference

`liso mcp` exposes **51 tools**. Every tool carries MCP annotations (`readOnlyHint`,
`destructiveHint`, `idempotentHint`, `openWorldHint`).

- **Approval** is the category the [approval mode](#approval-modes) checks. "No" means the tool
  never asks.
- **Needs** lists the profile permissions it requires beyond listing and metadata.

### Status and items

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `status` | Lock state, server, last sync, the profile's scope, permissions, approval mode and token expiry. Agents call it first. | No | | |
| `sync` | Push and pull. | No | | |
| `list_items` | Metadata only: id, title, template, vault, folder, tags, favorite, URLs without query strings. `query` matches non-secret field values and notes only when reads are free (`writes` or `none`). | No | | `query`, `vault`, `folder`, `tag`, `template`, `url`, `favorite`, `trash`, `limit` (max 200), `offset` |
| `get_item` | An item's fields. Values only with `include_secrets`; 2FA fields show the current code. | Read (with `include_secrets`) | `--read` for secrets | `item`, `include_secrets`, `reason` |
| `get_secret` | One field value (default: the password). | Read | `--read` | `item`, `field`, `reason` |
| `get_totp` | Current 2FA code and seconds remaining, never the seed. <Badge type="tip" text="Premium on Liso Cloud" /> | Read | `--read` | `item`, `reason` |
| `list_templates` | Every item type you can create. | No | | `category` |
| `get_template` | Field keys, types and required flags of one template, with an example. | No | | `template` |
| `create_item` | Create an item from any template. Returns the id, not values. (`save_secret` still works as an alias.) | Create | `--write` | `title`, `template`, `vault`, `folder`, `fields`, `custom_fields`, `urls`, `totp`, `tags`, `favorite`, `generate_password`, `reason` |
| `update_item` | Change fields, title, folder, tags, URLs, favorite. Old secrets go to the password history. (`update_secret` still works.) | Write | `--write` | `item`, `title`, `folder`, `add_tags`, `remove_tags`, `fields`, `generate_password`, `reason` |
| `trash_item` | Move to the trash. | Destructive | `--write` | `item`, `reason` |
| `restore_item` | Restore from the trash. | Write | `--write` | `item`, `reason` |
| `delete_item_permanently` | Delete for good, with its history. | Destructive | `--write --delete` | `item`, `reason` |
| `move_item` | Move to another folder or vault in scope. The item gets a new id in a new vault. | Write (Share into a shared vault) | `--write` (+ `--share` into a shared vault) | `item`, `folder`, `vault`, `reason` |
| `list_tags` | Tags used by items in scope with counts. | No | | `vault` |
| `list_item_history` | Previous revisions of an item (metadata and timestamps, never secret values). | No | | `item` |
| `restore_item_version` | Restore an item to a previous revision. | Write | `--write` | `item`, `version`, `reason` |

### Folders and vaults

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `list_folders` | Folders in scope with item counts. | No | | `vault` |
| `create_folder` | Create a folder. | Create | `--write` | `name`, `vault`, `parent`, `reason` |
| `rename_folder` | Rename a folder. | Write | `--write` | `folder`, `name`, `vault`, `reason` |
| `delete_folder` | Delete a folder; its items, files and sub-folders move to the parent. | Destructive | `--write` | `folder`, `vault`, `reason` |
| `list_vaults` | Vaults in scope with your role and item counts. | No | | |

Folder tools aren't available to folder-restricted profiles.

### Files

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `list_files` | Names, sizes, folders. | No | `--files` | `vault`, `folder`, `query`, `limit`, `offset` |
| `get_file` | Text or base64 inline up to 1 MiB, or `save_to` a path inside the profile's `--file-dir` (mode 0600). | Read | `--files --read` | `file`, `vault`, `save_to`, `overwrite`, `reason` |
| `upload_file` | Encrypt and upload from `text` or `content_base64` (1 MiB) or a `path` inside `--file-dir` (50 MiB). | Create | `--files --write` | `path`, `content_base64`, `text`, `name`, `mime`, `vault`, `folder`, `reason` |
| `rename_file` | Rename a file. | Write | `--files --write` | `file`, `name`, `vault`, `reason` |
| `move_file` | Move to another folder of its vault (`null` or `"none"`: the vault root). | Write | `--files --write` | `file`, `folder`, `vault`, `reason` |
| `delete_file` | Delete for good. | Destructive | `--files --write --delete` | `file`, `vault`, `reason` |
| `attach_file` | Attach an existing vault file to an item. | Write | `--files --write` | `item`, `file`, `vault`, `reason` |
| `detach_file` | Detach a file from an item (keeps the file in the vault). | Write | `--files --write` | `item`, `file`, `vault`, `reason` |

`..` and symlinks out of `--file-dir` are refused.

### Sharing and devices

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `list_members` | Members of a shared vault with roles and status. | No | `--share` | `vault` |
| `invite_member` | Invite a Liso ID as viewer, editor or admin (never owner). | Share | `--share --write` | `vault`, `liso_id`, `role`, `reason` |
| `change_role` | Change a member's role. Not for yourself; owners and admins only. | Share | `--share --write` | `vault`, `account_id`, `role`, `reason` |
| `remove_member` | Remove a member and rotate the vault key. | Destructive | `--share --write --delete` | `vault`, `account_id`, `reason` |
| `list_devices` | This account's devices. Approving or revoking devices isn't available to agents. | No | | |

### Health and breach checks

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `health_report` | Weak, reused, old, missing-2FA, insecure-URL and pack audit findings for items in scope. Never values. <Badge type="tip" text="Premium on Liso Cloud" /> | Report | `--read` | `vault`, `reason` |
| `check_breach` | Have I Been Pwned range lookups for up to 20 items. Only 5 hex characters of each SHA-1 leave the machine. <Badge type="tip" text="Premium on Liso Cloud" /> | External | `--read` | `item`, `items`, `reason` |

### Secrets without exposure

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `run_with_secrets` | Run a program (argv list, no shell) with environment variables from `liso://` references. Returns the exit code and stdout/stderr (256 KiB each) with every secret value redacted. | Read (shown as "run a command with") | `--exec --read` | `command`, `env`, `cwd`, `timeout_seconds` (1-600, default 60), `reason` |
| `http_with_secrets` | Make an HTTPS request with <code v-pre>{{liso://...}}</code> placeholders in headers or body. Returns status, headers and body with secret values redacted. | External | `--exec --read` | `method`, `url`, `headers`, `body`, `timeout_seconds` (1-120, default 30), `reason` |
| `inject_secrets` | Render a template containing `liso://` references into a file inside `--file-dir` (mode 0600) without returning secret values to the agent. | Read | `--files --read` | `template`, `output_path`, `overwrite`, `reason` |

`run_with_secrets` never passes or sets `LISO_*` variables, and checks every value against the
hard blocks before the command starts.

`http_with_secrets` adds guards against sending a secret where it shouldn't go:

- `https://` only (`http://` only for `localhost`, `127.0.0.1` and `::1`).
- Private, link-local and internal addresses, cloud metadata endpoints and odd IP spellings are
  blocked, including hostnames that resolve to them.
- If an item has URLs, its secrets are only sent to a matching site (same host, same registrable
  domain, or a domain the packs mark as equivalent). Items without URLs are never sent to
  localhost.
- Redirects aren't followed, headers like `Host` and `Content-Length` can't be overridden, and the
  response is capped at 256 KiB.

### Utilities, SSH, aliases & crypto

| Tool | What it does | Approval | Needs | Key arguments |
| --- | --- | --- | --- | --- |
| `generate_password` | A password, passphrase or PIN (not stored, doesn't read the vault). | No | | `mode`, `length`, `words`, `separator`, `lowercase`, `uppercase`, `digits`, `symbols`, `capitalize` |
| `list_packs` | Loaded content packs: ids, titles, versions, trust, counts. | No | | |
| `check_pack` | Validate a local pack folder with the pack-check rules. | No | | `path`, `strict` |
| `list_ssh_keys` | SSH key items in scope (public keys and fingerprints only, never private keys). | No | | `vault` |
| `sign_data` | Sign a payload using your account or vault signing key. | Read | `--read` | `data`, `encoding`, `reason` |
| `verify_signature` | Verify a Liso signature against a public key or Liso ID. | No | | `data`, `signature`, `public_key` |
| `list_contacts` | Verified contacts and emergency contacts in your vault. | No | | |
| `email_alias_status` | Check configured email alias provider (SimpleLogin, addy.io, Fastmail). | No | | |
| `create_email_alias` | Create a new masked email alias via your configured alias provider. | External | `--write` | `note`, `website`, `reason` |
| `encrypt_text` | Encrypt text using the Liso Encryption Tool (passphrase or recipient key). | No | | `text`, `passphrase`, `recipient` |
| `decrypt_text` | Decrypt text produced by the Liso Encryption Tool. | No | | `ciphertext`, `passphrase` |

### Liso Cloud Free

On Liso Cloud Free, `get_totp`, 2FA codes in `get_secret` and `get_item`, `totp` references in
`run_with_secrets` and `http_with_secrets`, `health_report` and `check_breach` return the error
code `premium_required` (HTTP 402 from `liso serve`). `get_item` then shows a 2FA field as
`value_hidden`. Breach checks refuse before anything is sent. Device-only and self-hosted accounts
are never limited. See [pricing](https://lisovault.com/pricing).

## Hard blocks

Whatever the profile or approval mode, `liso mcp` never returns the recovery phrase, the master
password, the account keyset, the account master key, vault keys, session keys or agent tokens.

- Tool arguments that name them (`recovery phrase`, `master password`, `keyset`, `vault key`,
  `agent token`, ...) are refused before anything is looked up.
- Reading tools ask for approval first (when the mode asks) and check afterwards, so an agent can't
  probe which item holds a blocked value.
- Field labels and titles that name Liso's own secrets ("Recovery phrase (backup)", "My Liso master
  password") are blocked.
- The recovery phrase is detected anywhere in an item, even reformatted: different case, accents,
  punctuation or numbering between words, words run together or cut to four letters, split across
  fields, or encoded as hex or base64. Fewer than 12 words of the phrase can't be recognised.
- Returned values are tried against your master password, and text encodings of every key in
  memory are searched for.
- Every result is scanned for key material, session keys and agent tokens before it's sent.
  `list_items` replaces a title or tag that carries the phrase with `[hidden by Liso]`.

## Audit log

`audit.jsonl` in the config directory is an append-only log of MCP activity: server start and stop,
client name and version, and for every call the tool, profile, item and vault ids, field names, the
approver and the outcome (`ok`, `denied`, `blocked`, `error`). It never contains secret values.
Calls that the approval mode let through are logged too, with the mode as the approver.

Each line carries a sequence number and the previous line's hash, so editing, removing or
reordering lines is detected. A separate tail anchor, authenticated with a key only you can read,
also catches lines cut off the end or the whole log being replaced by an older copy.

```sh
liso mcp audit verify      # exits 1 when the log is broken
liso mcp audit tail 50     # last 50 entries (default 20)
liso --json mcp audit tail # the same, as a JSON array
```

Several `liso mcp` processes can share the log safely.

## Troubleshooting

- **Every tool returns "locked"**: the server has no valid agent token. A `liso unlock` session key
  isn't enough. Create a token with `liso mcp token create --profile <name>` and pass it as
  `LISO_AGENT_TOKEN`, or rerun `liso mcp connect --client <name>` and restart the client.
- **"the agent token was revoked" or "expired"**: `liso lock`, `liso mcp token revoke` or
  `liso mcp profile remove` ended it, or its lifetime ran out. Create a new one.
- **"the profile was changed or removed"**: editing a profile ends its tokens. Create a new token.
- **Every request is denied without a prompt**: no approver is available. Link the desktop app
  (`liso mcp link-app`, then **Link** on the **AI Agents** page) and keep it open and unlocked, or
  run where a system dialog can appear. `liso mcp doctor` shows which approvers it found.
- **The sandboxed Mac app stopped showing requests after a restart**: it forgets access to the CLI
  folder when it quits. Choose the folder again on the AI Agents page.
- **`--approve-for` is refused**: the profile needs `--approve-for-max`, and `--approve-for` can't
  be longer than it.
- **HTTP transport returns 421 or 403**: use the exact loopback host and port in the URL, and add
  your web origin with `--allow-origin` if the client sends one.

## Related

- [CLI and AI agents](/guide/cli-and-mcp)
- [CLI reference](/guide/cli-reference)
- [SSH agent](/guide/ssh-agent)
- [Security and crypto](/guide/security-and-crypto)
