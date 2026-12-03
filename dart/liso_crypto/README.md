# liso_crypto

Dart implementation of the Liso v2 cryptography spec
([`packages/crypto-spec/SPEC.md`](../../packages/crypto-spec/SPEC.md)) on `package:sodium` (Sumo
API) plus `package:crypto` for SHA-256, HMAC and PBKDF2. BIP-39 (English) is implemented in house
with the wordlist as a Dart const. Byte-for-byte compatible with `@liso/crypto-ts`; both run the
shared vectors.

```dart
import 'package:liso_crypto/liso_crypto.dart';

await ready(); // load libsodium once

final phrase = generateMnemonic(); // 12 words
final seed = mnemonicToSeed(phrase);
final amk = generateKey();
final slot = createRecoverySlot(recoveryKek: deriveRecoveryKek(seed), amk: amk, accountId: accountId);
```

All functions are synchronous after `ready()` (Argon2id blocks; run it in an isolate from UI code).
Errors are `LisoCryptoException` with a `LisoErrorCode` whose `wire` string matches the spec.
Optional `nonce` / `nonces` parameters exist for test vectors only.

## Native libsodium

`sodium` 4.x builds libsodium from source with a build hook, so every build machine needs a C
toolchain (Xcode command line tools on macOS). Plain `dart test` works: the hook runs for the root
package, which is why the workspace root (`dart/pubspec.yaml`) also lists `sodium` as a dev
dependency. The first run compiles libsodium (about 30 s); later runs reuse
`.dart_tool/hooks_runner`.

## Commands

```sh
cd dart
dart analyze --fatal-infos liso_crypto
dart test liso_crypto                     # every vector in packages/crypto-spec/vectors
cd liso_crypto && dart run tool/bench_argon2.dart
```

Tests find the vectors by walking up from the working directory to `packages/crypto-spec/vectors`.

License: Apache-2.0.
