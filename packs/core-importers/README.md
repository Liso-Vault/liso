# Liso core importers

Each importer is a declarative mapping (no code) run by `liso_packs`' importer engine.
`tests/importers/<name>/` holds a small made-up export (`input.csv` or `input.json`) and the items
the engine must produce (`expected.json`); `dart test` in `dart/liso_packs` checks every one.

Column layouts follow each product's documented export as of late 2026. Formats drift, so
when an export changes, add the new columns as `from` alternatives rather than replacing the old ones.
KeePass KDBX/XML is not read: export to CSV from KeePassXC first.
