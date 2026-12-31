plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.plugin.compose")
    id("com.vanniktech.maven.publish")
}

android {
    namespace = "com.pdfstudio.sdk"
    compileSdk = 36
    defaultConfig {
        minSdk = 24
        consumerProguardFiles("consumer-rules.pro")
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }
    buildFeatures { compose = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions { unitTests.isReturnDefaultValues = true }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

// io.github.nandkishormewara:pdfstudio. `./gradlew :pdfstudio:publishToMavenLocal` tries it out on this computer;
// .github/workflows/maven-central.yml signs it and uploads it.
mavenPublishing {
    coordinates("io.github.nandkishormewara", "pdfstudio", providers.gradleProperty("pdfstudio.version").get())
    publishToMavenCentral()
    if (providers.gradleProperty("signingInMemoryKey").isPresent) signAllPublications()
    pom {
        name.set("PDF Studio")
        description.set("PDF viewer and editor for Android: annotations, forms, text editing, signatures and pages.")
        url.set("https://github.com/nandkishormewara/pdf-studio")
        inceptionYear.set("2026")
        licenses {
            license {
                name.set("MIT License")
                url.set("https://opensource.org/license/mit")
            }
        }
        developers {
            developer {
                id.set("nandkishormewara")
                name.set("Nandkishor Mewara")
                url.set("https://github.com/nandkishormewara")
            }
        }
        scm {
            url.set("https://github.com/nandkishormewara/pdf-studio")
            connection.set("scm:git:https://github.com/nandkishormewara/pdf-studio.git")
            developerConnection.set("scm:git:ssh://git@github.com/nandkishormewara/pdf-studio.git")
        }
    }
}

dependencies {
    // Apps that pin Compose (for example 1.9.4) build their copy against the same version:
    // ./gradlew :pdfstudio:assembleRelease -Ppdfstudio.composeBom=2025.10.01
    val composeBom = platform("androidx.compose:compose-bom:" + (providers.gradleProperty("pdfstudio.composeBom").orNull ?: "2025.12.00"))
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.core:core-ktx:1.16.0")
    implementation("androidx.activity:activity-compose:1.11.0")
    api("org.jetbrains.kotlinx:kotlinx-serialization-json:1.9.0")
    // Apache-2.0 port of Apache PDFBox: reading/writing annotations, forms and pages.
    api("com.tom-roush:pdfbox-android:2.0.27.0")

    // Apache-2.0: the live connection of a shared document (Android has no WebSocket client of its own).
    implementation("com.squareup.okhttp3:okhttp:4.12.0")

    testImplementation("junit:junit:4.13.2")
    androidTestImplementation("androidx.test.ext:junit:1.3.0")
    androidTestImplementation("androidx.test:runner:1.7.0")
}
