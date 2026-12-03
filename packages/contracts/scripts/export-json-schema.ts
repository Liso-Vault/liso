// Writes json-schema/contracts.schema.json and json-schema/records.schema.json from the zod registry.
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { buildContractsJsonSchema, buildRecordsJsonSchema } from "./json-schema.ts";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const outFile = join(root, "json-schema", "contracts.schema.json");
mkdirSync(dirname(outFile), { recursive: true });
const schema = buildContractsJsonSchema();
writeFileSync(outFile, `${JSON.stringify(schema, null, 2)}\n`);
console.log(`wrote ${outFile} (${Object.keys(schema.$defs as object).length} schemas)`);
const recordsFile = join(root, "json-schema", "records.schema.json");
const records = buildRecordsJsonSchema();
writeFileSync(recordsFile, `${JSON.stringify(records, null, 2)}\n`);
console.log(`wrote ${recordsFile} (${Object.keys(records.$defs as object).length} schemas)`);
