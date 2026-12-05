import { describe, expect, it } from "vitest";
import {
  ApprovalCreateRequest,
  MAX_CLIENT_HINT_CHARS,
  normalizeClientHint,
  PushRegistrationRequest,
} from "../src/index.ts";

const base = {
  approval_id: "0b6f6c1e-8a4b-4c62-9d1e-2f3a4b5c6d7e",
  nonce: "A".repeat(32),
  ciphertext: "B".repeat(40),
  expires_at: 1_800_000_120_000,
};

describe("ApprovalCreateRequest.client_hint", () => {
  it("is optional and 1..64 characters", () => {
    expect(ApprovalCreateRequest.safeParse(base).success).toBe(true);
    expect(ApprovalCreateRequest.safeParse({ ...base, client_hint: "Claude Code" }).success).toBe(
      true,
    );
    expect(ApprovalCreateRequest.safeParse({ ...base, client_hint: "x".repeat(64) }).success).toBe(
      true,
    );
    expect(ApprovalCreateRequest.safeParse({ ...base, client_hint: "x".repeat(65) }).success).toBe(
      false,
    );
    // zod counts code points; the server also caps the input at 64 UTF-16 units
    // (server/sync approvals tests).
    expect(ApprovalCreateRequest.safeParse({ ...base, client_hint: "" }).success).toBe(false);
    expect(ApprovalCreateRequest.safeParse({ ...base, client_hint: 7 }).success).toBe(false);
  });
});

describe("normalizeClientHint", () => {
  it("keeps plain names", () => {
    expect(normalizeClientHint("Claude Code")).toBe("Claude Code");
    expect(normalizeClientHint("Cursor")).toBe("Cursor");
  });

  it("strips controls, bidi and zero-width characters and collapses whitespace", () => {
    expect(normalizeClientHint("  Claude\t\n  Code  ")).toBe("Claude Code");
    expect(normalizeClientHint("Cla\u0000ude\u0007 Co\u009Bde")).toBe("Claude Code");
    expect(normalizeClientHint("\u202EedoC\u202C \u2066x\u2069\u200E\u200F")).toBe("edoC x");
    expect(normalizeClientHint("Cl\u200Bau\u200Cd\u200De\uFEFF\u2060")).toBe("Claude");
    expect(normalizeClientHint("a\u00A0\u2028b")).toBe("a b");
  });

  it("truncates to 40 code points without splitting surrogate pairs", () => {
    expect(normalizeClientHint("x".repeat(64))).toBe("x".repeat(MAX_CLIENT_HINT_CHARS));
    const emoji = normalizeClientHint("😀".repeat(50)) as string;
    expect(Array.from(emoji)).toHaveLength(40);
    expect(emoji).toBe("😀".repeat(40).slice(0, 80));
    // Truncation never leaves a trailing space.
    expect(normalizeClientHint(`${"a".repeat(39)} bcd`)).toBe("a".repeat(39));
  });

  it("drops empty results", () => {
    expect(normalizeClientHint(undefined)).toBeUndefined();
    expect(normalizeClientHint("   ")).toBeUndefined();
    expect(normalizeClientHint("\u200B\u202E\u0001")).toBeUndefined();
  });
});

describe("PushRegistrationRequest.live_activity_token", () => {
  const apns = { provider: "apns", token: "a1b2c3d4", env: "prod" };
  it("accepts hex of 8..200 characters", () => {
    expect(
      PushRegistrationRequest.safeParse({ ...apns, live_activity_token: "ABCDEF0123456789" })
        .success,
    ).toBe(true);
    expect(
      PushRegistrationRequest.safeParse({ ...apns, live_activity_token: "ab".repeat(100) }).success,
    ).toBe(true);
  });

  it("rejects non-hex, short and long tokens", () => {
    for (const bad of ["xyz12345", "abc1234", "ab".repeat(101), "", "ab cd ef 01"]) {
      expect(PushRegistrationRequest.safeParse({ ...apns, live_activity_token: bad }).success).toBe(
        false,
      );
    }
  });
  // apns-only is enforced by the server (validation_failed), see server/sync approvals tests.
});
