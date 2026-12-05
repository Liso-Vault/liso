# Liso core importers

Each importer is a declarative mapping (no code) run by `liso_packs`' importer engine.
`tests/importers/<name>/` holds a small made-up export (`input.csv` or `input.json`) and the items
the engine must produce (`expected.json`); `dart test` in `dart/liso_packs` checks every one.

Column layouts follow each product's documented export as of late 2026. Formats drift, so
when an export changes, add the new columns as `from` alternatives rather than replacing the old ones.
KeePass KDBX is not read (KeePass 2 XML is read by the app's built-in reader, not a pack importer).

Zip exports declare `container` (1Password `export.data`, Proton Pass `data.json`, Dashlane's five
CSVs). The SDK opens the zip and runs every importer from the same `source` whose entry it holds.
Fixtures use only made-up example.com data.
