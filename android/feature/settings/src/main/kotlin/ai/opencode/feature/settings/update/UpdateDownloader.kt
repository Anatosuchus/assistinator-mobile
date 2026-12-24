package ai.opencode.feature.settings.update

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.FileOutputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit

internal class UpdateDownloadException(message: String) : Exception(message)

/**
 * Streams [url] into [dir]/[fileName], hashing as it goes, and only keeps the file when its size
 * and SHA-256 match the manifest. Never buffers the APK in memory.
 */
internal suspend fun downloadVerifiedApk(
    http: OkHttpClient,
    url: String,
    dir: File,
    fileName: String,
    sha256: String,
    sizeBytes: Long,
    userAgent: String,
    onProgress: (Float) -> Unit,
): File {
    if (sizeBytes <= 0) throw UpdateDownloadException("manifest size is missing")
    if (!sha256.matches(Regex("[0-9a-fA-F]{64}"))) {
        throw UpdateDownloadException("manifest checksum is missing")
    }
    return withContext(Dispatchers.IO) {
        dir.mkdirs()
        dir.listFiles()?.forEach { it.delete() }
        val target = File(dir, fileName)
        val temp = File(dir, "update.tmp")
        val request = Request.Builder()
            .url(url)
            .header("User-Agent", userAgent)
            .build()
        val client = http.newBuilder()
            .callTimeout(15, TimeUnit.MINUTES)
            .connectTimeout(30, TimeUnit.SECONDS)
            .readTimeout(5, TimeUnit.MINUTES)
            .build()
        onProgress(0f)
        try {
            client.newCall(request).execute().use { response ->
                if (!response.isSuccessful) throw UpdateDownloadException("HTTP ${response.code}")
                val body = response.body
                val digest = MessageDigest.getInstance("SHA-256")
                var total = 0L
                var lastPercent = -1
                body.byteStream().use { input ->
                    FileOutputStream(temp).use { output ->
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val read = input.read(buffer)
                            if (read < 0) break
                            total += read
                            if (total > sizeBytes) {
                                throw UpdateDownloadException("download is larger than expected")
                            }
                            digest.update(buffer, 0, read)
                            output.write(buffer, 0, read)
                            val percent = ((total * 100) / sizeBytes).toInt().coerceIn(0, 100)
                            if (percent != lastPercent) {
                                lastPercent = percent
                                onProgress(percent / 100f)
                            }
                        }
                    }
                }
                if (total != sizeBytes) throw UpdateDownloadException("download size mismatch")
                val hash = digest.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                if (!hash.equals(sha256, ignoreCase = true)) {
                    throw UpdateDownloadException("download checksum mismatch")
                }
                if (target.exists()) target.delete()
                if (!temp.renameTo(target)) {
                    temp.copyTo(target, overwrite = true)
                }
            }
        } finally {
            temp.delete()
        }
        target
    }
}
