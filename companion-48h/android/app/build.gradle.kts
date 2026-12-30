plugins {
    id("com.android.application")
}

android {
    namespace = "dev.xisland.companion"
    compileSdk = 35

    defaultConfig {
        applicationId = "dev.xisland.companion"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0.0"
        // 只保留 arm64 与 armv7：真机都是 ARM，模拟器另开 x86_64 也行
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
    }

    buildTypes {
        debug {
            applicationIdSuffix = ".debug"
            versionNameSuffix = "-debug.3"
        }
        release {
            isMinifyEnabled = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    // 资产来自 staging 产物（只含运行时文件），不直接指向 pwa 源码目录
    sourceSets["main"].assets.srcDir(rootProject.file("../dist/mobile-pwa"))

    buildFeatures { buildConfig = true }
}

// 调试包允许直接覆盖首版，保持发行包版本不变。
androidComponents.onVariants(androidComponents.selector().withBuildType("debug")) { variant ->
    variant.outputs.forEach { it.versionCode.set(3) }
}

// 依赖里同时出现 kotlin-stdlib 1.8.22 与旧 jdk7/jdk8 1.6.21，会撞重复类；
// 统一收口到新 stdlib（Java 工程不写 Kotlin 代码，不需要 jdk7/jdk8 兼容包）。
configurations.all {
    exclude(group = "org.jetbrains.kotlin", module = "kotlin-stdlib-jdk7")
    exclude(group = "org.jetbrains.kotlin", module = "kotlin-stdlib-jdk8")
}

dependencies {
    // WebViewAssetLoader：用 https://appassets.androidplatform.net 提供本地资产，
    // 这样是安全上下文（WebCrypto / Service Worker 都能用），比 file:// 稳。
    implementation("androidx.webkit:webkit:1.12.1")
    // ComponentActivity：registerForActivityResult 用；zxing 扫码：原生相机解 QR
    implementation("androidx.activity:activity:1.9.2")
    implementation("androidx.window:window:1.3.0")
    implementation("androidx.window:window-java:1.3.0")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")
    testImplementation("junit:junit:4.13.2")
}

// 打包前把 ../pwa 摊到 dist/mobile-pwa，再同步进 assets；APK 里不含测试与截图。
val stagePwa = tasks.register<Exec>("stagePwa") {
    workingDir = rootProject.file("..")
    commandLine("bash", "scripts/stage-pwa.sh")
    inputs.dir(rootProject.file("../pwa"))
    outputs.dir(rootProject.file("../dist/mobile-pwa"))
}

tasks.named("preBuild") { dependsOn(stagePwa) }
// 任何 variant 的 merge*Assets 都要等 staging 完成，避免首次构建拿到空目录
tasks.configureEach {
    if (name.startsWith("merge") && name.endsWith("Assets")) dependsOn(stagePwa)
}
