// SPDX-License-Identifier: Apache-2.0
/**
 * @liso/pack-formats: the Liso Content Pack format. zod schemas, their JSON Schema export, and the
 * shared rule data (limits, the Public Suffix List and its matcher, protected domains, secret patterns, SVG allow lists) that
 * @liso/pack-check and the Dart `liso_packs` package both apply.
 */
import { z } from "zod";
import { McpManifest, PackManifest, PluginManifest } from "./envelope.ts";
import {
  Audit,
  Blueprint,
  CliPlugin,
  Domains,
  Importer,
  Policy,
  Template,
  Theme,
} from "./kinds.ts";

export { default as protectedDomains } from "../data/protected-domains.json" with { type: "json" };
export * from "./codes.ts";
export * from "./common.ts";
export * from "./envelope.ts";
export * from "./kinds.ts";
export * from "./predicate.ts";
export * from "./psl.ts";

/** Every schema with its exported JSON Schema file name. */
export const SCHEMAS = {
  plugin: PluginManifest,
  mcp: McpManifest,
  pack: PackManifest,
  template: Template,
  blueprint: Blueprint,
  domains: Domains,
  policy: Policy,
  importer: Importer,
  audit: Audit,
  theme: Theme,
  "cli-plugin": CliPlugin,
} as const;
export type SchemaName = keyof typeof SCHEMAS;

export const SCHEMA_BASE_URL = "https://liso.dev/schemas/packs/v1/";

/** The JSON Schema (draft 2020-12) for one schema. */
export function toJsonSchema(name: SchemaName): Record<string, unknown> {
  const js = z.toJSONSchema(SCHEMAS[name], {
    target: "draft-2020-12",
    unrepresentable: "throw",
  }) as Record<string, unknown>;
  return { ...js, $id: `${SCHEMA_BASE_URL}${name}.schema.json`, title: name };
}
