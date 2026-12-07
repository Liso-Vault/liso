/**
 * Decrypted record plaintexts (the JSON encrypted into a RecordBlob, crypto-spec §6).
 *
 * Every vault record decrypts to one `RecordPayload`: an object whose `type` equals the
 * server-visible `record_type` and whose `schema` is the payload's schema version. Shared by
 * the Dart SDK (generated into `dart/liso_contracts`), the TS SDK, the Flutter app, the CLI and
 * the browser extension. Rules, ids and merge semantics: `RECORDS.md`.
 *
 * Encoding before encryption: `utf8(canonicalRecordJson(payload))`, at most
 * `LIMITS.maxRecordPlaintextBytes` bytes. See `encodeRecordPlaintext`.
 */
import { z } from "zod";
import { B64Url, FileId, LIMITS, SemVer, TimestampMs, Uuid } from "./common.ts";
import { def } from "./registry.ts";

// ---------------------------------------------------------------------------------------------
// Record types, versions, well-known ids
// ---------------------------------------------------------------------------------------------

export const RECORD_TYPES = [
  "item",
  "folder",
  "template",
  "file_manifest",
  "vault_meta",
  "installed_pack",
  "generator_history",
  "settings",
] as const;

export const VaultRecordType = def(
  "VaultRecordType",
  z.enum(RECORD_TYPES),
  "Server-visible record_type of a vault record; equals the payload's `type`.",
);
export type VaultRecordType = z.infer<typeof VaultRecordType>;

/**
 * Highest payload `schema` this build understands, per record type. A reader that meets a
 * higher value must treat the record as read-only (never re-encrypt it), since it would drop
 * fields it does not know. Adding any field to a payload bumps its schema.
 */
export const RECORD_SCHEMA_VERSIONS = {
  item: 1,
  folder: 1,
  template: 1,
  file_manifest: 2,
  vault_meta: 1,
  installed_pack: 1,
  generator_history: 1,
  settings: 1,
} as const satisfies Record<VaultRecordType, number>;

/** Fixed record ids of singleton records. `file_manifest` records use `record_id = file_id`. */
export const SINGLETON_RECORD_IDS = {
  vault_meta: "00000000-0000-0000-0000-000000000001",
  settings: "00000000-0000-0000-0000-000000000002",
  generator_history: "00000000-0000-0000-0000-000000000003",
} as const;

/** Max entries kept in an item's `password_history` (newest first). */
export const MAX_PASSWORD_HISTORY = 50;
/** Max entries kept in `generator_history.entries` (newest first). */
export const MAX_GENERATOR_HISTORY = 200;

// ---------------------------------------------------------------------------------------------
// Shared pieces
// ---------------------------------------------------------------------------------------------

const SchemaVersion = z.number().int().min(1).max(10_000);
/** Field id, unique within an item: the template field `key`, or a random id for added fields. */
export const FieldId = z.string().regex(/^[A-Za-z0-9_-]{1,64}$/, "1-64 chars of [A-Za-z0-9_-]");
const Label = z.string().max(200);
const Tag = z.string().min(1).max(100);
const HexColor = z.string().regex(/^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$/, "#RRGGBB or #RRGGBBAA");
const IconName = z.string().min(1).max(128);
const PackIdish = z.string().regex(/^[a-z0-9][a-z0-9.-]{0,95}$/, "pack id, or `user`");
const TemplateIdish = z
  .string()
  .regex(/^[a-z0-9][a-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9_-]*)+$/, "template id (`pack.name`)")
  .max(96);
const Hex = (n: number) => z.string().regex(new RegExp(`^[0-9a-f]{${n}}$`), `${n} lowercase hex`);

/** Who edited what, when two writers changed the same thing. Values are never null; absent = deleted/unset. */
export const RecordConflict = def(
  "RecordConflict",
  z.object({
    /** Path of the conflicting value, e.g. `["title"]`, `["fields", "<field id>", "value"]`. */
    path: z.array(z.string()).min(1).max(8),
    base: z.unknown().optional(),
    /** The value kept in the record (this writer's). */
    local: z.unknown().optional(),
    /** The other writer's value, offered by the conflict banner. */
    remote: z.unknown().optional(),
  }),
  "A field both writers changed: `local` stays in the record, `remote` is kept here.",
);
export type RecordConflict = z.infer<typeof RecordConflict>;

