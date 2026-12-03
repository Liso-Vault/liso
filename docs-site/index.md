---
layout: home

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
  - title: Auditable libsodium Cryptography
    details: XChaCha20-Poly1305-IETF, Argon2id, Ed25519, and X25519 sealed boxes verified by shared cross-language test vectors in Dart and TypeScript.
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
