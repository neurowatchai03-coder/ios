plugins {
    id("com.android.application")
    id("com.google.gms.google-services")
    id("dev.flutter.flutter-gradle-plugin")
    id("org.jetbrains.kotlin.android")
}

android {
    namespace = "com.example.untitled5"
    compileSdk = 36  // ← UPDATED (was 34)
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.example.untitled5"
        minSdk = flutter.minSdkVersion
        targetSdk = 34  // ← UPDATED (was 34)
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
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
    // Firebase BOM - manages all Firebase library versions
    implementation(platform("com.google.firebase:firebase-bom:33.1.0"))

    // Use main modules instead of the deprecated -ktx extensions
    implementation("com.google.firebase:firebase-common")
    implementation("com.google.firebase:firebase-firestore")
    implementation("com.google.firebase:firebase-analytics")
    implementation("com.google.firebase:firebase-auth")

    // Coroutines integration for Firebase Tasks (.await() support)
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-play-services:1.8.1")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")

    // UI & Core
    implementation("androidx.core:core-splashscreen:1.0.1")

    // Background Tasks
    implementation("androidx.work:work-runtime-ktx:2.9.0")

    // AI/ML
    implementation("com.google.ai.client.generativeai:generativeai:0.9.0")

    // Camera
    val cameraxVersion = "1.3.0"
    implementation("androidx.camera:camera-core:${cameraxVersion}")
    implementation("androidx.camera:camera-camera2:${cameraxVersion}")
    implementation("androidx.camera:camera-lifecycle:${cameraxVersion}")

    // ML Kit Face Detection
    implementation("com.google.mlkit:face-detection:16.1.5")

    // Lifecycle
    implementation("androidx.lifecycle:lifecycle-common:2.6.1")
    implementation("androidx.lifecycle:lifecycle-runtime:2.6.1")

    // JSON
    implementation("com.google.code.gson:gson:2.10.1")
}