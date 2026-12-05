# Liso record payloads

What a vault record decrypts to, how it is encoded before encryption, and how two versions merge.
The schemas live in `src/records.ts` (zod), the merge in `src/merge.ts`; the Dart port is in
`dart/liso_contracts` (`records.dart`, `merge.dart`, generated classes in `models.g.dart`). JSON
Schema: `json-schema/records.schema.json`. Shared fixtures: `fixtures/records.json` and
`fixtures/merge-vectors.json` (both languages run them).

## 1. Envelope

A record's ciphertext (crypto-spec §6) holds one **payload**: a JSON object with

- `type`: equals the server-visible `record_type`, which is also in the AAD. Decoders reject a
  mismatch (`type_mismatch`).
- `schema`: the payload's schema version, an integer ≥ 1. Current versions are
  `RECORD_SCHEMA_VERSIONS` (TS) / `LisoRecordSchemas` (Dart): `file_manifest` is `2`, all
  others `1`. Writers always write the current version; readers also accept every lower one.

Schema rules:

- Adding, removing or retyping any member bumps that type's `schema`.
- A reader that meets a `schema` above what it supports gets `schema_too_new` with the raw JSON.
  It may show the record read-only, and must never re-encrypt it (it would drop members it does
  not know).
- Unknown members are dropped on parse, which is why the schema must bump first.

## 2. Record types

| `record_type`       | Payload                                        | `record_id`                            | Vault                |
| ------------------- | ---------------------------------------------- | -------------------------------------- | -------------------- |
| `item`              | `ItemRecord`                                   | `id` (UUIDv7)                          | any                  |
| `folder`            | `FolderRecord`                                 | `id`                                   | any                  |
| `template`          | `TemplateRecord` (user or customized template) | `id`                                   | any                  |
| `file_manifest`     | `FileManifestRecord`                           | `file_id`                              | any                  |
| `vault_meta`        | `VaultMetaRecord`                              | `00000000-0000-0000-0000-000000000001` | any (singleton)      |
| `installed_pack`    | `InstalledPackRecord`                          | random UUID; one per `pack_id`         | any                  |
| `generator_history` | `GeneratorHistoryRecord`                       | `00000000-0000-0000-0000-000000000003` | personal (singleton) |
| `settings`          | `SettingsRecord`                               | `00000000-0000-0000-0000-000000000002` | personal (singleton) |

Record ids are UUIDs because the record AAD carries them as 16 bytes. Singleton ids are
`SINGLETON_RECORD_IDS` / `LisoSingletonRecordIds`. If two `installed_pack` records name the
same `pack_id` (installed offline on two devices), clients keep the one with the earlier
`installed_at` and delete the other.

Timestamps are integer milliseconds since the Unix epoch. Dates inside field values are strings
(below). Every payload may carry `conflicts` (§5); it is omitted when empty.

### item

`id, template {pack_id, template_id, template_version}, title, fields[], urls[{url, match}],
app_ids[], tags[], folder_id|null, favorite, protected, trashed_at|null, notes (Markdown),
attachments[file_id], password_history[{value, changed_at, field_id?}], created_at, updated_at,
legacy?, conflicts?`

- `template`: pack templates use the pack id and template id (`dev.liso.core-vault`,
  `liso.v1.login`). User templates use `pack_id: "user"` and `template_id: "user.<template record id>"`.
- `urls[].match`: `domain` (registrable domain, eTLD+1), `host` (exact host), `exact` (exact URL),
  `never`.
- `password_history`: newest first, at most 50.
- `legacy` (v1 imports only, read-only): `v1_identifier, v1_category, v1_group_id?,
  rich_text_delta? {field id → Quill Delta JSON}, attachment_refs? (unresolved S3 ETags, quotes
  kept), raw_fields? (v1 field objects kept verbatim when they could not be mapped)`.

### Fields

Each field is `{type, id, label?, sensitive, section?, value}`; `id` is unique in the item (the
template field `key`, or a random id for fields the user added); `label` absent means "use the
template's"; `section` is the id of the `section` field it sits under. `value` depends on `type`:

