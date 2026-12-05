---
title: "SSH Agent"
description: "Keep Ed25519 SSH keys in your Liso vault and serve them to ssh and Git with liso ssh-agent, including SSH_AUTH_SOCK setup and Git commit signing."
---

# SSH Agent

`liso ssh-agent` is an OpenSSH-compatible SSH agent that serves the Ed25519 keys stored in your
Liso vault. `ssh`, `git`, `scp` and anything else that talks to `SSH_AUTH_SOCK` can use them, and
the private keys never sit unencrypted in `~/.ssh`.

| | macOS | Linux | Windows |
| --- | --- | --- | --- |
| `liso ssh-agent` | Yes | Yes | No |

The agent needs Unix domain sockets. On Windows the command exits with an error.

## What it supports

- **Ed25519 keys only** (`ssh-ed25519`). RSA and ECDSA keys stay in the vault but aren't served.
- **Unencrypted keys.** A passphrase-protected OpenSSH key is skipped. Liso already encrypts the
  key in your vault.
- **Listing keys and signing.** `ssh-add -l` and `ssh-add -L` work. Adding, removing or locking
  keys through `ssh-add` is not supported: manage keys in Liso instead.

## Store an SSH key in Liso

1. In the Liso app, create a new item from the **SSH Key** template (or **SSH Deploy Key** from the
   Developer Kit pack).
2. In the **SSH Key** field, choose one:
   - **Generate Ed25519 Key** to make a new key pair, or
   - **Import OpenSSH PEM** and paste an existing unencrypted private key (the whole OpenSSH key
     file, including its `BEGIN` and `END` lines).
3. Liso fills in **Public key** and **Fingerprint**. Save the item.
4. Add the public key where you sign in: a server's `~/.ssh/authorized_keys`, or your GitHub or
   GitLab SSH keys.

The item's title becomes the key's comment, which is what `ssh-add -l` shows.

You can read the public key from the CLI too:

```sh
liso --raw get field "GitHub SSH" public_key
```

::: tip Importing from another password manager
SSH keys imported from other password managers are kept. Only unencrypted Ed25519 keys are served
by the agent. If your old key is RSA or has a passphrase, generate a new Ed25519 key in Liso and add
its public key to your servers.
:::

## Run the agent

The agent reads keys from the vault, so unlock first:

```sh
export LISO_SESSION="$(liso unlock --raw)"
liso ssh-agent
```

It prints the line to set `SSH_AUTH_SOCK`, reports how many keys it serves, and keeps running until
you press **Ctrl+C** (or send it `SIGTERM`):

```text
SSH_AUTH_SOCK=/home/you/.config/liso/run/ssh-agent.sock; export SSH_AUTH_SOCK;
liso ssh-agent: serving 2 Ed25519 key(s) on /home/you/.config/liso/run/ssh-agent.sock. Ctrl+C stops it.
```

| Flag | What it does |
| --- | --- |
| `-s`, `--socket <path>` | Socket path (default `<config dir>/run/ssh-agent.sock`). |
| `--vault <vault>` | Only serve keys from this vault (id or name). |

Global `--json` prints `{"socket", "keys", "env": {"SSH_AUTH_SOCK"}}` instead, and `--raw` prints
only the socket path.

- The socket is created with mode 0600, so only your user can connect.
- If the default path is too long for a Unix socket, the agent uses
  `<temp dir>/liso-ssh-agent-<pid>.sock` instead. Pass `--socket` for a stable path.
- A stale socket at the same path is replaced. Any other file there is left alone and the agent
  exits with an error.
- When the agent stops, it wipes the keys from memory and removes the socket.

### Which keys it serves

At start, the agent loads every Ed25519 key it can parse from items that aren't in the trash:

- every **SSH Key** field, in any template;
- `private_key` or `ssh_key` fields that hold an OpenSSH private key;
- in the SSH Key and SSH Deploy Key templates, those fields may also hold a raw 32- or 64-byte
  Ed25519 key in hex or base64.

The same key stored in two items is served once. With Travel Mode on, keys in hidden vaults are
not served.

::: info Keys are loaded once
The agent reads the vault only when it starts. After you add, change or delete an SSH key, stop the
agent and start it again.
:::

## Point SSH at the agent

Choose a fixed socket path so your shell and SSH config can find it. The examples use
`~/.ssh/liso-agent.sock`.

### Run it in the background

::: code-group

```sh [bash & zsh]
liso ssh-agent --socket ~/.ssh/liso-agent.sock > /dev/null &
export SSH_AUTH_SOCK=~/.ssh/liso-agent.sock
```

```fish [fish]
liso ssh-agent --socket ~/.ssh/liso-agent.sock > /dev/null &
set -gx SSH_AUTH_SOCK ~/.ssh/liso-agent.sock
```

:::

Check that it works:

```sh
ssh-add -l
ssh -T git@github.com
```