const Conflicts = z.array(RecordConflict).max(200).optional();

// ---------------------------------------------------------------------------------------------
// Field types and values
// ---------------------------------------------------------------------------------------------

/** The 24 Liso v1 field types (PLAN §8.1) plus the v2 additions; same list as pack-formats. */
export const FIELD_TYPES = [
  "section",
  "mnemonicSeed",
  "textField",
  "textArea",
  "richText",
  "address",
  "date",
  "time",
  "datetime",
  "phone",
  "email",
  "url",
  "password",
  "totp",
  "pin",
  "choices",
  "coordinates",
  "divider",
  "spacer",
  "tags",
  "number",
  "passport",
  "toggle",
  "slider",
  "passkey",
  "sshKey",
  "file",
  "hotp",
  "cardNumber",
  "monthYear",
  "secretText",
] as const;
export const FieldType = def("FieldType", z.enum(FIELD_TYPES));
export type FieldType = z.infer<typeof FieldType>;

export const OtpAlgorithm = def("OtpAlgorithm", z.enum(["sha1", "sha256", "sha512"]));
export type OtpAlgorithm = z.infer<typeof OtpAlgorithm>;

const Base32Secret = z
  .string()
  .regex(/^[A-Z2-7]+=*$/, "RFC 4648 base32, uppercase, no spaces")
  .max(1024);

export const TotpValue = def(
  "TotpValue",
  z.object({
    secret: Base32Secret,
    algorithm: OtpAlgorithm,
    digits: z.number().int().min(6).max(10),
    period: z.number().int().min(1).max(3600),
    issuer: z.string().max(200).optional(),
    label: z.string().max(200).optional(),
  }),
  "RFC 6238 TOTP parameters (v1 stored only the secret: defaults sha1/6/30).",
);
export type TotpValue = z.infer<typeof TotpValue>;

export const HotpValue = def(
  "HotpValue",
  z.object({
    secret: Base32Secret,
    algorithm: OtpAlgorithm,
    digits: z.number().int().min(6).max(10),
    counter: z.number().int().nonnegative(),
  }),
  "RFC 4226 HOTP parameters.",
);
export type HotpValue = z.infer<typeof HotpValue>;

export const AddressValue = def(
  "AddressValue",
  z.object({
    street1: z.string().max(500).optional(),
    street2: z.string().max(500).optional(),
    city: z.string().max(200).optional(),
    state: z.string().max(200).optional(),
    zip: z.string().max(40).optional(),
    /** ISO 3166-1 alpha-2 where known (v1 stored its dropdown code, e.g. `PH`). */
    country: z.string().max(100).optional(),
  }),
  "Postal address (v1 kept these in field data.extra).",
);
export type AddressValue = z.infer<typeof AddressValue>;

export const CoordinatesValue = def(
  "CoordinatesValue",
  z.object({ lat: z.number().min(-90).max(90), lng: z.number().min(-180).max(180) }),
  "WGS 84 decimal degrees.",
);
export type CoordinatesValue = z.infer<typeof CoordinatesValue>;

export const PasskeyValue = def(
  "PasskeyValue",
  z.object({
    credential_id: B64Url.min(1).max(1400),
    rp_id: z.string().min(1).max(253),
    rp_name: z.string().max(200).optional(),
    user_handle: B64Url.max(100),
    user_name: z.string().max(500),
    user_display_name: z.string().max(500).optional(),
    /** PKCS#8 DER private key, base64url. */
    private_key: B64Url.min(1).max(8192),
    /** COSE algorithm identifier (-7 ES256, -8 EdDSA, -257 RS256). */
    algorithm: z.number().int(),
    sign_count: z.number().int().nonnegative(),
    discoverable: z.boolean(),
    created_at: TimestampMs,
  }),
  "A WebAuthn credential stored in the vault.",
);
export type PasskeyValue = z.infer<typeof PasskeyValue>;

