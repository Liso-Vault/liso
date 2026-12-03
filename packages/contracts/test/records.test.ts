import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { buildRecordsJsonSchema } from "../scripts/json-schema.ts";
import {
  canonicalRecordJson,
  decodeRecordPlaintext,
  encodeRecordPlaintext,
  FIELD_TYPES,
  LIMITS,
  MergeError,
  mergeRecord,
  mergeRecordJson,
  parseRecordPayload,
  RECORD_SCHEMA_VERSIONS,
  RECORD_TYPES,
  RecordCodecError,
  type RecordPayload,
} from "../src/index.ts";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (p: string) => JSON.parse(readFileSync(join(root, p), "utf8"));

type Obj = Record<string, unknown>;
const fixtures = read("fixtures/records.json") as {
  records: {
    name: string;
    record_type: string;
    record_id: string;
    payload: Obj;
    canonical: string;
  }[];
  numbers: { value: number; expected: string }[];
  rejected_numbers: number[];
  key_order: { value: unknown; expected: string };
};
const vectors = read("fixtures/merge-vectors.json") as {
  name: string;
  base: Obj | null;
  local: Obj;
  remote: Obj;
  expected?: Obj;
  conflicts?: Obj[];
  error?: boolean;
}[];

describe("record payload fixtures", () => {
  for (const r of fixtures.records) {
    it(r.name, () => {
      const p = parseRecordPayload(r.payload, r.record_type);
      expect(JSON.parse(JSON.stringify(p))).toEqual(r.payload);
      expect(canonicalRecordJson(r.payload)).toBe(r.canonical);
      const bytes = encodeRecordPlaintext(p);
      expect(new TextDecoder().decode(bytes)).toBe(r.canonical);
      expect(bytes.length).toBeLessThanOrEqual(LIMITS.maxRecordPlaintextBytes);
      expect(decodeRecordPlaintext(bytes, r.record_type)).toEqual(p);
    });
  }

  it("covers every record type", () => {
    expect(new Set(fixtures.records.map((r) => r.record_type))).toEqual(new Set(RECORD_TYPES));
    expect(Object.keys(RECORD_SCHEMA_VERSIONS)).toEqual([...RECORD_TYPES]);
  });

  it("covers every field type", () => {
    const item = fixtures.records[0]!.payload as { fields: { type: string }[] };
    expect(new Set(item.fields.map((f) => f.type))).toEqual(new Set(FIELD_TYPES));
  });

  it("field types match the pack template format", () => {
    const tpl = JSON.parse(
      readFileSync(join(root, "../pack-formats/schemas/template.schema.json"), "utf8"),
    );
    const found = JSON.stringify(tpl).match(/"enum":\["section"[^\]]*\]/);
    expect(found).not.toBeNull();
    expect(JSON.parse(`{${found![0]}}`).enum).toEqual([...FIELD_TYPES]);
  });
});

describe("canonicalRecordJson", () => {
  it("formats numbers like ECMAScript", () => {
    for (const n of fixtures.numbers) expect(canonicalRecordJson(n.value)).toBe(n.expected);
    for (const n of fixtures.rejected_numbers) expect(() => canonicalRecordJson(n)).toThrow();
    expect(canonicalRecordJson(-0)).toBe("0");
    expect(() => canonicalRecordJson(Number.NaN)).toThrow();
    expect(() => canonicalRecordJson(Number.POSITIVE_INFINITY)).toThrow();
  });
  it("sorts keys by UTF-16 code units and escapes like JSON.stringify", () => {
    expect(canonicalRecordJson(fixtures.key_order.value)).toBe(fixtures.key_order.expected);
    expect(canonicalRecordJson({ b: 1, a: undefined, A: [1.5, null] })).toBe(
      '{"A":[1.5,null],"b":1}',
    );
  });
});

describe("codec errors", () => {
  const folder = fixtures.records.find((r) => r.record_type === "folder")!.payload;
  const code = (f: () => unknown) => {
    try {
      f();
    } catch (e) {
      expect(e).toBeInstanceOf(RecordCodecError);
      return (e as RecordCodecError).code;
    }
    return "none";
  };
  it("type mismatch", () =>
    expect(code(() => parseRecordPayload(folder, "item"))).toBe("type_mismatch"));
  it("schema too new", () =>
    expect(code(() => parseRecordPayload({ ...folder, schema: 99 }))).toBe("schema_too_new"));
  it("invalid", () =>
    expect(code(() => parseRecordPayload({ ...folder, color: "red" }))).toBe("invalid_record"));
  it("bad json", () =>
    expect(code(() => decodeRecordPlaintext(new TextEncoder().encode("{x"), "folder"))).toBe(
      "invalid_json",
    ));
  it("too large", () => {
    const meta = {
      type: "vault_meta",
      schema: 1,
      name: "x",
      icon: null,
      color: null,
      description: "x".repeat(1000),
      updated_at: 1,
    } as RecordPayload;
    expect(encodeRecordPlaintext(meta).length).toBeGreaterThan(1000);
    const huge = {
      ...folder,
      type: "settings",
      generator: {
        mode: "pin",
        length: 6,
        uppercase: false,
        lowercase: false,
        digits: true,
        symbols: false,
        avoid_ambiguous: false,
        words: 3,
        separator: "",
      },
      autolock_seconds: 0,
      clipboard_clear_seconds: 0,
      prefs: { big: "x".repeat(LIMITS.maxRecordPlaintextBytes) },
      updated_at: 1,
    } as unknown as RecordPayload;
    expect(code(() => encodeRecordPlaintext(huge))).toBe("too_large");
  });
});

