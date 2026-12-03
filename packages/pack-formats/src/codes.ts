// SPDX-License-Identifier: Apache-2.0
/**
 * Stable issue codes. pack-check (TypeScript) and liso_packs (Dart) report the same codes for the
 * same input; the shared fixtures compare them.
 */
export const ISSUE_CODES = [
  "file.too-many",
  "file.too-large",
  "file.size",
  "path.unsafe",
  "path.symlink",
  "path.duplicate",
  "path.unknown",
  "json.invalid",
  "plugin.missing",
  "plugin.schema",
  "plugin.unknown-field",
  "plugin.extension-missing",
  "pack.missing",
  "pack.schema",
  "pack.kinds-mismatch",
  "schema.invalid",
  "id.duplicate",
  "id.reserved",
  "template.key-missing",
  "template.key-duplicate",
  "template.primary-field",
  "template.choices-missing",
  "range.invalid",
  "regex.invalid",
  "regex.unsafe",
  "ref.unresolved",
  "secret.literal",
  "domain.not-registrable",
  "domain.hijack",
  "domain.duplicate",
  "domain.suggestion-only",
  "domain.change-url-mismatch",
  "svg.unsafe",
  "svg.invalid",
  "wordlist.invalid",
  "predicate.limits",
  "importer.config",
  "cli.env-blocked",
  "cli.duplicate",
  "theme.contrast",
  "theme.default-multiple",
  "skill.invalid",
  "mcp.schema",
] as const;
export type IssueCode = (typeof ISSUE_CODES)[number];
export type Severity = "error" | "warning" | "info";

export interface Issue {
  code: IssueCode;
  severity: Severity;
  /** Pack-relative path of the file, when the issue belongs to one. */
  file?: string;
  message: string;
}
