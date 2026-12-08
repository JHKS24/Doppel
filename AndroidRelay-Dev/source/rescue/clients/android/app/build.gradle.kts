plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

dependencyLocking { lockAllConfigurations() }

val relaySigningStore = providers.gradleProperty("relaySigningStore")
    .orElse("${System.getProperty("user.home")}/.android/debug.keystore")
val relaySigningPassword = providers.environmentVariable("ANDROID_RELAY_SIGNING_STORE_PASSWORD").orElse("android")
val relaySigningAlias = providers.gradleProperty("relaySigningAlias").orElse("androiddebugkey")
val relaySigningKeyPassword = providers.environmentVariable("ANDROID_RELAY_SIGNING_KEY_PASSWORD").orElse("android")
val relayUnsignedForRemoteSigning = providers.gradleProperty("relayUnsignedForRemoteSigning")
    .map { it.toBooleanStrict() }.orElse(false)

val cloneSigningStore = providers.environmentVariable("ANDROID_RELAY_CLONE_SIGNING_STORE")
    .orElse("${System.getProperty("user.home")}/.android/doppel-clone.p12")
val cloneSigningPassword = providers.environmentVariable("ANDROID_RELAY_CLONE_SIGNING_PASSWORD")
val cloneUseDebugKey = providers.gradleProperty("relayCloneUseDebugKey")
    .map { it.toBooleanStrict() }.orElse(false)

val releaseRTCInputs = layout.buildDirectory.dir("generated/rtc-release-inputs")
val debugRTCInputs = layout.buildDirectory.dir("generated/rtc-debug-inputs")
val verifyRelayReleaseInputs by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    commandLine("python3", "Scripts/stage_android_rtc_release.py", "--root", ".",
        "--output", releaseRTCInputs.get().asFile.absolutePath)
}
val verifyScreenServerInputs by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    commandLine("python3", "Scripts/verify_screen_server.py")
}
val privateWebRTC = providers.environmentVariable("ANDROID_RELAY_WEBRTC_INPUTS")
val webRTCInput = privateWebRTC.map { file(it) }.getOrElse(rootProject.file("../../.deps/google-webrtc-145.17.0"))
val verifyPrivateWebRTC by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    doFirst {
        check(privateWebRTC.isPresent) { "Release requires ANDROID_RELAY_WEBRTC_INPUTS from Scripts/prepare_webrtc_release.py." }
    }
    commandLine("python3", "Scripts/prepare_webrtc_release.py", "--verify", "--output", webRTCInput.absolutePath)
}

android {
    namespace = "local.androidrelay.companion"
    compileSdk = 35
    ndkVersion = "28.1.13356709"

    defaultConfig {
        applicationId = "local.androidrelay.companion"
        minSdk = 29
        targetSdk = 35
        versionCode = 257
        versionName = "1.0.0"

        ndk { abiFilters += "arm64-v8a" }

    }

    signingConfigs {
        create("relayClone") {
            storeFile = file(cloneSigningStore.get())
            storePassword = cloneSigningPassword.orNull
            keyAlias = "android-relay-clone"
            keyPassword = cloneSigningPassword.orNull
        }
        create("relayRelease") {
            storeFile = file(relaySigningStore.get())
            storePassword = relaySigningPassword.get()
            keyAlias = relaySigningAlias.get()
            keyPassword = relaySigningKeyPassword.get()
        }
    }
    flavorDimensions += "identity"
    productFlavors {
        create("real") {
            dimension = "identity"
            manifestPlaceholders["relayAuthorityPrefix"] = "local.androidrelay"
            manifestPlaceholders["relayAppLabel"] = "@string/app_name"
            buildConfigField("String", "RELAY_AUTHORITY_PREFIX", "\"local.androidrelay\"")
            buildConfigField("String", "RELAY_DISCOVERY_TYPE", "\"_androidrelay._tcp.\"")
        }
        create("clone") {
            dimension = "identity"
            applicationIdSuffix = ".clone"
            manifestPlaceholders["relayAuthorityPrefix"] = "local.androidrelay.clone"
            manifestPlaceholders["relayAppLabel"] = "Doppel"
            buildConfigField("String", "RELAY_AUTHORITY_PREFIX", "\"local.androidrelay.clone\"")
            buildConfigField("String", "RELAY_DISCOVERY_TYPE", "\"_arclone._tcp.\"")
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = true
            isDebuggable = false
            signingConfig = if (relayUnsignedForRemoteSigning.get()) null else signingConfigs.getByName("relayRelease")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures { aidl = true; buildConfig = true }
    packaging.resources.excludes += "META-INF/versions/*/OSGI-INF/MANIFEST.MF"
    packaging.resources.merges += "META-INF/LICENSE.md"
    sourceSets.getByName("main").java.srcDir(rootProject.file("third_party/aosp-mms/src"))
    sourceSets.getByName("main").assets.srcDir(rootProject.file("third_party/aosp-mms/notices"))
    sourceSets.getByName("release").jniLibs.srcDir(releaseRTCInputs.map { it.dir(".deps/build/rtc-android/jniLibs") })
    sourceSets.getByName("release").assets.srcDir(releaseRTCInputs.map { it.dir(".deps/build/rtc-android/notices") })
    sourceSets.getByName("debug").jniLibs.srcDir(debugRTCInputs.map { it.dir("jniLibs") })
    sourceSets.getByName("debug").assets.srcDir(debugRTCInputs.map { it.dir("notices") })
}
androidComponents {
    onVariants(selector().withFlavor("identity" to "clone")) { variant ->
        val signer = if (variant.buildType == "debug" && cloneUseDebugKey.get()) "debug" else "relayClone"
        if (!relayUnsignedForRemoteSigning.get()) {
            variant.signingConfig?.setConfig(android.signingConfigs.getByName(signer))
        }
    }
    onVariants(selector().withBuildType("release")) { variant ->
        val suffix = variant.name.replaceFirstChar { it.uppercase() }
        tasks.matching { it.name == "validateSigning$suffix" || it.name == "package$suffix" }.configureEach {
            dependsOn(verifyRelayReleaseInputs, verifyPrivateWebRTC)
        }
    }
}

val buildNativeRelayRTC by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    commandLine("bash", "Scripts/build_rtc_transport.sh", "android",
        "--output-dir", debugRTCInputs.get().asFile.absolutePath)
    inputs.dir(rootProject.file("../../packages/rtc"))
    inputs.file(rootProject.file("../../Scripts/build_rtc_transport.sh"))
    outputs.upToDateWhen { false }
}
tasks.matching { it.name.startsWith("pre") && it.name.endsWith("DebugBuild") }.configureEach { dependsOn(buildNativeRelayRTC) }
tasks.matching { it.name.startsWith("pre") && it.name.endsWith("ReleaseBuild") }.configureEach {
    dependsOn(verifyRelayReleaseInputs, verifyPrivateWebRTC)
}
tasks.named("preBuild").configure { dependsOn(verifyScreenServerInputs) }
if (privateWebRTC.isPresent) tasks.named("preBuild").configure { dependsOn(verifyPrivateWebRTC) }

val buildGuardTouchInput by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    commandLine("bash", "Scripts/build_guard_touch_input.sh")
    inputs.file("src/main/cpp/guard_touch_input.c")
    inputs.file("src/main/cpp/guard_touch_parser.h")
    inputs.file(rootProject.file("../../Scripts/build_guard_touch_input.sh"))
    outputs.file(layout.buildDirectory.file("generated/guard-touch/jniLibs/arm64-v8a/libguard_touch_input.so"))
}
android.sourceSets.getByName("main").jniLibs.srcDir(layout.buildDirectory.dir("generated/guard-touch/jniLibs"))
tasks.named("preBuild").configure { dependsOn(buildGuardTouchInput) }

