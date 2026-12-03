import { defineConfig } from "vitepress";

export default defineConfig({
  title: "Liso v2",
  description:
    "Open-source, zero-knowledge password manager, encrypted vault, developer CLI, and self-hostable sync server.",
  cleanUrls: true,
  lastUpdated: true,
  themeConfig: {
    siteTitle: "Liso v2",
    nav: [
      { text: "Getting Started", link: "/guide/getting-started" },
      { text: "Security", link: "/guide/security-and-crypto" },
      { text: "CLI & MCP", link: "/guide/cli-and-mcp" },
      { text: "Self-Hosting", link: "/guide/self-hosting" },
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
      copyright: "Liso Vault",
    },
    search: {
      provider: "local",
    },
  },
});
