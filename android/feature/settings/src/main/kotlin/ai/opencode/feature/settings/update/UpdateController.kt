package ai.opencode.feature.settings.update

import ai.opencode.core.dependencies.AppContext
import ai.opencode.core.dependencies.DependencyKey
import ai.opencode.core.dependencies.dependency
import ai.opencode.core.log.AppLog
import ai.opencode.feature.settings.AppVersion
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.util.concurrent.TimeUnit

/** What a failed update step was; the UI turns it into local copy. */
enum class UpdateFailure { Check, Download, Install }

sealed interface UpdateNotice {
    data object UpToDate : UpdateNotice
    data class Failed(val step: UpdateFailure) : UpdateNotice
}

/** Everything the update dialog shows. */
data class UpdateUiState(
    val visible: Boolean = false,
    val manifest: UpdateManifest? = null,
    val checking: Boolean = false,
    val downloading: Boolean = false,
    val progress: Float? = null,
    val ready: Boolean = false,
    val needsInstallPermission: Boolean = false,
    val notice: UpdateNotice? = null,
)

private class UpdateException(message: String) : Exception(message)

/**
 * Checks the fork's public debug update manifest and installs a newer APK. Deliberately does not
 * use the OpenCode transport: the update endpoint is public and must never receive server
 * credentials.
 */
