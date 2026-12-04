import fs from "node:fs";
import path from "node:path";
import { defineConfig } from "vitepress";

const DOCS_URL = "https://docs.lisovault.com";
const SITE_URL = "https://lisovault.com";
const OG_IMAGE = `${SITE_URL}/opengraph.jpg`;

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
    const val = line.slice(idx + 1).trim().replace(/^["']|["']$/g, "");
    if (key && val) out[key] = val;
  }
  return out;
}

function homeHeroMarkdown(fm) {
  return `# Liso v2 Documentation

> ${fm.description || "Open-source, zero-knowledge password manager, post-quantum encrypted vault, developer CLI, MCP secret proxy, and self-hostable sync server."}

- **Canonical Website:** ${SITE_URL}/
- **Web Vault (zero tracking):** https://app.lisovault.com/
- **GitHub Repository:** https://github.com/Liso-Vault/liso
- **Main AI Index:** ${SITE_URL}/llms.txt

## Highlights

- **Auditable Post-Quantum Cryptography:** XChaCha20-Poly1305-IETF, Argon2id, X-Wing (X25519 + ML-KEM-768), and hybrid Ed25519 + ML-DSA-65 verified by shared cross-language test vectors in Dart and TypeScript.
- **Zero Telemetry by Default:** No analytics, crash reporters, ad SDKs, or third-party trackers in any client.
- **Zero-Exposure CLI & MCP Proxy:** Inject secrets with \`liso run\`, authenticate Git over \`liso ssh-agent\`, or let AI agents call tools via \`liso mcp\` without ever reading raw secret values.
- **Self-Host Anywhere:** Run the AGPL-3.0 sync server on Cloudflare Workers (Free plan), Docker Compose with Caddy HTTPS, or Kubernetes via Helm.
- **Open Content Packs:** Community-maintained templates, password generators, importers, domain rules, and vault blueprints validated with \`pack-check\`.
- **Seamless Migration:** Import vaults from 1Password, Bitwarden, KeePass, Google Authenticator, and FIDO CXF locally on your device.`;
}