export const SshKeyValue = def(
  "SshKeyValue",
  z.object({
    /** OpenSSH private key (PEM `-----BEGIN OPENSSH PRIVATE KEY-----`). */
    private_key: z.string().min(1).max(32768),
    /** authorized_keys line, e.g. `ssh-ed25519 AAAA... comment`. */
    public_key: z.string().max(16384),
    /** `SHA256:<base64>` fingerprint. */
    fingerprint: z.string().max(200),
    /** `ed25519`, `rsa`, `ecdsa-p256`, ... */
    key_type: z.string().min(1).max(40),
    comment: z.string().max(500).optional(),
  }),
  "An SSH key pair.",
);
export type SshKeyValue = z.infer<typeof SshKeyValue>;

const Str = z.string();
const DateStr = z.string().regex(/^(|\d{4}-\d{2}-\d{2})$/, "ISO date YYYY-MM-DD or empty");
const TimeStr = z.string().regex(/^(|([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?)$/, "HH:mm[:ss] or empty");
const DateTimeStr = z
  .string()
  .regex(
    /^(|\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,9})?)?(Z|[+-]\d{2}:\d{2}))$/,
    "ISO 8601 date-time with offset, or empty",
  );
const MonthYearStr = z.string().regex(/^(|\d{4}-(0[1-9]|1[0-2]))$/, "YYYY-MM or empty");

const fieldBase = {
  id: FieldId,
  /** Display label; absent = the template field's label. */
  label: Label.optional(),
  /** Masked, excluded from previews, search snippets and logs. */
  sensitive: z.boolean(),
  /** Id of the `section` field this field sits under, if any. */
  section: FieldId.optional(),
};

function pascal(s: string): string {
  return s[0]!.toUpperCase() + s.slice(1);
}

function valued<const T extends FieldType, V extends z.ZodType>(t: T, value: V, doc: string) {
  return def(`ItemField${pascal(t)}`, z.object({ type: z.literal(t), ...fieldBase, value }), doc);
}
function layout<const T extends FieldType>(t: T, doc: string) {
  return def(`ItemField${pascal(t)}`, z.object({ type: z.literal(t), ...fieldBase }), doc);
}

export const ItemFieldSection = layout("section", "Section header; `label` is its title.");
export const ItemFieldDivider = layout("divider", "Layout only.");
export const ItemFieldSpacer = layout("spacer", "Layout only.");
export const ItemFieldMnemonicSeed = valued("mnemonicSeed", Str, "Space-separated seed phrase.");
export const ItemFieldTextField = valued("textField", Str, "Single-line text.");
export const ItemFieldTextArea = valued("textArea", Str, "Multi-line plain text.");
export const ItemFieldRichText = valued(
  "richText",
  Str,
  "Markdown. v1 Quill Delta is kept in `legacy.rich_text_delta[<field id>]`.",
);
export const ItemFieldAddress = valued("address", AddressValue.nullable(), "Postal address.");
export const ItemFieldDate = valued("date", DateStr, "ISO date `YYYY-MM-DD` (v1: dd/MM/yyyy).");
export const ItemFieldTime = valued("time", TimeStr, "Local time `HH:mm[:ss]`.");
export const ItemFieldDatetime = valued("datetime", DateTimeStr, "ISO 8601 with offset.");
export const ItemFieldPhone = valued("phone", Str, "Phone number, E.164 where known.");
export const ItemFieldEmail = valued("email", Str, "Email address.");
export const ItemFieldUrl = valued("url", Str, "URL (not used for autofill; see item `urls`).");
export const ItemFieldPassword = valued("password", Str, "Password.");
export const ItemFieldTotp = valued("totp", TotpValue.nullable(), "TOTP parameters.");
export const ItemFieldPin = valued("pin", Str, "PIN.");
export const ItemFieldChoices = valued("choices", Str, "Selected choice `value`.");
export const ItemFieldCoordinates = valued(
  "coordinates",
  CoordinatesValue.nullable(),
  "Coordinates.",
);
export const ItemFieldTags = valued("tags", z.array(Tag).max(200), "Tag list (merged as a set).");
export const ItemFieldNumber = valued(
  "number",
  Str,
  "Number as a decimal string (keeps leading zeros and precision).",
);
export const ItemFieldPassport = valued("passport", Str, "Passport number.");
export const ItemFieldToggle = valued("toggle", z.boolean(), "On/off.");
export const ItemFieldSlider = valued("slider", z.number().nullable(), "Slider position.");
export const ItemFieldPasskey = valued("passkey", PasskeyValue.nullable(), "Passkey.");
export const ItemFieldSshKey = valued("sshKey", SshKeyValue.nullable(), "SSH key pair.");
export const ItemFieldFile = valued(
  "file",
  FileId.nullable(),
  "A file (its `file_manifest` record id).",
);
export const ItemFieldHotp = valued("hotp", HotpValue.nullable(), "HOTP parameters.");
export const ItemFieldCardNumber = valued("cardNumber", Str, "Payment card number, digits only.");
export const ItemFieldMonthYear = valued("monthYear", MonthYearStr, "`YYYY-MM` (card expiry).");
export const ItemFieldSecretText = valued("secretText", Str, "Any secret text.");

