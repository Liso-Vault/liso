// SPDX-License-Identifier: Apache-2.0
import { type ItemRecord, type RecordPayload, SINGLETON_RECORD_IDS } from "@liso/contracts";

/** One decrypted record in the in-memory index. */
export interface IndexedRecord {
  vaultId: string;
  recordId: string;
  recordType: string;
  /** Server rev of the confirmed version (0 if never confirmed). */
  rev: number;
  /** Null when the record could not be decoded (`error` says why). */
  payload: RecordPayload | null;
  /** A local write is waiting to be sent or confirmed. */
  pending: boolean;
  /** `schema_too_new`, `auth_failed`, ...: shown read-only, never re-encrypted. */
  error?: string;
  /** The decoded JSON of a `schema_too_new` record, for read-only display. */
  raw?: unknown;
}

/** The record id a payload is stored under (`installed_pack` has none and needs one). */
export function recordIdOf(payload: RecordPayload): string | null {
  switch (payload.type) {
    case "item":
    case "folder":
    case "template":
      return payload.id;
    case "file_manifest":
      return payload.file_id;
    case "vault_meta":
      return SINGLETON_RECORD_IDS.vault_meta;
    case "settings":
      return SINGLETON_RECORD_IDS.settings;
    case "generator_history":
      return SINGLETON_RECORD_IDS.generator_history;
    default:
      return null;
  }
}

export interface SearchOptions {
  vaultId?: string;
  includeTrashed?: boolean;
  limit?: number;
}

export interface SearchHit {
  record: IndexedRecord & { payload: ItemRecord };
  score: number;
}

function hostOf(url: string): string {
  const m = /^[a-z][a-z0-9+.-]*:\/\/(?:[^@/?#]*@)?([^:/?#]+)/i.exec(url.trim());
  return (m?.[1] ?? url).toLowerCase();
}

/** Text an item is searchable by: title, tags, url hosts, notes and non-sensitive string fields. */
function haystacks(item: ItemRecord): { text: string; weight: number }[] {
  const out: { text: string; weight: number }[] = [{ text: item.title, weight: 10 }];
  for (const t of item.tags) out.push({ text: t, weight: 5 });
  for (const u of item.urls) out.push({ text: hostOf(u.url), weight: 6 });
  for (const f of item.fields) {
    if (f.sensitive || !("value" in f)) continue;
    if (typeof f.value === "string" && f.value) out.push({ text: f.value, weight: 3 });
    else if (Array.isArray(f.value))
      for (const v of f.value) out.push({ text: String(v), weight: 3 });
  }
  if (item.notes) out.push({ text: item.notes, weight: 1 });
  return out;
}

/**
 * The decrypted, in-RAM view of every vault (PLAN §5.7: the plaintext index lives in memory
 * only and is dropped by `lock()`).
 */
export class RecordIndex {
  private readonly vaults = new Map<string, Map<string, IndexedRecord>>();

  set(r: IndexedRecord): void {
    let m = this.vaults.get(r.vaultId);
    if (!m) {
      m = new Map();
      this.vaults.set(r.vaultId, m);
    }
    m.set(r.recordId, r);
  }

  delete(vaultId: string, recordId: string): void {
    this.vaults.get(vaultId)?.delete(recordId);
  }

  dropVault(vaultId: string): void {
    this.vaults.delete(vaultId);
  }

  get(vaultId: string, recordId: string): IndexedRecord | undefined {
    return this.vaults.get(vaultId)?.get(recordId);
  }

  list(vaultId?: string): IndexedRecord[] {
    if (vaultId !== undefined) return [...(this.vaults.get(vaultId)?.values() ?? [])];
    return [...this.vaults.values()].flatMap((m) => [...m.values()]);
  }

  /** Live (not trashed by default) items. */
  items(opts: { vaultId?: string; includeTrashed?: boolean } = {}): (IndexedRecord & {
    payload: ItemRecord;
  })[] {
    return this.list(opts.vaultId).filter(
      (r): r is IndexedRecord & { payload: ItemRecord } =>
        r.payload?.type === "item" && (opts.includeTrashed || r.payload.trashed_at === null),
    );
  }

  /** Case-insensitive search: every query term must match somewhere; ranked by weight. */
  search(query: string, opts: SearchOptions = {}): SearchHit[] {
    const terms = query.toLowerCase().split(/\s+/).filter(Boolean);
    const items = this.items(opts);
    if (!terms.length) return [];
    const hits: SearchHit[] = [];
    for (const r of items) {
      const hs = haystacks(r.payload).map((h) => ({
        text: h.text.toLowerCase(),
        weight: h.weight,
      }));
      let score = 0;
      let all = true;
      for (const t of terms) {
        let best = 0;
        for (const h of hs) {
          const i = h.text.indexOf(t);
          if (i < 0) continue;
          const bonus = i === 0 ? 2 : h.text[i - 1] === " " || h.text[i - 1] === "." ? 1.5 : 1;
          best = Math.max(best, h.weight * bonus);
        }
        if (!best) {
          all = false;
          break;
        }
        score += best;
      }
      if (all) hits.push({ record: r, score: score + (r.payload.favorite ? 1 : 0) });
    }
    hits.sort(
      (a, b) => b.score - a.score || a.record.payload.title.localeCompare(b.record.payload.title),
    );
    return opts.limit ? hits.slice(0, opts.limit) : hits;
  }

  clear(): void {
    this.vaults.clear();
  }
}
