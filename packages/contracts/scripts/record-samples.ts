// Record payload samples and merge vectors. Imported by samples.ts, which writes
// fixtures/samples.json (per-schema samples), fixtures/records.json and fixtures/merge-vectors.json.
// Merge vector expectations are written by hand here, never computed by merge.ts.
import { canonicalRecordJson, SINGLETON_RECORD_IDS } from "../src/records.ts";

type Obj = Record<string, unknown>;
const clone = <T>(v: T): T => JSON.parse(JSON.stringify(v)) as T;
/** Deep-clones `v` and applies `f` to the copy. */
const edit = <T>(v: T, f: (c: T) => void): T => {
  const c = clone(v);
  f(c);
  return c;
};

const T = 1764662400000;
const ITEM_ID = "0193a5c0-0000-7abc-8def-000000000001";
const ITEM2_ID = "0193a5c0-0000-7abc-8def-000000000002";
const FOLDER_ID = "0193a5c1-0000-7abc-8def-000000000001";
const FOLDER2_ID = "0193a5c1-0000-7abc-8def-000000000002";
const TEMPLATE_ID = "0193a5c2-0000-7abc-8def-000000000001";
const FILE_ID = "0193a5b4-1111-7abc-8def-0123456789ab";
const FILE2_ID = "0193a5b4-2222-7abc-8def-0123456789ab";
const GEN1 = "0193a5c3-0000-7abc-8def-000000000001";
const GEN2 = "0193a5c3-0000-7abc-8def-000000000002";
const GEN3 = "0193a5c3-0000-7abc-8def-000000000003";
const GEN4 = "0193a5c3-0000-7abc-8def-000000000004";

// ---------------------------------------------------------------- values

export const totp = {
  secret: "JBSWY3DPEHPK3PXP",
  algorithm: "sha1",
  digits: 6,
  period: 30,
  issuer: "Example",
  label: "ada@example.com",
};
export const hotp = { secret: "GEZDGNBVGY3TQOJQ", algorithm: "sha256", digits: 8, counter: 7 };
export const address = {
  street1: "1 Infinite Loop",
  street2: "Suite 2",
  city: "Cupertino",
  state: "CA",
  zip: "95014",
  country: "US",
};
export const coordinates = { lat: 14.5995, lng: 120.9842 };
export const passkey = {
  credential_id: "AQIDBAUGBwgJCgsMDQ4PEA",
  rp_id: "example.com",
  rp_name: "Example",
  user_handle: "dXNlci0x",
  user_name: "ada@example.com",
  user_display_name: "Ada",
  private_key: "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQg",
  algorithm: -7,
  sign_count: 0,
  discoverable: true,
  created_at: T,
};
export const sshKey = {
  private_key:
    "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----\n",
  public_key: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample ada@laptop",
  fingerprint: "SHA256:47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU",
  key_type: "ed25519",
  comment: "ada@laptop",
};

/** One field of every type, in a fixed order. */
export const allFields: Obj[] = [
  { type: "section", id: "s_login", label: "Login", sensitive: false },
  {
    type: "textField",
    id: "username",
    label: "Username",
    sensitive: false,
    section: "s_login",
    value: "ada",
  },
  {
    type: "password",
    id: "password",
    label: "Password",
    sensitive: true,
    section: "s_login",
    value: "correct horse",
  },
  { type: "totp", id: "otp", sensitive: true, value: totp },
  { type: "hotp", id: "hotp", sensitive: true, value: hotp },
  { type: "divider", id: "d1", sensitive: false },
  { type: "mnemonicSeed", id: "seed", sensitive: true, value: "abandon ability able" },
  { type: "textArea", id: "memo", sensitive: false, value: "line 1\nline 2" },
  { type: "richText", id: "rich", sensitive: false, value: "**bold** text" },
  { type: "address", id: "addr", sensitive: false, value: address },
  { type: "date", id: "dob", sensitive: false, value: "1815-12-10" },
  { type: "time", id: "alarm", sensitive: false, value: "07:30" },
  { type: "datetime", id: "met", sensitive: false, value: "2026-12-02T09:15:00+08:00" },
  { type: "phone", id: "phone", sensitive: false, value: "+639171234567" },
  { type: "email", id: "email", sensitive: false, value: "ada@example.com" },
  { type: "url", id: "homepage", sensitive: false, value: "https://example.com" },
  { type: "pin", id: "pin", sensitive: true, value: "0420" },
  { type: "choices", id: "plan", sensitive: false, value: "pro" },
  { type: "coordinates", id: "where", sensitive: false, value: coordinates },
  { type: "spacer", id: "sp1", sensitive: false },
  { type: "tags", id: "labels", sensitive: false, value: ["red", "blue"] },
  { type: "number", id: "acct", sensitive: false, value: "007" },
  { type: "passport", id: "passport", sensitive: true, value: "P1234567" },
  { type: "toggle", id: "two_fa", sensitive: false, value: true },
  { type: "slider", id: "volume", sensitive: false, value: 30.5 },
  { type: "passkey", id: "pk", sensitive: true, value: passkey },
  { type: "sshKey", id: "ssh", sensitive: true, value: sshKey },
  { type: "file", id: "scan", sensitive: false, value: FILE_ID },
  { type: "cardNumber", id: "card", sensitive: true, value: "4111111111111111" },
  { type: "monthYear", id: "expiry", sensitive: false, value: "2029-08" },
  { type: "secretText", id: "note_secret", sensitive: true, value: "shh" },
];

