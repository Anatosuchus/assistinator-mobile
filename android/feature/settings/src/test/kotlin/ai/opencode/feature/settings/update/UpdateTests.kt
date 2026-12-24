package ai.opencode.feature.settings.update

import kotlinx.coroutines.runBlocking
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest

class UpdateTests {
    @Test fun manifestParsesPublishedFieldsAndIgnoresUnknownOnes() {
        val manifest = updateManifestJson.decodeFromString<UpdateManifest>(
            """
            {
              "versionCode": 2026122402,
              "versionName": "2026.12.24.2",
              "url": "https://savigear.com:18091/wadsworth/opencode-debug-2026122402.apk",
              "file": "opencode-debug-2026122402.apk",
              "sha256": "abc",
              "sizeBytes": 123,
              "notes": "fixes",
              "publishedAt": "2026-12-24T10:00:00+00:00",
              "futureField": true
            }
            """.trimIndent(),
        )
        assertEquals(2026122402, manifest.versionCode)
        assertEquals("2026.12.24.2", manifest.versionName)
        assertEquals("fixes", manifest.notes)
        assertEquals(123, manifest.sizeBytes)
        assertEquals(
            "https://savigear.com:18091/wadsworth/opencode-debug-2026122402.apk",
            manifest.downloadUrl("https://savigear.com:18091/wadsworth"),
        )
    }

    @Test fun downloadUrlFallsBackToBaseAndFile() {
        val manifest = UpdateManifest(versionCode = 2, file = "opencode-debug-2.apk")
        assertEquals(
            "https://savigear.com:18091/wadsworth/opencode-debug-2.apk",
            manifest.downloadUrl("https://savigear.com:18091/wadsworth/"),
        )
    }

    @Test fun onlyAHigherVersionCodeIsAnUpdate() {
        val manifest = UpdateManifest(versionCode = 10)
        assertTrue(UpdatePolicy.isNewer(manifest, currentVersionCode = 9))
        assertFalse(UpdatePolicy.isNewer(manifest, currentVersionCode = 10))
        assertFalse(UpdatePolicy.isNewer(manifest, currentVersionCode = 11))
    }

    @Test fun downloadVerifiesAndKeepsMatchingApk() = withTempDir { dir ->
        val payload = ByteArray(200_000) { (it % 251).toByte() }
        val progress = mutableListOf<Float>()
        val file = runBlocking {
            downloadVerifiedApk(
                http = fakeClient(payload),
                url = "https://updates.invalid/opencode-debug.apk",
                dir = dir,
                fileName = "update.apk",
                sha256 = sha256(payload),
                sizeBytes = payload.size.toLong(),
                userAgent = "Wadsworth-Android/1",
                onProgress = { progress += it },
            )
        }
        assertEquals(File(dir, "update.apk"), file)
        assertTrue(file.readBytes().contentEquals(payload))
        assertEquals(1f, progress.last())
        assertFalse(File(dir, "update.tmp").exists())
    }

    @Test fun downloadRejectsChecksumMismatchAndLeavesNothing() = withTempDir { dir ->
        val payload = "not the promised apk".toByteArray()
        val failure = runCatching {
            runBlocking {
                downloadVerifiedApk(
                    http = fakeClient(payload),
                    url = "https://updates.invalid/opencode-debug.apk",
                    dir = dir,
                    fileName = "update.apk",
                    sha256 = "0".repeat(64),
                    sizeBytes = payload.size.toLong(),
                    userAgent = "Wadsworth-Android/1",
                    onProgress = {},
                )
            }
        }.exceptionOrNull()
        assertTrue(failure is UpdateDownloadException)
        assertFalse(File(dir, "update.apk").exists())
        assertFalse(File(dir, "update.tmp").exists())
    }

    @Test fun downloadRejectsSizeMismatchOverAndUnder() = withTempDir { dir ->
        val payload = ByteArray(256) { 7 }
        for (expected in listOf(payload.size.toLong() - 1, payload.size.toLong() + 1)) {
            val failure = runCatching {
                runBlocking {
                    downloadVerifiedApk(
                        http = fakeClient(payload),
                        url = "https://updates.invalid/opencode-debug.apk",
                        dir = dir,
                        fileName = "update.apk",
                        sha256 = sha256(payload),
                        sizeBytes = expected,
                        userAgent = "Wadsworth-Android/1",
                        onProgress = {},
                    )
                }
            }.exceptionOrNull()
            assertTrue(failure is UpdateDownloadException)
            assertFalse(File(dir, "update.apk").exists())
            assertFalse(File(dir, "update.tmp").exists())
        }
    }

