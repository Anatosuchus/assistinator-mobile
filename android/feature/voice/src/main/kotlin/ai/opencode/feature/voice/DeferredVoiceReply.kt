package ai.opencode.feature.voice

import ai.opencode.core.dependencies.AppContext
import ai.opencode.core.dependencies.DependencyKey
import ai.opencode.core.dependencies.dependency
import ai.opencode.core.log.AppLog
import ai.opencode.core.sharing.shared
import ai.opencode.server.OpenCodeClient
import ai.opencode.server.OpenCodeServer
import ai.opencode.server.ServerSharedKeys
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.os.Bundle
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds

/** A side-button work prompt whose call ended before its server reply arrived. */
data class DeferredVoiceReply(
    val server: OpenCodeServer,
    val sessionID: String,
    val promptID: String,
    val title: String,
    val directory: String,
)

/** Hands a pending prompt to the background reply watcher after an idle assistant call ends. */
class DeferredReplyClient(val schedule: suspend (DeferredVoiceReply) -> Unit) {
    companion object Key : DependencyKey<DeferredReplyClient> {
        override val liveValue: DeferredReplyClient by lazy {
            DeferredReplyClient { reply ->
                DeferredVoiceReplyWorker.enqueue(dependency(AppContext), reply)
            }
        }

        override val testValue: DeferredReplyClient = DeferredReplyClient { }
    }
}

/**
 * Watches one deferred assistant prompt without keeping a Gemini Live session open. The server
 * runs the work; once the reply settles, the phone posts a notification and speaks it with the
 * device's own TTS. A worker that is stopped by Android retries with WorkManager's backoff.
 */
class DeferredVoiceReplyWorker(
    context: Context,
    params: WorkerParameters,
) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val serverID = inputData.getString(KEY_SERVER_ID) ?: return Result.success()
        val sessionID = inputData.getString(KEY_SESSION_ID) ?: return Result.success()
        val promptID = inputData.getString(KEY_PROMPT_ID) ?: return Result.success()
        val directory = inputData.getString(KEY_DIRECTORY) ?: return Result.success()
        val servers = shared(ServerSharedKeys.savedServers).value + listOfNotNull(shared(ServerSharedKeys.savedServer).value)
        val server = servers.firstOrNull { it.persistenceID == serverID } ?: run {
            AppLog.voice.notice("Deferred reply server missing")
            return Result.success()
        }
        val work = dependency(VoiceWorkClient)
        val outcome = try {
            withTimeoutOrNull(REPLY_WAIT) {
                try {
                    kotlin.Result.success(work.awaitReply(server, sessionID, promptID))
                } catch (cancel: CancellationException) {
                    throw cancel
                } catch (error: Exception) {
                    kotlin.Result.failure(error)
                }
            }
        } catch (cancel: CancellationException) {
            throw cancel
        }
        if (outcome == null) {
            return if (awaitingUserInput(server, sessionID, directory)) {
                DeferredVoiceReplyDelivery.deliver(
                    context = applicationContext,
                    text = null,
                    needsInput = true,
                    serverID = serverID,
                    sessionID = sessionID,
                )
                Result.success()
            } else if (runAttemptCount < MAX_ATTEMPTS) {
                Result.retry()
            } else {
                Result.failure()
            }
        }
        if (outcome.isFailure) {
            if (runAttemptCount < MAX_ATTEMPTS) return Result.retry()
            return Result.failure()
        }
        val reply = outcome.getOrNull()?.trim().orEmpty()
        DeferredVoiceReplyDelivery.deliver(
            context = applicationContext,
            text = reply.ifEmpty { null },
            needsInput = false,
            serverID = serverID,
            sessionID = sessionID,
        )
        return Result.success()
    }

    private suspend fun awaitingUserInput(server: OpenCodeServer, sessionID: String, directory: String): Boolean = try {
        val pending = dependency(OpenCodeClient).familyPendingRequests(server, listOf(sessionID), directory)
        pending.permissions.isNotEmpty() || pending.forms.isNotEmpty()
    } catch (cancel: CancellationException) {
        throw cancel
    } catch (_: Exception) {
        false
    }

    companion object {
        private const val KEY_SERVER_ID = "serverID"
        private const val KEY_SESSION_ID = "sessionID"
        private const val KEY_PROMPT_ID = "promptID"
        private const val KEY_DIRECTORY = "directory"
        private val REPLY_WAIT = 8.minutes
        private const val MAX_ATTEMPTS = 5

        fun enqueue(context: Context, reply: DeferredVoiceReply) {
            val data = Data.Builder()
                .putString(KEY_SERVER_ID, reply.server.persistenceID)
                .putString(KEY_SESSION_ID, reply.sessionID)
                .putString(KEY_PROMPT_ID, reply.promptID)
                .putString(KEY_DIRECTORY, reply.directory)
                .build()
            val request = OneTimeWorkRequestBuilder<DeferredVoiceReplyWorker>()
                .setInputData(data)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(
                "voice-deferred-${reply.promptID}",
                ExistingWorkPolicy.REPLACE,
                request,
            )
        }
    }
}