// ---------------------------------------------------------------- records

export const itemFull = {
  type: "item",
  schema: 1,
  id: ITEM_ID,
  template: { pack_id: "dev.liso.core-vault", template_id: "liso.v1.login", template_version: 1 },
  title: "Example account",
  fields: allFields,
  urls: [
    { url: "https://example.com/login", match: "domain" },
    { url: "https://accounts.example.com", match: "host" },
  ],
  app_ids: ["com.example.app"],
  tags: ["work", "shared"],
  folder_id: FOLDER_ID,
  favorite: true,
  protected: false,
  trashed_at: null,
  notes: "# Notes\n\nRecovery codes are in the safe.",
  attachments: [FILE_ID],
  password_history: [
    { value: "old-2", changed_at: T - 1000, field_id: "password" },
    { value: "old-1", changed_at: T - 2000, field_id: "password" },
  ],
  created_at: T - 10000,
  updated_at: T,
  legacy: {
    v1_identifier: "a1b2c3",
    v1_category: "login",
    v1_group_id: "personal",
    rich_text_delta: {
      rich: '[{"insert":"bold","attributes":{"bold":true}},{"insert":" text\\n"}]',
    },
    attachment_refs: ['"9b2cf535f27731c974343645a3985328"'],
    raw_fields: [{ identifier: "x", type: "unknownType", data: { value: "kept" } }],
  },
  conflicts: [{ path: ["title"], base: "Example", local: "Example account", remote: "Ex" }],
};

export const itemMinimal = {
  type: "item",
  schema: 1,
  id: ITEM2_ID,
  template: { pack_id: "user", template_id: `user.${TEMPLATE_ID}`, template_version: 2 },
  title: "",
  fields: [],
  urls: [],
  app_ids: [],
  tags: [],
  folder_id: null,
  favorite: false,
  protected: true,
  trashed_at: T,
  notes: "",
  attachments: [],
  password_history: [],
  created_at: T,
  updated_at: T,
};

export const folder = {
  type: "folder",
  schema: 1,
  id: FOLDER_ID,
  name: "Personal",
  parent_id: null,
  icon: "folder",
  color: "#3366FF",
  created_at: T,
  updated_at: T,
};
export const subfolder = {
  ...folder,
  id: FOLDER2_ID,
  name: "Banking",
  parent_id: FOLDER_ID,
  icon: null,
  color: null,
};

export const templateDefinition = {
  id: `user.${TEMPLATE_ID}`,
  version: 2,
  title: "Gym membership",
  description: "Member card and door PIN",
  icon: "dumbbell",
  category: "membership",
  primaryField: "member_no",
  fields: [
    { type: "section", label: "Card" },
    { key: "member_no", type: "textField", label: "Member number", required: true, copyable: true },
    { key: "door_pin", type: "pin", label: "Door PIN", sensitive: true, masked: true },
    {
      key: "tier",
      type: "choices",
      label: "Tier",
      default: "basic",
      choices: [
        { label: "Basic", value: "basic" },
        { label: "Gold", value: "gold" },
      ],
    },
    { key: "visits", type: "slider", min: 0, max: 10, step: 0.5 },
    {
      key: "email",
      type: "email",
      autofill: "email",
      validation: { pattern: "^.+@.+$", message: "Enter an email" },
      hint: "Login email",
      legacy: { identifier: "email", reserved: true },
    },
    { key: "password", type: "password", generator: "liso.strong" },
  ],
  legacy: { v1Category: "membership", reserved: false },
  schemaOnly: false,
};
export const template = {
  type: "template",
  schema: 1,
  id: TEMPLATE_ID,
  definition: templateDefinition,
  source: {
    pack_id: "dev.liso.core-vault",
    template_id: "liso.v1.membership",
    template_version: 1,
  },
  created_at: T,
  updated_at: T,
};

export const fileManifest = {
  type: "file_manifest",
  schema: 2,
  file_id: FILE_ID,
  name: "passport-scan.pdf",
  folder_id: FOLDER_ID,
  mime: "application/pdf",
  size: 482133,
  chunk_size: 65536,
  sealed_dek: "AQEEdms6MQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
  sha256_plaintext: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  created_at: T,
};

/** A schema 1 manifest (before folders): no folder_id, so it sits at the vault root. */
export const fileManifestV1 = (() => {
  const { folder_id: _f, ...rest } = fileManifest;
  return { ...rest, schema: 1 };
})();

export const vaultMeta = {
  type: "vault_meta",
  schema: 1,
  name: "Family",
  icon: "home",
  color: "#22AA66",
  description: "Shared household logins",
  updated_at: T,
};

export const installedPack = {
  type: "installed_pack",
  schema: 1,
  pack_id: "dev.liso.core-vault",
  version: "1.2.0",
  commit_sha: "0123456789abcdef0123456789abcdef01234567",
  source: "gallery",
  enabled: true,
  user_modified_templates: ["liso.v1.login"],
  installed_at: T - 5000,
  updated_at: T,
};
export const installedPackFile = {
  type: "installed_pack",
  schema: 1,
  pack_id: "com.example.devtools",
  version: "0.1.0-beta.1",
  source: "url",
  source_url: "https://example.com/devtools.zip",
  enabled: false,
  user_modified_templates: [],
  installed_at: T,
  updated_at: T,
};

