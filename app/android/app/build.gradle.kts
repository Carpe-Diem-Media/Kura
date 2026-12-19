import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val releasePropertiesFile = rootProject.file("key.properties")
val releaseProperties = Properties().apply {
    if (releasePropertiesFile.exists()) {
        releasePropertiesFile.inputStream().use { load(it) }
    }
}
val releaseApplicationId = providers.gradleProperty("kuraReleaseApplicationId").orNull

val verifyReleaseConfiguration = tasks.register("verifyReleaseConfiguration") {
    doLast {
        require(!releaseApplicationId.isNullOrBlank() && releaseApplicationId != "za.co.kura.reader_lab") {
            "Set -PkuraReleaseApplicationId to the verified Android application ID."
        }
        val required = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        require(required.all { !releaseProperties.getProperty(it).isNullOrBlank() }) {
            "Configure storeFile, storePassword, keyAlias and keyPassword in android/key.properties."
        }
        require(rootProject.file(releaseProperties.getProperty("storeFile")).isFile) {
            "The release keystore file does not exist."
        }
    }
}

android {
    namespace = "za.co.kura.reader_lab"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "za.co.kura.reader_lab"
        manifestPlaceholders["appLabel"] = "Kura Leeslab"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            releaseProperties.getProperty("storeFile")?.let { storeFile = rootProject.file(it) }
            storePassword = releaseProperties.getProperty("storePassword")
            keyAlias = releaseProperties.getProperty("keyAlias")
            keyPassword = releaseProperties.getProperty("keyPassword")
        }
    }
    buildTypes {
        release {
            manifestPlaceholders["appLabel"] = "Kura"
            signingConfig = signingConfigs.getByName("release")
        }
    }
}

androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        releaseApplicationId?.let { variant.applicationId.set(it) }
    }
}

tasks.matching { it.name == "preReleaseBuild" }.configureEach {
    dependsOn(verifyReleaseConfiguration)
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
dependencies { coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5") }
