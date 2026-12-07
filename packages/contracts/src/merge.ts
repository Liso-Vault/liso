/**
 * Three-way merge of record payloads (PLAN §6.4, rules in RECORDS.md).
 *
 * `mergeRecord(base, local, remote)` is pure and deterministic. `base` is the last cleanly synced
 * plaintext (or null when there is none), `local` this device's unsynced version, `remote` the
 * server's current version. When both sides changed the same value differently, the local value
 * stays in the record and a `RecordConflict` keeps the other one. The Dart port
 * (`dart/liso_contracts/lib/src/merge.dart`) must give identical results; both run
 * `fixtures/merge-vectors.json`.
 */
import { canonicalRecordJson, type RecordConflict, RecordPayload } from "./records.ts";

export class MergeError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "MergeError";
  }
}

type J = unknown;
type Obj = Record<string, unknown>;

/** Absent (missing key) is `undefined`; `null` is a value. */
const ABSENT = undefined;

type Strategy =
  | { k: "scalar" }
  | { k: "same" }
  | { k: "max" }
  | { k: "min" }
  | { k: "set" }
  | { k: "trash" }
  | { k: "field" }
  | { k: "object"; props: Record<string, Strategy> }
  | { k: "keyed"; key: string; elem: Strategy }
  | { k: "history"; key: string | null; sortBy: string; cap: number };

const scalar: Strategy = { k: "scalar" };
const same: Strategy = { k: "same" };
const max: Strategy = { k: "max" };
const min: Strategy = { k: "min" };
const set: Strategy = { k: "set" };

const common: Record<string, Strategy> = {
  type: same,
  schema: max,
  id: same,
  created_at: min,
  installed_at: min,
  updated_at: max,
};

/** Per record type: how each top-level member merges (unlisted members: scalar). */
export const MERGE_STRATEGIES: Record<string, Strategy> = {
  item: {
    k: "object",
    props: {
      ...common,
      fields: { k: "keyed", key: "id", elem: { k: "field" } },
      urls: { k: "keyed", key: "url", elem: { k: "object", props: { url: same } } },
      app_ids: set,
      tags: set,
      attachments: set,
      trashed_at: { k: "trash" },
      password_history: { k: "history", key: null, sortBy: "changed_at", cap: 50 },
    },
  },
  folder: { k: "object", props: { ...common } },
  template: { k: "object", props: { ...common } },
  file_manifest: { k: "object", props: { ...common, file_id: same } },
  vault_meta: { k: "object", props: { ...common } },
  installed_pack: {
    k: "object",
    props: { ...common, pack_id: same, user_modified_templates: set },
  },
  generator_history: {
    k: "object",
    props: {
      ...common,
      entries: { k: "history", key: "id", sortBy: "created_at", cap: 200 },
    },
  },
  settings: {
    k: "object",
    props: {
      ...common,
      generator: { k: "object", props: {} },
      prefs: { k: "object", props: {} },
    },
  },
};

/**
 * Per record type: optional members where `null` means the same as absent. They are dropped
 * when null before merging, so a schema 1 manifest (no `folder_id`) and a root manifest written
 * with `folder_id: null` compare equal.
 */
const NULL_IS_ABSENT: Record<string, readonly string[]> = {
  file_manifest: ["folder_id"],
  item: ["icon"],
};

function dropNulls(type: string, v: Obj): Obj {
  const keys = NULL_IS_ABSENT[type];
  if (!keys || !keys.some((k) => k in v && v[k] === null)) return v;
  const out: Obj = { ...v };
  for (const k of keys) if (out[k] === null) delete out[k];
  return out;
}

const canon = (v: J): string => (v === ABSENT ? "\u0000absent" : canonicalRecordJson(v));
const eq = (a: J, b: J): boolean => canon(a) === canon(b);
const isObj = (v: J): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const cmp = (a: string, b: string): number => (a < b ? -1 : a > b ? 1 : 0);

class Ctx {
  readonly conflicts: Obj[] = [];

  conflict(path: string[], b: J, l: J, r: J): void {
    const c: Obj = { path: [...path] };
    if (b !== ABSENT && b !== null) c.base = b;
    if (l !== ABSENT && l !== null) c.local = l;
    if (r !== ABSENT && r !== null) c.remote = r;
    this.conflicts.push(c);
  }