export const ItemField = def(
  "ItemField",
  z.discriminatedUnion("type", [
    ItemFieldSection,
    ItemFieldMnemonicSeed,
    ItemFieldTextField,
    ItemFieldTextArea,
    ItemFieldRichText,
    ItemFieldAddress,
    ItemFieldDate,
    ItemFieldTime,
    ItemFieldDatetime,
    ItemFieldPhone,
    ItemFieldEmail,
    ItemFieldUrl,
    ItemFieldPassword,
    ItemFieldTotp,
    ItemFieldPin,
    ItemFieldChoices,
    ItemFieldCoordinates,
    ItemFieldDivider,
    ItemFieldSpacer,
    ItemFieldTags,
    ItemFieldNumber,
    ItemFieldPassport,
    ItemFieldToggle,
    ItemFieldSlider,
    ItemFieldPasskey,
    ItemFieldSshKey,
    ItemFieldFile,
    ItemFieldHotp,
    ItemFieldCardNumber,
    ItemFieldMonthYear,
    ItemFieldSecretText,
  ]),
  "One item field; `value` is typed by `type`.",
);
export type ItemField = z.infer<typeof ItemField>;

// ---------------------------------------------------------------------------------------------
// item
// ---------------------------------------------------------------------------------------------

export const ItemTemplateRef = def(
  "ItemTemplateRef",
  z.object({
    /** Pack id (`dev.liso.core-vault`), or `user` for a user template record. */
    pack_id: PackIdish,
    /** Template id inside the pack; for user templates `user.<template record id>`. */
    template_id: TemplateIdish,
    template_version: z.number().int().min(1),
  }),
  "The template an item was made from.",
);
export type ItemTemplateRef = z.infer<typeof ItemTemplateRef>;

export const UrlMatch = def(
  "UrlMatch",
  z.enum(["domain", "host", "exact", "never"]),
  "Autofill match: registrable domain (eTLD+1), exact host, exact URL, or never.",
);
export type UrlMatch = z.infer<typeof UrlMatch>;

export const ItemUrl = def(
  "ItemUrl",
  z.object({ url: z.string().min(1).max(2048), match: UrlMatch }),
);
export type ItemUrl = z.infer<typeof ItemUrl>;

export const PasswordHistoryEntry = def(
  "PasswordHistoryEntry",
  z.object({
    value: z.string(),
    changed_at: TimestampMs,
    /** The field the value was replaced in. */
    field_id: FieldId.optional(),
  }),
  "A previous password value.",
);
export type PasswordHistoryEntry = z.infer<typeof PasswordHistoryEntry>;

