package ai.opencode.feature.settings.update

import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

internal val updateManifestJson = Json { ignoreUnknownKeys = true }

/**
 * The published debug build, as served by `GET /wadsworth/version.json`.
 *
 * Unknown fields are ignored so the publisher can add detail without breaking older clients.
 * Every field except [versionCode] has a default so a sparse manifest degrades rather than crashes.
 */
@Serializable
data class UpdateManifest(
    val versionCode: Int,
    val versionName: String = "",
    val url: String = "",
    val file: String = "",
    val sha256: String = "",
    val sizeBytes: Long = 0,
    val notes: String = "",
    val publishedAt: String = "",
) {
    /** Where the APK lives when the manifest omits an absolute URL. */
    fun downloadUrl(baseUrl: String): String =
        url.ifBlank { "${baseUrl.trimEnd('/')}/$file" }
}

/** How a published manifest compares to the running app. Pure so it can be tested without Android. */
object UpdatePolicy {
    /** An update exists exactly when the published code is higher than the installed one. */
    fun isNewer(manifest: UpdateManifest, currentVersionCode: Long): Boolean =
        manifest.versionCode.toLong() > currentVersionCode
}