class UpdateController internal constructor(
    private val supported: Boolean,
    private val manifestUrl: String,
    private val buildVersionCode: () -> Long,
    private val http: OkHttpClient,
) {
    private val _state = MutableStateFlow(UpdateUiState())
    val state: StateFlow<UpdateUiState> = _state.asStateFlow()
    val isSupported: Boolean get() = supported

    private var checkedOnLaunch = false

    /** One silent check per process, when the app opens in a fork debug build. */
    suspend fun checkOnLaunch() {
        if (!supported || checkedOnLaunch) return
        checkedOnLaunch = true
        check(manual = false)
    }

    /** Settings' Check for Updates row: always reports up-to-date or failure in the dialog. */
    suspend fun checkManually() {
        if (!supported) return
        check(manual = true)
    }

    private suspend fun check(manual: Boolean) {
        if (_state.value.checking || _state.value.downloading) return
        _state.value = _state.value.copy(checking = true, notice = null)
        try {
            val manifest = fetchManifest()
            val newer = UpdatePolicy.isNewer(manifest, buildVersionCode())
            if (newer) {
                _state.value = UpdateUiState(
                    visible = true,
                    manifest = manifest,
                    checking = false,
                )
            } else if (manual) {
                _state.value = UpdateUiState(
                    visible = true,
                    checking = false,
                    notice = UpdateNotice.UpToDate,
                )
            } else {
                _state.value = UpdateUiState()
            }
            AppLog.app.info {
                "Update check ok newer=$newer manual=$manual version=${manifest.versionCode}"
            }
        } catch (cancel: CancellationException) {
            _state.value = _state.value.copy(checking = false)
            throw cancel
        } catch (error: Exception) {
            AppLog.app.notice { "Update check failed: ${error::class.java.simpleName}" }
            _state.value = if (manual) {
                UpdateUiState(
                    visible = true,
                    checking = false,
                    notice = UpdateNotice.Failed(UpdateFailure.Check),
                )
            } else {
                UpdateUiState()
            }
        }
    }

    fun dismiss() {
        if (_state.value.downloading) return
        _state.value = UpdateUiState()
    }

    /** Download the offered APK, verify it, then hand it to Android's installer. */
    suspend fun downloadAndInstall(context: Context) {
        val manifest = _state.value.manifest ?: return
        if (_state.value.downloading) return
        val apk = try {
            if (_state.value.ready) {
                downloadedFile(context, manifest).takeIf { it.isFile }
            } else {
                download(context, manifest)
            }
        } catch (cancel: CancellationException) {
            _state.value = _state.value.copy(downloading = false, progress = null)
            throw cancel
        } catch (error: Exception) {
            AppLog.app.notice { "Update download failed: ${error::class.java.simpleName}" }
            _state.value = _state.value.copy(
                downloading = false,
                progress = null,
                visible = true,
                ready = false,
                notice = UpdateNotice.Failed(UpdateFailure.Download),
            )
            return
        }
        if (apk == null) {
            _state.value = _state.value.copy(
                downloading = false,
                progress = null,
                visible = true,
                ready = false,
                notice = UpdateNotice.Failed(UpdateFailure.Download),
            )
            return
        }
        _state.value = _state.value.copy(
            downloading = false,
            progress = null,
            ready = true,
            needsInstallPermission = false,
            notice = null,
        )
        install(context, manifest, apk)
    }

    /** Retry opening the installer after the user grants "install unknown apps". */
    fun install(context: Context) {
        val manifest = _state.value.manifest ?: return
        val apk = downloadedFile(context, manifest).takeIf { it.isFile } ?: return
        install(context, manifest, apk)
    }

    private fun install(context: Context, manifest: UpdateManifest, apk: File) {
        if (!canInstall(context)) {
            _state.value = _state.value.copy(
                visible = true,
                ready = true,
                needsInstallPermission = true,
                notice = null,
            )
            runCatching {
                context.startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:${context.packageName}"),
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                )
            }.onFailure {
                _state.value = _state.value.copy(notice = UpdateNotice.Failed(UpdateFailure.Install))
            }
            return
        }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.updatefileprovider", apk)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            context.startActivity(intent)
            _state.value = UpdateUiState()
        } catch (_: Exception) {
            _state.value = _state.value.copy(
                visible = true,
                notice = UpdateNotice.Failed(UpdateFailure.Install),
            )
        }
    }

    private fun canInstall(context: Context): Boolean =
        context.packageManager.canRequestPackageInstalls()

    private suspend fun fetchManifest(): UpdateManifest {
        val request = Request.Builder()
            .url(manifestUrl)
            .header("Accept", "application/json")
            .header("User-Agent", "Wadsworth-Android/${buildVersionCode()}")
            .build()
        val client = http.newBuilder()
            .callTimeout(20, TimeUnit.SECONDS)
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .build()
        val body = withContext(Dispatchers.IO) {
            client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) throw UpdateException("HTTP ${response.code}")
                response.body.string()
            }
        }
        val manifest = updateManifestJson.decodeFromString<UpdateManifest>(body)
        if (manifest.versionCode <= 0) throw UpdateException("invalid version code")
        return manifest
    }

    private suspend fun download(context: Context, manifest: UpdateManifest): File {
        _state.value = _state.value.copy(
            downloading = true,
            progress = 0f,
            visible = true,
            notice = null,
            needsInstallPermission = false,
        )
        val url = manifest.downloadUrl(manifestUrl.substringBeforeLast('/'))
        return downloadVerifiedApk(
            http = http,
            url = url,
            dir = File(context.cacheDir, "updates"),
            fileName = "opencode-debug-${manifest.versionCode}.apk",
            sha256 = manifest.sha256,
            sizeBytes = manifest.sizeBytes,
            userAgent = "Wadsworth-Android/${buildVersionCode()}",
            onProgress = { progress ->
                _state.value = _state.value.copy(progress = progress)
            },
        )
    }

    private fun downloadedFile(context: Context, manifest: UpdateManifest): File =
        File(File(context.cacheDir, "updates"), "opencode-debug-${manifest.versionCode}.apk")

    companion object Key : DependencyKey<UpdateController> {
        const val DEFAULT_MANIFEST_URL = "https://savigear.com:18091/wadsworth/version.json"

        override val liveValue: UpdateController by lazy {
            val context = dependency(AppContext)
            val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
            UpdateController(
                supported = debuggable && context.packageName.endsWith(".debug"),
                manifestUrl = DEFAULT_MANIFEST_URL,
                buildVersionCode = { AppVersion.current.build.toLongOrNull() ?: 0L },
                http = OkHttpClient.Builder().build(),
            )
        }

        override val testValue: UpdateController = UpdateController(
            supported = false,
            manifestUrl = DEFAULT_MANIFEST_URL,
            buildVersionCode = { 0L },
            http = OkHttpClient.Builder().build(),
        )

        fun isSupported(context: Context): Boolean =
            (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0 &&
                context.packageName.endsWith(".debug")
    }
}

/** Serves downloaded update APKs from `cacheDir/updates/` to Android's installer. */
class UpdateFileProvider : FileProvider()
