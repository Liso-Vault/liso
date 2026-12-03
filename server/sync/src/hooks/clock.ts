/** Time and id sources, swappable in tests (PLAN §6.8). */
export interface Clock {
  now(): number;
}

export interface Ids {
  uuid(): string;
}

export const systemClock: Clock = { now: () => Date.now() };
export const cryptoIds: Ids = { uuid: () => crypto.randomUUID() };
