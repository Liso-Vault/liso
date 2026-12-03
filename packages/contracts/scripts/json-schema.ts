import { z } from "zod";
import {
  ENDPOINTS,
  LIMITS,
  PROTOCOL_VERSION,
  RECORD_SCHEMA_VERSIONS,
  SINGLETON_RECORD_IDS,
  WS_CLOSE,
} from "../src/index.ts";
import { contractsRegistry } from "../src/registry.ts";

export type JsonSchema = Record<string, unknown>;

/** One JSON Schema document with every registered contract under `$defs`. */
export function buildContractsJsonSchema(): JsonSchema {
  const out = z.toJSONSchema(contractsRegistry, {
    uri: (id) => `#/$defs/${id}`,
    unrepresentable: "any",
  }) as { schemas: Record<string, JsonSchema> };
  const defs: Record<string, JsonSchema> = {};
  for (const name of Object.keys(out.schemas).sort()) {
    const { $schema: _s, $id: _i, ...rest } = out.schemas[name] as JsonSchema;
    defs[name] = stripClosedObjects(rest) as JsonSchema;
  }
  return {
    $schema: "https://json-schema.org/draft/2020-12/schema",
    $id: "https://liso.dev/schemas/contracts/v1.json",
    title: "Liso v2 sync contracts (wire protocol v1)",
    "x-protocol": PROTOCOL_VERSION,
    "x-limits": LIMITS,
    "x-ws-close": WS_CLOSE,
    "x-endpoints": ENDPOINTS,
    $defs: defs,
  };
}

/**
 * The decrypted record plaintexts: `RecordPayload` and every schema it references, as its own
 * document (`json-schema/records.schema.json`).
 */
export function buildRecordsJsonSchema(): JsonSchema {
  const all = buildContractsJsonSchema().$defs as Record<string, JsonSchema>;
  const keep = new Set<string>();
  const visit = (name: string) => {
    if (keep.has(name)) return;
    keep.add(name);
    const walk = (node: unknown): void => {
      if (Array.isArray(node)) node.forEach(walk);
      else if (node && typeof node === "object") {
        for (const [k, v] of Object.entries(node)) {
          if (k === "$ref" && typeof v === "string") visit(v.replace("#/$defs/", ""));
          else walk(v);
        }
      }
    };
    walk(all[name]);
  };
  visit("RecordPayload");
  visit("VaultRecordType");
  const defs: Record<string, JsonSchema> = {};
  for (const name of [...keep].sort()) defs[name] = all[name] as JsonSchema;
  return {
    $schema: "https://json-schema.org/draft/2020-12/schema",
    $id: "https://liso.dev/schemas/records/v1.json",
    title: "Liso v2 decrypted record payloads",
    $ref: "#/$defs/RecordPayload",
    "x-schema-versions": RECORD_SCHEMA_VERSIONS,
    "x-singleton-record-ids": SINGLETON_RECORD_IDS,
    "x-max-plaintext-bytes": LIMITS.maxRecordPlaintextBytes,
    $defs: defs,
  };
}

/** Drop `additionalProperties: false` so readers tolerate fields added by newer servers. */
function stripClosedObjects(node: unknown): unknown {
  if (Array.isArray(node)) return node.map(stripClosedObjects);
  if (node && typeof node === "object") {
    const out: Record<string, unknown> = {};
    for (const [k, v] of Object.entries(node)) {
      if (k === "additionalProperties" && v === false) continue;
      out[k] = stripClosedObjects(v);
    }
    return out;
  }
  return node;
}
