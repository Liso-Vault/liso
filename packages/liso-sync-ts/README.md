# @liso/sync-ts

The Liso 2 vault engine for TypeScript, used by the browser extension: the sync API client and
realtime account socket, an encrypted local store (IndexedDB or memory), the sync engine, vault
records and files, account bundle and QR pairing, autofill helpers (domain matching with the
Public Suffix List, credentials, save prompts, generator, TOTP) and the pack loader. ESM, safe for
browsers and MV3 service workers.

Crypto comes from [@liso/crypto-ts](../liso-crypto-ts/README.md), wire types from
[@liso/contracts](../contracts/README.md) and pack rules from
[@liso/pack-formats](../pack-formats/README.md).

```sh
pnpm --filter @liso/sync-ts build
pnpm --filter @liso/sync-ts typecheck
pnpm --filter @liso/sync-ts test
pnpm --filter @liso/sync-ts test:interop    # Dart liso_sdk <-> TypeScript against `wrangler dev`
```

The API is not stable yet and the package is not published to npm.

License: Apache-2.0.