| `type`                                                                                                                                                         | `value`                                                                                                                                                                             |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `section`, `divider`, `spacer`                                                                                                                                 | none (no `value` member)                                                                                                                                                            |
| `textField`, `textArea`, `phone`, `email`, `url`, `password`, `pin`, `passport`, `mnemonicSeed`, `cardNumber`, `secretText`, `choices` (selected choice value) | string                                                                                                                                                                              |
| `richText`                                                                                                                                                     | Markdown string (v1 Delta kept in `legacy.rich_text_delta`)                                                                                                                         |
| `number`                                                                                                                                                       | decimal string (keeps leading zeros and precision)                                                                                                                                  |
| `date`                                                                                                                                                         | `YYYY-MM-DD` or `""` (v1 stored `dd/MM/yyyy`)                                                                                                                                       |
| `time`                                                                                                                                                         | `HH:mm[:ss]` or `""`                                                                                                                                                                |
| `datetime`                                                                                                                                                     | ISO 8601 with `Z` or offset, or `""`                                                                                                                                                |
| `monthYear`                                                                                                                                                    | `YYYY-MM` or `""`                                                                                                                                                                   |
| `toggle`                                                                                                                                                       | boolean (v1 `"true"/"false"`)                                                                                                                                                       |
| `slider`                                                                                                                                                       | number or null (v1 `"30.0"`)                                                                                                                                                        |
| `tags`                                                                                                                                                         | string array (merged as a set)                                                                                                                                                      |
| `address`                                                                                                                                                      | `{street1?, street2?, city?, state?, zip?, country?}` or null                                                                                                                       |
| `coordinates`                                                                                                                                                  | `{lat, lng}` (WGS 84 degrees) or null                                                                                                                                               |
| `totp`                                                                                                                                                         | `{secret (base32, uppercase), algorithm sha1/sha256/sha512, digits 6–10, period, issuer?, label?}` or null; v1 secrets map to sha1/6/30                                             |
| `hotp`                                                                                                                                                         | `{secret, algorithm, digits, counter}` or null                                                                                                                                      |
| `passkey`                                                                                                                                                      | `{credential_id, rp_id, rp_name?, user_handle, user_name, user_display_name?, private_key (PKCS#8 DER, base64url), algorithm (COSE), sign_count, discoverable, created_at}` or null |
| `sshKey`                                                                                                                                                       | `{private_key (OpenSSH PEM), public_key, fingerprint, key_type, comment?}` or null                                                                                                  |
| `file`                                                                                                                                                         | `file_manifest` record id or null                                                                                                                                                   |

The type list is the same as `FIELD_TYPES` in `@liso/pack-formats` (a test checks it).

### Other payloads

- `folder`: `id, name, parent_id|null, icon|null, color|null (#RRGGBB[AA]), created_at, updated_at`.
- `template`: `id, definition, source?, created_at, updated_at`. `definition` has the same shape
  as a pack template (`@liso/pack-formats` `Template`, camelCase members), so a pack template
  copies in unchanged; `definition.id` is `user.<id>`. `source` names the pack template it was
  customized from.
- `file_manifest`: `file_id, name, folder_id?, mime, size, chunk_size, sealed_dek,
  sha256_plaintext, created_at`. `sealed_dek` is a base64url WrappedKey (crypto-spec §4.1, slot
  `file-dek`, scope `file_id`, kid `vk:<epoch>`) under the vault's file-wrap key. File contents
  are immutable: new bytes get a new `file_id` (and a new manifest). The manifest's `name` and
  `folder_id` may change (rename, move); everything else is fixed once written.
  - `folder_id` (schema 2): a `folder` record id in the same vault, so items and files share one
    folder tree. Omitted at the vault root (writers omit it; readers treat `null` the same, and
    the merge drops a `null` before comparing). Schema 1 manifests have no `folder_id` and are
    at the root; rewriting one (rename, move) writes schema 2.
  - Deleting a folder moves its files, like its items and sub-folders, to the folder's parent
    (the root when it has none). A `folder_id` naming a folder that no longer exists is shown at
    the root.
- `vault_meta`: `name, icon|null, color|null, description, updated_at`.
- `installed_pack`: `pack_id, version (semver), commit_sha?, source (builtin|gallery|url|file),
  source_url?, enabled, user_modified_templates[], installed_at, updated_at`. Pack updates never
  overwrite templates listed in `user_modified_templates`.
- `generator_history`: `entries[{id, value, mode (password|passphrase|pin), created_at,
  used_for?}], updated_at`, newest first, at most 200.
- `settings`: `generator {mode, length, uppercase, lowercase, digits, symbols, avoid_ambiguous,
  words, separator}, autolock_seconds, clipboard_clear_seconds (0 = never), prefs {key → JSON},
  updated_at`. `prefs` keys are `<area>.<name>` (`ui.theme`). `device.<device_id>` holds what that
  device reports about itself (`{v: 1, model?, manufacturer?, os?, os_version?, app_version?,
  app_build?, browser?, browser_version?, form_factor?, locale?, time_zone?, hostname?,
  added_via?: "created"|"pairing"|"recovery", updated_at?}`, strings at most 128 characters),
  written only by that device; `device_label.<device_id>` is a name the user gave it (at most 64
  characters). Both are removed when the device is revoked.

## 3. Encoding before encryption

```
plaintext = utf8(canonicalRecordJson(payload))      // ≤ 262 103 bytes
```

- `canonicalRecordJson` (TS `src/records.ts`, Dart `records.dart`) is RFC 8785 (JCS) for the values
  records hold: object members sorted by UTF-16 code units, no whitespace, strings escaped as
  `JSON.stringify` does, numbers in ECMAScript shortest form (`30`, `0.5`, `1e-7`, `-0` → `0`).
  Integers must be within ±(2^53 − 1); NaN and infinities are rejected. It differs from the
  signing `canonicalJson` only in allowing non-integer numbers.
- Optional members are omitted, never `null`. Members typed `X | null` (`folder_id`, `trashed_at`,
  `icon`, ...) are always present.
