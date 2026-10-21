plugins {
    application
    alias(libs.plugins.javafx)
}

java {
    toolchain {
        languageVersion = JavaLanguageVersion.of(21)
    }
}

javafx {
    version = libs.versions.javafx.get()
    modules = listOf("javafx.controls")
}

application {
    mainClass = "dev.simpletracker.desktop.App"
}

dependencies {
    implementation(project(":core"))
    implementation(libs.jserialcomm)
    implementation(libs.zxing.core)
    implementation(libs.zxing.javase)
}

/**
 * Build a self-contained app image with jpackage
 * (uses only JavaFX's modular jars - no installer tools required).
 *
 *   ./gradlew :desktop:jpackageImage
 */
tasks.register<Exec>("jpackageImage") {
    group = "distribution"
    description = "Create a self-contained SimpleTracker app image via jpackage"
    dependsOn(tasks.installDist)

    val javafxJars = configurations.runtimeClasspath.get()
        .filter { it.name.startsWith("javafx-") && it.name.contains("linux") }
    val modulePath = javafxJars.map { it.parentFile }
        .distinct()
        .joinToString(File.pathSeparator) { it.absolutePath }
    val javaBin = "${System.getProperty("java.home")}/bin"
    val destDir = layout.buildDirectory.dir("jpackage").get().asFile

    doFirst {
        // jpackage refuses to overwrite an existing app image.
        destDir.deleteRecursively()
    }

    commandLine(
        "$javaBin/jpackage",
        "--name", "SimpleTracker",
        "--app-version", project.version.toString(),
        "--type", "app-image",
        "--input", layout.buildDirectory.dir("install/desktop/lib").get().asFile.absolutePath,
        "--main-class", "dev.simpletracker.desktop.App",
        "--main-jar", "desktop-${project.version}.jar",
        "--module-path", modulePath,
        "--add-modules", "javafx.controls,java.net.http,java.desktop,jdk.crypto.ec",
        "--dest", destDir.absolutePath
    )
}