export const ItemLegacy = def(
  "ItemLegacy",
  z.object({
    v1_identifier: z.string().min(1).max(200),
    v1_category: z.string().max(100),
    v1_group_id: z.string().max(200).optional(),
    /** Original Quill Delta JSON of richText fields, keyed by field id. */
    rich_text_delta: z.record(FieldId, z.string()).optional(),
    /** v1 attachment references (S3 ETags, quotes kept) that did not resolve to a file. */
    attachment_refs: z.array(z.string().max(200)).max(500).optional(),
    /** v1 field objects that could not be mapped losslessly, verbatim. */
    raw_fields: z.array(z.record(z.string(), z.unknown())).max(500).optional(),
  }),
  "Liso v1 provenance (PLAN §8.4). Read-only after import.",
);
export type ItemLegacy = z.infer<typeof ItemLegacy>;

export const ItemRecord = def(
  "ItemRecord",
  z.object({
    type: z.literal("item"),
    schema: SchemaVersion,
    /** = record_id. */
    id: Uuid,
    template: ItemTemplateRef,
    title: z.string().max(500),
    /** Optional custom icon override (`brand:<slug>` or `icon:<name>`); omitted/null = automatic. */
    icon: IconName.nullable().optional(),
    fields: z.array(ItemField).max(500),
    urls: z.array(ItemUrl).max(100),
    /** Android package names / Apple bundle ids for app autofill. */
    app_ids: z.array(z.string().min(1).max(255)).max(100),
    tags: z.array(Tag).max(200),
    /** A `folder` record id in the same vault. */
    folder_id: Uuid.nullable(),
    favorite: z.boolean(),
    protected: z.boolean(),
    trashed_at: TimestampMs.nullable(),
    /** Markdown. */
    notes: z.string(),
    /** `file_manifest` record ids. */
    attachments: z.array(FileId).max(500),
    password_history: z.array(PasswordHistoryEntry).max(MAX_PASSWORD_HISTORY),
    created_at: TimestampMs,
    updated_at: TimestampMs,
    legacy: ItemLegacy.optional(),
    conflicts: Conflicts,
  }),
  "A vault item (login, card, note, ...).",
);
export type ItemRecord = z.infer<typeof ItemRecord>;

// ---------------------------------------------------------------------------------------------
// folder, vault_meta
// ---------------------------------------------------------------------------------------------

