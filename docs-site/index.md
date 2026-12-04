---
layout: home
title: "Liso v2 Documentation — Zero-Knowledge Password Manager & MCP Vault"
description: "Official documentation for Liso v2: post-quantum libsodium cryptography, zero-telemetry password & encrypted file vault, CLI & 36-tool MCP server, Content Packs, and self-hosting."

hero:
  name: Liso v2
  text: Zero-knowledge secrets for humans and AI agents
  tagline: Open-source password manager, libsodium-encrypted vault, developer CLI, MCP secret proxy, and self-hostable sync server.
  actions:
    - theme: brand
      text: Get Started
      link: /guide/getting-started
    - theme: alt
      text: Security Spec
      link: /guide/security-and-crypto
    - theme: alt
      text: Self-Host
      link: /guide/self-hosting

features:
  - title: Auditable Post-Quantum Cryptography
    details: XChaCha20-Poly1305-IETF, Argon2id, X-Wing (X25519 + ML-KEM-768), and hybrid Ed25519 + ML-DSA-65 verified by shared cross-language test vectors in Dart and TypeScript.
  - title: Zero Telemetry by Default
    details: No analytics, crash reporters, ad SDKs, or third-party trackers in any client. Your vault metadata and contents stay yours.
  - title: Zero-Exposure CLI & MCP Proxy
    details: Inject secrets into commands with liso run, authenticate Git over liso ssh-agent, or let AI agents call tools via liso mcp without ever seeing raw secret values.
  - title: Self-Host Anywhere
    details: Run the AGPL-3.0 sync server on Cloudflare Workers (Free plan), Docker Compose with Caddy HTTPS, or Kubernetes via Helm.
  - title: Open Content Packs
    details: Community-maintained templates, password generators, importers, domain rules, and vault blueprints validated with pack-check.
  - title: Seamless Migration
    details: Import vaults from 1Password, Bitwarden, KeePass, Google Authenticator, and FIDO Credential Exchange Format (CXF) locally on your device.
---
