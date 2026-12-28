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
        versionCode = 3
        versionName = "1.0.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }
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

val engineInputs = files(
    repo.resolve("Cargo.toml"), repo.resolve("Cargo.lock"), repo.resolve("core/Cargo.toml"),
    fileTree(repo.resolve("core/src")),
)

val indexDictionary = tasks.register<Exec>("indexDictionary") {
    val source = dictionary.resolve("en.dictio")
    val output = layout.buildDirectory.file("indexed/en.dictio")
    inputs.files(
        source, engineInputs, repo.resolve("core/examples/mobile_pack.rs"),
        repo.resolve("scripts/mobile-pack.sh"),
    )
    outputs.file(output)
    workingDir = repo
    commandLine("sh", "scripts/mobile-pack.sh", output.get().asFile)
    doFirst {
        check(source.isFile) {
            "build/en.dictio is missing. Run scripts/fetch-pack.sh, or build it as described in data/README.md."
        }
    }
}

val copyDictionary = tasks.register<Sync>("copyDictionary") {
    from(indexDictionary)
    from(repo.resolve("licenses")) { include("NOTICES.txt") }
    into(layout.buildDirectory.dir("dictionary"))
}

val buildEngine = tasks.register<Exec>("buildEngine") {
    val engineAbis = android.defaultConfig.ndk.abiFilters.sorted()
    val sdk = providers.environmentVariable("ANDROID_HOME").orNull
        ?: Properties().apply { rootDir.resolve("local.properties").takeIf(File::exists)?.reader()?.use(::load) }.getProperty("sdk.dir")
    workingDir = repo
    environment("ANDROID_NDK_HOME", "$sdk/ndk/${android.ndkVersion}")
    commandLine(
        listOf("cargo", "ndk") + engineAbis.flatMap { listOf("-t", it) } +
            listOf("-P", "28", "-o", "android/app/src/main/jniLibs", "build", "--locked", "--release", "-p", "dictio-core", "--lib"),
    )
    inputs.property("abis", engineAbis)
    inputs.property("ndkVersion", android.ndkVersion)
    inputs.files(engineInputs)
    outputs.files(engineAbis.map { "src/main/jniLibs/$it/libdictio_core.so" })
}

tasks.named("preBuild") { dependsOn(copyDictionary, buildEngine) }

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.runtime:runtime-retain")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.navigationevent:navigationevent-compose:1.1.2")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")

    androidTestImplementation(platform("androidx.compose:compose-bom:2026.12.00"))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
