// The Android app: a Kotlin shell over the library, which Android/Swift builds for Android
// (scripts/android.py). `just android` builds it, `just android-test` runs its instrumented tests.
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "ExperimentationService"
include(":app")