  merge(s: Strategy, b: J, l: J, r: J, path: string[]): J {
    switch (s.k) {
      case "scalar":
        return this.scalar3(b, l, r, path);
      case "same":
        if (!eq(l, r)) throw new MergeError(`${path.join(".")} differs between local and remote`);
        return l;
      case "max":
      case "min": {
        if (typeof l !== "number") return r;
        if (typeof r !== "number") return l;
        return s.k === "max" ? Math.max(l, r) : Math.min(l, r);
      }
      case "trash": {
        if (eq(l, r)) return l;
        if (eq(b, l)) return r;
        if (eq(b, r)) return l;
        if (typeof l === "number" && typeof r === "number") return Math.min(l, r);
        return typeof l === "number" ? l : r;
      }
      case "set":
        return this.set3(b, l, r);
      case "object":
        return this.object3(s.props, b, l, r, path);
      case "field": {
        const lo = l as Obj;
        const ro = r as Obj;
        if (lo.type !== ro.type) return this.scalar3(b, l, r, path);
        return this.object3({ id: same, value: lo.type === "tags" ? set : scalar }, b, l, r, path);
      }
      case "keyed":
        return this.keyed3(s.key, s.elem, b, l, r, path);
      case "history":
        return this.history3(s, b, l, r);
    }
  }

  scalar3(b: J, l: J, r: J, path: string[]): J {
    if (eq(l, r)) return l;
    if (eq(b, l)) return r;
    if (eq(b, r)) return l;
    this.conflict(path, b, l, r);
    return l;
  }

  object3(props: Record<string, Strategy>, b: J, l: J, r: J, path: string[]): J {
    if (!isObj(l) || !isObj(r)) return this.scalar3(b, l, r, path);
    const bo = isObj(b) ? b : {};
    const keys = [...new Set([...Object.keys(bo), ...Object.keys(l), ...Object.keys(r)])].sort(cmp);
    const out: Obj = {};
    for (const k of keys) {
      if (path.length === 0 && k === "conflicts") continue;
      const v = this.merge(props[k] ?? scalar, bo[k], l[k], r[k], [...path, k]);
      if (v !== ABSENT) out[k] = v;
    }
    return out;
  }

  set3(b: J, l: J, r: J): J {
    if (l === ABSENT && r === ABSENT) return ABSENT;
    const arr = (v: J): J[] => (Array.isArray(v) ? v : []);
    const B = new Set(arr(b).map(canon));
    const L = new Set(arr(l).map(canon));
    const R = new Set(arr(r).map(canon));
    const out: J[] = [];
    const seen = new Set<string>();
    for (const x of arr(l)) {
      const c = canon(x);
      if (seen.has(c)) continue;
      seen.add(c);
      if (!B.has(c) || R.has(c)) out.push(x);
    }
    for (const x of arr(r)) {
      const c = canon(x);
      if (seen.has(c) || L.has(c)) continue;
      seen.add(c);
      if (!B.has(c)) out.push(x);
    }
    return out;
  }

  keyed3(key: string, elem: Strategy, b: J, l: J, r: J, path: string[]): J {
    if (l === ABSENT && r === ABSENT) return ABSENT;
    const index = (v: J): [string[], Map<string, Obj>] => {
      const order: string[] = [];
      const map = new Map<string, Obj>();
      for (const e of Array.isArray(v) ? v : []) {
        if (!isObj(e) || typeof e[key] !== "string")
          throw new MergeError(`${path.join(".")}: element without string "${key}"`);
        const k = e[key] as string;
        if (map.has(k)) continue;
        map.set(k, e);
        order.push(k);
      }
      return [order, map];
    };
    const [bk, B] = index(b);
    const [lk, L] = index(l);
    const [rk, R] = index(r);

    // Which keys survive.
    const keep = new Set<string>();
    for (const k of [...lk, ...rk]) {
      const bv = B.get(k);
      const lv = L.get(k);
      const rv = R.get(k);
      if (lv && rv) keep.add(k);
      else if (lv) {
        if (!bv || !eq(bv, lv)) keep.add(k);
      } else if (rv) {
        if (!bv || !eq(bv, rv)) keep.add(k);
      }
    }

    // Order: the side that reordered or edited the list wins; the other side's additions go
    // after their nearest surviving predecessor.
    const sameOrder = lk.length === bk.length && lk.every((k, i) => k === bk[i]);
    const skeleton = sameOrder ? rk : lk;
    const other = sameOrder ? lk : rk;
    const order = skeleton.filter((k) => keep.has(k));
    other.forEach((k, i) => {
      if (!keep.has(k) || order.includes(k)) return;
      let pos = 0;
      for (let j = i - 1; j >= 0; j--) {
        const idx = order.indexOf(other[j] as string);
        if (idx >= 0) {
          pos = idx + 1;
          break;
        }
      }
      order.splice(pos, 0, k);
    });

    const out: J[] = [];
    for (const k of order) {
      const bv = B.get(k);
      const lv = L.get(k);
      const rv = R.get(k);
      const p = [...path, k];
      if (lv && rv) {
        if (bv) out.push(this.merge(elem, bv, lv, rv, p));
        else {
          if (!eq(lv, rv)) this.conflict(p, ABSENT, lv, rv);
          out.push(lv);
        }
      } else if (lv) {
        if (bv) this.conflict(p, bv, lv, ABSENT); // remote deleted, local edited: keep edit
        out.push(lv);
      } else if (rv) {
        if (bv) this.conflict(p, bv, ABSENT, rv); // local deleted, remote edited: keep edit
        out.push(rv);
      }
    }
    return out;
  }

