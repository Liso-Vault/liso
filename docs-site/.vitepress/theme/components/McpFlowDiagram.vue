<template>
  <figure class="liso-diagram">
    <svg viewBox="0 0 760 268" role="img" aria-labelledby="mcp-title mcp-desc">
      <title id="mcp-title">How liso mcp keeps secrets away from AI agents</title>
      <desc id="mcp-desc">
        The AI agent asks liso mcp to run a command or HTTP request and names secrets by
        reference. liso mcp checks the profile's scope and policy, asks you to approve, and logs
        the call. It injects the secret values in memory into the command or request, then
        returns the output to the agent with every secret value redacted.
      </desc>
      <defs>
        <marker id="mcp-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0,0 L10,5 L0,10 z" class="d-arrowhead" />
        </marker>
      </defs>

      <rect x="10" y="40" width="200" height="150" rx="14" class="d-card" />
      <text x="28" y="66" class="d-label">Untrusted</text>
      <text x="28" y="92" class="d-title">AI agent</text>
      <text x="28" y="116" class="d-muted">Claude Code, Cursor,</text>
      <text x="28" y="134" class="d-muted">VS Code, Codex…</text>
      <text x="28" y="170" class="d-mono">liso://Vault/Item/field</text>

      <rect x="280" y="20" width="200" height="190" rx="14" class="d-accent" />
      <text x="298" y="46" class="d-label">On your machine</text>
      <text x="298" y="72" class="d-title">liso mcp</text>
      <text x="298" y="98" class="d-muted">1. Check scope and policy</text>
      <text x="298" y="120" class="d-muted">2. Ask you to approve</text>
      <text x="298" y="142" class="d-muted">3. Write the audit log</text>
      <text x="298" y="164" class="d-muted">4. Inject secrets in memory</text>
      <text x="298" y="186" class="d-muted">5. Redact the output</text>

      <rect x="550" y="40" width="200" height="150" rx="14" class="d-card" />
      <text x="568" y="66" class="d-label">Gets the real value</text>
      <text x="568" y="92" class="d-title">Command or API</text>
      <text x="568" y="116" class="d-muted">psql, terraform, curl…</text>
      <text x="568" y="134" class="d-muted">or an HTTPS request</text>
      <text x="568" y="170" class="d-mono">env var · header · body</text>

      <path d="M212 96 H275" class="d-line d-flow" marker-end="url(#mcp-arrow)" />
      <text x="218" y="86" class="d-muted">tool call</text>
      <path d="M482 96 H545" class="d-line d-flow" marker-end="url(#mcp-arrow)" />
      <text x="488" y="86" class="d-muted">secrets</text>
      <path d="M545 150 H482" class="d-line d-flow" marker-end="url(#mcp-arrow)" />
      <text x="496" y="168" class="d-muted">output</text>
      <path d="M275 150 H212" class="d-line d-flow" marker-end="url(#mcp-arrow)" />
      <text x="218" y="168" class="d-muted">[redacted]</text>

      <text x="380" y="252" text-anchor="middle" class="d-muted">The agent works with references. Secret values never enter its context window.</text>
    </svg>
  </figure>
</template>
