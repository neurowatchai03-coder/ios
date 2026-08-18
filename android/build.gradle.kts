plugins {
    id("com.android.application") apply false
    id("com.android.library") apply false
    id("org.jetbrains.kotlin.android") apply false
    id("com.google.gms.google-services") version "4.4.2" apply false
    id("dev.flutter.flutter-gradle-plugin") apply false
}

allprojects {

    repositories {

        google()

        mavenCentral()
    }
}

val newBuildDir: org.gradle.api.file.Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()

rootProject.layout.buildDirectory
    .value(newBuildDir)

subprojects {

    val newSubprojectBuildDir:
            org.gradle.api.file.Directory =
        newBuildDir.dir(project.name)

    project.layout.buildDirectory
        .value(newSubprojectBuildDir)
}

subprojects {

    project.evaluationDependsOn(
        ":app"
    )
}

tasks.register<org.gradle.api.tasks.Delete>("clean") {

    delete(
        rootProject.layout.buildDirectory
    )
}