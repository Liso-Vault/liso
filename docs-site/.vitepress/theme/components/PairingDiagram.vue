<template>
  <figure class="liso-diagram">
    <svg viewBox="0 0 760 420" role="img" aria-labelledby="pair-title pair-desc">
      <title id="pair-title">How QR device pairing works</title>
      <desc id="pair-desc">
        The new device makes a fresh X-Wing key and shows a QR code that carries a hash of it. On
        the signed-in device you enter the master password and scan the code; it checks the key
        hash, the device name and location. The signed-in device shows a 6-digit code that you
        type into the new device. Only then does the signed-in device seal your account key to the
        new device's X-Wing key with SealPQ. The server only relays the exchange, which ends after
        two minutes or three wrong codes.
      </desc>
      <defs>
        <marker id="pair-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0,0 L10,5 L0,10 z" class="d-arrowhead" />
        </marker>
      </defs>

      <!-- Lifeline headers -->
      <rect x="10" y="10" width="200" height="52" rx="12" class="d-accent" />
      <text x="110" y="42" text-anchor="middle" class="d-title">New device</text>
      <rect x="290" y="10" width="180" height="52" rx="12" class="d-card" />
      <text x="380" y="34" text-anchor="middle" class="d-title">Sync server</text>
      <text x="380" y="52" text-anchor="middle" class="d-muted">relays only</text>
      <rect x="550" y="10" width="200" height="52" rx="12" class="d-accent" />
      <text x="650" y="42" text-anchor="middle" class="d-title">Signed-in device</text>

      <path d="M110 64 V372" class="d-line-muted" stroke-dasharray="3 5" />
      <path d="M380 64 V372" class="d-line-muted" stroke-dasharray="3 5" />
      <path d="M650 64 V372" class="d-line-muted" stroke-dasharray="3 5" />

      <!-- 1 -->
      <rect x="20" y="80" width="180" height="56" rx="10" class="d-card" />
      <text x="34" y="102" class="d-text">1 · Fresh X-Wing key</text>
      <text x="34" y="122" class="d-muted">Shows a QR with its hash</text>

      <!-- 2 -->
      <path d="M202 108 C 400 108, 450 108, 545 150" class="d-line d-flow" marker-end="url(#pair-arrow)" />
      <text x="290" y="96" class="d-muted">you scan the QR</text>
      <rect x="560" y="140" width="180" height="76" rx="10" class="d-card" />
      <text x="574" y="162" class="d-text">2 · Approve New Device</text>
      <text x="574" y="182" class="d-muted">Master password, check key</text>
      <text x="574" y="200" class="d-muted">hash, name and location</text>

      <!-- 3 -->
      <rect x="560" y="232" width="180" height="56" rx="10" class="d-card" />
      <text x="574" y="254" class="d-text">3 · Shows a 6-digit code</text>
      <text x="574" y="274" class="d-muted">"This device is in front of me"</text>
      <path d="M555 260 H205" class="d-line d-flow" marker-end="url(#pair-arrow)" />
      <text x="292" y="252" class="d-muted">you type the code on the new device</text>
      <rect x="20" y="232" width="180" height="56" rx="10" class="d-card" />
      <text x="34" y="254" class="d-text">Enter the 6-digit code</text>
      <text x="34" y="274" class="d-muted">3 tries · 2-minute window</text>

      <!-- 4 -->
      <rect x="560" y="304" width="180" height="56" rx="10" class="d-accent" />
      <text x="574" y="326" class="d-text">4 · Seal account key</text>
      <text x="574" y="346" class="d-mono">SealPQ → X-Wing key</text>
      <path d="M555 334 H385" class="d-line d-flow" marker-end="url(#pair-arrow)" />
      <path d="M375 334 H205" class="d-line d-flow" marker-end="url(#pair-arrow)" />
      <text x="392" y="326" class="d-muted">sealed grant</text>
      <rect x="20" y="304" width="180" height="56" rx="10" class="d-accent" />
      <text x="34" y="326" class="d-text">5 · Open and unlock</text>
      <text x="34" y="346" class="d-muted">Joins your account</text>

      <text x="380" y="396" text-anchor="middle" class="d-muted">The server cannot read the grant or swap in its own key: the QR hash pins the new device's key.</text>
    </svg>
  </figure>
</template>
