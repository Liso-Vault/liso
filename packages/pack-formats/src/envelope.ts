// SPDX-License-Identifier: Apache-2.0
/** `plugin.json` (Agent Plugins 1.0 envelope), `mcp.json` and `dev.liso/pack.json`. */
import { z } from "zod";
import {
  IconRef,
  ItemId,
  MCP_SCHEMA_1_0,
  PACK_FORMAT,
  PACK_FORMAT_VERSION,
  PackId,
  PLUGIN_SCHEMA_1_0,
  SemVer,
  Text,
  Title,
} from "./common.ts";

export const PluginName = z
  .string()
  .min(1)
  .max(64)
  .regex(/^(?!.*(--|\.\.))[a-z0-9]([a-z0-9.-]*[a-z0-9])?$/);

/** Liso's own object inside `extensions["dev.liso"]`. */
export const LisoExtension = z.strictObject({
  /** Path of the pack manifest; always `dev.liso/pack.json` in format version 1. */
  pack: z.literal("dev.liso/pack.json"),
  /** Lowest Liso app version that can install the pack. */
  minAppVersion: SemVer.optional(),
});

export const PluginManifest = z.looseObject({
  $schema: z.literal(PLUGIN_SCHEMA_1_0),
  name: PluginName,
  version: SemVer,
  description: z.string().min(1).max(500),
  author: z.strictObject({
    name: z.string().min(1).max(100),
    email: z.string().max(200).optional(),
    url: z.string().max(500).optional(),
  }),
  homepage: z.string().max(500).optional(),
  repository: z.string().max(500).optional(),
  license: z.string().min(1).max(100),
  keywords: z.array(z.string().max(40)).max(20).optional(),
  /** App-specific objects keyed by reverse-domain name; other apps' entries are ignored. */
  extensions: z.record(z.string(), z.record(z.string(), z.unknown())).optional(),
});
export type PluginManifest = z.infer<typeof PluginManifest>;

/** Top-level plugin.json fields Agent Plugins 1.0 defines (others are warned about). */
export const PLUGIN_FIELDS = [
  "$schema",
  "name",
  "version",
  "description",
  "author",
  "homepage",
  "repository",
  "license",
  "keywords",
  "extensions",
] as const;

export const KINDS = [
  "templates",
  "blueprints",
  "domains",
  "policies",
  "wordlists",
  "importers",
  "audits",
  "themes",
  "icons",
  "cliPlugins",
] as const;
export type Kind = (typeof KINDS)[number];

export const PackManifest = z.strictObject({
  format: z.literal(PACK_FORMAT),
  version: z.literal(PACK_FORMAT_VERSION),
  id: PackId,
  title: Title,
  summary: Text,
  icon: IconRef,
  /** How many files of each kind the pack holds (checked against the folders). */
  kinds: z.strictObject(
    Object.fromEntries(
      KINDS.map((k) => [k, z.number().int().min(0).max(400).optional()]),
    ) as Record<Kind, z.ZodOptional<z.ZodNumber>>,
  ),
  /** Other packs whose templates or wordlists this one refers to. */
  requires: z.array(PackId).max(20).optional(),
  /** Ids of templates, blueprints... worth showing first in the pack preview. */
  highlights: z.array(ItemId).max(12).optional(),
});
export type PackManifest = z.infer<typeof PackManifest>;

export const McpManifest = z.strictObject({
  $schema: z.literal(MCP_SCHEMA_1_0),
  mcpServers: z.record(
    z.string().regex(/^[a-z0-9][a-z0-9_-]*$/),
    z.union([
      z.strictObject({
        type: z.literal("stdio"),
        command: z
          .string()
          .min(1)
          .regex(/^[A-Za-z0-9._/-]+$/),
        args: z.array(z.string().max(200)).max(30).optional(),
        env: z.record(z.string(), z.string()).optional(),
      }),
      z.strictObject({
        type: z.enum(["streamable-http", "sse"]),
        url: z.string().max(2048),
        headers: z.record(z.string(), z.string()).optional(),
      }),
    ]),
  ),
});
