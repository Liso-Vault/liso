import fs from "node:fs";
import path from "node:path";
import { defineConfig } from "vitepress";

const DOCS_URL = "https://docs.lisovault.com";
const SITE_URL = "https://lisovault.com";
const DEFAULT_OG_IMAGE = `${DOCS_URL}/og/home.png`;
const PUBLIC_OG_DIR = path.resolve(import.meta.dirname, "../public/og");

function resolveOgImage(relativePath) {
  if (!relativePath || relativePath === "index.md") return DEFAULT_OG_IMAGE;
  const slug = path.basename(relativePath, ".md");
  const candidate = path.join(PUBLIC_OG_DIR, `${slug}.png`);
  if (fs.existsSync(candidate)) {
    return `${DOCS_URL}/og/${slug}.png`;
  }
  return DEFAULT_OG_IMAGE;
}

function pageUrlPath(relativePath) {
  if (!relativePath || relativePath === "index.md") return "/";
  return `/${relativePath.replace(/(?:\/index)?\.md$/, "")}`;
}

function mdMirrorPath(relativePath) {
  if (!relativePath || relativePath === "index.md") return "/index.md";
  return `/${relativePath}`;
}

function stripFrontmatter(raw) {
  if (!raw.startsWith("---\n")) return raw.trim();
  const end = raw.indexOf("\n---\n", 4);
  if (end === -1) return raw.trim();
  return raw.slice(end + 5).trim();
}

