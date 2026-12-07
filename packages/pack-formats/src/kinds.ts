// SPDX-License-Identifier: Apache-2.0
/** Schemas for each pack kind under `dev.liso/`. */
import { z } from "zod";
import {
  DomainName,
  FIELD_TYPES,
  FieldKey,
  HexColor,
  HttpsUrl,
  IconRef,
  ItemId,
  LongText,
  rules,
  Text,
  Title,
} from "./common.ts";
import { Predicate } from "./predicate.ts";

// ---------------------------------------------------------------- templates

/** What autofill may use a field for (a hint; the client decides). */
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

export const Choice = z.strictObject({ label: z.string().max(80), value: z.string().max(80) });

export const TemplateField = z.strictObject({
  /** Stable key; required for every type except section, divider and spacer. */
  key: FieldKey.optional(),
  type: z.enum(FIELD_TYPES),
  label: z.string().max(80).optional(),
  hint: z.string().max(200).optional(),
  required: z.boolean().optional(),
  /** Secret value: encrypted like all fields, but also masked, kept out of previews and logs. */
  sensitive: z.boolean().optional(),
  /** Hidden behind dots until revealed (defaults to `sensitive`). */
  masked: z.boolean().optional(),
  copyable: z.boolean().optional(),
  /** A default value. Never a secret: pack-check scans it. */
  default: z.string().max(200).optional(),
  choices: z.array(Choice).max(300).optional(),
  min: z.number().optional(),
  max: z.number().optional(),
  step: z.number().positive().optional(),
  validation: z
    .strictObject({
      pattern: z.string().min(1).max(rules.limits.maxRegexLength),
      message: z.string().max(200).optional(),
    })
    .optional(),
  /** A generator policy id (`policies/`), for password-like fields. */
  generator: ItemId.optional(),
  autofill: z.enum(AUTOFILL_ROLES).optional(),
  /** Where this field came from in Liso v1 (`identifier`, `reserved`). */
  legacy: z
    .strictObject({ identifier: z.string().max(64), reserved: z.boolean().optional() })
    .optional(),
});
export type TemplateField = z.infer<typeof TemplateField>;

export const Template = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title,
  description: Text.optional(),
  icon: IconRef.optional(),
  category: z.string().max(40).optional(),
  /** The field shown under the title in lists (v1 `significant`). */
  primaryField: FieldKey.optional(),
  fields: z.array(TemplateField).min(1).max(200),
  /** Liso v1 category this template stands for (`liso.v1.<category>`). */
  legacy: z
    .strictObject({ v1Category: z.string().max(40), reserved: z.boolean().optional() })
    .optional(),
  /** Schema only: the client can show items but not create them yet. */
  schemaOnly: z.boolean().optional(),
});
export type Template = z.infer<typeof Template>;

// ---------------------------------------------------------------- blueprints

export type BlueprintFolder = {
  name: string;
  icon?: string | undefined;
  children?: BlueprintFolder[] | undefined;
};
export const BlueprintFolder: z.ZodType<BlueprintFolder> = z.lazy(() =>
  z.strictObject({
    name: z
      .string()
      .min(1)
      .max(60)
      .regex(/^[^/\\]+$/),
    icon: IconRef.optional(),
    children: z.array(BlueprintFolder).max(50).optional(),
  }),
);

export const Blueprint = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title,
  description: Text.optional(),
  icon: IconRef.optional(),
  folders: z.array(BlueprintFolder).max(50).optional(),
  /** Placeholder items: a title, a template and a checklist. Never values. */
  items: z
    .array(
      z.strictObject({
        title: Title,
        template: ItemId,
        folder: z.string().max(200).optional(),
        tags: z.array(z.string().min(1).max(40)).max(20).optional(),
        checklist: z.array(z.string().min(1).max(200)).max(30).optional(),
      }),
    )
    .max(200)
    .optional(),
  smartViews: z
    .array(
      z.strictObject({
        id: z
          .string()
          .regex(/^[a-z0-9][a-z0-9-]*$/)
          .max(60),
        title: Title,
        icon: IconRef.optional(),
        where: Predicate,
      }),
    )
    .max(50)
    .optional(),
});
export type Blueprint = z.infer<typeof Blueprint>;

