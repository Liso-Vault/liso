# Liso Documentation Site (`docs.lisovault.com`)

Public user and developer documentation for Liso, built with [VitePress](https://vitepress.dev/). Licensed under Apache-2.0.

## Local development

```sh
pnpm --dir docs-site install
pnpm --dir docs-site dev        # local dev server with hot reload
pnpm --dir docs-site build      # static build + llms.txt + llms-full.txt + sitemap.xml
pnpm --dir docs-site preview    # preview the built site locally
```

## Structure

- `index.md` — landing page for `docs.lisovault.com`.
- `guide/` — all 28 user, developer, CLI/MCP, self-hosting, and cryptography guides.
- `.vitepress/config.mjs` — navigation, sidebar, SEO metadata, and `llms.txt` / `llms-full.txt` generation.
- `public/` — static assets, `_headers`, `robots.txt`, and per-page OG images (`public/og/`).
