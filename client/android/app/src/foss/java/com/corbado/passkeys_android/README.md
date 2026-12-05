# passkeys_android, foss copy

This is the Android code of [`passkeys_android`](https://pub.dev/packages/passkeys_android) 2.15.0
(BSD-3-Clause, Corbado GmbH; see `LICENSE`), compiled only into the `foss` flavor. The `foss` build
drops the plugin's own Android project because it depends on Google Play services
(`play-services-auth`, `play-services-fido`, `credentials-play-services-auth`), which F-Droid does not
allow.

One change from upstream: `canAuthenticate` checks for a secure screen lock (`KeyguardManager`)
instead of asking the Play services FIDO client. Everything else talks to the system Credential
Manager through `androidx.credentials` (Apache-2.0). Without Play services, passkeys work on Android
14 and later with any installed passkey provider; older Android versions report no provider.

When upgrading `passkeys_android` in `client/pubspec.yaml`, copy its `android/src/main/java` here
again and reapply the change (search for "Liso foss").
