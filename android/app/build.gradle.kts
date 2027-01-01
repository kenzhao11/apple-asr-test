plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.kenzhao.facetranslate.test"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.kenzhao.facetranslate.test"
        minSdk = 26
        targetSdk = 35
        versionCode = 5
        versionName = "0.2.0-diag1-android"
        ndk { abiFilters += "arm64-v8a" }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    sourceSets["test"].resources.srcDir("../../../tests/fixtures")
    testOptions { unitTests.all {
        it.maxHeapSize = "768m"
        it.systemProperty("file.encoding", "UTF-8")
        it.testLogging.showStandardStreams = true
    } }
    buildFeatures { compose = true }
    packaging { jniLibs.useLegacyPackaging = true }
}

dependencies {
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation(platform("androidx.compose:compose-bom:2025.04.01"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.material3:material3")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    testImplementation("junit:junit:4.13.2")
}