export default defineConfig({
  title: "Liso v2",
  description:
    "Open-source, zero-knowledge password manager, post-quantum encrypted vault, developer CLI, MCP server, and self-hostable sync server.",
  lang: "en-US",
  cleanUrls: true,
  lastUpdated: true,
  sitemap: {
    hostname: DOCS_URL,
  },
  head: [
    ["meta", { name: "theme-color", content: "#00A465" }],
    ["meta", { property: "og:site_name", content: "Liso v2 Docs" }],
    ["meta", { property: "og:type", content: "article" }],
    ["meta", { property: "og:image", content: OG_IMAGE }],
    ["meta", { name: "twitter:card", content: "summary_large_image" }],
    ["meta", { name: "twitter:image", content: OG_IMAGE }],
    ["link", { rel: "icon", type: "image/png", href: `${SITE_URL}/logo512.png` }],
  ],
  transformHead({ pageData, siteData }) {
    const rel = pageData.relativePath || "index.md";
    const urlPath = pageUrlPath(rel);
    const canonical = `${DOCS_URL}${urlPath}`;
    const mdUrl = `${DOCS_URL}${mdMirrorPath(rel)}`;
    const isHome = rel === "index.md";

    const rawTitle = pageData.frontmatter?.title || pageData.title || siteData.title;
    const title = isHome ? rawTitle : `${rawTitle} | Liso v2 Docs`;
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
        sameAs: ["https://github.com/Liso-Vault/liso", "https://github.com/Liso-Vault"],
      },
      {
        "@type": "WebSite",
        "@id": `${DOCS_URL}/#website`,
        name: "Liso v2 Documentation",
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
      ["meta", { property: "og:url", content: canonical }],
      ["meta", { property: "og:title", content: title }],
      ["meta", { property: "og:description", content: description }],
      ["meta", { name: "twitter:title", content: title }],
      ["meta", { name: "twitter:description", content: description }],
      [
        "script",
        { type: "application/ld+json" },
        JSON.stringify({ "@context": "https://schema.org", "@graph": graph }),
      ],
    ];
  },
  buildEnd(siteConfig) {
    const pages = [...siteConfig.pages].sort((a, b) => {
      if (a === "index.md") return -1;
      if (b === "index.md") return 1;
      return a.localeCompare(b);
    });

    const guideEntries = [];
    const corpusChunks = [];

    for (const rel of pages) {
      const srcPath = path.join(siteConfig.srcDir, rel);
      if (!fs.existsSync(srcPath)) continue;
      const raw = fs.readFileSync(srcPath, "utf8");
      const fm = parseFrontmatter(raw);
      const isHome = rel === "index.md";
      const cleanBody = isHome ? homeHeroMarkdown(fm) : stripFrontmatter(raw);

      const mirrorOut = path.join(siteConfig.outDir, rel);
      fs.mkdirSync(path.dirname(mirrorOut), { recursive: true });
      fs.writeFileSync(
        mirrorOut,
        `${cleanBody}\n\n---\nSource: ${DOCS_URL}${pageUrlPath(rel)} · Canonical site: ${SITE_URL}/\n`,
        "utf8",
      );

      const title =
        fm.title ||
        cleanBody.match(/^#\s+(.+)$/m)?.[1]?.trim() ||
        path.basename(rel, ".md");
      const desc = fm.description || "";
      guideEntries.push({
        title,
        desc,
        url: `${DOCS_URL}${pageUrlPath(rel)}`,
        mdUrl: `${DOCS_URL}${mdMirrorPath(rel)}`,
      });
      corpusChunks.push(cleanBody);
    }

    const llmsTxt = `# Liso v2 Documentation

> Official technical documentation for Liso v2 — an open-source, post-quantum zero-knowledge password manager, encrypted file vault, CLI, 36-tool MCP secret proxy, and self-hostable sync server.

## Documentation Pages

${guideEntries
  .map(
    (e) =>
      `- [${e.title}](${e.mdUrl}) ([HTML](${e.url})): ${e.desc}`,
  )
  .join("\n")}

## Machine-Readable Mirrors & Indexes

- [Full documentation corpus](${DOCS_URL}/llms-full.txt): Complete single-file Markdown bundle of all documentation pages.
- [Liso Main Site AI Index](${SITE_URL}/llms.txt): Product overview, pricing, competitor comparisons, and tools on lisovault.com.
- [Liso Pricing Spec](${SITE_URL}/pricing.md): Structured pricing and quota specification.
- [Liso Agent Skill](${SITE_URL}/SKILL.md): Machine-readable integration guide for AI agents.
- [Source Repository](https://github.com/Liso-Vault/liso): Open-source AGPL-3.0 / Apache-2.0 codebase and Vault v2.2 post-quantum cryptography spec.
`;

    fs.writeFileSync(path.join(siteConfig.outDir, "llms.txt"), llmsTxt, "utf8");
    fs.writeFileSync(
      path.join(siteConfig.outDir, "llms-full.txt"),
      `${corpusChunks.join("\n\n---\n\n")}\n`,
      "utf8",
    );
  },
  themeConfig: {
    siteTitle: "Liso v2",
    nav: [
      { text: "Getting Started", link: "/guide/getting-started" },
      { text: "Security", link: "/guide/security-and-crypto" },
      { text: "CLI & MCP", link: "/guide/cli-and-mcp" },
      { text: "Self-Hosting", link: "/guide/self-hosting" },
      { text: "Website", link: SITE_URL },
      { text: "GitHub", link: "https://github.com/Liso-Vault/liso" },
    ],
    sidebar: [
      {
        text: "Introduction",
        items: [
          { text: "Getting Started", link: "/guide/getting-started" },
          { text: "Security & Cryptography", link: "/guide/security-and-crypto" },
          { text: "Migrating to Liso", link: "/guide/migration" },
        ],
      },
      {
        text: "Developers & Automation",
        items: [
          { text: "CLI, SSH Agent & MCP", link: "/guide/cli-and-mcp" },
          { text: "Content Packs", link: "/guide/content-packs" },
        ],
      },
      {
        text: "Operations",
        items: [{ text: "Self-Hosting", link: "/guide/self-hosting" }],
      },
    ],
    socialLinks: [{ icon: "github", link: "https://github.com/Liso-Vault/liso" }],
    footer: {
      message:
        "Documentation licensed under Apache-2.0. Clients & sync server under AGPL-3.0-only.",
      copyright: "Liso Vault · Stackwares",
    },
    search: {
      provider: "local",
    },
  },
});
