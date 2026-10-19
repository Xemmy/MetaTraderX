plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.metatraderx.android_app"
    compileSdk = flutter.compileSdkVersion
    // No plugin in this project uses native/NDK code; omitting ndkVersion
    // avoids Gradle installing the NDK + CMake toolchain on every build.

    compileOptions {
        // Required by flutter_local_notifications (Phase 4's price/trend
        // alerts): from 18.x it ships an AAR that declares a core-library
        // desugaring requirement, and AGP's :app:checkReleaseAarMetadata
        // task hard-fails the build when the consuming module has not
        // enabled it. Adding the dependency without this flag is what broke
        // `flutter build apk --release` from Phase 4 onward.
        //
        // Invisible to `flutter analyze` and `flutter test` -- neither runs
        // Gradle -- so the phase gates stayed green through every one of
        // those failed builds. The APK workflow is the only thing that
        // catches this class of break.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.metatraderx.android_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // No committed release key. This falls back to the debug signing
            // config, so APKs are signed with whatever debug keystore the
            // build machine has (CI: a fresh random one per run).
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // The desugared JDK library backing `isCoreLibraryDesugaringEnabled`
    // above. 2.1.4 is the minimum flutter_local_notifications 18.x asks for,
    // and needs AGP 8.x -- this project is on 8.9.1 (settings.gradle.kts).
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
