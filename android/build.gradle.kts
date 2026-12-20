plugins {
    id("com.android.library") version "8.7.3"
    id("org.jetbrains.kotlin.android") version "2.0.21"
    id("maven-publish")
}

// JitPack sets GROUP, ARTIFACT and VERSION from the repository and tag.
val publishGroup = System.getenv("GROUP") ?: "app.managemyapps"
val publishArtifact = System.getenv("ARTIFACT") ?: "managemyapps-android"
val publishVersion = System.getenv("VERSION") ?: "0.1.0"
group = publishGroup
version = publishVersion

android {
    namespace = "app.managemyapps.sdk"
    compileSdk = 35
    defaultConfig {
        minSdk = 21
        consumerProguardFiles("consumer-rules.pro")
        buildConfigField("String", "SDK_VERSION", "\"0.1.0\"")
    }
    buildFeatures { buildConfig = true }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions { unitTests.isReturnDefaultValues = true }
    publishing {
        singleVariant("release") { withSourcesJar() }
    }
}

afterEvaluate {
    publishing {
        publications {
            create<MavenPublication>("release") {
                from(components["release"])
                groupId = publishGroup
                artifactId = publishArtifact
                version = publishVersion
                pom {
                    name.set("ManageMyApps Android SDK")
                    description.set("Active users, screens, custom events and crashes, without persistent ids.")
                    url.set("https://github.com/Ojbirke/managemyapps-sdk")
                    licenses { license { name.set("MIT"); url.set("https://opensource.org/licenses/MIT") } }
                }
            }
        }
    }
}

kotlin { jvmToolchain(17) }

dependencies {
    testImplementation("junit:junit:4.13.2")
}
