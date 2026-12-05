---
layout: home
title: "Liso Documentation: Zero-Knowledge Password Manager, CLI and MCP Vault"
description: "Official Liso docs: set up your post-quantum encrypted vault, autofill everywhere, share safely, automate with the CLI and MCP server, and self-host the sync server."

hero:
  name: Liso Docs
  text: Your secrets, encrypted on your device. Everywhere you work.
  tagline: Guides for the Liso password manager and encrypted file vault, the browser extension, the liso CLI and MCP server for AI agents, and the open-source sync server.
  image:
    src: /img/hero.webp
    alt: A glass vault surrounded by floating cards for keys, files, passkeys and a terminal.
  actions:
    - theme: brand
      text: Get Liso
      link: https://lisovault.com/download
    - theme: alt
      text: Get started
      link: /guide/getting-started
    - theme: alt
      text: How the encryption works
      link: /guide/security-and-crypto
    - theme: alt
      text: CLI and MCP
      link: /guide/cli-and-mcp

features:
  - icon:
      src: /img/vault.webp
      alt: ""
      width: 64
      height: 64
    title: Vault, 2FA and files
    details: Logins, cards, notes, identities, 2FA codes and encrypted files in one end-to-end encrypted vault, with custom templates.
    link: /guide/vault-and-items
    linkText: Explore the vault
  - icon:
      src: /img/devices.webp
      alt: ""
      width: 64
      height: 64
    title: Every device and browser
    details: iOS, Android, macOS, Windows, Linux, the web app, a Chrome and Firefox extension, and a desktop quick panel.
    link: /guide/autofill-and-passkeys
    linkText: Set up autofill
  - icon:
      src: /img/sharing.webp
      alt: ""
      width: 64
      height: 64
    title: Share and plan ahead
    details: Shared vaults verified with Safety Numbers, plus emergency access for the people you trust.
    link: /guide/sharing
    linkText: Share a vault
  - icon:
      src: /img/developers.webp
      alt: ""
      width: 64
      height: 64
    title: Secrets for developers and AI agents
    details: Inject secrets with liso run, sign Git with liso ssh-agent, and give agents tools through liso mcp without exposing values.
    link: /guide/mcp-server
    linkText: Connect an agent
  - icon:
      src: /img/security.webp
      alt: ""
      width: 64
      height: 64
    title: Post-quantum by default
    details: X-Wing (X25519 + ML-KEM-768), Ed25519 + ML-DSA-65 and XChaCha20-Poly1305, checked by shared test vectors in Dart and TypeScript.
    link: /guide/security-and-crypto
    linkText: Read the design
  - icon:
      src: /img/selfhost.webp
      alt: ""
      width: 64
      height: 64
    title: Open source, self-hostable
    details: Run the AGPL sync server on Cloudflare's free plan, Docker Compose or Kubernetes, with every feature included.
    link: /guide/self-hosting
    linkText: Self-host Liso
---

<HomePaths />

## How Liso protects your data

Liso encrypts every item and file on your device before it syncs. Liso Cloud, or your own server,
only ever stores ciphertext and public keys. Nobody at Liso can read your vault, and nobody can
reset it for you, which is why your [recovery phrase](/guide/recovery) matters.

<ZeroKnowledgeDiagram />

- **No email or username needed.** Your account is a key pair, not a profile.
- **No telemetry.** No analytics, crash reporting, ads or attribution SDKs in any Liso app.
- **Open source.** Apps, extension, CLI and sync server are on
  [GitHub](https://github.com/Liso-Vault/liso), with a public [crypto specification](https://github.com/Liso-Vault/liso/blob/main/packages/crypto-spec/SPEC.md).

## Two minutes with the CLI

::: code-group

```sh [Install (macOS, Linux)]
curl -fsSLO https://raw.githubusercontent.com/Liso-Vault/liso/main/dart/cli/install/install.sh
less install.sh        # read it first
bash install.sh
```

```sh [Inject a secret]
# The command gets PGPASSWORD; your shell history and logs never do.
liso run --env PGPASSWORD=liso://Personal/Prod%20DB/password -- psql -h db.internal app
```

```sh [Connect an AI agent]
# Adds a scoped, approval-gated Liso MCP server to Claude Code.
liso mcp setup --client claude-code --create-token --profile agent --approval first-use --write
```

:::

Read the [CLI overview](/guide/cli-and-mcp), then the [MCP server guide](/guide/mcp-server).

## Docs for AI assistants

Every page is also published as Markdown. Point your assistant at
[`llms.txt`](https://docs.lisovault.com/llms.txt) for the index, or
[`llms-full.txt`](https://docs.lisovault.com/llms-full.txt) for every page in one file. Add `.md`
to any page URL to get its source, for example
[`/guide/getting-started.md`](https://docs.lisovault.com/guide/getting-started.md).

## Need help?

- Search these docs with <kbd>/</kbd> or <kbd>Ctrl</kbd> <kbd>K</kbd>.
- Check [Troubleshooting](/guide/troubleshooting) and the [FAQ](/guide/faq).
- Email [hello@lisovault.com](mailto:hello@lisovault.com). Report security issues to
  [security@lisovault.com](mailto:security@lisovault.com).
