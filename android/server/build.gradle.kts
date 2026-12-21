import org.gradle.api.DefaultTask
import org.gradle.api.file.ConfigurableFileCollection
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputFiles
import org.gradle.api.tasks.Optional
import org.gradle.api.tasks.OutputDirectory
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction
import org.gradle.process.ExecOperations
import java.io.File
import javax.inject.Inject

plugins {
    id("opencode.android.library")
}

abstract class RustClientCoreLibsTask : DefaultTask() {
    @get:Inject
    abstract val execOperations: ExecOperations

    @get:Input
    @get:Optional
    abstract val clientCoreDir: Property<String>

    @get:InputFiles
    @get:PathSensitive(PathSensitivity.RELATIVE)
    abstract val sourceInputs: ConfigurableFileCollection

    @get:Input
    abstract val devMode: Property<Boolean>

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun syncLibs() {
        val outDir = outputDir.get().asFile
        outDir.deleteRecursively()
        outDir.mkdirs()

        val repoPath = clientCoreDir.orNull?.takeIf { it.isNotBlank() } ?: return
        val repoDir = File(repoPath)
        if (!repoDir.isDirectory) return

        val isDev = devMode.get()
        val buildScript = File(repoDir, "scripts/build-android-libs.sh")
        if (!buildScript.isFile) return
        execOperations.exec {
            workingDir = repoDir
            if (isDev) {
                commandLine("bash", buildScript.absolutePath, "--dev")
            } else {
                commandLine("bash", buildScript.absolutePath)
            }
        }

        val sourceDir = File(repoDir, if (isDev) "target/android/jniLibs-dev" else "target/android/jniLibs")
        if (sourceDir.isDirectory) {
            sourceDir.copyRecursively(outDir, overwrite = true)
        }
    }
}

val resolvedClientCoreDir = providers.environmentVariable("CLIENT_CORE_RS_DIR")
    .orElse(
        providers.provider {
            val sibling = project.projectDir.resolve("../../../client-core-rs").canonicalFile
            if (sibling.isDirectory) sibling.absolutePath else ""
        },
    )

val clientCoreSourceInputs = providers.provider {
    val path = resolvedClientCoreDir.orNull?.takeIf { it.isNotBlank() } ?: return@provider emptyList<File>()
    val root = File(path)
    if (!root.isDirectory) return@provider emptyList<File>()
    buildList {
        for (name in listOf("Cargo.toml", "Cargo.lock", "rust-toolchain.toml")) {
            val file = File(root, name)
            if (file.isFile) add(file)
        }
        for (dirName in listOf("scripts", "crates", "include", ".cargo")) {
            val dir = File(root, dirName)
            if (dir.isDirectory) dir.walkTopDown().filter { it.isFile }.forEach { add(it) }
        }
    }
}

val rustClientCoreLibsDev = tasks.register<RustClientCoreLibsTask>("rustClientCoreLibsDev") {
    clientCoreDir.set(resolvedClientCoreDir)
    sourceInputs.from(clientCoreSourceInputs)
    devMode.set(true)
    outputDir.set(layout.buildDirectory.dir("generated/rustJniLibs/debug"))
}

val rustClientCoreLibsRelease = tasks.register<RustClientCoreLibsTask>("rustClientCoreLibsRelease") {
    clientCoreDir.set(resolvedClientCoreDir)
    sourceInputs.from(clientCoreSourceInputs)
    devMode.set(false)
    outputDir.set(layout.buildDirectory.dir("generated/rustJniLibs/release"))
}

android {
    namespace = "ai.opencode.server"
    defaultConfig {
        consumerProguardFiles("consumer-rules.pro")
    }
    // Shared test support (WireFixture, the network block's guard plugin) for modules above.
    testFixtures { enable = true }
}

androidComponents {
    onVariants { variant ->
        val taskProvider = if (variant.buildType == "release") {
            rustClientCoreLibsRelease
        } else {
            rustClientCoreLibsDev
        }
        variant.sources.jniLibs?.addGeneratedSourceDirectory(
            taskProvider,
            RustClientCoreLibsTask::outputDir,
        )
    }
}


dependencies {
    api(project(":core"))
    api(libs.okhttp)
    implementation(libs.okhttp.sse)
    testImplementation(libs.okhttp.mockwebserver)
    testFixturesApi(testFixtures(project(":core")))
}