export const generatorHistory = {
  type: "generator_history",
  schema: 1,
  entries: [
    {
      id: GEN2,
      value: "tidy-otter-canal-41",
      mode: "passphrase",
      created_at: T,
      used_for: "example.com",
    },
    { id: GEN1, value: "x9$Kq!2mZ", mode: "password", created_at: T - 1000 },
  ],
  updated_at: T,
};

export const generatorSettings = {
  mode: "password",
  length: 20,
  uppercase: true,
  lowercase: true,
  digits: true,
  symbols: true,
  avoid_ambiguous: false,
  words: 4,
  separator: "-",
};
export const settings = {
  type: "settings",
  schema: 1,
  generator: generatorSettings,
  autolock_seconds: 300,
  clipboard_clear_seconds: 30,
  prefs: { "ui.theme": "dark", "autofill.inline": true, "security.watchtower": { breach: true } },
  updated_at: T,
};

export const recordSamples: { name: string; record_id: string; payload: Obj }[] = [
  { name: "item: every field type", record_id: ITEM_ID, payload: itemFull },
  { name: "item: minimal, trashed, user template", record_id: ITEM2_ID, payload: itemMinimal },
  { name: "folder", record_id: FOLDER_ID, payload: folder },
  { name: "folder: nested, no look", record_id: FOLDER2_ID, payload: subfolder },
  { name: "template", record_id: TEMPLATE_ID, payload: template },
  { name: "file_manifest", record_id: FILE_ID, payload: fileManifest },
  { name: "file_manifest: schema 1, no folder", record_id: FILE_ID, payload: fileManifestV1 },
  { name: "vault_meta", record_id: SINGLETON_RECORD_IDS.vault_meta, payload: vaultMeta },
  {
    name: "installed_pack: gallery",
    record_id: "0193a5c4-0000-7abc-8def-000000000001",
    payload: installedPack,
  },
  {
    name: "installed_pack: url",
    record_id: "0193a5c4-0000-7abc-8def-000000000002",
    payload: installedPackFile,
  },
  {
    name: "generator_history",
    record_id: SINGLETON_RECORD_IDS.generator_history,
    payload: generatorHistory,
  },
  { name: "settings", record_id: SINGLETON_RECORD_IDS.settings, payload: settings },
];

/** Samples keyed by schema name, merged into fixtures/samples.json `valid`. */
export const recordValid: Record<string, unknown[]> = {
  RecordPayload: recordSamples.map((s) => s.payload),
  ItemRecord: [itemFull, itemMinimal],
  ItemField: allFields,
  FolderRecord: [folder, subfolder],
  TemplateRecord: [template],
  FileManifestRecord: [fileManifest, fileManifestV1],
  VaultMetaRecord: [vaultMeta],
  InstalledPackRecord: [installedPack, installedPackFile],
  GeneratorHistoryRecord: [generatorHistory],
  SettingsRecord: [settings],
  TotpValue: [totp, { secret: "JBSWY3DP", algorithm: "sha512", digits: 8, period: 60 }],
  HotpValue: [hotp],
  AddressValue: [address, {}],
  CoordinatesValue: [coordinates, { lat: -33, lng: 151 }],
  PasskeyValue: [passkey],
  SshKeyValue: [sshKey],
  ItemTemplateRef: [itemFull.template],
  ItemUrl: itemFull.urls,
  PasswordHistoryEntry: [...itemFull.password_history, { value: "x", changed_at: 0 }],
  ItemLegacy: [itemFull.legacy, { v1_identifier: "seed", v1_category: "cryptoWallet" }],
  RecordConflict: [
    ...itemFull.conflicts,
    { path: ["fields", "password"], base: { a: 1 } },
    { path: ["folder_id"] },
  ],
  TemplateDefinition: [templateDefinition],
  TemplateDefinitionField: templateDefinition.fields,
  TemplateFieldChoice: [{ label: "Basic", value: "basic" }],
  TemplateFieldValidation: [{ pattern: "^\\d+$" }],
  TemplateFieldLegacy: [{ identifier: "email", reserved: true }],
  TemplateLegacy: [{ v1Category: "login" }],
  GeneratorHistoryEntry: generatorHistory.entries,
  GeneratorSettings: [generatorSettings],
  VaultRecordType: [
    "item",
    "folder",
    "template",
    "file_manifest",
    "vault_meta",
    "installed_pack",
    "generator_history",
    "settings",
  ],
  FieldType: ["section", "mnemonicSeed", "sshKey", "monthYear"],
  OtpAlgorithm: ["sha1", "sha256", "sha512"],
  UrlMatch: ["domain", "host", "exact", "never"],
  AutofillRole: ["username", "newPassword", "cardExpiry"],
  PackSource: ["builtin", "gallery", "url", "file"],
  GeneratorMode: ["password", "passphrase", "pin"],
};