Stop it with `kill %1` (or `kill <pid>`) in the same shell, or Ctrl+C if it runs in the foreground.

### Every new shell

To use the Liso agent in every new terminal, add the export to your shell's startup file. Start the
agent itself after `liso unlock`, since it needs a session.

::: code-group

```sh [zsh (~/.zshrc)]
export SSH_AUTH_SOCK=~/.ssh/liso-agent.sock
```

```sh [bash (~/.bashrc)]
export SSH_AUTH_SOCK=~/.ssh/liso-agent.sock
```

```fish [fish (~/.config/fish/config.fish)]
set -gx SSH_AUTH_SOCK ~/.ssh/liso-agent.sock
```

:::

### Only for some hosts

To keep your system agent for everything else, leave `SSH_AUTH_SOCK` alone and name the Liso socket
per host in `~/.ssh/config`:

```text
Host github.com
  IdentityAgent ~/.ssh/liso-agent.sock
```

### macOS notes

macOS starts its own agent and sets `SSH_AUTH_SOCK` for every app. Exporting `SSH_AUTH_SOCK` in your
shell overrides it for that shell and the programs it starts. GUI apps (like a Git client) keep
using the system agent; use `IdentityAgent` in `~/.ssh/config` for them.

The default socket path on macOS is under `~/Library/Application Support/liso/run/`, which contains
a space. Quote it in config files, or use `--socket` with a path without spaces.

## Sign Git commits with SSH

Git can sign commits and tags with an SSH key held by an agent.

1. Start `liso ssh-agent` and point `SSH_AUTH_SOCK` at it (above).
2. Save the key's public half and tell Git to sign with SSH:

   ```sh
   liso --raw get field "GitHub SSH" public_key > ~/.ssh/liso_signing.pub
   git config --global gpg.format ssh
   git config --global user.signingkey ~/.ssh/liso_signing.pub
   git config --global commit.gpgsign true
   ```

3. Add the same public key to GitHub or GitLab as a **signing key**, so commits show as verified.

Git hands the public key to `ssh-keygen`, which asks the agent to sign. To verify signatures
locally, list trusted keys in a file and set `gpg.ssh.allowedSignersFile`:

```sh
echo "you@example.com $(cat ~/.ssh/liso_signing.pub)" >> ~/.ssh/allowed_signers
git config --global gpg.ssh.allowedSignersFile ~/.ssh/allowed_signers
git log --show-signature -1
```

::: info `liso sign` is something else
`liso sign` signs text with your Liso account's post-quantum identity keys, not an SSH key. See the
[CLI reference](/guide/cli-reference#sign-and-verify).
:::

## Approvals and security

`liso ssh-agent` does **not** ask before each signature. While it runs, any process under your
user account that can open the socket can ask it to sign with any key it serves, just like
OpenSSH's own `ssh-agent`.

- **The private keys stay in memory.** They are never written to disk, and they are wiped when the
  agent stops.
- **Stop the agent to remove the keys.** The agent loads keys once at start. `liso lock` or an
  expired session stops new `liso` commands, but not a running agent: stop it with Ctrl+C or
  `kill`.
- **Limit what it serves.** Use `--vault` to serve only the keys in one vault, and keep keys you
  don't need day to day in another vault.
- **Don't forward it to hosts you don't trust.** With `ssh -A` (agent forwarding), the remote host
  can ask your agent to sign while you're connected.

`liso ssh-agent` runs on your own session, not on an agent token, and the
[MCP server](/guide/mcp-server) has no SSH agent tools.

## Troubleshooting

- **"vault is locked: run `liso unlock` and set LISO_SESSION"**: start the agent from a shell with
  a valid session.
- **"serving 0 Ed25519 key(s)"**: no usable key was found. Check that the key is Ed25519, has no
  passphrase, isn't in the trash, is in the vault you passed with `--vault`, and isn't hidden by
  Travel Mode.
- **`ssh-add -l` says "Could not open a connection to your authentication agent"**:
  `SSH_AUTH_SOCK` doesn't point at the running agent's socket. Compare it with the path the agent
  printed, and check the agent is still running.
- **"Could not parse an unencrypted OpenSSH Ed25519 private key"** when importing in the app: the
  key is RSA or ECDSA, or protected with a passphrase. Generate a new Ed25519 key in Liso instead.
- **"could not bind ssh-agent socket"** or **"socket path already exists and is not a socket"**:
  pick another `--socket` path, or remove the file that's in the way.
- **"liso ssh-agent is only supported on POSIX systems with Unix domain sockets"**: you ran it on
  Windows. Run it on macOS or Linux.
- **A new key isn't offered**: the agent loads keys only at start. Restart it.

## Related

- [CLI and AI agents](/guide/cli-and-mcp)
- [CLI reference](/guide/cli-reference)
- [Vault and items](/guide/vault-and-items)
- [Content packs](/guide/content-packs)
- [Migration](/guide/migration)
