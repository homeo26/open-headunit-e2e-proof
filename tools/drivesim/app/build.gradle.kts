plugins {
    id("com.android.application")
    kotlin("android")
}

android {
    namespace = "dev.homeo.drivesim"
    compileSdk = 36
    defaultConfig {
        applicationId = "dev.homeo.drivesim"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

kotlin { jvmToolchain(17) }

dependencies {
    implementation("com.google.android.gms:play-services-location:21.3.0")
}