  history3(s: Extract<Strategy, { k: "history" }>, b: J, l: J, r: J): J {
    if (l === ABSENT && r === ABSENT) return ABSENT;
    const keyOf = (e: J): string => {
      const k = s.key !== null && isObj(e) ? e[s.key] : undefined;
      return typeof k === "string" ? k : canon(e);
    };
    const index = (v: J): Map<string, J> => {
      const m = new Map<string, J>();
      for (const e of Array.isArray(v) ? v : []) {
        const k = keyOf(e);
        if (!m.has(k)) m.set(k, e);
      }
      return m;
    };
    const B = index(b);
    const L = index(l);
    const R = index(r);
    const entries: [string, J][] = [];
    for (const k of new Set([...L.keys(), ...R.keys()])) {
      if (B.has(k) && (!L.has(k) || !R.has(k))) continue;
      entries.push([k, L.has(k) ? L.get(k) : R.get(k)]);
    }
    const at = (e: J): number => {
      const v = isObj(e) ? e[s.sortBy] : undefined;
      return typeof v === "number" ? v : 0;
    };
    entries.sort((x, y) => at(y[1]) - at(x[1]) || cmp(x[0], y[0]));
    return entries.slice(0, s.cap).map((e) => e[1]);
  }
}

export interface JsonMergeResult {
  /** The merged payload JSON. */
  record: Obj;
  /** Conflicts found by this merge (also appended to `record.conflicts`). */
  conflicts: Obj[];
}

/** JSON-level merge (inputs and output are plain decoded JSON). */
export function mergeRecordJson(base: Obj | null, local: Obj, remote: Obj): JsonMergeResult {
  const type = local.type;
  if (typeof type !== "string" || type !== remote.type || (base && base.type !== type))
    throw new MergeError("record types differ");
  const strategy = MERGE_STRATEGIES[type];
  if (!strategy) throw new MergeError(`unknown record type ${type}`);
  base = base && dropNulls(type, base);
  local = dropNulls(type, local);
  remote = dropNulls(type, remote);
  const ctx = new Ctx();
  const record = ctx.merge(strategy, base ?? ABSENT, local, remote, []) as Obj;

  const prior = ctx.set3(base?.conflicts, local.conflicts ?? [], remote.conflicts ?? []) as J[];
  const seen = new Set(prior.map(canon));
  const all = [...prior];
  for (const c of ctx.conflicts) {
    const k = canon(c);
    if (!seen.has(k)) {
      seen.add(k);
      all.push(c);
    }
  }
  if (all.length) record.conflicts = all;
  return { record, conflicts: ctx.conflicts };
}

export interface MergeResult {
  record: RecordPayload;
  conflicts: RecordConflict[];
}

/** Typed merge: validates the inputs and the merged payload. */
export function mergeRecord(
  base: RecordPayload | null,
  local: RecordPayload,
  remote: RecordPayload,
): MergeResult {
  const plain = (v: RecordPayload) => JSON.parse(JSON.stringify(RecordPayload.parse(v))) as Obj;
  const r = mergeRecordJson(base ? plain(base) : null, plain(local), plain(remote));
  return {
    record: RecordPayload.parse(r.record),
    conflicts: r.conflicts as RecordConflict[],
  };
}