// ---------------------------------------------------------------- domains

export const AppId = z.strictObject({
  platform: z.enum(["android", "ios", "macos", "windows"]),
  id: z
    .string()
    .min(3)
    .max(150)
    .regex(/^[A-Za-z][A-Za-z0-9_-]*(\.[A-Za-z0-9_-]+)+$/),
  domain: DomainName,
});

export const FormHint = z.strictObject({
  domain: DomainName,
  path: z
    .string()
    .max(200)
    .regex(/^\/[A-Za-z0-9._~/-]*$/)
    .optional(),
  fields: z
    .array(
      z.strictObject({
        selector: z
          .string()
          .min(1)
          .max(200)
          .regex(/^[A-Za-z0-9 _#.\-[\]="':>*^$|~,()]+$/),
        /** Only ever selects or labels a field; never changes where values are sent. */
        action: z.enum(["select", "label"]),
        role: z.enum(AUTOFILL_ROLES).optional(),
        label: z.string().max(80).optional(),
      }),
    )
    .min(1)
    .max(30),
});

export const Domains = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title.optional(),
  equivalences: z
    .array(
      z.strictObject({
        id: z
          .string()
          .regex(/^[a-z0-9][a-z0-9-]*$/)
          .max(60),
        owner: z.string().min(1).max(100),
        domains: z.array(DomainName).min(2).max(100),
      }),
    )
    .max(500)
    .optional(),
  apps: z.array(AppId).max(2000).optional(),
  formHints: z.array(FormHint).max(500).optional(),
  passwordChange: z
    .array(z.strictObject({ domain: DomainName, url: HttpsUrl }))
    .max(5000)
    .optional(),
  rules: z.array(z.strictObject({
    domains: z.array(DomainName).min(1).max(100),
    folder: z.string().trim().min(1).max(80),
    tags: z.array(z.string().trim().min(1).max(50)).min(1).max(12),
  })).max(100).optional(),
  twoFactor: z
    .array(
      z.strictObject({
        domain: DomainName,
        methods: z.array(z.enum(["totp", "webauthn", "sms", "email", "push", "hardware"])).min(1),
        docs: HttpsUrl.optional(),
      }),
    )
    .max(5000)
    .optional(),
});
export type Domains = z.infer<typeof Domains>;

// ---------------------------------------------------------------- policies

