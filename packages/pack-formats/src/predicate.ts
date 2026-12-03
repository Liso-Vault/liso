// SPDX-License-Identifier: Apache-2.0
/**
 * The safe predicate language used by audits and smart views. Plain JSON data: a fixed set of
 * operands and operators, no regular expressions, no code, bounded depth and size.
 */
import { z } from "zod";
import { FIELD_TYPES, FieldKey, ItemId } from "./common.ts";

export const META_KEYS = [
  "title",
  "template",
  "folder",
  "tags",
  "urls",
  "favorite",
  "protected",
  "createdAt",
  "updatedAt",
  "passwordUpdatedAt",
] as const;
export const AGE_KEYS = ["createdAt", "updatedAt", "passwordUpdatedAt"] as const;
export const DOMAIN_FLAGS = [
  "twoFactor",
  "twoFactor.totp",
  "twoFactor.webauthn",
  "twoFactor.sms",
  "passwordChange",
] as const;

export const FieldRef = z.union([
  z.strictObject({ field: FieldKey }),
  z.strictObject({ fieldType: z.enum(FIELD_TYPES) }),
]);
export type FieldRef = z.infer<typeof FieldRef>;

const Literal = z.union([z.string().max(500), z.number(), z.boolean()]);

export const Operand = z.union([
  z.strictObject({ field: FieldKey }),
  z.strictObject({ fieldType: z.enum(FIELD_TYPES) }),
  z.strictObject({ meta: z.enum(META_KEYS) }),
  z.strictObject({ age: z.enum(AGE_KEYS) }),
  z.strictObject({ strength: FieldRef }),
  z.strictObject({ reuseCount: FieldRef }),
  z.strictObject({ length: FieldRef }),
  z.strictObject({ domainFlag: z.enum(DOMAIN_FLAGS) }),
  z.strictObject({ value: Literal }),
]);
export type Operand = z.infer<typeof Operand>;

const Pair = z.array(Operand).min(2).max(2);

export type Predicate =
  | { and: Predicate[] }
  | { or: Predicate[] }
  | { not: Predicate }
  | { eq: Operand[] }
  | { neq: Operand[] }
  | { lt: Operand[] }
  | { lte: Operand[] }
  | { gt: Operand[] }
  | { gte: Operand[] }
  | { startsWith: Operand[] }
  | { endsWith: Operand[] }
  | { contains: Operand[] }
  | { exists: Operand }
  | { in: { left: Operand; values: Array<string | number> } }
  | { hasTag: string }
  | { template: string[] }
  | { const: boolean };

export const Predicate: z.ZodType<Predicate> = z.lazy(() =>
  z.union([
    z.strictObject({ and: z.array(Predicate).min(1).max(32) }),
    z.strictObject({ or: z.array(Predicate).min(1).max(32) }),
    z.strictObject({ not: Predicate }),
    z.strictObject({ eq: Pair }),
    z.strictObject({ neq: Pair }),
    z.strictObject({ lt: Pair }),
    z.strictObject({ lte: Pair }),
    z.strictObject({ gt: Pair }),
    z.strictObject({ gte: Pair }),
    z.strictObject({ startsWith: Pair }),
    z.strictObject({ endsWith: Pair }),
    z.strictObject({ contains: Pair }),
    z.strictObject({ exists: Operand }),
    z.strictObject({
      in: z.strictObject({
        left: Operand,
        values: z
          .array(z.union([z.string().max(200), z.number()]))
          .min(1)
          .max(100),
      }),
    }),
    z.strictObject({ hasTag: z.string().min(1).max(64) }),
    z.strictObject({ template: z.array(ItemId).min(1).max(100) }),
    z.strictObject({ const: z.boolean() }),
  ]),
);

/** Depth and node count of a predicate (both limited by rules.limits). */
export function predicateSize(p: unknown, depth = 1): { depth: number; nodes: number } {
  if (typeof p !== "object" || p === null) return { depth, nodes: 1 };
  const o = p as Record<string, unknown>;
  const children: unknown[] = Array.isArray(o.and)
    ? o.and
    : Array.isArray(o.or)
      ? o.or
      : o.not !== undefined
        ? [o.not]
        : [];
  let maxDepth = depth;
  let nodes = 1;
  for (const c of children) {
    const s = predicateSize(c, depth + 1);
    maxDepth = Math.max(maxDepth, s.depth);
    nodes += s.nodes;
  }
  return { depth: maxDepth, nodes };
}
