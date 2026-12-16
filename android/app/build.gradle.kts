import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val releaseStoreFile = if (keystorePropertiesFile.isFile) {
    keystorePropertiesFile.reader(Charsets.UTF_8).use { keystoreProperties.load(it) }
    val rawStoreFile = keystoreProperties.getProperty("storeFile")?.trim().orEmpty()
    if (rawStoreFile.isNotEmpty()) {
        val appRelativeOrAbs = file(rawStoreFile)
        if (appRelativeOrAbs.isFile) appRelativeOrAbs else rootProject.file(rawStoreFile)
    } else {
        null
    }
} else {
    null
}
val hasReleaseSigning = releaseStoreFile != null &&
    releaseStoreFile.isFile &&
    !keystoreProperties.getProperty("keyAlias").isNullOrBlank() &&
    !keystoreProperties.getProperty("keyPassword").isNullOrBlank() &&
    !keystoreProperties.getProperty("storePassword").isNullOrBlank()
val requireReleaseSigning = when (providers.gradleProperty("requireReleaseSigning").orNull?.lowercase()) {
    "true" -> true
    "false", null -> false
    else -> throw GradleException("requireReleaseSigning must be true or false.")
}
if (!hasReleaseSigning) {
    if (requireReleaseSigning) {
        throw GradleException(
            "Release signing is required. Set storeFile, storePassword, keyAlias, and keyPassword in " +
                "android/key.properties and make sure storeFile points to an existing keystore.",
        )
    }
    logger.warn(
        "Release signing is unavailable. Release builds will use the debug keystore. " +
            "Pass -PrequireReleaseSigning=true to enforce release signing.",
    )
}

android {
    namespace = "com.lirvelo.app"
    compileSdk = 36
    ndkVersion = "28.2.13676358"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    dependenciesInfo {
        includeInApk = false
        includeInBundle = false
    }

    defaultConfig {
        applicationId = "com.lirvelo.app"
        minSdk = 26
        targetSdk = 36
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias").trim()
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = releaseStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            ndk {
                debugSymbolLevel = "NONE"
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
        resources {
            excludes += listOf(
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE",
                "META-INF/LICENSE.txt",
                "META-INF/NOTICE",
                "META-INF/NOTICE.txt",
                "META-INF/*.kotlin_module",
                "DebugProbesKt.bin"
            )
        }
    }
}

// Exclude media_kit's unused web-only HLS bundle from Android APKs
// without affecting Windows builds or Flutter's AssetManifest.bin.
tasks.withType<com.flutter.gradle.tasks.CopyFlutterAssetsTask>().configureEach {
    doLast {
        destinationDir.get().asFile
            .resolve("flutter_assets/packages/media_kit/assets/web")
            .deleteRecursively()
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
    implementation("androidx.exifinterface:exifinterface:1.3.7")
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}