describe("file_manifest folders (schema 2)", () => {
  const byName = (n: string) => fixtures.records.find((r) => r.name === n)!.payload as Obj;
  const v2 = byName("file_manifest");
  const v1 = byName("file_manifest: schema 1, no folder");
  it("readers accept schema 1 (no folder_id) and null folder_id", () => {
    expect(RECORD_SCHEMA_VERSIONS.file_manifest).toBe(2);
    expect((parseRecordPayload(v1, "file_manifest") as Obj).folder_id).toBeUndefined();
    expect(
      (parseRecordPayload({ ...v1, schema: 2, folder_id: null }, "file_manifest") as Obj).folder_id,
    ).toBeNull();
  });
  it("rejects a bad folder_id and a newer schema", () => {
    expect(() => parseRecordPayload({ ...v2, folder_id: "nope" })).toThrow(RecordCodecError);
    expect(() => parseRecordPayload({ ...v2, schema: 3 })).toThrow(/schema 3/);
  });
  it("null folder_id merges as absent", () => {
    const local = { ...v1, schema: 2, folder_id: null };
    const r = mergeRecordJson(v1, local, v1);
    expect(r.conflicts).toEqual([]);
    expect("folder_id" in r.record).toBe(false);
    expect(r.record.schema).toBe(2);
  });
});

describe("merge vectors", () => {
  for (const v of vectors) {
    it(v.name, () => {
      if (v.error) {
        expect(() => mergeRecordJson(v.base, v.local, v.remote)).toThrow(MergeError);
        return;
      }
      const r = mergeRecordJson(v.base, v.local, v.remote);
      expect(r.record).toEqual(v.expected);
      expect(r.conflicts).toEqual(v.conflicts);
      expect(canonicalRecordJson(r.record)).toBe(canonicalRecordJson(v.expected));
      const typed = mergeRecord(
        v.base as RecordPayload | null,
        v.local as RecordPayload,
        v.remote as RecordPayload,
      );
      expect(canonicalRecordJson(typed.record)).toBe(canonicalRecordJson(v.expected));
    });
  }

  it("inputs are not mutated", () => {
    const v = vectors.find((x) => x.conflicts?.length)!;
    const before = JSON.stringify([v.base, v.local, v.remote]);
    mergeRecordJson(v.base, v.local, v.remote);
    expect(JSON.stringify([v.base, v.local, v.remote])).toBe(before);
  });
});

describe("merge properties", () => {
  const payloads = fixtures.records.map((r) => r.payload);
  for (const p of payloads) {
    it(`identity and one-sided changes for ${p.type}`, () => {
      expect(mergeRecordJson(p, p, p)).toEqual({ record: p, conflicts: [] });
      // merge(b, b, r) = r and merge(b, l, b) = l for every other sample of the same type.
      for (const q of payloads.filter((x) => x.type === p.type && x !== p)) {
        if (p.id !== q.id || p.pack_id !== q.pack_id || p.file_id !== q.file_id) continue;
        // `schema` merges as max, so a one-sided schema downgrade is not taken back.
        if (p.schema !== q.schema) continue;
        expect(canonicalRecordJson(mergeRecordJson(p, p, q).record)).toBe(canonicalRecordJson(q));
      }
    });
  }

  it("is deterministic and symmetric where nothing conflicts (random edits)", () => {
    // Small seeded property test over item titles, tags and field values.
    let seed = 42;
    const rnd = (n: number) => {
      seed = (seed * 1103515245 + 12345) % 2147483648;
      return seed % n;
    };
    const base = vectors[0]!.base as Obj;
    for (let i = 0; i < 300; i++) {
      const mutate = (o: Obj): Obj => {
        const c = JSON.parse(JSON.stringify(o)) as Obj & { tags: string[]; fields: Obj[] };
        if (rnd(2)) c.tags = [...c.tags, `t${rnd(4)}`].filter(() => rnd(5) > 0);
        if (rnd(3) === 0) (c.fields[rnd(c.fields.length)] as Obj).value = `v${rnd(3)}`;
        if (rnd(4) === 0) c.title = `title${rnd(2)}`;
        if (rnd(5) === 0) c.fields = [...c.fields].reverse();
        return c;
      };
      const l = mutate(base);
      const r = mutate(base);
      const a = mergeRecordJson(base, l, r);
      const b = mergeRecordJson(base, l, r);
      expect(a).toEqual(b);
      // Every result is a valid payload.
      expect(() => parseRecordPayload(a.record, "item")).not.toThrow();
      // Without conflicts, swapping sides gives the same content (field order aside).
      const s = mergeRecordJson(base, r, l);
      if (a.conflicts.length === 0 && s.conflicts.length === 0) {
        const norm = (x: Obj) => {
          const y = JSON.parse(JSON.stringify(x)) as Obj & { fields: Obj[]; tags: string[] };
          y.fields.sort((p, q) => String(p.id).localeCompare(String(q.id)));
          y.tags.sort();
          return canonicalRecordJson(y);
        };
        expect(norm(a.record)).toBe(norm(s.record));
      }
    }
  });
});

describe("records JSON Schema", () => {
  it("committed records.schema.json is up to date", () => {
    expect(read("json-schema/records.schema.json")).toEqual(
      JSON.parse(JSON.stringify(buildRecordsJsonSchema())),
    );
  });
});
