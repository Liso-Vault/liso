<template>
  <figure class="liso-diagram">
    <svg viewBox="0 0 760 236" role="img" aria-labelledby="zk-title zk-desc">
      <title id="zk-title">How Liso syncs without seeing your data</title>
      <desc id="zk-desc">
        Your device encrypts every item before it leaves. The sync server, Liso Cloud or your own,
        stores only ciphertext and public keys. Your other devices download the ciphertext and
        decrypt it locally.
      </desc>
      <defs>
        <marker id="zk-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0,0 L10,5 L0,10 z" class="d-arrowhead" />
        </marker>
      </defs>

      <!-- Your device -->
      <rect x="10" y="30" width="210" height="176" rx="14" class="d-accent" />
      <text x="30" y="56" class="d-label">Plaintext lives here</text>
      <text x="30" y="84" class="d-title">Your device</text>
      <text x="30" y="110" class="d-muted">Holds your keys</text>
      <text x="30" y="130" class="d-muted">Encrypts every item and file</text>
      <text x="30" y="150" class="d-muted">before anything is sent</text>
      <text x="30" y="184" class="d-mono">XChaCha20-Poly1305</text>

      <!-- Server -->
      <rect x="275" y="30" width="210" height="176" rx="14" class="d-card" />
      <text x="295" y="56" class="d-warn">Ciphertext only</text>
      <text x="295" y="84" class="d-title">Sync server</text>
      <text x="295" y="110" class="d-muted">Liso Cloud or self-hosted</text>
      <text x="295" y="130" class="d-muted">Stores encrypted records</text>
      <text x="295" y="150" class="d-muted">and public keys. Cannot</text>
      <text x="295" y="170" class="d-muted">read or reset your vault.</text>
      <text x="295" y="194" class="d-mono">signed requests only</text>

      <!-- Other devices -->
      <rect x="540" y="30" width="210" height="176" rx="14" class="d-accent" />
      <text x="560" y="56" class="d-label">Plaintext lives here</text>
      <text x="560" y="84" class="d-title">Your other devices</text>
      <text x="560" y="110" class="d-muted">Download ciphertext</text>
      <text x="560" y="130" class="d-muted">and decrypt it locally</text>
      <text x="560" y="150" class="d-muted">Joined by QR pairing</text>
      <text x="560" y="184" class="d-mono">X-Wing + ML-DSA-65</text>

      <!-- Flows -->
      <path d="M222 104 H270" class="d-line d-flow" marker-end="url(#zk-arrow)" />
      <path d="M487 104 H535" class="d-line d-flow" marker-end="url(#zk-arrow)" />
      <path d="M535 140 H487" class="d-line d-flow" marker-end="url(#zk-arrow)" />
      <path d="M270 140 H222" class="d-line d-flow" marker-end="url(#zk-arrow)" />
    </svg>
    <figcaption>Encryption and decryption only happen on your devices. The server is a mailbox for ciphertext.</figcaption>
  </figure>
</template>
