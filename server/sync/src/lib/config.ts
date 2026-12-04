import { RegistrationMode } from "@liso/contracts";
import type { Env } from "../env.ts";

export const SERVER_VERSION = "0.1.0";
export const DEFAULT_MIN_CLIENT_VERSION = "2.1.0";

export function registrationMode(env: Env): RegistrationMode {
  const parsed = RegistrationMode.safeParse((env.REGISTRATION_MODE ?? "owner").trim());
  return parsed.success ? parsed.data : "owner";
}

export function minClientVersion(env: Env): string {
  return env.MIN_CLIENT_VERSION?.trim() || DEFAULT_MIN_CLIENT_VERSION;
}

export function staleUploadMs(env: Env): number {
  const n = Number(env.STALE_UPLOAD_SECONDS);
  return (Number.isFinite(n) && n > 0 ? n : 86_400) * 1000;
}

/** Compares `a.b.c` versions (pre-release suffixes sort before the release). */
export function compareVersions(a: string, b: string): number {
  const parse = (v: string) => {
    const [core = "", pre] = v.split(/[-+]/, 2);
    return { nums: core.split(".").map((x) => Number.parseInt(x, 10) || 0), pre: pre ?? null };
  };
  const pa = parse(a);
  const pb = parse(b);
  for (let i = 0; i < 3; i++) {
    const d = (pa.nums[i] ?? 0) - (pb.nums[i] ?? 0);
    if (d !== 0) return d < 0 ? -1 : 1;
  }
  if (pa.pre && !pb.pre) return -1;
  if (!pa.pre && pb.pre) return 1;
  return 0;
}

export function corsOrigins(env: Env): string[] {
  return (env.CORS_ORIGINS ?? "")
    .split(",")
    .map((s) => s.trim())
    .filter(Boolean);
}
