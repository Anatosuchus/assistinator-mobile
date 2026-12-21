import org.gradle.api.DefaultTask
import org.gradle.api.GradleException
import org.gradle.api.file.ConfigurableFileCollection
import org.gradle.api.file.DirectoryProperty
import org.gradle.api.provider.Property
import org.gradle.api.tasks.Input
import org.gradle.api.tasks.InputFiles
import org.gradle.api.tasks.Internal
import org.gradle.api.tasks.Optional
import org.gradle.api.tasks.OutputDirectory
import org.gradle.api.tasks.PathSensitive
import org.gradle.api.tasks.PathSensitivity
import org.gradle.api.tasks.TaskAction
import org.gradle.process.ExecOperations
import java.io.ByteArrayOutputStream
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
    abstract val clientCoreRev: Property<String>

    @get:Input
    abstract val devMode: Property<Boolean>

    @get:Input
    abstract val requireNativeCore: Property<Boolean>

    @get:Input
    abstract val explicitClientCoreDir: Property<Boolean>

    @get:Internal
    abstract val cargoTargetDir: DirectoryProperty

    @get:OutputDirectory
    abstract val outputDir: DirectoryProperty

    @TaskAction
    fun syncLibs() {
        val outDir = outputDir.get().asFile
        outDir.deleteRecursively()
        outDir.mkdirs()

        val strict = explicitClientCoreDir.get() || requireNativeCore.get()
        val repoPath = clientCoreDir.orNull?.trim().orEmpty()
        val repoDir = repoPath.takeIf { it.isNotEmpty() }?.let(::File)
        if (repoDir == null || !repoDir.isDirectory) {
            if (strict) {
                val reason = if (repoPath.isEmpty()) {
                    "CLIENT_CORE_RS_DIR is not set and the sibling client-core-rs checkout is missing"
                } else {
                    "client-core-rs directory does not exist: $repoPath"
                }
                throw GradleException("Cannot package native client core: $reason")
            }
            return
        }

        val expectedRev = clientCoreRev.get()
        if (expectedRev.isNotBlank() && File(repoDir, ".git").exists()) {
            val output = ByteArrayOutputStream()
            execOperations.exec {
                workingDir = repoDir
                commandLine("git", "rev-parse", "HEAD")
                standardOutput = output
            }
            val actualRev = output.toString(Charsets.UTF_8.name()).trim()
            if (actualRev != expectedRev) {
                throw GradleException("client-core-rs is at $actualRev; expected pinned revision $expectedRev")
            }
        }

        val isDev = devMode.get()
        val buildScript = File(repoDir, "scripts/build-android-libs.sh")
        if (!buildScript.isFile) {
            if (strict) {
                throw GradleException("Cannot package native client core: missing build script ${buildScript.absolutePath}")
            }
            return
        }

        val targetDir = cargoTargetDir.get().asFile
        val sourceDir = File(targetDir, if (isDev) "android/jniLibs-dev" else "android/jniLibs")
        sourceDir.deleteRecursively()
        targetDir.mkdirs()
        execOperations.exec {
            workingDir = repoDir
            environment("CARGO_TARGET_DIR", targetDir.absolutePath)
            if (isDev) {
                commandLine("bash", buildScript.absolutePath, "--dev")
            } else {
                commandLine("bash", buildScript.absolutePath)
            }
        }

        val requiredAbis = listOf("arm64-v8a", "x86_64")
        val missing = requiredAbis.filterNot { File(sourceDir, "$it/libopencode_core.so").isFile }
        if (missing.isNotEmpty()) {
            throw GradleException(
                "client-core-rs build did not produce libopencode_core.so for ${missing.joinToString()} in $sourceDir",
            )
        }
        for (abi in requiredAbis) {
            val destination = File(outDir, abi)
            destination.mkdirs()
            File(sourceDir, "$abi/libopencode_core.so").copyTo(File(destination, "libopencode_core.so"), overwrite = true)
        }
    }
}

val explicitClientCoreDirEnv = providers.environmentVariable("CLIENT_CORE_RS_DIR")
val requireNativePackaging = providers.gradleProperty("opencode.requireNativeCore")
    .map { it.equals("true", ignoreCase = true) }
    .orElse(false)
val resolvedClientCoreDir = explicitClientCoreDirEnv.orElse(
    providers.provider {
        val sibling = project.projectDir.resolve("../../../client-core-rs").canonicalFile
        if (sibling.isDirectory) sibling.absolutePath else ""
    },
)

val pinnedClientCoreRev = providers.gradleProperty("opencode.clientCoreRev")
    .orElse("72eacd3bbc7b33b8520b584ebe70364c0f774835")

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
    clientCoreRev.set(pinnedClientCoreRev)
    devMode.set(true)
    requireNativeCore.set(requireNativePackaging)
    explicitClientCoreDir.set(explicitClientCoreDirEnv.isPresent)
    cargoTargetDir.set(layout.buildDirectory.dir("cargo/client-core-debug"))
    outputDir.set(layout.buildDirectory.dir("generated/rustJniLibs/debug"))
}

val rustClientCoreLibsRelease = tasks.register<RustClientCoreLibsTask>("rustClientCoreLibsRelease") {
    clientCoreDir.set(resolvedClientCoreDir)
    sourceInputs.from(clientCoreSourceInputs)
    clientCoreRev.set(pinnedClientCoreRev)
    devMode.set(false)
    requireNativeCore.set(requireNativePackaging)
    explicitClientCoreDir.set(explicitClientCoreDirEnv.isPresent)
    cargoTargetDir.set(layout.buildDirectory.dir("cargo/client-core-release"))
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
