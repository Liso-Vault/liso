<template>
  <figure class="liso-diagram">
    <svg viewBox="0 0 760 486" role="img" aria-labelledby="kh-title kh-desc">
      <title id="kh-title">Liso key hierarchy</title>
      <desc id="kh-desc">
        The master password (through Argon2id), the recovery phrase (through BIP-39 and HKDF) and
        device-only factors (biometrics, PIN, passkey) each wrap the same random Account Master
        Key in their own unlock slot. The Account Master Key wraps the account keyset, your
        personal vault key and the Encryption Tool key. Shared vault keys arrive as SealPQ grants
        to your X-Wing key. Each vault key derives record and file keys with HKDF-SHA256.
      </desc>
      <defs>
        <marker id="kh-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0,0 L10,5 L0,10 z" class="d-arrowhead" />
        </marker>
        <marker id="kh-arrow-muted" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
          <path d="M0,0 L10,5 L0,10 z" class="d-arrowhead-muted" />
        </marker>
      </defs>

      <!-- Row 1: unlock factors -->
      <rect x="10" y="10" width="230" height="86" rx="12" class="d-card" />
      <text x="26" y="32" class="d-label">Synced slot</text>
      <text x="26" y="56" class="d-title">Master password</text>
      <text x="26" y="80" class="d-mono">Argon2id · 64 MiB · 3 passes</text>

      <rect x="265" y="10" width="230" height="86" rx="12" class="d-card" />
      <text x="281" y="32" class="d-label">Synced slot</text>
      <text x="281" y="56" class="d-title">Recovery phrase</text>
      <text x="281" y="80" class="d-mono">24 words · BIP-39 → HKDF</text>

      <rect x="520" y="10" width="230" height="86" rx="12" class="d-dashed" />
      <text x="536" y="32" class="d-warn">This device only</text>
      <text x="536" y="56" class="d-title">Biometrics · PIN · Passkey</text>
      <text x="536" y="80" class="d-mono">hardware key · PIN KEK · PRF</text>

      <path d="M125 98 C125 130, 330 120, 340 150" class="d-line" marker-end="url(#kh-arrow)" />
      <path d="M380 98 V150" class="d-line" marker-end="url(#kh-arrow)" />
      <path d="M635 98 C635 130, 430 120, 420 150" class="d-line-muted" stroke-dasharray="5 5" marker-end="url(#kh-arrow-muted)" />
      <text x="166" y="132" class="d-muted">wraps</text>
      <text x="388" y="130" class="d-muted">wraps</text>
      <text x="556" y="132" class="d-muted">wraps</text>

      <!-- Row 2: AMK -->
      <rect x="215" y="154" width="330" height="70" rx="14" class="d-accent" />
      <text x="380" y="184" text-anchor="middle" class="d-title">Account Master Key (AMK)</text>
      <text x="380" y="206" text-anchor="middle" class="d-muted">32 random bytes, generated on your device</text>

      <path d="M260 226 C200 250, 125 240, 125 272" class="d-line" marker-end="url(#kh-arrow)" />
      <path d="M380 226 V272" class="d-line" marker-end="url(#kh-arrow)" />
      <path d="M500 226 C560 250, 635 240, 635 272" class="d-line" marker-end="url(#kh-arrow)" />

      <!-- Row 3 -->
      <rect x="10" y="276" width="230" height="92" rx="12" class="d-card" />
      <text x="26" y="302" class="d-title">Account keyset</text>
      <text x="26" y="326" class="d-muted">Ed25519 + ML-DSA-65 identity</text>
      <text x="26" y="346" class="d-muted">X-Wing sharing key</text>

      <rect x="265" y="276" width="230" height="92" rx="12" class="d-card" />
      <text x="281" y="302" class="d-title">Personal vault key</text>
      <text x="281" y="326" class="d-muted">Random, one per key epoch</text>
      <text x="281" y="346" class="d-muted">Wrapped by the AMK</text>

      <rect x="520" y="276" width="230" height="92" rx="12" class="d-card" />
      <text x="536" y="302" class="d-title">Encryption Tool key</text>
      <text x="536" y="326" class="d-muted">Derived from the AMK</text>
      <text x="536" y="346" class="d-mono">HKDF liso/v2/cipher-tool</text>

      <!-- Row 4 -->
      <path d="M125 370 V398" class="d-line" marker-end="url(#kh-arrow)" />
      <text x="134" y="390" class="d-muted">opens</text>
      <rect x="10" y="402" width="230" height="74" rx="12" class="d-dashed" />
      <text x="26" y="428" class="d-title">Shared vault keys</text>
      <text x="26" y="452" class="d-muted">Arrive as signed SealPQ grants</text>

      <path d="M380 370 V398" class="d-line" marker-end="url(#kh-arrow)" />
      <path d="M242 440 H262" class="d-line" marker-end="url(#kh-arrow)" />
      <rect x="265" y="402" width="485" height="74" rx="12" class="d-accent" />
      <text x="281" y="428" class="d-title">Record and file keys</text>
      <text x="281" y="452" class="d-muted">HKDF-SHA256 from each vault key → XChaCha20-Poly1305 per record and file</text>
    </svg>
    <figcaption>Every unlock method opens the same Account Master Key. Device-only slots never leave the device.</figcaption>
  </figure>
</template>
