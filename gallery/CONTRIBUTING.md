# Contributing to the Liso Pack Gallery

The Liso Pack Gallery (`gallery/packs.json`) is the curated index of Content Packs shown in the
Liso app's Pack Directory. Content Packs are **data only** (JSON, UTF-8 text, and sanitized SVG)
and never execute code.

## Trust Tiers

Every gallery entry declares a `trustTier` (or legacy `trust` alias):

| Tier | Who maintains it | Domain-equivalence behavior |
| --- | --- | --- |
| `first-party` | Liso maintainers (shipped in `packs/` and bundled with the app) | Equivalences drive autofill directly; may use `dev.liso.*` / `liso.*` namespaces. |
| `reviewed` | Community authors whose pinned commit passed maintainer security review | Equivalences drive autofill after human review of every domain rule. |
| `community` | Community packs listed for discovery or installed directly by URL | Equivalences are **suggestions only** and never auto-trigger autofill until the user confirms each rule per item. |

## Manifest Requirements

Every submitted pack must conform to the [Liso Content Pack Format](../packages/pack-formats/FORMAT.md):

1. **`plugin.json`** (Agent Plugins 1.0 envelope) at the pack root:
   - `name` (lowercase letters, digits, dots, dashes), `version` (semver), `description`, `author`, `license`.
   - `extensions["dev.liso"]` pointing to `dev.liso/pack.json` and specifying `minAppVersion`.
2. **`dev.liso/pack.json`** pack manifest:
   - `"format": "liso.pack"` and `"version": 1`.
   - Reverse-domain `id` (e.g. `com.example.my-pack`). The `dev.liso.*` and `liso.*` prefixes are reserved for `first-party` packs.
   - `title`, `summary`, `icon` (built-in icon name or `looks/icons/<file>.svg`), and `kinds` whose counts match the files under `dev.liso/` exactly.
3. **Limits and safety checks**:
   - At most **400 files**, **10 MB** total, and **2 MB** per file.
   - No symlinks, no path traversal (`..`), no backslashes, and no case-only duplicate filenames.
   - Zero embedded secrets (API keys, tokens, private keys, seed phrases, or high-entropy literals).
   - SVGs under `dev.liso/looks/icons/` must pass the strict SVG allowlist (no scripts, `foreignObject`, event handlers, external references, or inline `<style>`).
   - Password-change URLs must use `https://` and share the item's registrable domain (eTLD+1).
   - Form hints may only `select` or `label` fields; they never redirect where values are submitted.
   - Agent skills inside packs are never injected into `liso mcp` tool descriptions.

## Submission Process

1. **Build and validate locally**:
   Start from [`examples/hello-pack`](../examples/hello-pack) and run the validator in strict mode:
   ```sh
   npx @liso/pack-check --strict ./my-pack
   ```
   You can also add the [Liso pack-check GitHub Action](../.github/actions/pack-check/action.yml) to your repository CI.
2. **Pin a commit**:
   Every non-first-party entry in `gallery/packs.json` must pin an exact 40-character Git `commit` SHA in `source.commit` (never a moving branch name or mutable tag).
3. **Add your entry to `gallery/packs.json`**:
   Ensure your entry conforms to [`gallery/gallery.schema.json`](./gallery.schema.json) and includes:
   - `id`, `plugin`, `version`, `title`, `summary`, `icon`, `kinds`, `license`
   - `trustTier` (`"reviewed"` or `"community"`)
   - `author`, `categories`, `repository` (or `source.repository`), and `source` (`repository`, `path`, `commit`)
   - Optional `bundleUrl`, `sha256`, and `signature` (populated during gallery release signing)
4. **Open a pull request**:
   - One pack per pull request.
   - Updates to an existing pack must be submitted as a new pull request updating `version`, `source.commit`, and any changed metadata.
   - Maintainers run `npx @liso/pack-check --strict --trust reviewed` (for `reviewed` submissions) or `--trust third-party` (for `community` submissions).

## Ed25519 Signature Verification Process

To prevent supply-chain tampering between a reviewed commit and what users install:

1. **Deterministic bundle hashing**:
   When a gallery release is cut, the release pipeline fetches each entry at its pinned `source.commit`, validates it with `@liso/pack-check --strict`, computes the lowercase hex **SHA-256** digest of every file and of the canonical pack bundle (`sha256`), and writes `manifest.json`.
2. **Offline Ed25519 signing**:
   The gallery `manifest.json` (and per-pack digests) is signed with an **offline Ed25519** signing key controlled by the Liso maintainers. Private key material is never stored in CI or online repositories.
3. **Client verification**:
   The Liso app pins the gallery's Ed25519 public key. When downloading a signed gallery pack, the client verifies the Ed25519 signature and every file's SHA-256 hash before loading the pack. Any mismatch causes the pack to be rejected.
4. **Key rotation**:
   Public key rotation is announced in release notes and ships with overlapping verification windows before retiring an old key.

## Domain-Equivalence Review Policy

Domain equivalences (rules stating that two registrable domains share credentials, such as `example.com` and `example-auth.com`) are **phishing-sensitive**: a malicious rule pairing `bank.com` with `attacker.example` would cause autofill to leak bank credentials onto `attacker.example`.

Therefore, Liso enforces a strict two-tier policy:

- **First-party & Reviewed packs (`first-party`, `reviewed`)**:
  - Every domain equivalence and native app association in `dev.liso/domains/` must be backed by verifiable public ownership (e.g., official documentation, shared TLS/DNS/company ownership, or well-known regional variants).
  - Reviewers manually inspect every added or modified domain entry in the diff.
  - Submissions attempting to map protected high-value domains without clear proof of shared ownership are rejected.
- **Community & Direct-URL packs (`community`, third-party URLs)**:
  - Domain equivalences are loaded in **suggestions-only** mode (`domain.suggestion-only`).
  - They **never** automatically trigger autofill. The client displays an explicit warning before installing and requires the user to confirm each suggested domain rule per item before it can be used for autofill.
  - Protected domains (high-value sites and domains already covered by `dev.liso.core-domains`) are rejected by the validator (`domain.hijack`).
