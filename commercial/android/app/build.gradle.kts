import java.util.Properties
plugins { id("com.android.application"); id("org.jetbrains.kotlin.android") }
android {
    namespace = "com.thozha.companion"
    compileSdk = 35
    defaultConfig { applicationId = "com.thozha.companion"; minSdk = 28; targetSdk = 35; versionCode = 1; versionName = "0.2.0-beta2" }
    val ks = rootProject.file("keystore.properties")
    if (ks.exists()) {
        val p = Properties().apply { load(ks.inputStream()) }
        signingConfigs { create("release") { storeFile = file(p["storeFile"] as String); storePassword = p["storePassword"] as String; keyAlias = p["keyAlias"] as String; keyPassword = p["keyPassword"] as String } }
    }
    buildTypes { release { isMinifyEnabled = false
        signingConfig = if (ks.exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug") } }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }
}
dependencies { implementation("com.google.android.gms:play-services-code-scanner:16.1.0") }
