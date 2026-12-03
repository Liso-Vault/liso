import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { buildContractsJsonSchema } from "../scripts/json-schema.ts";
import {
  canonicalJson,
  ENDPOINTS,
  fromB64Url,
  schemasByName,
  signingString,
  toB64Url,
} from "../src/index.ts";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const samples = JSON.parse(readFileSync(join(root, "fixtures/samples.json"), "utf8")) as {
  valid: Record<string, unknown[]>;
  invalid: Record<string, unknown[]>;
};
const canonical = JSON.parse(readFileSync(join(root, "fixtures/canonical.json"), "utf8")) as {
  purpose: string;
  statement: never;
  expected: string;
}[];

describe("shared fixtures", () => {
  for (const [name, list] of Object.entries(samples.valid)) {
    it(`${name}: valid samples round-trip`, () => {
      const schema = schemasByName.get(name);
      expect(schema, `schema ${name} is registered`).toBeDefined();
      for (const sample of list) {
        const parsed = schema!.parse(sample);
        expect(JSON.parse(JSON.stringify(parsed))).toEqual(sample);
      }
    });
  }
  for (const [name, list] of Object.entries(samples.invalid)) {
    it(`${name}: invalid samples are rejected`, () => {
      const schema = schemasByName.get(name)!;
      for (const sample of list) expect(schema.safeParse(sample).success).toBe(false);
    });
  }

  it("every registered schema is covered by a sample (directly or through a union)", () => {
    const covered = new Set(Object.keys(samples.valid));
    const doc = buildContractsJsonSchema();
    const defs = doc.$defs as Record<string, { oneOf?: { $ref: string }[] }>;
    for (const [name, s] of Object.entries(defs)) {
      if (covered.has(name) && s.oneOf) {
        for (const b of s.oneOf) covered.add(b.$ref.replace("#/$defs/", ""));
      }
    }
    const missing = [...schemasByName.keys()].filter((n) => !covered.has(n));
    expect(missing).toEqual([]);
  });
});

describe("canonical signing bytes", () => {
  it("matches the shared vectors", () => {
    for (const c of canonical)
      expect(signingString(c.purpose as never, c.statement)).toBe(c.expected);
  });
  it("sorts keys, drops undefined, rejects floats", () => {
    expect(canonicalJson({ b: 1, a: [true, null], c: undefined })).toBe('{"a":[true,null],"b":1}');
    expect(() => canonicalJson(1.5)).toThrow();
  });
  it("base64url round-trips", () => {
    const b = Uint8Array.from([0, 251, 255, 1, 2]);
    expect(toB64Url(b)).toBe("APv_AQI");
    expect(fromB64Url(toB64Url(b))).toEqual(b);
  });
});

describe("endpoint table", () => {
  it("names only registered schemas", () => {
    for (const e of ENDPOINTS as readonly { request?: string; response: string }[]) {
      if (e.request) expect(schemasByName.has(e.request), e.request).toBe(true);
      if (!["binary", "websocket"].includes(e.response))
        expect(schemasByName.has(e.response), e.response).toBe(true);
    }
  });
  it("committed JSON Schema is up to date", () => {
    const committed = JSON.parse(
      readFileSync(join(root, "json-schema/contracts.schema.json"), "utf8"),
    );
    expect(committed).toEqual(JSON.parse(JSON.stringify(buildContractsJsonSchema())));
  });
});