val buildIndependentVideo by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    commandLine("bash", "Scripts/build_independent_video.sh")
    inputs.dir(rootProject.file("../../packages/video"))
    inputs.file("src/main/cpp/independent_video_jni.c")
    inputs.file(rootProject.file("../../Scripts/build_independent_video.sh"))
    outputs.file(layout.buildDirectory.file("generated/independent-video/jniLibs/arm64-v8a/libindependent_video.so"))
}
android.sourceSets.getByName("main").jniLibs.srcDir(layout.buildDirectory.dir("generated/independent-video/jniLibs"))
tasks.named("preBuild").configure { dependsOn(buildIndependentVideo) }

val launcherResources = layout.buildDirectory.dir("generated/launcher/res")
val generateLauncherIcon by tasks.registering(Sync::class) {
    from(rootProject.file("../../Design/Assets/android-relay-hybrid-a-white.webp"))
    into(launcherResources.map { it.dir("drawable-nodpi") })
    rename { "android_relay_launcher.webp" }
}
android.sourceSets.getByName("main").res.srcDir(launcherResources)
tasks.named("preBuild").configure { dependsOn(generateLauncherIcon) }

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.6.4")
    implementation(files(webRTCInput.resolve("libwebrtc.aar")))
    implementation("com.github.MuntashirAkon:libadb-android:3.1.1") {
        exclude(group = "org.bouncycastle", module = "bcprov-jdk15to18")
    }
    implementation("org.bouncycastle:bcpkix-jdk18on:1.86")
    implementation("org.conscrypt:conscrypt-android:2.7.0")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}

val stageHelperRules by tasks.registering(Exec::class) {
    workingDir(rootProject.file("../.."))
    commandLine("python3", "Scripts/stage_helper_rules.py")
    inputs.dir(rootProject.file("../../docs/helper"))
    inputs.file(rootProject.file("../../Scripts/stage_helper_rules.py"))
    outputs.dir(layout.buildDirectory.dir("generated/helper"))
}
android.sourceSets.getByName("main").assets.srcDir(layout.buildDirectory.dir("generated/helper/assets"))
tasks.named("preBuild").configure { dependsOn(stageHelperRules) }

val fetchGoogleWebRTC by tasks.registering(Exec::class) {
    onlyIf { !privateWebRTC.isPresent }
    workingDir(rootProject.file("../.."))
    commandLine("bash", "Scripts/fetch_google_webrtc.sh")
    inputs.file(rootProject.file("../../Scripts/fetch_google_webrtc.sh"))
    outputs.file(rootProject.file("../../.deps/google-webrtc-145.17.0/libwebrtc.aar"))
}
tasks.named("preBuild").configure { dependsOn(fetchGoogleWebRTC) }

val googleWebRTCAssets = layout.buildDirectory.dir("generated/google-webrtc-notices/assets")
val packageGoogleWebRTCNotices by tasks.registering(Sync::class) {
    dependsOn(fetchGoogleWebRTC)
    from(webRTCInput.resolve("notices"))
    into(googleWebRTCAssets.map { it.dir("google-webrtc") })
}
android.sourceSets.getByName("main").assets.srcDir(googleWebRTCAssets)
tasks.named("preBuild").configure { dependsOn(packageGoogleWebRTCNotices) }