/** A wordlist ref: `name` (this pack's wordlists/name.txt) or `<pack-id>/<name>`. */
export const WordlistRef = z
  .string()
  .max(140)
  .regex(/^([a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+\/)?[a-z0-9][a-z0-9_-]*$/);

const Range = z.strictObject({
  min: z.number().int().min(1),
  max: z.number().int().max(1024),
  default: z.number().int(),
});

export const Policy = z.union([
  z.strictObject({
    id: ItemId,
    version: z.number().int().min(1),
    title: Title,
    description: Text.optional(),
    kind: z.literal("password"),
    length: Range,
    lower: z.boolean(),
    upper: z.boolean(),
    digits: z.boolean(),
    symbols: z.boolean(),
    symbolSet: z
      .string()
      .min(1)
      .max(64)
      .regex(/^[!-/:-@[-`{-~]+$/)
      .optional(),
    excludeAmbiguous: z.boolean().optional(),
    minEach: z.number().int().min(0).max(8).optional(),
  }),
  z.strictObject({
    id: ItemId,
    version: z.number().int().min(1),
    title: Title,
    description: Text.optional(),
    kind: z.literal("passphrase"),
    wordlist: WordlistRef,
    words: Range,
    separator: z.string().max(3),
    capitalize: z.boolean().optional(),
    includeNumber: z.boolean().optional(),
  }),
  z.strictObject({
    id: ItemId,
    version: z.number().int().min(1),
    title: Title,
    description: Text.optional(),
    kind: z.literal("pin"),
    length: Range,
  }),
]);
export type Policy = z.infer<typeof Policy>;

// ---------------------------------------------------------------- importers

export const Transform = z.union([
  z.enum(
    rules.transforms.filter((t) => !rules.transformsWithArg.includes(t)) as [string, ...string[]],
  ),
  z.strictObject({
    name: z.enum(rules.transformsWithArg as [string, ...string[]]),
    arg: z.string().max(20),
  }),
]);

/** A column name (CSV) or a relative JSON path such as `login.uris[*].uri` or `fields[?name=x].value`. */
export const SourcePath = z.string().min(1).max(200);

export type ValueSource =
  | {
      from: string | string[];
      transforms?: Array<z.infer<typeof Transform>> | undefined;
      default?: string | undefined;
    }
  | { const: string }
  | {
      concat: ValueSource[];
      sep?: string | undefined;
      transforms?: Array<z.infer<typeof Transform>> | undefined;
    }
  | { lookup: { from: string; in: string; key: string; value: string } };

export const ValueSource: z.ZodType<ValueSource> = z.lazy(() =>
  z.union([
    z.strictObject({
      from: z.union([SourcePath, z.array(SourcePath).min(1).max(10)]),
      transforms: z.array(Transform).max(8).optional(),
      default: z.string().max(200).optional(),
    }),
    z.strictObject({ const: z.string().max(200) }),
    z.strictObject({
      concat: z.array(ValueSource).min(1).max(8),
      sep: z.string().max(10).optional(),
      transforms: z.array(Transform).max(8).optional(),
    }),
    z.strictObject({
      lookup: z.strictObject({
        from: SourcePath,
        in: SourcePath,
        key: SourcePath,
        value: SourcePath,
      }),
    }),
  ]),
);

export type ImportCondition =
  | { and: ImportCondition[] }
  | { or: ImportCondition[] }
  | { not: ImportCondition }
  | { eq: { path: string; value: string } }
  | { in: { path: string; values: string[] } }
  | { exists: string }
  | { startsWith: { path: string; value: string } };

export const ImportCondition: z.ZodType<ImportCondition> = z.lazy(() =>
  z.union([
    z.strictObject({ and: z.array(ImportCondition).min(1).max(16) }),
    z.strictObject({ or: z.array(ImportCondition).min(1).max(16) }),
    z.strictObject({ not: ImportCondition }),
    z.strictObject({ eq: z.strictObject({ path: SourcePath, value: z.string().max(200) }) }),
    z.strictObject({
      in: z.strictObject({ path: SourcePath, values: z.array(z.string().max(200)).min(1).max(50) }),
    }),
    z.strictObject({ exists: SourcePath }),
    z.strictObject({
      startsWith: z.strictObject({ path: SourcePath, value: z.string().max(200) }),
    }),
  ]),
);

export const ImportRule = z.strictObject({
  when: ImportCondition.optional(),
  /** Template id the item is created from. */
  template: ItemId,
  title: ValueSource,
  folder: ValueSource.optional(),
  tags: ValueSource.optional(),
  favorite: ValueSource.optional(),
  createdAt: ValueSource.optional(),
  updatedAt: ValueSource.optional(),
  fields: z.record(FieldKey, ValueSource),
  /**
   * An array of `{name, value}` objects turned into custom fields (JSON, or a CSV cell holding
   * JSON). `when` keeps only matching objects; `sensitive` marks matching ones masked. Both are
   * conditions on the object itself.
   */
  customFields: z
    .strictObject({
      from: SourcePath,
      name: SourcePath,
      value: SourcePath,
      when: ImportCondition.optional(),
      sensitive: ImportCondition.optional(),
    })
    .optional(),
  /** CSV: what happens to columns no rule maps (default `customFields`). */
  unmapped: z.enum(["customFields", "drop"]).optional(),
  skip: z.boolean().optional(),
});

export const Importer = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title,
  source: z.string().min(1).max(60),
  description: Text.optional(),
  format: z.enum(["csv", "json"]),
  /**
   * The file is a zip the client opens first (1PUX, Proton Pass, Dashlane): the entry it reads,
   * matched by full path or by file name in any folder.
   */
  container: z
    .strictObject({ type: z.literal("zip"), entry: z.string().min(1).max(100) })
    .optional(),
  csv: z
    .strictObject({
      delimiter: z.enum([",", ";", "\t", "|"]).optional(),
      caseInsensitive: z.boolean().optional(),
    })
    .optional(),
  json: z.strictObject({ root: z.string().min(1).max(200) }).optional(),
  /** How the client recognises a file (header columns or JSON paths that must exist). */
  detect: z
    .strictObject({
      columns: z.array(z.string().min(1).max(80)).max(30).optional(),
      paths: z.array(SourcePath).max(10).optional(),
    })
    .optional(),
  rules: z.array(ImportRule).min(1).max(30),
});
export type Importer = z.infer<typeof Importer>;

// ---------------------------------------------------------------- audits

export const Audit = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title,
  description: Text,
  severity: z.enum(["critical", "high", "medium", "low", "info"]),
  /** Short advice shown with each finding. */
  fix: Text.optional(),
  /** Only items made from these templates (default: all). */
  templates: z.array(ItemId).max(100).optional(),
  where: Predicate,
});
export type Audit = z.infer<typeof Audit>;

// ---------------------------------------------------------------- looks

export const THEME_TOKENS = [
  "background",
  "surface",
  "surfaceVariant",
  "primary",
  "primaryVariant",
  "onPrimary",
  "secondary",
  "text",
  "textMuted",
  "border",
  "danger",
  "warning",
  "success",
  "gradientStart",
  "gradientEnd",
] as const;

export const Theme = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title,
  description: Text.optional(),
  brightness: z.enum(["dark", "light"]),
  default: z.boolean().optional(),
  /** The theme with the other brightness that pairs with this one. */
  pair: ItemId.optional(),
  tokens: z.strictObject(
    Object.fromEntries(
      THEME_TOKENS.map((t) => [
        t,
        ["gradientStart", "gradientEnd", "secondary", "surfaceVariant", "primaryVariant"].includes(
          t,
        )
          ? HexColor.optional()
          : HexColor,
      ]),
    ) as Record<(typeof THEME_TOKENS)[number], typeof HexColor>,
  ),
  radius: z.number().int().min(0).max(32).optional(),
});
export type Theme = z.infer<typeof Theme>;

// ---------------------------------------------------------------- cli plugins

export const CliPlugin = z.strictObject({
  id: ItemId,
  version: z.number().int().min(1),
  title: Title,
  description: Text.optional(),
  /** The program `liso run` starts (a bare name looked up on PATH, never a shell line). */
  command: z
    .string()
    .min(1)
    .max(64)
    .regex(/^[A-Za-z0-9._-]+$/),
  template: ItemId,
  env: z
    .array(
      z.strictObject({
        name: z
          .string()
          .max(64)
          .regex(/^[A-Z_][A-Z0-9_]*$/),
        field: FieldKey,
        optional: z.boolean().optional(),
      }),
    )
    .max(30)
    .optional(),
  flags: z
    .array(
      z.strictObject({
        flag: z
          .string()
          .max(64)
          .regex(/^--?[A-Za-z0-9][A-Za-z0-9-]*$/),
        field: FieldKey,
        optional: z.boolean().optional(),
      }),
    )
    .max(30)
    .optional(),
  docs: HttpsUrl.optional(),
});
export type CliPlugin = z.infer<typeof CliPlugin>;

export const KIND_SCHEMAS = {
  templates: Template,
  blueprints: Blueprint,
  domains: Domains,
  policies: Policy,
  importers: Importer,
  audits: Audit,
  "looks/themes": Theme,
  "cli-plugins": CliPlugin,
} as const;

export { LongText };
