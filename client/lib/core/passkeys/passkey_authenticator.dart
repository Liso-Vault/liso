// SPDX-License-Identifier: AGPL-3.0-only
/// The platform [PasskeyAuthenticator] for passkey unlock (SPEC §4.6): `navigator.credentials`
/// on the web, the `passkeys_*` plugins on iOS, macOS, Android and Windows, none on Linux.
library;

export 'passkey_native.dart'
    if (dart.library.js_interop) 'passkey_web.dart'
    show createPlatformPasskeyAuthenticator;
