package ai.opencode.feature.voice

import ai.opencode.core.experiments.AssistantExperiment
import ai.opencode.core.sharing.shared
import java.net.URI
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.Locale
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.Json

/** One manually configured WhatsApp group: [alias] is what the owner says, [code] is the invite code. */
@Serializable
data class WhatsAppGroup(val alias: String, val code: String)

/**
 * Phone-local allowlist for WhatsApp groups. The invite code opens the group chat directly when
 * the owner is already a member; it is stored only in app storage and never logged or uploaded.
 */
object WhatsAppGroups {
    private const val MAX_ALIAS = 60
    private val codePattern = Regex("[A-Za-z0-9_-]{6,64}")
    private val json = Json { ignoreUnknownKeys = true }
    private val listSerializer = ListSerializer(WhatsAppGroup.serializer())

    fun decode(raw: String): List<WhatsAppGroup> =
        runCatching { json.decodeFromString(listSerializer, raw) }.getOrDefault(emptyList())

    fun encode(groups: List<WhatsAppGroup>): String = json.encodeToString(listSerializer, groups)

    fun load(): List<WhatsAppGroup> = decode(shared(AssistantExperiment.whatsAppGroups).value)

    private fun save(groups: List<WhatsAppGroup>) {
        shared(AssistantExperiment.whatsAppGroups).set(encode(groups))
    }

    /** Accepts `https://chat.whatsapp.com/<code>` or `whatsapp://chat?code=<code>`; returns the code. */
    fun inviteCode(raw: String): String? {
        val text = raw.trim()
        if (text.isEmpty()) return null
        val uri = runCatching { URI(text) }.getOrNull() ?: return null
        val scheme = uri.scheme?.lowercase(Locale.ROOT)
        val host = uri.host?.lowercase(Locale.ROOT)
        val candidate = when {
            scheme == "https" && host == "chat.whatsapp.com" -> uri.path?.trim('/')?.takeIf { it.isNotEmpty() && !it.contains('/') }
            scheme == "whatsapp" && host == "chat" -> queryParam(uri.rawQuery, "code")
            else -> null
        } ?: return null
        val code = runCatching { URLDecoder.decode(candidate, "UTF-8") }.getOrDefault(candidate)
        return code.takeIf { codePattern.matches(it) }
    }

    private fun queryParam(query: String?, name: String): String? {
        if (query.isNullOrEmpty()) return null
        for (part in query.split('&')) {
            val pieces = part.split('=', limit = 2)
            if (pieces.size == 2 && pieces[0] == name) return pieces[1]
        }
        return null
    }

    fun inviteLink(code: String): String =
        "whatsapp://chat?code=" + URLEncoder.encode(code, "UTF-8").replace("+", "%20")

    fun displayLink(code: String): String = "https://chat.whatsapp.com/$code"

    fun find(alias: String): WhatsAppGroup? {
        val wanted = alias.trim()
        if (wanted.isEmpty()) return null
        return load().firstOrNull { it.alias.equals(wanted, ignoreCase = true) }
    }

    /** Adds or replaces a group; returns an error to show the user, or null when saved. */
    fun add(alias: String, invite: String, replacing: String? = null): String? {
        val cleanAlias = alias.trim()
        if (cleanAlias.isEmpty()) return "Enter a group name."
        if (cleanAlias.length > MAX_ALIAS) return "The group name must be $MAX_ALIAS characters or fewer."
        val code = inviteCode(invite)
            ?: return "Paste a WhatsApp group invite link, such as https://chat.whatsapp.com/… or whatsapp://chat?code=…"
        val groups = load()
        val duplicate = groups.any {
            it.alias.equals(cleanAlias, ignoreCase = true) &&
                (replacing == null || !it.alias.equals(replacing, ignoreCase = true))
        }
        if (duplicate) return "A WhatsApp group called “$cleanAlias” already exists."
        val updated = groups.filterNot {
            replacing != null && it.alias.equals(replacing, ignoreCase = true)
        } + WhatsAppGroup(cleanAlias, code)
        save(updated)
        return null
    }

    fun remove(alias: String) {
        val wanted = alias.trim()
        save(load().filterNot { it.alias.equals(wanted, ignoreCase = true) })
    }
}
