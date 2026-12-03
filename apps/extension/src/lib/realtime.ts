// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Realtime is best effort in an extension (PLAN §9.2): the account socket runs only while the
 * vault is unlocked AND the user was active recently; otherwise a 1-minute alarm catches up via
 * `/changes`, and opening the popup catches up immediately.
 */

export const CATCHUP_ALARM = "liso-catchup";
export const AUTOLOCK_ALARM = "liso-autolock";
/** The socket stays open this long after the last user activity. */
export const ACTIVE_WINDOW_MS = 5 * 60_000;
/** Chrome terminates an idle worker after 30 s; ping a bit faster than that. */
export const KEEPALIVE_MS = 20_000;

export interface RealtimeState {
  enrolled: boolean;
  unlocked: boolean;
  lastActivity: number;
  now: number;
}

export function wantSocket(s: RealtimeState): boolean {
  return s.enrolled && s.unlocked && s.now - s.lastActivity < ACTIVE_WINDOW_MS;
}

export interface CatchUpState {
  enrolled: boolean;
  socketConnected: boolean;
  syncing: boolean;
  lastSyncAt: number;
  now: number;
  /** `popup` and `startup` always sync; `alarm` skips while the socket is live and fresh. */
  trigger: "alarm" | "popup" | "startup" | "manual";
}

export function shouldCatchUp(s: CatchUpState): boolean {
  if (!s.enrolled || s.syncing) return false;
  if (s.trigger !== "alarm") return true;
  if (s.socketConnected && s.now - s.lastSyncAt < 5 * 60_000) return false;
  return s.now - s.lastSyncAt >= 50_000;
}

/**
 * Keeps a Chrome MV3 service worker alive with a cheap extension API call every 20 s, only
 * while realtime is wanted (Chrome 110+ resets the idle timer on extension API calls). Firefox
 * event pages cannot be kept alive this way; there the alarm catch-up does the work.
 */
export class KeepAlive {
  private timer: ReturnType<typeof setInterval> | null = null;

  constructor(
    private readonly ping: () => Promise<unknown>,
    private readonly enabled: boolean,
    private readonly intervalMs = KEEPALIVE_MS,
  ) {}

  get running(): boolean {
    return this.timer !== null;
  }

  set(want: boolean): void {
    if (!this.enabled) return;
    if (want && !this.timer) {
      this.timer = setInterval(() => {
        this.ping().catch(() => undefined);
      }, this.intervalMs);
    } else if (!want && this.timer) {
      clearInterval(this.timer);
      this.timer = null;
    }
  }
}
