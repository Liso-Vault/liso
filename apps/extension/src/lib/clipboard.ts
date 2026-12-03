// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Copy with auto-clear (PLAN §5.7). The background owns the clear so it still happens after the
 * popup closes: a timer for short delays plus a `chrome.alarms` fallback (alarms survive a
 * service worker restart; their minimum delay is 30 s). Each copy gets a token kept in
 * `storage.session`; a clear only runs for the latest Liso copy, so an older timer never wipes
 * a newer secret. We do not read the clipboard (that would need `clipboardRead`), so a value the
 * user copied elsewhere after ours is also cleared at the deadline (documented in README).
 */
import { browser } from "wxt/browser";

export interface ClipboardWriter {
  write(text: string): Promise<void>;
}

export const CLIPBOARD_ALARM = "liso-clipboard-clear";
const KEY = "liso.clipboard";

interface PendingClear {
  token: string;
  clearAt: number;
}

export interface ClipboardServiceOptions {
  now?: () => number;
  setTimer?: (fn: () => void, ms: number) => unknown;
}

export class ClipboardService {
  private readonly now: () => number;
  private readonly setTimer: (fn: () => void, ms: number) => unknown;

  constructor(
    private readonly writer: ClipboardWriter,
    opts: ClipboardServiceOptions = {},
  ) {
    this.now = opts.now ?? Date.now;
    this.setTimer = opts.setTimer ?? ((fn, ms) => setTimeout(fn, ms));
  }

  /** Writes `text`; schedules a clear after `clearAfterSeconds` (0 = never). */
  async copy(text: string, clearAfterSeconds: number): Promise<void> {
    await this.writer.write(text);
    if (clearAfterSeconds <= 0) {
      await browser.storage.session.remove(KEY);
      return;
    }
    const token = crypto.randomUUID();
    const clearAt = this.now() + clearAfterSeconds * 1000;
    await browser.storage.session.set({ [KEY]: { token, clearAt } satisfies PendingClear });
    this.setTimer(() => void this.clearIfDue(), clearAfterSeconds * 1000);
    await browser.alarms.create(CLIPBOARD_ALARM, {
      when: Math.max(clearAt, this.now() + 30_000),
    });
  }

  /** Clears the clipboard when the latest copy's deadline has passed. True if it cleared. */
  async clearIfDue(): Promise<boolean> {
    const p = (await browser.storage.session.get(KEY))[KEY] as PendingClear | undefined;
    if (!p || this.now() < p.clearAt) return false;
    await browser.storage.session.remove(KEY);
    await this.writer.write("");
    return true;
  }
}
