# F-Droid packaging (`com.liso.app`)

Liso's Android `foss` flavor builds from public source in `Liso-Vault/liso` with zero proprietary Google code (no Google Play Services, Firebase, ML Kit, or Play Billing):

- **Push wake-ups:** UnifiedPush (`org.unifiedpush.android:connector` + Tink)
- **QR scanner:** ZXing (`com.journeyapps:zxing-android-embedded`)
- **Passkeys:** Android Credential Manager (`androidx.credentials:credentials`)
- **Verifier:** `client/tool/check_foss_apk.sh`
- **Fastlane metadata:** `client/fastlane/metadata/android/` (34 locales, screenshots, feature graphic, icon, and changelogs)

## Submitting to `fdroiddata`

1. Fork <https://gitlab.com/fdroid/fdroiddata>.
2. Copy `com.liso.app.yml` into `metadata/com.liso.app.yml` in your `fdroiddata` checkout.
3. Run `fdroid lint com.liso.app` and `fdroid build --test com.liso.app` inside the F-Droid buildserver / container.
4. Open a merge request against `fdroid/fdroiddata`.

## Self-hosted F-Droid repository

The `.github/workflows/release-fdroid.yml` workflow builds and verifies the `foss` APK on `v*` tags and generates an F-Droid repository index (`fdroid update`) when `FDROID_KEYSTORE_BASE64`, `FDROID_KEY_PASS`, and `FDROID_REPO_URL` are configured.