export const FolderRecord = def(
  "FolderRecord",
  z.object({
    type: z.literal("folder"),
    schema: SchemaVersion,
    id: Uuid,
    name: z.string().min(1).max(200),
    parent_id: Uuid.nullable(),
    icon: IconName.nullable(),
    color: HexColor.nullable(),
    created_at: TimestampMs,
    updated_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "A folder (v1 custom group).",
);
export type FolderRecord = z.infer<typeof FolderRecord>;

export const VaultMetaRecord = def(
  "VaultMetaRecord",
  z.object({
    type: z.literal("vault_meta"),
    schema: SchemaVersion,
    name: z.string().min(1).max(200),
    icon: IconName.nullable(),
    color: HexColor.nullable(),
    description: z.string().max(2000),
    updated_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "Vault name and look. Singleton: record_id `SINGLETON_RECORD_IDS.vault_meta`.",
);
export type VaultMetaRecord = z.infer<typeof VaultMetaRecord>;

// ---------------------------------------------------------------------------------------------
// template (user / customized templates), mirrors pack-formats `Template`
// ---------------------------------------------------------------------------------------------

export const AUTOFILL_ROLES = [
  "username",
  "email",
  "password",
  "newPassword",
  "totp",
  "url",
  "name",
  "givenName",
  "familyName",
  "phone",
  "address",
  "postalCode",
  "country",
  "cardholder",
  "cardNumber",
  "cardExpiry",
  "cardCvc",
  "birthDate",
] as const;
export const AutofillRole = def("AutofillRole", z.enum(AUTOFILL_ROLES));
export type AutofillRole = z.infer<typeof AutofillRole>;

export const TemplateFieldChoice = def(
  "TemplateFieldChoice",
  z.object({ label: z.string().max(80), value: z.string().max(80) }),
);
export const TemplateFieldValidation = def(
  "TemplateFieldValidation",
  z.object({ pattern: z.string().min(1).max(500), message: z.string().max(200).optional() }),
);
export const TemplateFieldLegacy = def(
  "TemplateFieldLegacy",
  z.object({ identifier: z.string().max(64), reserved: z.boolean().optional() }),
);
export const TemplateLegacy = def(
  "TemplateLegacy",
  z.object({ v1Category: z.string().max(40), reserved: z.boolean().optional() }),
);

export const TemplateDefinitionField = def(
  "TemplateDefinitionField",
  z.object({
    key: z
      .string()
      .regex(/^[a-z][a-z0-9_]{0,63}$/)
      .optional(),
    type: FieldType,
    label: z.string().max(80).optional(),
    hint: z.string().max(200).optional(),
    required: z.boolean().optional(),
    sensitive: z.boolean().optional(),
    masked: z.boolean().optional(),
    copyable: z.boolean().optional(),
    default: z.string().max(200).optional(),
    choices: z.array(TemplateFieldChoice).max(300).optional(),
    min: z.number().optional(),
    max: z.number().optional(),
    step: z.number().positive().optional(),
    validation: TemplateFieldValidation.optional(),
    generator: TemplateIdish.optional(),
    autofill: AutofillRole.optional(),
    legacy: TemplateFieldLegacy.optional(),
  }),
  "A template field, same shape as a pack template field (camelCase keys).",
);
export type TemplateDefinitionField = z.infer<typeof TemplateDefinitionField>;

export const TemplateDefinition = def(
  "TemplateDefinition",
  z.object({
    id: TemplateIdish.min(3),
    version: z.number().int().min(1),
    title: z.string().min(1).max(80),
    description: z.string().max(500).optional(),
    icon: IconName.optional(),
    category: z.string().max(40).optional(),
    primaryField: z
      .string()
      .regex(/^[a-z][a-z0-9_]{0,63}$/)
      .optional(),
    fields: z.array(TemplateDefinitionField).min(1).max(200),
    legacy: TemplateLegacy.optional(),
    schemaOnly: z.boolean().optional(),
  }),
  "A template, same shape as pack-formats `Template` so a pack template copies in as-is.",
);
export type TemplateDefinition = z.infer<typeof TemplateDefinition>;

export const TemplateRecord = def(
  "TemplateRecord",
  z.object({
    type: z.literal("template"),
    schema: SchemaVersion,
    id: Uuid,
    /** `definition.id` is `user.<id>`; items reference it with `pack_id: "user"`. */
    definition: TemplateDefinition,
    /** The pack template this one was customized from. */
    source: ItemTemplateRef.optional(),
    created_at: TimestampMs,
    updated_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "A user-made or customized template (v1 custom category).",
);
export type TemplateRecord = z.infer<typeof TemplateRecord>;

// ---------------------------------------------------------------------------------------------
// file_manifest
// ---------------------------------------------------------------------------------------------

export const FileManifestRecord = def(
  "FileManifestRecord",
  z.object({
    type: z.literal("file_manifest"),
    schema: SchemaVersion,
    /** = record_id. New contents get a new file_id; `name` and `folder_id` may change. */
    file_id: FileId,
    name: z.string().min(1).max(255),
    /**
     * Schema 2. A `folder` record id in the same vault; omitted (or null) at the vault root.
     * Schema 1 records have no folder_id and are at the root.
     */
    folder_id: Uuid.nullable().optional(),
    mime: z.string().min(1).max(255),
    /** Plaintext size in bytes. */
    size: z.number().int().nonnegative(),
    /** LISO2F chunk size (65536 for vault files). */
    chunk_size: z.number().int().min(1).max(16_777_216),
    /** WrappedKey (crypto-spec §4.1, slot `file-dek`, scope file_id) under the file-wrap key. */
    sealed_dek: B64Url.min(1).max(512),
    sha256_plaintext: Hex(64),
    created_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "Describes one encrypted file (LISO2F) and holds its wrapped DEK.",
);
export type FileManifestRecord = z.infer<typeof FileManifestRecord>;

// ---------------------------------------------------------------------------------------------
// installed_pack
// ---------------------------------------------------------------------------------------------

export const PackSource = def("PackSource", z.enum(["builtin", "gallery", "url", "file"]));
export type PackSource = z.infer<typeof PackSource>;

export const InstalledPackRecord = def(
  "InstalledPackRecord",
  z.object({
    type: z.literal("installed_pack"),
    schema: SchemaVersion,
    pack_id: PackIdish,
    version: SemVer,
    /** Gallery-reviewed commit the pack was installed from. */
    commit_sha: Hex(40).optional(),
    source: PackSource,
    source_url: z.string().max(2048).optional(),
    enabled: z.boolean(),
    /** Template ids the user edited; pack updates never overwrite them. */
    user_modified_templates: z.array(TemplateIdish).max(500),
    installed_at: TimestampMs,
    updated_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "A content pack installed in this vault (PLAN §7). One record per pack_id.",
);
export type InstalledPackRecord = z.infer<typeof InstalledPackRecord>;

// ---------------------------------------------------------------------------------------------
// Account-scoped records in the personal vault: generator_history, settings
// ---------------------------------------------------------------------------------------------

export const GeneratorMode = def("GeneratorMode", z.enum(["password", "passphrase", "pin"]));
export type GeneratorMode = z.infer<typeof GeneratorMode>;

export const GeneratorHistoryEntry = def(
  "GeneratorHistoryEntry",
  z.object({
    id: Uuid,
    value: z.string().max(1024),
    mode: GeneratorMode,
    created_at: TimestampMs,
    /** Host or app id the value was generated for, if known. */
    used_for: z.string().max(255).optional(),
  }),
);
export type GeneratorHistoryEntry = z.infer<typeof GeneratorHistoryEntry>;

export const GeneratorHistoryRecord = def(
  "GeneratorHistoryRecord",
  z.object({
    type: z.literal("generator_history"),
    schema: SchemaVersion,
    entries: z.array(GeneratorHistoryEntry).max(MAX_GENERATOR_HISTORY),
    updated_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "Generated values, newest first. Personal vault singleton.",
);
export type GeneratorHistoryRecord = z.infer<typeof GeneratorHistoryRecord>;

export const GeneratorSettings = def(
  "GeneratorSettings",
  z.object({
    mode: GeneratorMode,
    length: z.number().int().min(4).max(128),
    uppercase: z.boolean(),
    lowercase: z.boolean(),
    digits: z.boolean(),
    symbols: z.boolean(),
    avoid_ambiguous: z.boolean(),
    words: z.number().int().min(3).max(20),
    separator: z.string().max(3),
  }),
  "Generator defaults.",
);
export type GeneratorSettings = z.infer<typeof GeneratorSettings>;

export const SettingsRecord = def(
  "SettingsRecord",
  z.object({
    type: z.literal("settings"),
    schema: SchemaVersion,
    generator: GeneratorSettings,
    /** Auto-lock after this many idle seconds; 0 = never. */
    autolock_seconds: z.number().int().nonnegative(),
    /** Clear copied secrets after this many seconds; 0 = never. */
    clipboard_clear_seconds: z.number().int().nonnegative(),
    /** Other synced preferences, `<area>.<name>` keys, JSON values. Merged per key. */
    prefs: z.record(z.string().min(1).max(100), z.unknown()),
    updated_at: TimestampMs,
    conflicts: Conflicts,
  }),
  "Account settings that sync. Personal vault singleton.",
);
export type SettingsRecord = z.infer<typeof SettingsRecord>;

// ---------------------------------------------------------------------------------------------
// Payload union and codec
// ---------------------------------------------------------------------------------------------

export const RecordPayload = def(
  "RecordPayload",
  z.discriminatedUnion("type", [
    ItemRecord,
    FolderRecord,
    TemplateRecord,
    FileManifestRecord,
    VaultMetaRecord,
    InstalledPackRecord,
    GeneratorHistoryRecord,
    SettingsRecord,
  ]),
  "Decrypted plaintext of any vault record; `type` equals the record_type.",
);
export type RecordPayload = z.infer<typeof RecordPayload>;

export type RecordCodecErrorCode =
  | "invalid_json"
  | "invalid_record"
  | "type_mismatch"
  | "schema_too_new"
  | "too_large";

export class RecordCodecError extends Error {
  readonly code: RecordCodecErrorCode;
  /** For `schema_too_new`: the decoded JSON, to show read-only. */
  readonly raw: unknown;

  constructor(code: RecordCodecErrorCode, message: string, raw?: unknown) {
    super(message);
    this.name = "RecordCodecError";
    this.code = code;
    this.raw = raw;
  }
}

/**
 * Canonical JSON for record plaintexts: RFC 8785 (JCS) for the values records use. Keys sorted
 * by UTF-16 code units, no whitespace, `undefined` object members dropped, strings escaped as
 * `JSON.stringify` does, numbers in ECMAScript shortest form (`1`, `0.5`, `1e+21`, `1e-7`;
 * `-0` is `0`). Integers must be safe; NaN and infinities are rejected.
 */
export function canonicalRecordJson(value: unknown): string {
  if (value === null) return "null";
  switch (typeof value) {
    case "string":
      return JSON.stringify(value);
    case "boolean":
      return value ? "true" : "false";
    case "number":
      if (!Number.isFinite(value)) throw new Error("canonicalRecordJson: non-finite number");
      if (Number.isInteger(value) && !Number.isSafeInteger(value))
        throw new Error("canonicalRecordJson: integer outside the safe range");
      return JSON.stringify(value);
    case "object": {
      if (Array.isArray(value))
        return `[${value.map((v) => (v === undefined ? "null" : canonicalRecordJson(v))).join(",")}]`;
      const obj = value as Record<string, unknown>;
      const keys = Object.keys(obj)
        .filter((k) => obj[k] !== undefined)
        .sort();
      return `{${keys.map((k) => `${JSON.stringify(k)}:${canonicalRecordJson(obj[k])}`).join(",")}}`;
    }
    default:
      throw new Error(`canonicalRecordJson: unsupported value type ${typeof value}`);
  }
}

function checkSchema(json: unknown): void {
  if (json && typeof json === "object" && !Array.isArray(json)) {
    const o = json as Record<string, unknown>;
    const max = RECORD_SCHEMA_VERSIONS[o.type as VaultRecordType];
    if (max !== undefined && typeof o.schema === "number" && o.schema > max)
      throw new RecordCodecError(
        "schema_too_new",
        `${String(o.type)} schema ${o.schema} > supported ${max}; keep it read-only`,
        json,
      );
  }
}

/** Validates a decoded JSON value as a payload of `recordType` (if given). */
export function parseRecordPayload(json: unknown, recordType?: string): RecordPayload {
  checkSchema(json);
  const r = RecordPayload.safeParse(json);
  if (!r.success) throw new RecordCodecError("invalid_record", r.error.message);
  if (recordType !== undefined && r.data.type !== recordType)
    throw new RecordCodecError(
      "type_mismatch",
      `payload type ${r.data.type} != record_type ${recordType}`,
    );
  return r.data;
}

/** The plaintext bytes to encrypt: validated, canonical, size-checked. */
export function encodeRecordPlaintext(payload: RecordPayload): Uint8Array {
  const parsed = parseRecordPayload(payload);
  const bytes = new TextEncoder().encode(canonicalRecordJson(parsed));
  if (bytes.length > LIMITS.maxRecordPlaintextBytes)
    throw new RecordCodecError(
      "too_large",
      `record plaintext is ${bytes.length} bytes (max ${LIMITS.maxRecordPlaintextBytes}); move content to files`,
    );
  return bytes;
}

/** Parses decrypted plaintext bytes; checks the payload type against the AAD's record_type. */
export function decodeRecordPlaintext(bytes: Uint8Array, recordType: string): RecordPayload {
  if (bytes.length > LIMITS.maxRecordPlaintextBytes)
    throw new RecordCodecError("too_large", "record plaintext over the limit");
  let json: unknown;
  try {
    json = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes));
  } catch (e) {
    throw new RecordCodecError("invalid_json", String(e));
  }
  return parseRecordPayload(json, recordType);
}
