// SPDX-License-Identifier: Apache-2.0
import { z } from "zod";
import rules from "../data/rules.json" with { type: "json" };

export { rules };

export const PACK_FORMAT = "liso.pack";
export const PACK_FORMAT_VERSION = 1;
export const EXTENSION_NAME = "dev.liso";
export const PACK_DIR = "dev.liso";
export const PACK_FILE = "dev.liso/pack.json";
export const PLUGIN_SCHEMA_1_0 = "https://agent-plugins.org/schemas/1.0.0/plugin.schema.json";
export const MCP_SCHEMA_1_0 = "https://agent-plugins.org/schemas/1.0.0/mcp.schema.json";
export const MAX_FILES = rules.limits.maxFiles;
export const MAX_BYTES = rules.limits.maxBytes;

/** The 24 field types of Liso v1 (docs/PLAN.md §8.1), kept with their v1 names. */
export const V1_FIELD_TYPES = [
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
] as const;

/** Field types new in v2. */
export const V2_FIELD_TYPES = [
  "passkey",
  "sshKey",
  "file",
  "hotp",
  "cardNumber",
  "monthYear",
  "secretText",
] as const;

export const FIELD_TYPES = [...V1_FIELD_TYPES, ...V2_FIELD_TYPES] as const;
export type FieldType = (typeof FIELD_TYPES)[number];

/** Layout-only field types: they hold no value and need no key. */
export const LAYOUT_FIELD_TYPES = ["section", "divider", "spacer"] as const;

/** Field types whose values are secret by default (masked, excluded from previews and logs). */
export const SENSITIVE_FIELD_TYPES = [
  "mnemonicSeed",
  "password",
  "totp",
  "pin",
  "passkey",
  "sshKey",
  "hotp",
  "cardNumber",
  "secretText",
] as const;

/** Item ids (templates, blueprints, policies, importers, audits, themes, cli plugins). */
export const ItemId = z
  .string()
  .min(3)
  .max(96)
  .regex(/^[a-z0-9][a-z0-9-]*(\.[A-Za-z0-9][A-Za-z0-9_-]*)+$/);

/** Pack ids: reverse-domain, lowercase. */
export const PackId = z
  .string()
  .min(3)
  .max(96)
  .regex(/^[a-z0-9][a-z0-9-]*(\.[a-z0-9][a-z0-9-]*)+$/);

export const FieldKey = z
  .string()
  .min(1)
  .max(64)
  .regex(/^[a-z][a-z0-9_]*$/);

export const Title = z.string().min(1).max(80);
export const Text = z.string().max(500);
export const LongText = z.string().max(4000);

/** A built-in icon name, or a path to an SVG in dev.liso/looks/icons/. */
export const IconRef = z
  .string()
  .min(1)
  .max(128)
  .regex(/^([a-z0-9][a-z0-9-]*|looks\/icons\/[A-Za-z0-9._-]+\.svg)$/);

export const HexColor = z.string().regex(/^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$/);

/** A registrable host name (lowercase ASCII or punycode, no port, no wildcard). */
export const DomainName = z
  .string()
  .min(3)
  .max(253)
  .regex(/^(?=.{3,253}$)([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9]$/);

export const HttpsUrl = z
  .string()
  .max(2048)
  .regex(/^https:\/\/[a-z0-9.-]+(:[0-9]{1,5})?(\/[^\s]*)?$/);

export const SemVer = z
  .string()
  .regex(/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$/);
