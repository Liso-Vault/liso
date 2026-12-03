// SPDX-License-Identifier: Apache-2.0
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import {
  Audit,
  Blueprint,
  FIELD_TYPES,
  Importer,
  ISSUE_CODES,
  PackManifest,
  publicSuffix,
  rules,
  SCHEMAS,
  type SchemaName,
  Template,
  toJsonSchema,
  V1_FIELD_TYPES,
} from "../src/index.ts";

const root = join(import.meta.dirname, "..");

describe("JSON Schema export", () => {
  for (const name of Object.keys(SCHEMAS) as SchemaName[])
    it(`${name}.schema.json is up to date (run pnpm gen)`, () => {
      const onDisk = JSON.parse(readFileSync(join(root, "schemas", `${name}.schema.json`), "utf8"));
      expect(onDisk).toEqual(toJsonSchema(name));
    });

  it("uses only the keywords the Dart validator implements", () => {
    const supported = new Set([
      "$schema",
      "$id",
      "$ref",
      "$defs",
      "title",
      "type",
      "properties",
      "required",
      "additionalProperties",
      "propertyNames",
      "items",
      "minItems",
      "maxItems",
      "enum",
      "const",
      "minLength",
      "maxLength",
      "pattern",
      "minimum",
      "maximum",
      "exclusiveMinimum",
      "exclusiveMaximum",
      "anyOf",
      "oneOf",
      "allOf",
    ]);
    const walk = (s: unknown, inProps = false): void => {
      if (Array.isArray(s)) {
        for (const x of s) walk(x);
        return;
      }
      if (!s || typeof s !== "object") return;
      for (const [k, v] of Object.entries(s)) {
        if (inProps) walk(v);
        else {
          expect(supported, `keyword ${k}`).toContain(k);
          walk(v, k === "properties" || k === "$defs");
        }
      }
    };
    for (const name of Object.keys(SCHEMAS) as SchemaName[]) walk(toJsonSchema(name));
  });
});

describe("format", () => {
  it("keeps all 24 v1 field types", () => {
    expect(V1_FIELD_TYPES).toHaveLength(24);
    for (const t of ["passkey", "sshKey", "file"]) expect(FIELD_TYPES).toContain(t);
  });

  it("issue codes are unique", () => {
    expect(new Set(ISSUE_CODES).size).toBe(ISSUE_CODES.length);
  });

  it("shared regexes compile", () => {
    for (const p of rules.secretPatterns) expect(() => new RegExp(p.pattern)).not.toThrow();
    expect(rules.limits.maxFiles).toBe(400);
    expect(rules.limits.maxBytes).toBe(10 * 1024 * 1024);
    expect(publicSuffix("www.bbc.co.uk")).toBe("co.uk");
  });

  it("blueprints cannot carry values", () => {
    const r = Blueprint.safeParse({
      id: "a.b",
      version: 1,
      title: "x",
      items: [{ title: "x", template: "a.c", value: "s" }],
    });
    expect(r.success).toBe(false);
  });

  it("audits accept only the predicate language", () => {
    const ok = { id: "a.b", version: 1, title: "x", description: "d", severity: "low" };
    expect(
      Audit.safeParse({ ...ok, where: { gt: [{ age: "updatedAt" }, { value: 365 }] } }).success,
    ).toBe(true);
    expect(Audit.safeParse({ ...ok, where: { regex: ["x", ".*"] } }).success).toBe(false);
    expect(Audit.safeParse({ ...ok, where: { eq: [{ code: "1" }, { value: 1 }] } }).success).toBe(
      false,
    );
  });

  it("importers accept only listed transforms", () => {
    const base = { id: "a.b", version: 1, title: "x", source: "s", format: "csv" };
    const rule = (t: unknown) => ({
      ...base,
      rules: [
        { template: "a.c", title: { from: "n" }, fields: { x: { from: "y", transforms: [t] } } },
      ],
    });
    expect(Importer.safeParse(rule("trim")).success).toBe(true);
    expect(Importer.safeParse(rule({ name: "split", arg: ";" })).success).toBe(true);
    expect(Importer.safeParse(rule("exec")).success).toBe(false);
    expect(Importer.safeParse(rule({ name: "trim", arg: "x" })).success).toBe(false);
  });

  it("templates and pack manifests parse", () => {
    expect(
      Template.safeParse({
        id: "liso.v1.login",
        version: 1,
        title: "Login",
        fields: [{ key: "u", type: "textField" }],
      }).success,
    ).toBe(true);
    expect(
      PackManifest.safeParse({
        format: "liso.pack",
        version: 2,
        id: "a.b",
        title: "x",
        summary: "",
        icon: "x",
        kinds: {},
      }).success,
    ).toBe(false);
  });
});
