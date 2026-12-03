import { z } from "zod";

/**
 * Every named schema is registered here. The registry drives the JSON Schema export
 * (`json-schema/contracts.schema.json`) and the Dart model generator, so every object
 * schema that crosses the wire, including nested ones, must be registered with `def`.
 */
export const contractsRegistry = z.registry<{ id: string; description?: string }>();

/** Name -> schema, in registration order. */
export const schemasByName = new Map<string, z.ZodType>();

export function def<T extends z.ZodType>(id: string, schema: T, description?: string): T {
  if (schemasByName.has(id)) throw new Error(`duplicate contract schema id: ${id}`);
  contractsRegistry.add(schema, description ? { id, description } : { id });
  schemasByName.set(id, schema);
  return schema;
}
