<template>
  <figure class="liso-diagram">
    <svg viewBox="0 0 760 300" role="img" aria-labelledby="sh-title sh-desc">
      <title id="sh-title">Self-hosting options</title>
      <desc id="sh-desc">
        Liso apps, the browser extension and the liso CLI connect over HTTPS and WebSockets to
        one sync server you run: on Cloudflare Workers with D1 and Durable Objects (and optional
        R2 for files), with Docker Compose using workerd, SQLite in a /data volume and optional
        Caddy HTTPS, or on Kubernetes with the Helm chart, a persistent volume and Ingress TLS.
      </desc>
      <defs>
        <marker id="sh-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0,0 L10,5 L0,10 z" class="d-arrowhead" />
        </marker>
      </defs>

      <rect x="10" y="40" width="200" height="220" rx="14" class="d-accent" />
      <text x="28" y="66" class="d-label">Encrypt on device</text>
      <text x="28" y="94" class="d-title">Your clients</text>
      <text x="28" y="122" class="d-muted">iOS · Android</text>
      <text x="28" y="144" class="d-muted">macOS · Windows · Linux</text>
      <text x="28" y="166" class="d-muted">Web app</text>
      <text x="28" y="188" class="d-muted">Browser extension</text>
      <text x="28" y="210" class="d-muted">liso CLI and MCP</text>
      <text x="28" y="242" class="d-mono">server URL + setup code</text>

      <path d="M212 150 H268" class="d-line d-flow" marker-end="url(#sh-arrow)" />
      <path d="M268 166 H212" class="d-line d-flow" marker-end="url(#sh-arrow)" />
      <text x="216" y="140" class="d-muted">HTTPS</text>
      <text x="216" y="184" class="d-muted">WSS</text>

      <rect x="275" y="40" width="200" height="220" rx="14" class="d-card" />
      <text x="293" y="66" class="d-warn">Ciphertext only</text>
      <text x="293" y="94" class="d-title">Liso sync server</text>
      <text x="293" y="122" class="d-muted">server/sync · AGPL-3.0</text>
      <text x="293" y="144" class="d-muted">Verifies signed requests</text>
      <text x="293" y="166" class="d-muted">Never sees vault keys</text>
      <text x="293" y="196" class="d-muted">Registration: owner,</text>
      <text x="293" y="216" class="d-muted">invite or open</text>

      <path d="M477 85 C 510 85, 510 70, 535 70" class="d-line" marker-end="url(#sh-arrow)" />
      <path d="M477 150 H535" class="d-line" marker-end="url(#sh-arrow)" />
      <path d="M477 215 C 510 215, 510 230, 535 230" class="d-line" marker-end="url(#sh-arrow)" />

      <rect x="540" y="30" width="210" height="80" rx="12" class="d-card" />
      <text x="556" y="54" class="d-text">Cloudflare Workers</text>
      <text x="556" y="74" class="d-muted">D1 · Durable Objects</text>
      <text x="556" y="94" class="d-muted">R2 for files (optional)</text>

      <rect x="540" y="120" width="210" height="80" rx="12" class="d-card" />
      <text x="556" y="144" class="d-text">Docker Compose</text>
      <text x="556" y="164" class="d-muted">workerd · SQLite in /data</text>
      <text x="556" y="184" class="d-muted">Caddy HTTPS (optional)</text>

      <rect x="540" y="210" width="210" height="80" rx="12" class="d-card" />
      <text x="556" y="234" class="d-text">Kubernetes (Helm)</text>
      <text x="556" y="254" class="d-muted">PVC · probes</text>
      <text x="556" y="274" class="d-muted">Ingress TLS</text>
    </svg>
  </figure>
</template>
