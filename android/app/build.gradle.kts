import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

val repo = rootDir.parentFile
val dictionary = repo.resolve("build")

android {
    namespace = "com.amanthanvi.dictio"
    compileSdk { version = release(37) { minorApiLevel = 2 } }
    ndkVersion = "30.0.14904198"

    defaultConfig {
        applicationId = "com.amanthanvi.dictio"
        minSdk = 28
        targetSdk = 37
        versionCode = 1
        versionName = "1.0.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += "arm64-v8a" }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"))
            // Left unsigned, so that it cannot ship under a throwaway key by accident.
        }
        // The release build, installable on an emulator: `./gradlew installLocal`.
        create("local") {
            initWith(getByName("release"))
            signingConfig = signingConfigs.getByName("debug")
            matchingFallbacks += "release"
        }
    }

    // The dictionary is read straight out of the APK, which needs it uncompressed.
    androidResources { noCompress += "dictio" }
    sourceSets.getByName("main").assets.directories.add(layout.buildDirectory.dir("dictionary").get().asFile.path)

    buildFeatures { compose = true }
    packaging { resources.excludes += "/META-INF/{AL2.0,LGPL2.1}" }
}

val copyDictionary = tasks.register<Sync>("copyDictionary") {
    from(dictionary) { include("en.dictio") }
    from(repo.resolve("licenses")) { include("NOTICES.txt") }
    into(layout.buildDirectory.dir("dictionary"))
    doFirst {
        check(inputs.files.any { it.name == "en.dictio" }) {
            "build/en.dictio is missing. Run scripts/fetch-pack.sh, or build it as described in data/README.md."
        }
    }
}

val buildEngine = tasks.register<Exec>("buildEngine") {
    val sdk = providers.environmentVariable("ANDROID_HOME").orNull
        ?: Properties().apply { rootDir.resolve("local.properties").takeIf(File::exists)?.reader()?.use(::load) }.getProperty("sdk.dir")
    workingDir = repo
    environment("ANDROID_NDK_HOME", "$sdk/ndk/${android.ndkVersion}")
    commandLine("cargo", "ndk", "-t", "arm64-v8a", "-P", "28", "-o", "android/app/src/main/jniLibs", "build", "--release", "-p", "dictio-core", "--lib")
    inputs.files(fileTree(repo.resolve("core/src")), repo.resolve("core/Cargo.toml"), repo.resolve("Cargo.lock"))
    outputs.dir("src/main/jniLibs")
}

tasks.named("preBuild") { dependsOn(copyDictionary, buildEngine) }

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.navigation3:navigation3-ui:1.2.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")

    androidTestImplementation(platform("androidx.compose:compose-bom:2026.12.00"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