- Size: the RecordBlob is at most 262 144 bytes, so the plaintext is at most 262 103 bytes
  (`LIMITS.maxRecordPlaintextBytes`). Encoding more fails with `too_large`; move content to files.
- APIs: `encodeRecordPlaintext(payload)` validates and encodes; `decodeRecordPlaintext(bytes,
  recordType)` parses, checks `type` and `schema`. TS validates with zod (patterns, lengths);
  Dart validates structure (types, required members).

## 4. Merge

`mergeRecord(base, local, remote)`: `base` is the decrypted snapshot from the last clean sync
(null if there is none), `local` the unsynced local version, `remote` the server's current version
(returned by a `rev_conflict`). The function is pure; the caller stores the result with a new
`updated_at` and retries the mutation with `expected_rev` = the remote rev.

Three-way rule for one value (**scalar**): if local = remote, take it; else if base = local,
take remote; else if base = remote, take local; else it is a **conflict**: keep local in the record
and append a conflict entry (§5). Values compare by canonical JSON; a missing member is its own
value, distinct from `null`.

Per member (unlisted members are scalar):

| Members                                                                                                                                                                           | Rule                                                                                        |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------- |
| `type`, `id`, `file_id` (manifest), `pack_id` (installed pack)                                                                                                                    | must be equal, else `MergeError`                                                            |
| `schema`, `updated_at`                                                                                                                                                            | max                                                                                         |
| `created_at`, `installed_at`                                                                                                                                                      | min                                                                                         |
| item `fields`                                                                                                                                                                     | keyed list by `id` (below)                                                                  |
| item `urls`                                                                                                                                                                       | keyed list by `url`; `match` is scalar                                                      |
| item `tags`, `app_ids`, `attachments`; installed pack `user_modified_templates`; `tags` field `value`                                                                             | set                                                                                         |
| item `trashed_at`                                                                                                                                                                 | scalar, but when both changed: earlier non-null time wins, trash beats restore, no conflict |
| item `password_history`                                                                                                                                                           | history keyed by the whole entry, sorted by `changed_at`, cap 50                            |
| generator history `entries`                                                                                                                                                       | history keyed by `id`, sorted by `created_at`, cap 200                                      |
| settings `generator`, `prefs`                                                                                                                                                     | per member scalar                                                                           |
| `title`, `notes`, `folder_id`, `favorite`, `protected`, `template`, `legacy`, template `definition`, everything in folder, vault_meta, file_manifest (`name`, `folder_id`), installed pack `version`... | scalar (whole value); a null manifest `folder_id` counts as absent                          |

**Keyed list** (fields, urls):

- A key present on both sides merges element-wise when it exists in base: fields merge per member
  (`label`, `sensitive`, `section`, `value` each scalar; `value` of a `tags` field is a set). If
  the two sides have different `type`s, the whole field is one scalar (so a type change never
  mixes with a value of the old type).
- Added on one side: kept. Added on both with the same key: one copy if equal, else conflict on
  `[list, key]` (no base) keeping local.
- Deleted on one side and unchanged on the other: deleted. Deleted on one side and edited on the
  other: the edited element is kept and a conflict `[list, key]` records base and the edit.
- Order: if local kept base's order, remote's order is used; otherwise local's. Elements only in
  the other side go right after their nearest preceding element that survived (or first).

**Set**: an element is in the result if it is on either side, unless base had it and one side
removed it. Order: local's surviving elements, then remote's additions in remote order.

**History**: union of both sides; an entry base had and either side removed is dropped (clearing
history works); sort newest first (ties by key), then cap.

## 5. Conflicts

`conflicts[]` entries are `RecordConflict {path, base?, local?, remote?}`:

- `path`: member path as strings, e.g. `["title"]`, `["fields", "password", "value"]`,
  `["fields", "recovery"]` (whole field), `["urls", "https://mail.example.com", "match"]`,
  `["prefs", "ui.theme"]`.
- `local` is the value kept in the record; `remote` the other writer's value; `base` the common
  ancestor. A member that is missing or `null` is omitted from the entry.
- The record's `conflicts` after a merge = the set merge of the three sides' `conflicts` (an entry
  one side removed is resolved and dropped), then this merge's new entries, without duplicates.
- Conflict order is deterministic: members in sorted order, keyed-list elements in result order.
- The app shows a banner per entry: "Keep this" removes the entry; "Use other" writes `remote`
  at `path` and removes the entry. The losing value also stays in `record_revisions`.

## 6. Conformance

- `pnpm --filter @liso/contracts gen` regenerates the fixtures, JSON Schemas and Dart classes.
  Merge vector expectations are written by hand in `scripts/record-samples.ts`, never computed by
  either implementation.
- `pnpm --filter @liso/contracts test` and `cd dart/liso_contracts && dart test` must both pass
  `records.json` (decode, round-trip, canonical bytes, number formatting) and
  `merge-vectors.json` (record and conflicts).
- A change to any rule here updates both implementations and the vectors in the same commit.
