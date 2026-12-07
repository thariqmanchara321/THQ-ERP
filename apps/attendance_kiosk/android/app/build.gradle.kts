import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keyPropertiesFile = rootProject.file("key.properties")
val keyProperties = Properties().apply {
    if (keyPropertiesFile.exists()) {
        FileInputStream(keyPropertiesFile).use { load(it) }
    }
}

fun resolveSigningProp(envName: String, propName: String): String {
    val envVal = System.getenv(envName)?.trim().orEmpty()
    if (envVal.isNotEmpty()) return envVal
    val propVal = keyProperties.getProperty(propName)?.trim().orEmpty()
    if (propVal.isNotEmpty() && !propVal.contains("CHANGE_ME") && !propVal.contains("YOUR_USER")) {
        return propVal
    }
    return ""
}

val releaseStorePath = resolveSigningProp("THQ_ANDROID_KEYSTORE_PATH", "storeFile")
val releaseStorePassword = resolveSigningProp("THQ_ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = resolveSigningProp("THQ_ATTENDANCE_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = resolveSigningProp("THQ_ATTENDANCE_KEY_PASSWORD", "keyPassword")
val requireReleaseSigning =
    (project.findProperty("thqRequireReleaseSigning")?.toString()?.toBooleanStrictOrNull() == true) ||
        (System.getenv("THQ_REQUIRE_RELEASE_SIGNING")?.trim()?.equals("true", ignoreCase = true) == true)

val hasCompleteReleaseSigning =
    releaseStorePath.isNotEmpty() &&
        releaseStorePassword.isNotEmpty() &&
        releaseKeyAlias.isNotEmpty() &&
        releaseKeyPassword.isNotEmpty() &&
        file(releaseStorePath).exists()

if (requireReleaseSigning && !hasCompleteReleaseSigning) {
    throw GradleException(
        "Release signing is required for attendance_kiosk. Provide android/key.properties or THQ_ANDROID_KEYSTORE_PATH, THQ_ANDROID_KEYSTORE_PASSWORD, THQ_ATTENDANCE_KEY_ALIAS, and THQ_ATTENDANCE_KEY_PASSWORD pointing to an existing keystore.",
    )
}

android {
    namespace = "com.thq.erp.attendance_kiosk"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.thq.erp.attendance_kiosk"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasCompleteReleaseSigning) {
            create("release") {
                storeFile = file(releaseStorePath)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            if (hasCompleteReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            } else {
                logger.warn("[WARN] attendance_kiosk release APK is signed with the debug keystore. Configure android/key.properties or env vars for fleet/production release.")
                signingConfig = signingConfigs.getByName("debug")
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
