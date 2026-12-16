import java.io.FileInputStream
import java.util.Properties

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.kagi.kagi"
    // 組み込みの Tor（tor-android 0.4.9）が 37 以上でのビルドを求めるため。動く端末（minSdk）と振る舞い（targetSdk）は変えない
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    // ネイティブの部品（Tor・Snowflake など）を APK の中で圧縮しておく。配布の大きさがおよそ半分になる
    // （入れるときに端末の中で展開される）
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.kagi.kagi"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile.exists()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
                storeType = keystoreProperties["storeType"] as String
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (keystorePropertiesFile.exists()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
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
    // MP4 の入れ物に入れ直せない動画（WebM・AVI など）を、端末の中で H.264 / AAC の MP4 に作り直す。
    // 版は video_player が使っている Media3 と揃える
    implementation("androidx.media3:media3-transformer:1.9.2")
    implementation("androidx.media3:media3-common:1.9.2")
    // 指紋・顔認証でのロック解除（BiometricPrompt）。Keystore の鍵を、認証が通ったときだけ使えるようにする
    implementation("androidx.biometric:biometric:1.1.0")
    // Tor をアプリに組み込み、開いている間の通信をすべて Tor 経由にする（Guardian Project の tor-android）
    implementation("info.guardianproject:tor-android:0.4.9.14")
    implementation("androidx.localbroadcastmanager:localbroadcastmanager:1.1.0")
    // Tor を遮断している回線でも使えるよう、Snowflake（Tor Browser と同じブリッジ）を組み込む
    implementation("com.netzarchitekten:IPtProxy:5.7.0")
}
