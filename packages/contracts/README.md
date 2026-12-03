# @liso/contracts

The Liso 2 wire contracts: zod schemas for the sync server's HTTP API and WebSocket messages,
signed statements (canonical signing bytes), error codes, and the decrypted record payloads with
their three-way merge.

- [RECORDS.md](RECORDS.md): what each record type decrypts to, schema versions, and how two edits
  merge.
- `json-schema/`: JSON Schema exports (`contracts.schema.json`, `records.schema.json`).
- `fixtures/`: shared samples and merge vectors that the TypeScript and Dart implementations both
  run.
- Dart: `dart/liso_contracts` is generated from these schemas.

The byte-level encryption of these payloads is in
[packages/crypto-spec/SPEC.md](../crypto-spec/SPEC.md) (§15 for the wire encodings).

```sh
pnpm --filter @liso/contracts gen          # fixtures, JSON Schema and the generated Dart types
pnpm --filter @liso/contracts typecheck
pnpm --filter @liso/contracts test
```

A wire change updates the schemas, regenerates fixtures and Dart types, and keeps both sides
passing, in one pull request.

License: Apache-2.0.
