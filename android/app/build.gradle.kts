import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 签名：android/key.properties 存在才用自有签名，否则回退 debug。
// key.properties 字段为 Flutter 官方约定（storeFile/storePassword/
// keyAlias/keyPassword），由完整版工作流从 Secrets 生成，不入库。
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseSigning = keystorePropertiesFile.exists()
if (hasReleaseSigning) {
    keystoreProperties.load(keystorePropertiesFile.inputStream())
}

// libbox 内核条件编译：android/app/libs/libbox.aar 由 CI 的
// tool/fetch_libbox.sh 自构建放入（不提交仓库）。
// AAR 存在 -> src/kernel（真 VpnService）+ 链接 AAR；
// AAR 缺失 -> src/nokernel（占位服务，start 返回 core_unavailable），
// 无内核也能编译出包。见 docs/kernel-integration.md。
val libboxAar = file("libs/libbox.aar")
val hasLibbox = libboxAar.exists()
println("SkyLane: libbox.aar ${if (hasLibbox) "present (kernel build)" else "absent (no-kernel build)"}")

android {
    namespace = "com.bj1995112.skylane"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.bj1995112.skylane"
        // libbox 主变体要求 minSdk 24（v1.14 起 androidapi 24），显式锁定，
        // 不用 flutter.minSdkVersion 默认值。
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        // 只出 arm64，与 CI 构建目标一致；如需多 ABI 再放开。
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
        // 界面只有简体中文（英文为依赖库兜底文案）：裁掉 CameraX/
        // ML Kit 等依赖库的其它语言资源，配合 shrinkResources 瘦身。
        resourceConfigurations += listOf("zh", "en")
    }

    sourceSets {
        getByName("main") {
            java.srcDirs(
                "src/main/kotlin",
                if (hasLibbox) "src/kernel/kotlin" else "src/nokernel/kotlin",
            )
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // R8 代码收缩/混淆 + 资源收缩：主要压 CameraX/ML Kit/
            // Kotlin 的 dex 与依赖库资源。libbox 与 Flutter 的 JNI
            // 反射入口在 proguard-rules.pro 中显式 keep，勿删。
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }

    packaging {
        jniLibs {
            // 瘦身：.so 在 APK 内压缩存储（extractNativeLibs=true，
            // 安装时解压）。libbox/Flutter 的 .so 未压缩时占 APK
            // 大头，压缩后下载体积显著减小；代价是安装稍慢、安装后
            // 磁盘多一份解压副本，运行性能无影响。
            useLegacyPackaging = true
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
    // KernelChannel 更新安装用 FileProvider，显式声明不靠传递依赖。
    implementation("androidx.core:core:1.13.1")
    if (hasLibbox) {
        implementation(files(libboxAar))
        // libbox 1.15+ LocalDNSTransport 为 suspend 函数，绑定依赖协程。
        implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")
    }
}