    @Test fun downloadRejectsMissingChecksumAndHttpError() = withTempDir { dir ->
        val payload = "apk".toByteArray()
        val missingHash = runCatching {
            runBlocking {
                downloadVerifiedApk(
                    http = fakeClient(payload),
                    url = "https://updates.invalid/opencode-debug.apk",
                    dir = dir,
                    fileName = "update.apk",
                    sha256 = "",
                    sizeBytes = payload.size.toLong(),
                    userAgent = "Wadsworth-Android/1",
                    onProgress = {},
                )
            }
        }.exceptionOrNull()
        assertTrue(missingHash is UpdateDownloadException)

        val httpError = runCatching {
            runBlocking {
                downloadVerifiedApk(
                    http = fakeClient(payload, code = 404),
                    url = "https://updates.invalid/opencode-debug.apk",
                    dir = dir,
                    fileName = "update.apk",
                    sha256 = sha256(payload),
                    sizeBytes = payload.size.toLong(),
                    userAgent = "Wadsworth-Android/1",
                    onProgress = {},
                )
            }
        }.exceptionOrNull()
        assertTrue(httpError is UpdateDownloadException)
    }

    @Test fun manualCheckShowsNewerManifest() {
        val manifest = manifestJson(versionCode = 7)
        val controller = UpdateController(
            supported = true,
            manifestUrl = "https://updates.invalid/wadsworth/version.json",
            buildVersionCode = { 6L },
            http = fakeClient(manifest.toByteArray()),
        )
        runBlocking { controller.checkManually() }
        assertTrue(controller.state.value.visible)
        assertEquals(7, controller.state.value.manifest?.versionCode)
        assertEquals(null, controller.state.value.notice)
    }

    @Test fun launchCheckIsSilentWhenCurrentAndShowsNewer() {
        val current = UpdateController(
            supported = true,
            manifestUrl = "https://updates.invalid/wadsworth/version.json",
            buildVersionCode = { 7L },
            http = fakeClient(manifestJson(7).toByteArray()),
        )
        runBlocking { current.checkOnLaunch() }
        assertFalse(current.state.value.visible)

        val newer = UpdateController(
            supported = true,
            manifestUrl = "https://updates.invalid/wadsworth/version.json",
            buildVersionCode = { 6L },
            http = fakeClient(manifestJson(7).toByteArray()),
        )
        runBlocking { newer.checkOnLaunch() }
        assertTrue(newer.state.value.visible)
        assertEquals(7, newer.state.value.manifest?.versionCode)
    }

    @Test fun manualCheckReportsUpToDate() {
        val controller = UpdateController(
            supported = true,
            manifestUrl = "https://updates.invalid/wadsworth/version.json",
            buildVersionCode = { 7L },
            http = fakeClient(manifestJson(7).toByteArray()),
        )
        runBlocking { controller.checkManually() }
        assertTrue(controller.state.value.visible)
        assertEquals(UpdateNotice.UpToDate, controller.state.value.notice)
    }

    @Test fun failedManualCheckReportsFailure() {
        val controller = UpdateController(
            supported = true,
            manifestUrl = "https://updates.invalid/wadsworth/version.json",
            buildVersionCode = { 6L },
            http = fakeClient("".toByteArray(), code = 500),
        )
        runBlocking { controller.checkManually() }
        assertTrue(controller.state.value.visible)
        assertEquals(UpdateNotice.Failed(UpdateFailure.Check), controller.state.value.notice)
    }

    private fun withTempDir(block: (File) -> Unit) {
        val dir = Files.createTempDirectory("update-test").toFile()
        try {
            block(dir)
        } finally {
            dir.deleteRecursively()
        }
    }

    private fun fakeClient(body: ByteArray, code: Int = 200): OkHttpClient =
        OkHttpClient.Builder().addInterceptor { chain ->
            Response.Builder()
                .request(chain.request())
                .protocol(Protocol.HTTP_1_1)
                .code(code)
                .message(if (code == 200) "OK" else "Error")
                .body(body.toResponseBody("application/octet-stream".toMediaType()))
                .build()
        }.build()

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun manifestJson(versionCode: Int): String = """
        {
          "versionCode": $versionCode,
          "versionName": "2026.12.24.$versionCode",
          "url": "https://updates.invalid/wadsworth/opencode-debug-$versionCode.apk",
          "file": "opencode-debug-$versionCode.apk",
          "sha256": "${"a".repeat(64)}",
          "sizeBytes": 10,
          "notes": "new build"
        }
    """.trimIndent()
}