/** Posts a deferred reply notification and reads it aloud with the phone's local TTS. */
object DeferredVoiceReplyDelivery {
    const val CHANNEL = "voice-deferred-replies"
    private const val CHANNEL_ID = CHANNEL

    suspend fun deliver(context: Context, text: String?, needsInput: Boolean, serverID: String, sessionID: String) {
        val title = "Wadsworth"
        val body = when {
            needsInput -> context.getString(R.string.voice_deferred_needs_input)
            text.isNullOrBlank() -> context.getString(R.string.voice_deferred_finished)
            else -> text
        }
        postNotification(context, title, body, serverID, sessionID)
        speak(context, body)
    }

    @SuppressLint("MissingPermission")
    private fun postNotification(context: Context, title: String, body: String, serverID: String, sessionID: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(
            NotificationChannel(
                CHANNEL_ID,
                context.getString(R.string.voice_deferred_channel_name),
                NotificationManager.IMPORTANCE_DEFAULT,
            ).apply {
                description = context.getString(R.string.voice_deferred_channel_description)
                setSound(null, null)
                enableVibration(false)
            },
        )
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
        val intent = launch?.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) ?: Intent()
        val pending = android.app.PendingIntent.getActivity(
            context,
            sessionID.hashCode(),
            intent,
            android.app.PendingIntent.FLAG_UPDATE_CURRENT or android.app.PendingIntent.FLAG_IMMUTABLE,
        )
        val public = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_voice_call_notification)
            .setContentTitle(title)
            .setContentText(context.getString(R.string.voice_deferred_public_text))
            .build()
        val notification = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_voice_call_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setContentIntent(pending)
            .setAutoCancel(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(public)
            .build()
        runCatching { manager.notify(sessionID.hashCode(), notification) }
    }

    private suspend fun speak(context: Context, text: String) {
        if (text.isBlank()) return
        withContext(Dispatchers.Main.immediate) {
            val finished = CompletableDeferred<Unit>()
            val stopped = AtomicBoolean(false)
            val engineRef = AtomicReference<TextToSpeech?>()
            fun finish(engine: TextToSpeech?) {
                if (stopped.compareAndSet(false, true)) {
                    runCatching { engine?.shutdown() }
                    finished.complete(Unit)
                }
            }
            val tts = TextToSpeech(context) { status ->
                val engine = engineRef.get()
                if (status != TextToSpeech.SUCCESS || engine == null) {
                    finish(engine)
                } else {
                    runCatching {
                        engine.setLanguage(Locale.getDefault())
                        engine.setAudioAttributes(
                            AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_ASSISTANCE_NAVIGATION_GUIDANCE)
                                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                                .build(),
                        )
                    }
                    engine.setOnUtteranceProgressListener(
                        object : UtteranceProgressListener() {
                            override fun onStart(utteranceId: String?) = Unit
                            override fun onDone(utteranceId: String?) = finish(engine)
                            @Deprecated("Deprecated in Java")
                            override fun onError(utteranceId: String?) = finish(engine)
                            override fun onError(utteranceId: String?, errorCode: Int) = finish(engine)
                        },
                    )
                    val id = UUID.randomUUID().toString()
                    val clipped = text.take(TextToSpeech.getMaxSpeechInputLength())
                    if (engine.speak(clipped, TextToSpeech.QUEUE_FLUSH, Bundle(), id) != TextToSpeech.SUCCESS) finish(engine)
                }
            }
            engineRef.set(tts)
            if (stopped.get()) runCatching { tts.shutdown() }
            withTimeoutOrNull(SPEAK_WAIT) { finished.await() }
            finish(engineRef.get())
        }
    }

    private val SPEAK_WAIT = 60.seconds
}