function parseFrontmatter(raw) {
  const out = {};
  if (!raw.startsWith("---\n")) return out;
  const end = raw.indexOf("\n---\n", 4);
  if (end === -1) return out;
  const block = raw.slice(4, end);
  for (const line of block.split("\n")) {
    const idx = line.indexOf(":");
    if (idx <= 0) continue;
    const key = line.slice(0, idx).trim();
    const val = line
      .slice(idx + 1)
      .trim()
      .replace(/^["']|["']$/g, "");
    if (key && val) out[key] = val;
  }
  return out;
}

// Plain-text stand-ins for the Vue components used in pages, so the .md mirrors and llms files
// stay readable for people and AI assistants.
const COMPONENT_TEXT = {
  HomePaths: "",
  ZeroKnowledgeDiagram:
    "> **Diagram: how Liso syncs.** Your device encrypts every item and file before it leaves (XChaCha20-Poly1305). The sync server, Liso Cloud or self-hosted, stores only ciphertext and public keys and cannot read or reset your vault. Your other devices download the ciphertext and decrypt it locally.",
  KeyHierarchyDiagram:
    "> **Diagram: key hierarchy.** The master password (Argon2id), the recovery phrase (BIP-39 + HKDF) and device-only factors (biometrics, PIN, passkey PRF) each wrap the same random Account Master Key (AMK) in their own unlock slot. The AMK wraps the account keyset (Ed25519 + ML-DSA-65 identity keys, X-Wing sharing key) and the personal vault key, and derives the Encryption Tool key. Shared vault keys arrive as signed SealPQ grants to the X-Wing key. Each vault key derives record and file keys with HKDF-SHA256.",
  PairingDiagram:
    "> **Diagram: QR device pairing.** The new device makes a fresh X-Wing key and shows a QR code carrying its hash. On the signed-in device you enter the master password and scan the code; it checks the hash, device name and location, then shows a 6-digit code you type into the new device (3 tries, 2-minute window). The signed-in device then seals your account key to the new device's X-Wing key with SealPQ. The server only relays the exchange.",
  SelfHostDiagram:
    "> **Diagram: self-hosting.** Liso apps, the browser extension and the `liso` CLI connect over HTTPS and WebSockets to one sync server you run (`server/sync`, AGPL-3.0), which stores only ciphertext: on Cloudflare Workers (D1, Durable Objects, optional R2 for files), with Docker Compose (workerd, SQLite in `/data`, optional Caddy HTTPS), or on Kubernetes with Helm (persistent volume, probes, Ingress TLS).",
  McpFlowDiagram:
    "> **Diagram: how `liso mcp` keeps secrets from AI agents.** The agent calls a tool and names secrets by `liso://` reference. `liso mcp` checks the profile's scope and policy, asks you to approve, writes the audit log, injects the secret values in memory into the command or HTTP request, and returns the output with every secret value replaced by `[redacted]`.",
};

function componentsToText(body) {
  return body
    .replace(/^<([A-Z][A-Za-z]+)\s*\/>\s*$/gm, (_m, name) => COMPONENT_TEXT[name] ?? "")
    .replace(/<Badge\s+type="[a-z]+"\s+text="([^"]+)"\s*\/>/g, "($1)")
    .replace(/^<img class="page-art"[^>]*>\s*$/gm, "")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
}

function homeHeroMarkdown(fm, body) {
  return `# Liso Documentation

> ${fm.description || "Official Liso docs."}

Liso is an open-source, end-to-end encrypted, post-quantum password manager and encrypted file vault, with a browser extension, a desktop quick panel, the \`liso\` CLI and MCP server for AI agents, and a self-hostable sync server.

- **Website:** ${SITE_URL}/
- **Web app:** https://app.lisovault.com/
- **Source code:** https://github.com/Liso-Vault/liso
- **Main site AI index:** ${SITE_URL}/llms.txt

${componentsToText(body)}`;
}

/** Sidebar order and group names, used to order llms.txt and llms-full.txt. */
function sidebarIndex(themeConfig) {
  const order = new Map();
  const groups = themeConfig?.sidebar?.["/guide/"] ?? [];
  let i = 0;
  for (const g of groups) {
    for (const item of g.items ?? []) {
      order.set(`${item.link.replace(/^\//, "")}.md`, { pos: i++, group: g.text });
    }
  }
  return order;
}

export default defineConfig({
  title: "Liso Docs",
  description:
    "Official Liso docs: open-source, post-quantum, zero-knowledge password manager and encrypted file vault, CLI and MCP server for AI agents, and a self-hostable sync server.",
  lang: "en-US",
  cleanUrls: true,
  srcExclude: ["art-src/**", "**/README.md"],
  lastUpdated: true,
  sitemap: {
    hostname: DOCS_URL,
  },
  head: [
    ["meta", { name: "theme-color", media: "(prefers-color-scheme: light)", content: "#ffffff" }],
    ["meta", { name: "theme-color", media: "(prefers-color-scheme: dark)", content: "#141414" }],
    ["meta", { name: "msvalidate.01", content: "2F1196B2ABBBDBB8E619D9FB28A64F3A" }],
    ["meta", { property: "og:site_name", content: "Liso Docs" }],
    ["meta", { property: "og:locale", content: "en_US" }],
    ["meta", { name: "twitter:card", content: "summary_large_image" }],
    ["link", { rel: "icon", type: "image/png", sizes: "64x64", href: "/favicon.png" }],
    ["link", { rel: "apple-touch-icon", sizes: "180x180", href: "/apple-touch-icon.png" }],
  ],
  transformHead({ pageData, siteData }) {
    const rel = pageData.relativePath || "index.md";
    const urlPath = pageUrlPath(rel);
    const canonical = `${DOCS_URL}${urlPath}`;
    const mdUrl = `${DOCS_URL}${mdMirrorPath(rel)}`;
    const isHome = rel === "index.md";
    const ogImage = resolveOgImage(rel);

    const rawTitle = pageData.frontmatter?.title || pageData.title || siteData.title;
    const title = isHome ? rawTitle : `${rawTitle} | Liso Docs`;
    const description =
      pageData.frontmatter?.description || pageData.description || siteData.description;

    const breadcrumbs = [
      { "@type": "ListItem", position: 1, name: "Liso", item: `${SITE_URL}/` },
      { "@type": "ListItem", position: 2, name: "Docs", item: `${DOCS_URL}/` },
    ];
    if (!isHome) {
      breadcrumbs.push({
        "@type": "ListItem",
        position: 3,
        name: rawTitle,
        item: canonical,
      });
    }

    const graph = [
      {
        "@type": "Organization",
        "@id": `${SITE_URL}/#organization`,
        name: "Stackwares",
        url: `${SITE_URL}/`,
        sameAs: ["https://github.com/Liso-Vault/liso", "https://github.com/Liso-Vault", "https://www.youtube.com/@lisovault"],
      },
      {
        "@type": "WebSite",
        "@id": `${DOCS_URL}/#website`,
        name: "Liso Documentation",
        url: `${DOCS_URL}/`,
        inLanguage: "en-US",
        publisher: { "@id": `${SITE_URL}/#organization` },
      },
      {
        "@type": "BreadcrumbList",
        "@id": `${canonical}#breadcrumb`,
        itemListElement: breadcrumbs,
      },
      {
        "@type": isHome ? "WebPage" : "TechArticle",
        "@id": `${canonical}#webpage`,
        url: canonical,
        name: rawTitle,
        headline: rawTitle,
        description,
        inLanguage: "en-US",
        isPartOf: { "@id": `${DOCS_URL}/#website` },
        breadcrumb: { "@id": `${canonical}#breadcrumb` },
        publisher: { "@id": `${SITE_URL}/#organization` },
        ...(pageData.lastUpdated
          ? { dateModified: new Date(pageData.lastUpdated).toISOString().slice(0, 10) }
          : {}),
      },
    ];

    return [
      ["link", { rel: "canonical", href: canonical }],
      ["link", { rel: "alternate", type: "text/markdown", href: mdUrl }],
      ["meta", { property: "og:type", content: isHome ? "website" : "article" }],
      ["meta", { property: "og:url", content: canonical }],
      ["meta", { property: "og:title", content: title }],
      ["meta", { property: "og:description", content: description }],
      ["meta", { property: "og:image", content: ogImage }],
      ["meta", { property: "og:image:type", content: "image/png" }],
      ["meta", { property: "og:image:width", content: "1200" }],
      ["meta", { property: "og:image:height", content: "630" }],
      ["meta", { property: "og:image:alt", content: title }],
      ["meta", { name: "twitter:title", content: title }],
      ["meta", { name: "twitter:description", content: description }],
      ["meta", { name: "twitter:image", content: ogImage }],
      ["meta", { name: "twitter:image:alt", content: title }],
      [
        "script",
        { type: "application/ld+json" },
        JSON.stringify({ "@context": "https://schema.org", "@graph": graph }),
      ],
    ];
  },
  buildEnd(siteConfig) {
    const order = sidebarIndex(siteConfig.site.themeConfig);
    const rank = (rel) => (rel === "index.md" ? -1 : (order.get(rel)?.pos ?? 9999));
    const pages = [...siteConfig.pages].sort((a, b) => rank(a) - rank(b) || a.localeCompare(b));

    const groups = new Map();
    const corpusChunks = [];

    for (const rel of pages) {
      const srcPath = path.join(siteConfig.srcDir, rel);
      if (!fs.existsSync(srcPath)) continue;
      const raw = fs.readFileSync(srcPath, "utf8");
      const fm = parseFrontmatter(raw);
      const isHome = rel === "index.md";
      const body = stripFrontmatter(raw);
      const cleanBody = isHome ? homeHeroMarkdown(fm, body) : componentsToText(body);

      const mirrorOut = path.join(siteConfig.outDir, rel);
      fs.mkdirSync(path.dirname(mirrorOut), { recursive: true });
      fs.writeFileSync(
        mirrorOut,
        `${cleanBody}\n\n---\nSource: ${DOCS_URL}${pageUrlPath(rel)} · Canonical site: ${SITE_URL}/\n`,
        "utf8",
      );

      const title =
        fm.title || cleanBody.match(/^#\s+(.+)$/m)?.[1]?.trim() || path.basename(rel, ".md");
      const group = isHome ? "Overview" : (order.get(rel)?.group ?? "Other");
      if (!groups.has(group)) groups.set(group, []);
      groups.get(group).push({
        title: isHome ? "Liso Documentation home" : title,
        desc: fm.description || "",
        url: `${DOCS_URL}${pageUrlPath(rel)}`,
        mdUrl: `${DOCS_URL}${mdMirrorPath(rel)}`,
      });
      corpusChunks.push(cleanBody);
    }

    const sections = [...groups.entries()]
      .map(
        ([group, entries]) =>
          `## ${group}\n\n${entries
            .map((e) => `- [${e.title}](${e.mdUrl}) ([HTML](${e.url})): ${e.desc}`)
            .join("\n")}`,
      )
      .join("\n\n");

    const llmsTxt = `# Liso Documentation

> Official documentation for Liso: an open-source, end-to-end encrypted, post-quantum password manager and encrypted file vault, with a browser extension, the \`liso\` CLI, an MCP server that lets AI agents use secrets without seeing them, and a self-hostable sync server.

Every page below is available as Markdown (the first link) and HTML.

${sections}

## Machine-Readable Mirrors & Indexes

- [Full documentation corpus](${DOCS_URL}/llms-full.txt): Every documentation page in one Markdown file.
- [Liso Main Site AI Index](${SITE_URL}/llms.txt): Product overview, pricing, comparisons and tools on lisovault.com.
- [Liso Pricing Spec](${SITE_URL}/pricing.md): Structured pricing and quota specification.
- [Liso Agent Skill](${SITE_URL}/SKILL.md): Machine-readable integration guide for AI agents.
- [Source Repository](https://github.com/Liso-Vault/liso): Open-source AGPL-3.0 / Apache-2.0 codebase and the post-quantum cryptography specification.
- [Support](${SITE_URL}/support): General support & billing (\`hello@lisovault.com\`), security disclosures (\`security@lisovault.com\`), and privacy requests (\`privacy@lisovault.com\`).
`;

    fs.writeFileSync(path.join(siteConfig.outDir, "llms.txt"), llmsTxt, "utf8");
    fs.writeFileSync(
      path.join(siteConfig.outDir, "llms-full.txt"),
      `${corpusChunks.join("\n\n---\n\n")}\n`,
      "utf8",
    );
  },
  themeConfig: {
    siteTitle: "Liso Docs",
    logo: { src: "/logo.png", width: 26, height: 26, alt: "" },
    nav: [
      {
        text: "Guide",
        activeMatch:
          "^/guide/(getting-started|plans|web-app|vault-and-items|authenticator|generator-and-health|files|sharing|emergency-access|devices|security-settings|recovery|browser-extension|desktop-quick-panel|autofill-and-passkeys|migration|migrate-from-v1|move-to-liso-cloud)",
        items: [
          {
            text: "Start here",
            items: [
              { text: "Getting started", link: "/guide/getting-started" },
              { text: "Plans", link: "/guide/plans" },
              { text: "Migrate to Liso", link: "/guide/migration" },
            ],
          },
          {
            text: "Apps",
            items: [
              { text: "Browser extension", link: "/guide/browser-extension" },
              { text: "Autofill and passkeys", link: "/guide/autofill-and-passkeys" },
              { text: "Desktop quick panel", link: "/guide/desktop-quick-panel" },
              { text: "Web app", link: "/guide/web-app" },
            ],
          },
        ],
      },
      {
        text: "Developers",
        activeMatch:
          "^/guide/(cli-and-mcp|cli-reference|mcp-server|ssh-agent|content-packs|pack-format)",
        items: [
          { text: "CLI overview", link: "/guide/cli-and-mcp" },
          { text: "Command reference", link: "/guide/cli-reference" },
          { text: "MCP server for AI agents", link: "/guide/mcp-server" },
          { text: "SSH agent", link: "/guide/ssh-agent" },
          { text: "Content Packs", link: "/guide/content-packs" },
        ],
      },
      { text: "Self-hosting", link: "/guide/self-hosting", activeMatch: "^/guide/self-hosting" },
      {
        text: "Security",
        link: "/guide/security-and-crypto",
        activeMatch: "^/guide/security-and-crypto",
      },
      {
        text: "More",
        items: [
          { text: "Troubleshooting", link: "/guide/troubleshooting" },
          { text: "FAQ", link: "/guide/faq" },
          { text: "Support", link: `${SITE_URL}/support` },
          { text: "lisovault.com", link: SITE_URL },
          { text: "Open the web app", link: "https://app.lisovault.com" },
          { text: "llms.txt", link: `${DOCS_URL}/llms.txt`, target: "_blank" },
        ],
      },
      { text: "Get Liso", link: `${SITE_URL}/download` },
    ],
    sidebar: {
      "/guide/": [
        {
          text: "Start here",
          items: [
            { text: "Getting started", link: "/guide/getting-started" },
            { text: "Plans and billing", link: "/guide/plans" },
            { text: "Web app", link: "/guide/web-app" },
          ],
        },
        {
          text: "Using Liso",
          items: [
            { text: "Vault and items", link: "/guide/vault-and-items" },
            { text: "2FA codes", link: "/guide/authenticator" },
            { text: "Generator and Health", link: "/guide/generator-and-health" },
            { text: "Files and Encryption Tool", link: "/guide/files" },
            { text: "Shared vaults", link: "/guide/sharing" },
            { text: "Emergency access", link: "/guide/emergency-access" },
            { text: "Devices and pairing", link: "/guide/devices" },
            { text: "Security settings", link: "/guide/security-settings" },
            { text: "Recovery and Emergency Kit", link: "/guide/recovery" },
          ],
        },
        {
          text: "Apps and autofill",
          items: [
            { text: "Browser extension", link: "/guide/browser-extension" },
            { text: "Autofill and passkeys", link: "/guide/autofill-and-passkeys" },
            { text: "Desktop quick panel", link: "/guide/desktop-quick-panel" },
          ],
        },
        {
          text: "Moving to Liso",
          items: [
            { text: "Import from another manager", link: "/guide/migration" },
            { text: "Upgrade from Liso 1.x", link: "/guide/migrate-from-v1" },
            { text: "Move to Liso Cloud", link: "/guide/move-to-liso-cloud" },
          ],
        },
        {
          text: "Developers",
          items: [
            { text: "CLI overview", link: "/guide/cli-and-mcp" },
            { text: "Command reference", link: "/guide/cli-reference" },
            { text: "MCP server for AI agents", link: "/guide/mcp-server" },
            { text: "SSH agent", link: "/guide/ssh-agent" },
            { text: "Content Packs", link: "/guide/content-packs" },
            { text: "Pack format reference", link: "/guide/pack-format" },
          ],
        },
        {
          text: "Self-hosting",
          items: [{ text: "Run your own server", link: "/guide/self-hosting" }],
        },
        {
          text: "Security",
          items: [{ text: "Security and cryptography", link: "/guide/security-and-crypto" }],
        },
        {
          text: "Help",
          items: [
            { text: "Troubleshooting", link: "/guide/troubleshooting" },
            { text: "FAQ", link: "/guide/faq" },
          ],
        },
      ],
    },
    outline: { level: [2, 3], label: "On this page" },
    editLink: {
      pattern: "https://github.com/Liso-Vault/liso/edit/main/docs-site/:path",
      text: "Suggest a change on GitHub",
    },
    lastUpdated: { text: "Last updated", formatOptions: { dateStyle: "medium" } },
    docFooter: { prev: "Previous", next: "Next" },
    externalLinkIcon: true,
    notFound: {
      title: "This page is not in the vault",
      quote: "The page may have moved. Search the docs or start from the home page.",
      linkText: "Back to the docs home",
    },
    socialLinks: [
      { icon: "github", link: "https://github.com/Liso-Vault/liso", ariaLabel: "Liso on GitHub" },
      { icon: "youtube", link: "https://www.youtube.com/@lisovault", ariaLabel: "Liso on YouTube" },
    ],
    footer: {
      message:
        'Docs licensed under Apache-2.0. Apps and sync server under AGPL-3.0-only. Support: <a href="mailto:hello@lisovault.com">hello@lisovault.com</a> · Security: <a href="mailto:security@lisovault.com">security@lisovault.com</a>',
      copyright: "© Liso Vault · Stackwares",
    },
    search: {
      provider: "local",
      options: {
        detailedView: "auto",
        miniSearch: {
          searchOptions: { fuzzy: 0.2, prefix: true, boost: { title: 4, text: 2, titles: 1 } },
        },
      },
    },
  },
});
