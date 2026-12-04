---
title: "Getting Started"
description: "Set up Liso v2 on mobile, desktop, web, or browser extension with zero-email 24-word BIP-39 accounts, offline or self-hosted sync, and post-quantum QR device pairing."
---

# Getting Started

Liso v2 is a cross-platform, zero-knowledge password manager and encrypted vault for mobile,
desktop, browser extensions, and developer terminals.

## Choose How You Sync

- **Offline-first local vault**: Use Liso completely offline with encrypted local storage and
  encrypted export files.
- **Self-hosted sync server**: Run `server/sync` on Cloudflare Workers, Docker Compose, or
  Kubernetes. See the [Self-Hosting guide](/guide/self-hosting).

## Create Your Account

1. Launch the Liso app (iOS, Android, macOS, Windows, Linux, or Web) or install the browser
   extension.
2. Choose **Create Vault**.
3. Save your **24-word BIP-39 Recovery Phrase** (12-word phrases are also accepted on recovery)
   and optional Emergency Kit in a safe offline location.
4. Set a strong **Master Password** (stretched with Argon2id on-device).
5. Optionally enable **Biometrics**, a **PIN**, or a **Passkey (PRF)** for fast local unlock.
   Device-local unlock slots never leave your device.

## Pair Additional Devices

Liso supports end-to-end encrypted device pairing over QR codes and short verification codes:

- Each device generates its own hybrid Ed25519 + ML-DSA-65 key pair and registers with the sync server.
- Shared vaults and account keysets are transferred using X-Wing (X25519 + ML-KEM-768) post-quantum
  sealed boxes and verified with **Safety Numbers** so neither the sync server nor any network
  intermediary can inspect them.

## Next Steps

- Review the [Security & Cryptography](/guide/security-and-crypto) architecture.
- Set up the [CLI, SSH Agent & MCP](/guide/cli-and-mcp) for terminal and AI agent workflows.
- Bring your existing logins via the [Migration Guide](/guide/migration).
