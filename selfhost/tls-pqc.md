# Post-quantum TLS for a self-hosted server

Liso encrypts your vault on your devices with post-quantum cryptography (X-Wing and ML-DSA-65),
so the server never sees plaintext. TLS is a second layer: it protects tokens, metadata and the
encrypted payloads in transit. To keep that layer safe from "record now, decrypt later" attacks,
your server should negotiate the hybrid key exchange **X25519MLKEM768** (X25519 combined with
ML-KEM-768, NIST FIPS 203).

## Cloudflare Workers

Nothing to configure. Cloudflare's edge offers X25519MLKEM768 to every client that supports it,
on `*.workers.dev` and on custom domains. Current Chrome, Edge, Firefox and Safari, recent
Android and Apple platform TLS stacks, and OpenSSL 3.5+ clients all use it automatically. Older
clients fall back to classical X25519, which still works but is not post-quantum.

## Behind your own reverse proxy (Docker, Helm)

If TLS ends at your own proxy (nginx, Caddy, Traefik, HAProxy, a load balancer), the proxy decides
the key exchange:

- **OpenSSL-based proxies** (nginx, HAProxy): build against OpenSSL 3.5 or later and allow the
  group, for example in nginx:

  ```nginx
  ssl_protocols TLSv1.3 TLSv1.2;
  ssl_ecdh_curve X25519MLKEM768:X25519:prime256v1;
  ```

- **Go-based proxies** (Caddy, Traefik): Go 1.24+ enables X25519MLKEM768 by default. Use a release
  built with Go 1.24 or later.
- **Managed load balancers:** check your provider's TLS policy for an ML-KEM or "post-quantum"
  option and select it.

Keep classical X25519 in the list so older clients can still connect.

## Checking your server

You need OpenSSL 3.5 or later on the machine that runs the check (`openssl version`). The macOS
system `openssl` is LibreSSL and does not support the group; install OpenSSL from Homebrew or your
package manager.

```sh
openssl s_client -connect sync.example.com:443 -servername sync.example.com \
  -groups X25519MLKEM768 -brief </dev/null 2>&1 | grep -i 'group\|temp key'
```

A post-quantum server prints:

```
Negotiated TLS1.3 group: X25519MLKEM768
```

If the handshake fails or prints another group, your TLS terminator does not offer
X25519MLKEM768 yet. Liso still works and your vault stays end-to-end encrypted, but the transport
layer is classical only.

To check several hosts at once:

```sh
for host in sync.example.com app.example.com; do
  if openssl s_client -connect "$host:443" -servername "$host" -groups X25519MLKEM768 -brief \
      </dev/null 2>&1 | grep -q 'group: X25519MLKEM768'; then
    echo "PASS $host"
  else
    echo "FAIL $host"
  fi
done
```
