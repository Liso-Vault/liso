import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

// Firebase (FCM) config for the `play` flavor only, read from android/firebase.properties
// (gitignored; copy firebase.properties.example). Without it the play build gets MOCK values and
// push stays unsupported at runtime (packages/liso_push). The foss flavor never sees these.
val firebaseProperties = Properties()
val firebasePropertiesFile = rootProject.file("firebase.properties")
if (firebasePropertiesFile.exists()) {
    FileInputStream(firebasePropertiesFile).use { firebaseProperties.load(it) }
}
fun firebaseValue(key: String): String =
    firebaseProperties.getProperty(key)?.trim()?.takeIf { it.isNotEmpty() } ?: "MOCK_$key"
val firebaseIsMock = listOf("appId", "apiKey", "projectId", "senderId")
    .any { firebaseValue(it).startsWith("MOCK_") }

android {
    namespace = "com.liso.app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.liso.app"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildFeatures {
        resValues = true
    }

    // Store flavors (plan 2026-12-04 §3 A12): `play` (default, Google Play) adds FCM; `foss`
    // (F-Droid and the open source build) uses UnifiedPush and has no Google/Firebase
    // dependency. Without --flavor, Android builds `play` (see the end of this file).
    flavorDimensions += "store"
    productFlavors {
        create("foss") {
            dimension = "store"
        }
        create("play") {
            dimension = "store"
            isDefault = true
            resValue("string", "liso_fcm_app_id", firebaseValue("appId"))
            resValue("string", "liso_fcm_api_key", firebaseValue("apiKey"))
            resValue("string", "liso_fcm_project_id", firebaseValue("projectId"))
            resValue("string", "liso_fcm_sender_id", firebaseValue("senderId"))
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = keystoreProperties.getProperty("storeFile")?.let { file(it) }
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.credentials:credentials:1.6.0")
    // AutoFill suggestions inside the keyboard (Android 11+ inline suggestions UI).
    implementation("androidx.autofill:autofill:1.1.0")

    // Push transports, one per store flavor (packages/liso_push supplies the shared plugin).
    // play: FCM data messages. The BOM pins every Firebase artifact version.
    "playImplementation"(platform("com.google.firebase:firebase-bom:35.2.0"))
    "playImplementation"("com.google.firebase:firebase-messaging")
    // foss: UnifiedPush connector (Apache-2.0; needs Tink, Apache-2.0, for RFC 8291 decryption).
    // The connector depends on the JVM `tink` artifact, which duplicates every class of the
    // `tink-android` that flutter_secure_storage already brings, so it is swapped for
    // tink-android at the connector's Tink version (UnifiedPush's documented setup).
    "fossImplementation"("org.unifiedpush.android:connector:3.3.6") {
        exclude(group = "com.google.crypto.tink", module = "tink")
    }
    "fossImplementation"("com.google.crypto.tink:tink-android:1.24.0")
    // foss: QR scanning with ZXing (Apache-2.0) in place of mobile_scanner's Google ML Kit
    // (src/foss/kotlin/com/liso/app/flavor/FossQrScanner.kt).
    "fossImplementation"("com.journeyapps:zxing-android-embedded:4.3.0")
    "fossImplementation"("com.google.zxing:core:3.5.3")
}

// foss: no proprietary Google code (F-Droid; LICENSING.md). Three plugins bring it in, so the foss
// build drops their Android projects and src/foss supplies Google-free classes under the names
// GeneratedPluginRegistrant uses:
// - mobile_scanner (Google ML Kit): a no-op stand-in; ZXing reads QR codes (FossQrScanner).
// - passkeys_android (Play services auth/FIDO): a copy of its Android code without Play services.
// - purchases_flutter (Play Billing): a no-op stand-in; plans are bought on the web checkout.
// The group excludes are a backstop so nothing proprietary sneaks back in through another plugin;
// `tool/check_foss_apk.sh` checks the built APK.
val fossDroppedPlugins = listOf("mobile_scanner", "passkeys_android", "purchases_flutter")
val fossBannedGroups = listOf(
    "com.google.android.gms",
    "com.google.mlkit",
    "com.google.firebase",
    "com.google.android.datatransport",
    "com.google.android.odml",
    "com.google.android.libraries.identity.googleid",
    "com.android.billingclient",
    "com.revenuecat.purchases",
)
configurations.configureEach {
    if (name.startsWith("foss")) {
        fossDroppedPlugins.forEach { exclude(module = it) }
        fossBannedGroups.forEach { exclude(group = it) }
        exclude(group = "androidx.credentials", module = "credentials-play-services-auth")
    }
}

// Warn (don't fail) when a play build has no real Firebase config yet.
gradle.taskGraph.whenReady {
    val buildsPlay = allTasks.any { it.project == project && it.name.contains("Play") }
    if (buildsPlay && firebaseIsMock) {
        logger.warn(
            "warning: android/firebase.properties is missing or incomplete; the play flavor " +
                "uses MOCK Firebase values and FCM push will report unsupported.",
        )
    }
}

// `play` is the default Android build. A run or build without --flavor (`flutter run`,
// `flutter build apk`, the shared Run Release/Run Debug scripts) asks Gradle for the
// flavorless `assemble<Type>` / `bundle<Type>`, which would build every flavor while the Flutter
// tool then looks for `app-<type>.apk` / `app-<type>.aab` (and installed a stale one). So for
// those requests only the play variants are built, and their output is copied to the
// flavorless name the tool expects. `--flavor foss` / `--flavor play` are unaffected.
val flavorlessRequest = Regex("^(:app:)?(assemble|bundle)(Debug|Profile|Release)$")
val buildsDefaultFlavorOnly = gradle.startParameter.taskNames.any { flavorlessRequest.matches(it) }
if (buildsDefaultFlavorOnly) {
    androidComponents {
        beforeVariants { variant ->
            if (variant.flavorName == "foss") variant.enable = false
        }
    }
}
listOf("debug", "profile", "release").forEach { type ->
    val cap = type.replaceFirstChar { it.uppercase() }
    val copyApk = tasks.register<Copy>("copyDefaultFlavorApk$cap") {
        from(layout.buildDirectory.file("outputs/flutter-apk/app-play-$type.apk"))
        into(layout.buildDirectory.dir("outputs/flutter-apk"))
        rename { "app-$type.apk" }
    }
    val copyAab = tasks.register<Copy>("copyDefaultFlavorAab$cap") {
        from(layout.buildDirectory.file("outputs/bundle/play$cap/app-play-$type.aab"))
        into(layout.buildDirectory.dir("outputs/bundle/$type"))
        rename { "app-$type.aab" }
    }
    tasks.matching { it.name == "assemble$cap" }.configureEach {
        if (buildsDefaultFlavorOnly) finalizedBy(copyApk)
    }
    tasks.matching { it.name == "bundle$cap" }.configureEach {
        if (buildsDefaultFlavorOnly) finalizedBy(copyAab)
    }
}
