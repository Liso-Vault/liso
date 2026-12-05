<script setup>
import { withBase } from "vitepress";

const paths = [
  {
    eyebrow: "For everyone",
    title: "Use Liso every day",
    body: "Set up your vault, save logins and 2FA codes, autofill everywhere, and share safely with family.",
    links: [
      { text: "Getting started", href: "/guide/getting-started" },
      { text: "Browser extension", href: "/guide/browser-extension" },
      { text: "Autofill and passkeys", href: "/guide/autofill-and-passkeys" },
      { text: "Recovery phrase and Emergency Kit", href: "/guide/recovery" },
    ],
  },
  {
    eyebrow: "For developers",
    title: "Automate with the CLI and MCP",
    body: "Inject secrets into commands, sign Git over SSH, and let AI agents use secrets they never see.",
    links: [
      { text: "CLI overview", href: "/guide/cli-and-mcp" },
      { text: "MCP server for AI agents", href: "/guide/mcp-server" },
      { text: "SSH agent", href: "/guide/ssh-agent" },
      { text: "Command reference", href: "/guide/cli-reference" },
    ],
  },
  {
    eyebrow: "For operators",
    title: "Run your own server",
    body: "Host the open-source sync server on Cloudflare's free plan, Docker Compose or Kubernetes.",
    links: [
      { text: "Self-hosting", href: "/guide/self-hosting" },
      { text: "Move to Liso Cloud", href: "/guide/move-to-liso-cloud" },
      { text: "Security and cryptography", href: "/guide/security-and-crypto" },
      { text: "Content Packs", href: "/guide/content-packs" },
    ],
  },
];
</script>

<template>
  <section class="home-paths" aria-labelledby="home-paths-title">
    <h2 id="home-paths-title" class="home-section-title">Find your path</h2>
    <div class="grid">
      <article v-for="p in paths" :key="p.title" class="card">
        <p class="eyebrow">{{ p.eyebrow }}</p>
        <h3>{{ p.title }}</h3>
        <p class="body">{{ p.body }}</p>
        <ul>
          <li v-for="l in p.links" :key="l.href">
            <a :href="withBase(l.href)">{{ l.text }} <span aria-hidden="true">→</span></a>
          </li>
        </ul>
      </article>
    </div>
  </section>

  <section class="home-shots" aria-label="Liso on desktop and mobile">
    <figure class="shot desktop">
      <img
        :src="withBase('/img/screenshots/desktop-vault.webp')"
        width="1600"
        height="1000"
        loading="lazy"
        alt="The Liso desktop app showing the vault sidebar, an item list and a login's details."
      />
    </figure>
    <figure class="shot mobile">
      <img
        :src="withBase('/img/screenshots/mobile-vault.webp')"
        width="720"
        height="1564"
        loading="lazy"
        alt="The Liso mobile app showing the vault item list."
      />
    </figure>
  </section>
</template>

<style scoped>
.home-section-title {
  margin: 0 0 20px;
  border: 0;
  padding: 0;
  font-size: 26px;
  font-weight: 700;
  letter-spacing: -0.02em;
}
.home-paths {
  margin-top: 8px;
}
.grid {
  display: grid;
  gap: 16px;
  grid-template-columns: 1fr;
}
@media (min-width: 768px) {
  .grid {
    grid-template-columns: repeat(3, 1fr);
  }
}
.card {
  padding: 24px;
  border: 1px solid var(--vp-c-divider);
  border-radius: 16px;
  background: var(--vp-c-bg-soft);
  transition: border-color 0.2s;
}
.card:hover {
  border-color: var(--vp-c-brand-2);
}
.eyebrow {
  margin: 0;
  color: var(--vp-c-brand-1);
  font-size: 12px;
  font-weight: 600;
  letter-spacing: 0.08em;
  text-transform: uppercase;
}
.card h3 {
  margin: 8px 0 8px;
  font-size: 19px;
  font-weight: 650;
}
.body {
  margin: 0 0 16px;
  color: var(--vp-c-text-2);
  font-size: 14px;
  line-height: 1.6;
}
.card ul {
  margin: 0;
  padding: 0;
  list-style: none;
}
.card li {
  margin: 0;
  padding: 6px 0;
  border-top: 1px solid var(--vp-c-divider);
  font-size: 14px;
}
.card li a {
  text-decoration: none;
  font-weight: 500;
}
.home-shots {
  position: relative;
  display: flex;
  align-items: flex-end;
  gap: 20px;
  margin: 56px 0 8px;
}
.shot {
  margin: 0;
}
.shot img {
  display: block;
  width: 100%;
  height: auto;
  border-radius: 14px;
  border: 1px solid var(--vp-c-divider);
  box-shadow: 0 30px 60px -30px rgba(0, 0, 0, 0.55);
}
.desktop {
  flex: 1 1 auto;
}
.mobile {
  flex: 0 0 22%;
}
.mobile img {
  border-radius: 22px;
}
@media (max-width: 640px) {
  .mobile {
    display: none;
  }
}
</style>