export const recordInvalid: Record<string, unknown[]> = {
  RecordPayload: [
    { ...folder, type: "login" },
    edit(folder, (f: Obj) => {
      delete f.schema;
    }),
    { ...folder, id: "not-a-uuid" },
    { ...itemMinimal, fields: [{ type: "date", id: "d", sensitive: false, value: "10/12/1815" }] },
    { ...itemMinimal, fields: [{ type: "totp", id: "t", sensitive: true, value: "JBSWY3DP" }] },
    { ...itemMinimal, fields: [{ type: "bogus", id: "b", sensitive: false, value: "x" }] },
    { ...itemMinimal, urls: [{ url: "https://a.example", match: "regex" }] },
    { ...fileManifest, sha256_plaintext: "E3B0" },
  ],
  TotpValue: [
    { ...totp, secret: "jbsw y3dp" },
    { ...totp, digits: 4 },
  ],
  ItemFieldMonthYear: [{ type: "monthYear", id: "e", sensitive: false, value: "2029-13" }],
};

// ---------------------------------------------------------------- codec fixtures

/** Number formatting vectors for canonicalRecordJson (ECMAScript shortest form). */
const numberCases: { value: number; expected: string }[] = [
  0, 1, -1, 30, 0.5, 1.25, -3.75, 0.1, 30.5, 123456.789, 0.000001, 1e-7, 2.5e-7, 5e-324,
  4503599627370495.5, 1.0000000000000002, 9007199254740991, -9007199254740991, 14.5995,
].map((value) => ({ value, expected: canonicalRecordJson(value) }));

export const recordFixtures = {
  records: recordSamples.map((s) => ({
    name: s.name,
    record_type: s.payload.type as string,
    record_id: s.record_id,
    payload: s.payload,
    canonical: canonicalRecordJson(s.payload),
  })),
  numbers: numberCases,
  /** Values canonicalRecordJson must reject. JSON can't carry NaN/Infinity; these are unsafe integers. */
  rejected_numbers: [9007199254740992, 1e21, -1e300],
  key_order: {
    value: {
      b: 1,
      a: { d: [3, { z: null, y: "é" }], c: '\u0001\n"' },
      B: true,
      é: 0,
      "10": 1,
      "9": 2,
    },
    expected: canonicalRecordJson({
      b: 1,
      a: { d: [3, { z: null, y: "é" }], c: '\u0001\n"' },
      B: true,
      é: 0,
      "10": 1,
      "9": 2,
    }),
  },
};

// ---------------------------------------------------------------- merge vectors

interface Item extends Obj {
  id: string;
  title: string;
  fields: Obj[];
  urls: { url: string; match: string }[];
  app_ids: string[];
  tags: string[];
  folder_id: string | null;
  favorite: boolean;
  trashed_at: number | null;
  notes: string;
  attachments: string[];
  password_history: Obj[];
  created_at: number;
  updated_at: number;
  conflicts?: unknown[];
}
const baseItem: Item & { fields: Obj[] } = {
  type: "item",
  schema: 1,
  id: ITEM_ID,
  template: { pack_id: "dev.liso.core-vault", template_id: "liso.v1.login", template_version: 1 },
  title: "Mail",
  fields: [
    { type: "textField", id: "username", label: "Username", sensitive: false, value: "ada" },
    { type: "password", id: "password", label: "Password", sensitive: true, value: "p1" },
    { type: "textField", id: "recovery", label: "Recovery", sensitive: false, value: "r1" },
  ],
  urls: [{ url: "https://mail.example.com", match: "domain" }],
  app_ids: [],
  tags: ["a", "b"],
  folder_id: FOLDER_ID,
  favorite: false,
  protected: false,
  trashed_at: null,
  notes: "n0",
  attachments: [],
  password_history: [{ value: "p0", changed_at: T - 100 }],
  created_at: T - 1000,
  updated_at: T,
};
const item = (f?: (c: Item) => void): Item => edit(baseItem, f ?? (() => {}));
const fld = (c: Item, id: string): Obj => c.fields.find((x) => x.id === id) as Obj;

interface Vector {
  name: string;
  base: Obj | null;
  local: Obj;
  remote: Obj;
  expected?: Obj;
  conflicts?: Obj[];
  error?: boolean;
}

const v: Vector[] = [];
const add = (x: Vector) => v.push(x);

