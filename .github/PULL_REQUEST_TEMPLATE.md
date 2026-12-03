## What and why

<!-- What does this change, and why? Link the issue: "Fixes #123". -->

## How it was tested

<!-- Commands you ran (e.g. `flutter test`, `pnpm --filter @liso/extension test`, `cd dart/liso_crypto && dart test`) and anything you checked by hand. Screenshots for UI changes (no vault contents). -->

## Checklist

- [ ] I have signed the [CLA](https://github.com/Liso-Vault/liso/blob/main/CLA.md) by commenting "I have read the Liso CLA (CLA.md) and I agree to it." on this pull request (first contribution only).
- [ ] Tests cover the change, and the checks for the parts I touched pass locally.
- [ ] I formatted only the code I changed (`dart format`, `pnpm exec biome check --write <files>`).
- [ ] No secrets, keys, `dart_defines/*.json` or `.dev.vars` files, and nothing logs plaintext or keys.
- [ ] No analytics, crash-reporting, ad or attribution SDKs, and no new dependency without a reason given above.

If it applies:

- [ ] **Crypto or wire format:** `packages/crypto-spec/SPEC.md` (or `packages/contracts`) is updated, the vectors are regenerated, and both the Dart and TypeScript implementations pass them.
- [ ] **New user-facing strings:** added to `client/assets/translations/en.json` or `apps/extension/public/_locales/en/messages.json`; other locales are left for human translators, not filled with English or machine translation.
- [ ] **Packs:** `pack-check --strict` passes and the bundled copies are regenerated (`client/tool/bundle_packs.dart`, `dart/cli/tool/bundle_packs.dart`).
- [ ] **Docs:** READMEs are updated for changed commands, flags or behavior.
