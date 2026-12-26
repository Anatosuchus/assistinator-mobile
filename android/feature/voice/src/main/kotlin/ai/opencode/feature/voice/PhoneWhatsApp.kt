package ai.opencode.feature.voice

import ai.opencode.core.dependencies.AppContext
import ai.opencode.core.dependencies.dependency
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.PowerManager
import android.telephony.PhoneNumberUtils
import android.telephony.TelephonyManager
import java.net.URLEncoder
import java.util.Locale
import kotlinx.serialization.json.JsonPrimitive

/**
 * Sends a WhatsApp message through WhatsApp’s own deep-linked chat. The user approves the card
 * (or has Send WhatsApp set to Always); Accessibility notices the draft and clicks Send. Contact
 * messages arrive prefilled; configured group messages are filled by Accessibility after the
 * group invite link opens the chat.
 */
internal object PhoneWhatsApp {
    /** Keep deep links and Accessibility text comfortably below Android's Intent/Binder limits. */
    const val MAX_MESSAGE = 10_000

    fun link(digits: String, message: String): String {
        val encoded = URLEncoder.encode(message, "UTF-8").replace("+", "%20")
        return "whatsapp://send?phone=$digits&text=$encoded"
    }

    /** WhatsApp needs international digits without “+”; local-format contact numbers use the phone’s region. */
    fun normalizeNumber(context: Context, raw: String): String? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val digits = trimmed.filter(Char::isDigit)
        if (digits.length !in 6..15) return null
        if (trimmed.startsWith("+")) return digits

        val telephony = context.getSystemService(TelephonyManager::class.java)
        val country = listOfNotNull(telephony?.networkCountryIso, telephony?.simCountryIso, Locale.getDefault().country)
            .firstOrNull { it.isNotBlank() }
            ?.uppercase(Locale.ROOT)
            ?: return null
        val international = if (trimmed.startsWith("00")) "+" + trimmed.drop(2) else trimmed
        val e164 = runCatching { PhoneNumberUtils.formatNumberToE164(international, country) }.getOrNull() ?: return null
        val normalized = e164.filter(Char::isDigit)
        return normalized.takeIf { it.length in 6..15 }
    }

    suspend fun send(call: PhoneTools.Call.SendWhatsApp): PhoneTools.Result {
        val context = dependency(AppContext)
        val digits = normalizeNumber(context, call.to)
            ?: return PhoneTools.Result.failure(
                "“${call.to}” isn’t an international phone number, so nothing was sent. Ask the user for the number with its country code, such as +44…, and try again.",
            )
        checkReady(context)?.let { return it }
        val who = call.contact ?: call.to
        return launchAndAwait(
            context = context,
            uri = Uri.parse(link(digits, call.message)),
            message = call.message,
            mode = WhatsAppAutomation.Mode.Prefilled,
            successText = "Sent to $who on WhatsApp: “${call.message}”.",
            successAction = "Sent WhatsApp to $who",
            details = mapOf("app" to JsonPrimitive("WhatsApp")),
        )
    }

    suspend fun sendGroup(call: PhoneTools.Call.SendWhatsAppGroup): PhoneTools.Result {
        val group = WhatsAppGroups.find(call.group)
            ?: return PhoneTools.Result.failure(
                "No WhatsApp group called “${call.group}” is configured, so nothing was sent. Add it in Settings › Assistant › WhatsApp Groups, then try again.",
            )
        val context = dependency(AppContext)
        checkReady(context)?.let { return it }
        return launchAndAwait(
            context = context,
            uri = Uri.parse(WhatsAppGroups.inviteLink(group.code)),
            message = call.message,
            mode = WhatsAppAutomation.Mode.Group,
            successText = "Sent to WhatsApp group ${group.alias}: “${call.message}”.",
            successAction = "Sent WhatsApp to ${group.alias}",
            details = mapOf("app" to JsonPrimitive("WhatsApp"), "group" to JsonPrimitive(group.alias)),
        )
    }

    private suspend fun checkReady(context: Context): PhoneTools.Result? {
        if (!WhatsAppAccessibilityService.isEnabled(context)) {
            PhoneAccess.allow(context, PhoneAccess.whatsAppAccessibility)
            return PhoneTools.Result.failure(
                "OpenCode’s WhatsApp accessibility service isn’t on, so nothing was sent. The phone opened Accessibility settings: turn on OpenCode WhatsApp, then try again.",
            )
        }
        if (PhoneLaunch.isLocked(context)) {
            return PhoneTools.Result.failure("The phone is locked, so nothing was sent. Unlock the phone and try again.")
        }
        if (!WhatsAppAutomation.awaitConnected()) {
            return PhoneTools.Result.failure(
                "OpenCode’s WhatsApp accessibility service isn’t connected yet, so nothing was sent. Try again in a moment.",
            )
        }
        wakeScreenIfOff(context)
        return null
    }

    private suspend fun launchAndAwait(
        context: Context,
        uri: Uri,
        message: String,
        mode: WhatsAppAutomation.Mode,
        successText: String,
        successAction: String,
        details: Map<String, kotlinx.serialization.json.JsonElement>,
    ): PhoneTools.Result {
        val pending = WhatsAppAutomation.begin(message, mode)
            ?: return PhoneTools.Result.failure("Another WhatsApp message is already being sent, so nothing else was sent.")
        try {
            val intent = Intent(Intent.ACTION_VIEW, uri)
                .setPackage(WhatsAppAutomation.PACKAGE)
                .addCategory(Intent.CATEGORY_BROWSABLE)
            val launch = PhoneLaunch.start(intent)
            if (launch.status != PhoneLaunch.Status.started) {
                return PhoneTools.Result.failure(
                    when (launch.status) {
                        PhoneLaunch.Status.blocked -> PhoneTools.BLOCKED
                        PhoneLaunch.Status.noApp -> "WhatsApp isn’t installed on this phone, so nothing was sent."
                        PhoneLaunch.Status.started -> ""
                    },
                )
            }
            if (launch.chooser) {
                return PhoneTools.Result.failure("Android asked which app to open instead of WhatsApp, so nothing was sent.")
            }
            return when (val outcome = WhatsAppAutomation.await(pending)) {
                WhatsAppAutomation.Outcome.Sent -> PhoneTools.Result(
                    PhoneDetails.text(
                        successText,
                        mapOf("characters" to JsonPrimitive(message.length)) + details,
                    ),
                    action = PhoneTools.Action.other(successAction),
                )
                is WhatsAppAutomation.Outcome.Failed -> PhoneTools.Result.failure(outcome.message)
            }
        } finally {
            WhatsAppAutomation.cancel(pending)
        }
    }

    /**
     * The WhatsApp draft is rendered by an Activity, so with Extend Unlock keeping the phone
     * unlocked while its screen is off, wake the display just long enough for the draft to draw.
     */
    private fun wakeScreenIfOff(context: Context) {
        val power = context.getSystemService(PowerManager::class.java) ?: return
        if (power.isInteractive) return
        @Suppress("DEPRECATION")
        val wake = power.newWakeLock(
            PowerManager.SCREEN_BRIGHT_WAKE_LOCK or PowerManager.ACQUIRE_CAUSES_WAKEUP,
            "opencode:whatsapp",
        )
        wake.setReferenceCounted(false)
        wake.acquire(10_000L)
    }
}