add({
  name: "item: nothing changed",
  base: item(),
  local: item(),
  remote: item(),
  expected: item(),
  conflicts: [],
});
add({
  name: "item: only local changed title",
  base: item(),
  local: item((c) => {
    c.title = "Mail (L)";
    c.updated_at = T + 1;
  }),
  remote: item(),
  expected: item((c) => {
    c.title = "Mail (L)";
    c.updated_at = T + 1;
  }),
  conflicts: [],
});
add({
  name: "item: only remote changed title",
  base: item(),
  local: item(),
  remote: item((c) => {
    c.title = "Mail (R)";
    c.updated_at = T + 2;
  }),
  expected: item((c) => {
    c.title = "Mail (R)";
    c.updated_at = T + 2;
  }),
  conflicts: [],
});
add({
  name: "item: both set the same title",
  base: item(),
  local: item((c) => {
    c.title = "Same";
    c.updated_at = T + 1;
  }),
  remote: item((c) => {
    c.title = "Same";
    c.updated_at = T + 2;
  }),
  expected: item((c) => {
    c.title = "Same";
    c.updated_at = T + 2;
  }),
  conflicts: [],
});
{
  const conflict = { path: ["title"], base: "Mail", local: "Mail L", remote: "Mail R" };
  add({
    name: "item: title conflict keeps local and records remote",
    base: item(),
    local: item((c) => {
      c.title = "Mail L";
      c.updated_at = T + 5;
    }),
    remote: item((c) => {
      c.title = "Mail R";
      c.updated_at = T + 3;
    }),
    expected: item((c) => {
      c.title = "Mail L";
      c.updated_at = T + 5;
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
add({
  name: "item: different fields edited on each side",
  base: item(),
  local: item((c) => {
    fld(c, "username").value = "ada.l";
  }),
  remote: item((c) => {
    fld(c, "password").value = "p2";
  }),
  expected: item((c) => {
    fld(c, "username").value = "ada.l";
    fld(c, "password").value = "p2";
  }),
  conflicts: [],
});
{
  const conflict = { path: ["fields", "password", "value"], base: "p1", local: "pL", remote: "pR" };
  add({
    name: "item: same field value conflict",
    base: item(),
    local: item((c) => {
      fld(c, "password").value = "pL";
    }),
    remote: item((c) => {
      fld(c, "password").value = "pR";
    }),
    expected: item((c) => {
      fld(c, "password").value = "pL";
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
add({
  name: "item: label edited locally, value remotely, same field",
  base: item(),
  local: item((c) => {
    fld(c, "username").label = "Login";
  }),
  remote: item((c) => {
    fld(c, "username").value = "ada.r";
  }),
  expected: item((c) => {
    fld(c, "username").label = "Login";
    fld(c, "username").value = "ada.r";
  }),
  conflicts: [],
});
add({
  name: "item: optional label removed locally, sensitive flipped remotely",
  base: item(),
  local: item((c) => {
    delete fld(c, "recovery").label;
  }),
  remote: item((c) => {
    fld(c, "recovery").sensitive = true;
  }),
  expected: item((c) => {
    delete fld(c, "recovery").label;
    fld(c, "recovery").sensitive = true;
  }),
  conflicts: [],
});
{
  const lf = { type: "email", id: "email", sensitive: false, value: "l@example.com" };
  const rf = { type: "pin", id: "pin", sensitive: true, value: "1234" };
  add({
    name: "item: fields added on both sides keep their positions",
    base: item(),
    // local inserts after username, remote appends after recovery
    local: item((c) => {
      c.fields.splice(1, 0, lf);
    }),
    remote: item((c) => {
      c.fields.push(rf);
    }),
    expected: item((c) => {
      c.fields.splice(1, 0, lf);
      c.fields.push(rf);
    }),
    conflicts: [],
  });
}
add({
  name: "item: field deleted remotely, untouched locally",
  base: item(),
  local: item(),
  remote: item((c) => {
    c.fields = c.fields.filter((x) => x.id !== "recovery");
  }),
  expected: item((c) => {
    c.fields = c.fields.filter((x) => x.id !== "recovery");
  }),
  conflicts: [],
});
{
  const conflict = {
    path: ["fields", "recovery"],
    base: baseItem.fields[2],
    local: { ...baseItem.fields[2], value: "r2" },
  };
  add({
    name: "item: field deleted remotely but edited locally keeps the edit",
    base: item(),
    local: item((c) => {
      fld(c, "recovery").value = "r2";
    }),
    remote: item((c) => {
      c.fields = c.fields.filter((x) => x.id !== "recovery");
    }),
    expected: item((c) => {
      fld(c, "recovery").value = "r2";
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
{
  const conflict = {
    path: ["fields", "recovery"],
    base: baseItem.fields[2],
    remote: { ...baseItem.fields[2], value: "r3" },
  };
  add({
    name: "item: field deleted locally but edited remotely keeps the edit",
    base: item(),
    local: item((c) => {
      c.fields = c.fields.filter((x) => x.id !== "recovery");
    }),
    remote: item((c) => {
      fld(c, "recovery").value = "r3";
    }),
    expected: item((c) => {
      fld(c, "recovery").value = "r3";
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
{
  const localField = {
    type: "totp",
    id: "recovery",
    label: "Recovery",
    sensitive: true,
    value: { secret: "JBSWY3DP", algorithm: "sha1", digits: 6, period: 30 },
  };
  const remoteField = { ...baseItem.fields[2], value: "r9" };
  const conflict = {
    path: ["fields", "recovery"],
    base: baseItem.fields[2],
    local: localField,
    remote: remoteField,
  };
  add({
    name: "item: field type changed locally, value changed remotely: whole-field conflict",
    base: item(),
    local: item((c) => {
      c.fields[2] = localField;
    }),
    remote: item((c) => {
      c.fields[2] = remoteField;
    }),
    expected: item((c) => {
      c.fields[2] = localField;
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
add({
  name: "item: field type changed locally only",
  base: item(),
  local: item((c) => {
    c.fields[2] = { type: "password", id: "recovery", sensitive: true, value: "r1" };
  }),
  remote: item((c) => {
    c.notes = "n1";
  }),
  expected: item((c) => {
    c.fields[2] = { type: "password", id: "recovery", sensitive: true, value: "r1" };
    c.notes = "n1";
  }),
  conflicts: [],
});
add({
  name: "item: remote reorders fields, local edits a value",
  base: item(),
  local: item((c) => {
    fld(c, "username").value = "ada.l";
  }),
  remote: item((c) => {
    c.fields.reverse();
  }),
  expected: item((c) => {
    fld(c, "username").value = "ada.l";
    c.fields.reverse();
  }),
  conflicts: [],
});
add({
  name: "item: both add the same new field identically",
  base: item(),
  local: item((c) => {
    c.fields.push({ type: "url", id: "web", sensitive: false, value: "https://x.example" });
  }),
  remote: item((c) => {
    c.fields.push({ type: "url", id: "web", sensitive: false, value: "https://x.example" });
  }),
  expected: item((c) => {
    c.fields.push({ type: "url", id: "web", sensitive: false, value: "https://x.example" });
  }),
  conflicts: [],
});
{
  const lf = { type: "url", id: "web", sensitive: false, value: "https://l.example" };
  const rf = { type: "url", id: "web", sensitive: false, value: "https://r.example" };
  const conflict = { path: ["fields", "web"], local: lf, remote: rf };
  add({
    name: "item: both add the same field id with different values",
    base: item(),
    local: item((c) => {
      c.fields.push(lf);
    }),
    remote: item((c) => {
      c.fields.push(rf);
    }),
    expected: item((c) => {
      c.fields.push(lf);
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
add({
  name: "item: tags merge as a set",
  base: item(),
  local: item((c) => {
    c.tags = ["a", "b", "c"];
  }),
  remote: item((c) => {
    c.tags = ["b", "d"];
  }),
  expected: item((c) => {
    c.tags = ["b", "c", "d"];
  }),
  conflicts: [],
});
add({
  name: "item: app_ids and attachments merge as sets",
  base: item((c) => {
    c.app_ids = ["com.a"];
    c.attachments = [FILE_ID];
  }),
  local: item((c) => {
    c.app_ids = ["com.a", "com.l"];
    c.attachments = [];
  }),
  remote: item((c) => {
    c.app_ids = ["com.r", "com.a"];
    c.attachments = [FILE_ID, FILE2_ID];
  }),
  expected: item((c) => {
    c.app_ids = ["com.a", "com.l", "com.r"];
    c.attachments = [FILE2_ID];
  }),
  conflicts: [],
});
add({
  name: "item: tags field value merges as a set",
  base: item((c) => {
    c.fields.push({ type: "tags", id: "labels", sensitive: false, value: ["x", "y"] });
  }),
  local: item((c) => {
    c.fields.push({ type: "tags", id: "labels", sensitive: false, value: ["x", "y", "l"] });
  }),
  remote: item((c) => {
    c.fields.push({ type: "tags", id: "labels", sensitive: false, value: ["y", "r"] });
  }),
  expected: item((c) => {
    c.fields.push({ type: "tags", id: "labels", sensitive: false, value: ["y", "l", "r"] });
  }),
  conflicts: [],
});
add({
  name: "item: urls keyed by url",
  base: item(),
  local: item((c) => {
    c.urls[0]!.match = "host";
  }),
  remote: item((c) => {
    c.urls.push({ url: "https://m.example.com", match: "exact" });
  }),
  expected: item((c) => {
    c.urls[0]!.match = "host";
    c.urls.push({ url: "https://m.example.com", match: "exact" });
  }),
  conflicts: [],
});
{
  const conflict = {
    path: ["urls", "https://mail.example.com", "match"],
    base: "domain",
    local: "host",
    remote: "never",
  };
  add({
    name: "item: url match conflict",
    base: item(),
    local: item((c) => {
      c.urls[0]!.match = "host";
    }),
    remote: item((c) => {
      c.urls[0]!.match = "never";
    }),
    expected: item((c) => {
      c.urls[0]!.match = "host";
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
add({
  name: "item: trashed remotely",
  base: item(),
  local: item((c) => {
    c.notes = "n1";
  }),
  remote: item((c) => {
    c.trashed_at = T + 50;
  }),
  expected: item((c) => {
    c.notes = "n1";
    c.trashed_at = T + 50;
  }),
  conflicts: [],
});
add({
  name: "item: trashed on both sides keeps the earlier time",
  base: item(),
  local: item((c) => {
    c.trashed_at = T + 70;
  }),
  remote: item((c) => {
    c.trashed_at = T + 50;
  }),
  expected: item((c) => {
    c.trashed_at = T + 50;
  }),
  conflicts: [],
});
add({
  name: "item: restored on one side, re-trashed on the other keeps it trashed",
  base: item((c) => {
    c.trashed_at = T + 10;
  }),
  local: item(),
  remote: item((c) => {
    c.trashed_at = T + 90;
  }),
  expected: item((c) => {
    c.trashed_at = T + 90;
  }),
  conflicts: [],
});
add({
  name: "item: favorite remotely, notes locally",
  base: item(),
  local: item((c) => {
    c.notes = "n-local";
  }),
  remote: item((c) => {
    c.favorite = true;
  }),
  expected: item((c) => {
    c.notes = "n-local";
    c.favorite = true;
  }),
  conflicts: [],
});
{
  const conflict = { path: ["folder_id"], base: FOLDER_ID, remote: FOLDER2_ID };
  add({
    name: "item: folder_id conflict with local null omits null in the conflict",
    base: item(),
    local: item((c) => {
      c.folder_id = null;
    }),
    remote: item((c) => {
      c.folder_id = FOLDER2_ID;
    }),
    expected: item((c) => {
      c.folder_id = null;
      c.conflicts = [conflict];
    }),
    conflicts: [conflict],
  });
}
add({
  name: "item: password history unions, sorts newest first, honors deletions",
  base: item((c) => {
    c.password_history = [
      { value: "p0", changed_at: T - 100 },
      { value: "pz", changed_at: T - 900 },
    ];
  }),
  local: item((c) => {
    c.password_history = [
      { value: "pl", changed_at: T + 1, field_id: "password" },
      { value: "p0", changed_at: T - 100 },
    ];
  }),
  remote: item((c) => {
    c.password_history = [
      { value: "pr", changed_at: T + 2 },
      { value: "p0", changed_at: T - 100 },
      { value: "pz", changed_at: T - 900 },
    ];
  }),
  expected: item((c) => {
    c.password_history = [
      { value: "pr", changed_at: T + 2 },
      { value: "pl", changed_at: T + 1, field_id: "password" },
      { value: "p0", changed_at: T - 100 },
    ];
  }),
  conflicts: [],
});
{
  const titleC = { path: ["title"], local: "L", remote: "R" };
  const fieldC = {
    path: ["fields", "username"],
    local: { ...baseItem.fields[0], value: "l" },
    remote: { ...baseItem.fields[0], value: "r" },
  };
  add({
    name: "item: no base (two-way): equal parts merge, differing parts conflict",
    base: null,
    local: item((c) => {
      c.title = "L";
      fld(c, "username").value = "l";
      c.tags = ["a"];
      c.updated_at = T + 1;
    }),
    remote: item((c) => {
      c.title = "R";
      fld(c, "username").value = "r";
      c.tags = ["z"];
      c.created_at = T - 2000;
    }),
    expected: item((c) => {
      c.title = "L";
      fld(c, "username").value = "l";
      c.tags = ["a", "z"];
      c.updated_at = T + 1;
      c.created_at = T - 2000;
      c.conflicts = [fieldC, titleC];
    }),
    conflicts: [fieldC, titleC],
  });
}
{
  const c1 = { path: ["notes"], base: "x", local: "y", remote: "z" };
  const c2 = { path: ["title"], local: "a", remote: "b" };
  add({
    name: "item: prior conflicts: resolved ones drop, others carry over",
    base: item((c) => {
      c.conflicts = [c1];
    }),
    local: item(), // user resolved c1 here
    remote: item((c) => {
      c.conflicts = [c1, c2];
    }),
    expected: item((c) => {
      c.conflicts = [c2];
    }),
    conflicts: [],
  });
}
{
  const notesC = { path: ["notes"], base: "n0", local: "nl", remote: "nr" };
  const pwC = { path: ["fields", "password", "value"], base: "p1", local: "pl", remote: "pr" };
  const urlC = {
    path: ["urls", "https://mail.example.com", "match"],
    base: "domain",
    local: "exact",
    remote: "host",
  };
  add({
    name: "item: several conflicts come out in key order",
    base: item(),
    local: item((c) => {
      c.notes = "nl";
      fld(c, "password").value = "pl";
      c.urls[0]!.match = "exact";
    }),
    remote: item((c) => {
      c.notes = "nr";
      fld(c, "password").value = "pr";
      c.urls[0]!.match = "host";
    }),
    expected: item((c) => {
      c.notes = "nl";
      fld(c, "password").value = "pl";
      c.urls[0]!.match = "exact";
      c.conflicts = [pwC, notesC, urlC];
    }),
    conflicts: [pwC, notesC, urlC],
  });
}
add({
  name: "item: different ids is an error",
  base: item(),
  local: item(),
  remote: item((c) => {
    c.id = ITEM2_ID;
  }),
  error: true,
});
add({
  name: "item vs folder is an error",
  base: null,
  local: item(),
  remote: folder,
  error: true,
});

// folder
{
  const conflict = { path: ["name"], base: "Personal", local: "Home", remote: "Private" };
  add({
    name: "folder: name conflict, color from remote",
    base: folder,
    local: { ...folder, name: "Home", updated_at: T + 1 },
    remote: { ...folder, name: "Private", color: "#FF0000", updated_at: T + 2 },
    expected: {
      ...folder,
      name: "Home",
      color: "#FF0000",
      updated_at: T + 2,
      conflicts: [conflict],
    },
    conflicts: [conflict],
  });
}
add({
  name: "folder: moved remotely, icon cleared locally",
  base: folder,
  local: { ...folder, icon: null },
  remote: { ...folder, parent_id: FOLDER2_ID },
  expected: { ...folder, icon: null, parent_id: FOLDER2_ID },
  conflicts: [],
});

// template
{
  const ld = { ...templateDefinition, version: 3, title: "Gym (L)" };
  const rd = { ...templateDefinition, version: 3, title: "Gym (R)" };
  const conflict = { path: ["definition"], base: templateDefinition, local: ld, remote: rd };
  add({
    name: "template: definition merges as a whole",
    base: template,
    local: { ...template, definition: ld },
    remote: { ...template, definition: rd },
    expected: { ...template, definition: ld, conflicts: [conflict] },
    conflicts: [conflict],
  });
}

// file_manifest
add({
  name: "file_manifest: unchanged",
  base: fileManifest,
  local: fileManifest,
  remote: fileManifest,
  expected: fileManifest,
  conflicts: [],
});
add({
  name: "file_manifest: renamed remotely",
  base: fileManifest,
  local: fileManifest,
  remote: { ...fileManifest, name: "scan.pdf" },
  expected: { ...fileManifest, name: "scan.pdf" },
  conflicts: [],
});
add({
  name: "file_manifest: renamed locally, moved remotely",
  base: fileManifest,
  local: { ...fileManifest, name: "scan.pdf" },
  remote: { ...fileManifest, folder_id: FOLDER2_ID },
  expected: { ...fileManifest, name: "scan.pdf", folder_id: FOLDER2_ID },
  conflicts: [],
});
add({
  name: "file_manifest: moved to the root remotely",
  base: fileManifest,
  local: fileManifest,
  remote: fileManifestRoot(),
  expected: fileManifestRoot(),
  conflicts: [],
});
{
  const conflict = { path: ["folder_id"], base: FOLDER_ID, local: FOLDER2_ID };
  add({
    name: "file_manifest: moved locally, moved to the root remotely",
    base: fileManifest,
    local: { ...fileManifest, folder_id: FOLDER2_ID },
    remote: fileManifestRoot(),
    expected: { ...fileManifest, folder_id: FOLDER2_ID, conflicts: [conflict] },
    conflicts: [conflict],
  });
}
add({
  name: "file_manifest: schema 1 base, renamed locally (root as null), moved remotely",
  base: fileManifestV1,
  local: { ...fileManifestV1, schema: 2, name: "scan.pdf", folder_id: null },
  remote: { ...fileManifestV1, schema: 2, folder_id: FOLDER2_ID },
  expected: { ...fileManifestV1, schema: 2, name: "scan.pdf", folder_id: FOLDER2_ID },
  conflicts: [],
});
add({
  name: "file_manifest: schema 1 on both sides, moved locally",
  base: fileManifestV1,
  local: { ...fileManifestV1, schema: 2, folder_id: FOLDER_ID },
  remote: fileManifestV1,
  expected: { ...fileManifestV1, schema: 2, folder_id: FOLDER_ID },
  conflicts: [],
});

/** A schema 2 manifest at the vault root (folder_id omitted). */
function fileManifestRoot(): Obj {
  return { ...fileManifestV1, schema: 2 };
}

// vault_meta
add({
  name: "vault_meta: description locally, name remotely",
  base: vaultMeta,
  local: { ...vaultMeta, description: "d-local", updated_at: T + 9 },
  remote: { ...vaultMeta, name: "Household", updated_at: T + 4 },
  expected: { ...vaultMeta, description: "d-local", name: "Household", updated_at: T + 9 },
  conflicts: [],
});

// installed_pack
add({
  name: "installed_pack: version locally, enabled and modified templates remotely",
  base: installedPack,
  local: {
    ...installedPack,
    version: "1.3.0",
    commit_sha: "fedcba9876543210fedcba9876543210fedcba98",
  },
  remote: {
    ...installedPack,
    enabled: false,
    user_modified_templates: ["liso.v1.login", "liso.v1.note"],
  },
  expected: {
    ...installedPack,
    version: "1.3.0",
    commit_sha: "fedcba9876543210fedcba9876543210fedcba98",
    enabled: false,
    user_modified_templates: ["liso.v1.login", "liso.v1.note"],
  },
  conflicts: [],
});
add({
  name: "installed_pack: different pack ids is an error",
  base: installedPack,
  local: installedPack,
  remote: { ...installedPack, pack_id: "dev.liso.other" },
  error: true,
});

// generator_history
{
  const e1 = generatorHistory.entries[1]!;
  const e2 = generatorHistory.entries[0]!;
  const e3 = { id: GEN3, value: "local-new", mode: "password", created_at: T + 10 };
  const e4 = { id: GEN4, value: "remote-new", mode: "pin", created_at: T + 5 };
  add({
    name: "generator_history: union by id, newest first, deletions win",
    base: generatorHistory,
    local: { ...generatorHistory, entries: [e3, e2, e1], updated_at: T + 10 },
    remote: { ...generatorHistory, entries: [e4, e2], updated_at: T + 5 }, // e1 deleted remotely
    expected: { ...generatorHistory, entries: [e3, e4, e2], updated_at: T + 10 },
    conflicts: [],
  });
}

// settings
{
  const conflict = { path: ["prefs", "ui.theme"], base: "dark", local: "light", remote: "system" };
  add({
    name: "settings: generator and prefs merge per key",
    base: settings,
    local: {
      ...settings,
      generator: { ...generatorSettings, length: 24 },
      prefs: { ...settings.prefs, "ui.theme": "light", "ui.density": "compact" },
    },
    remote: {
      ...settings,
      generator: { ...generatorSettings, symbols: false },
      autolock_seconds: 60,
      prefs: {
        "ui.theme": "system",
        "autofill.inline": true,
        "security.watchtower": { breach: true },
        "x.new": 1,
      },
    },
    expected: {
      ...settings,
      generator: { ...generatorSettings, length: 24, symbols: false },
      autolock_seconds: 60,
      prefs: {
        "autofill.inline": true,
        "security.watchtower": { breach: true },
        "ui.density": "compact",
        "ui.theme": "light",
        "x.new": 1,
      },
      conflicts: [conflict],
    },
    conflicts: [conflict],
  });
}
add({
  name: "settings: pref deleted locally, untouched remotely",
  base: settings,
  local: { ...settings, prefs: { "ui.theme": "dark", "autofill.inline": true } },
  remote: settings,
  expected: { ...settings, prefs: { "ui.theme": "dark", "autofill.inline": true } },
  conflicts: [],
});

export const mergeVectors = v.map((x) => clone(x));
