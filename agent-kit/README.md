# Liso Agent Kit

Skills and MCP plugin configuration for AI coding agents (Claude Code, Cursor, Codex, and other MCP-compatible tools). Licensed under Apache-2.0.

## Contents

- `mcp.json` — standard stdio MCP server definition (`liso mcp`).
- `plugin.json` & `.claude-plugin/` — plugin manifest for agent marketplaces.
- `skills/` — six focused skills for working with Liso:
  - `liso-overview` — architecture, sync modes, and security model.
  - `liso-cli` — using the `liso` CLI, `liso run`, `liso mcp`, and approvals.
  - `liso-crypto` — vault cryptography (`packages/crypto-spec/SPEC.md`).
  - `liso-selfhost` — deploying `server/sync` on Cloudflare Workers, Docker Compose, or Helm.
  - `liso-pack` — authoring and validating declarative content packs.
  - `liso-contribute` — building, testing, and contributing to Liso.

## Quick setup

1. Install the `liso` CLI (`brew install liso-vault/tap/liso` or `npm install -g @liso-vault/cli`).
2. Run `liso mcp connect` to create a scoped profile, token, and client config automatically.
3. See [docs.lisovault.com/guide/mcp-server](https://docs.lisovault.com/guide/mcp-server) and [dart/cli/README.md](../dart/cli/README.md) for the full 51-tool reference and approval options.
