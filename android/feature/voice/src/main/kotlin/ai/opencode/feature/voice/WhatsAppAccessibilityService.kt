package ai.opencode.feature.voice

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.content.Context
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Android only: a deliberately tiny AccessibilityService for WhatsApp. It watches only
 * `com.whatsapp`, does nothing unless [WhatsAppAutomation] has a pending OpenCode request, and
 * only recognizes or fills the draft and clicks its Send button. It never types through the
 * keyboard, searches, scrolls, opens chats, or performs global gestures.
 */
class WhatsAppAccessibilityService : AccessibilityService() {
    override fun onServiceConnected() {
        super.onServiceConnected()
        WhatsAppAutomation.attach(this)
    }

    override fun onDestroy() {
        WhatsAppAutomation.detach(this)
        super.onDestroy()
    }

    override fun onInterrupt() = Unit

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.packageName?.toString() != WhatsAppAutomation.PACKAGE) return
        if (!WhatsAppAutomation.hasPending()) return
        runCatching { WhatsAppAutomation.inspect(rootInActiveWindow) }
    }

    companion object {
        fun isEnabled(context: Context): Boolean {
            val manager = context.getSystemService(AccessibilityManager::class.java) ?: return false
            return manager.getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK).any { info ->
                val service = info.resolveInfo?.serviceInfo ?: return@any false
                service.packageName == context.packageName &&
                    service.name == WhatsAppAccessibilityService::class.java.name
            }
        }
    }
}

/** Coordinates the one pending WhatsApp draft between the phone tool and the AccessibilityService. */
internal object WhatsAppAutomation {
    const val PACKAGE = "com.whatsapp"

    private val INPUT_IDS = listOf(
        "com.whatsapp:id/input_edit_text",
        "com.whatsapp:id/entry",
    )
    private val SEND_IDS = listOf(
        "com.whatsapp:id/send",
        "com.whatsapp:id/send_btn",
        "com.whatsapp:id/send_button",
    )

    private const val VERIFY_DELAY_MS = 300L
    private const val VERIFY_LIMIT_MS = 3_000L
    private const val MISMATCH_GRACE_MS = 1_500L
    private const val TEXT_SETTLE_MS = 1_500L
    private const val TEXT_RETRY_MS = 150L

    /** [Prefilled] is a contact deep link; [Group] is an invite-link chat whose composer we fill. */
    enum class Mode { Prefilled, Group }

    sealed interface Outcome {
        data object Sent : Outcome
        data class Failed(val message: String) : Outcome
    }

    private data class Pending(val id: Long, val expected: String, val mode: Mode, val outcome: CompletableDeferred<Outcome>)

    private var service: WhatsAppAccessibilityService? = null
    private var connected = CompletableDeferred<Unit>()
    private var pending: Pending? = null
    private var nextID = 0L
    private var clicked = false
    private var clickedAt = 0L
    private var mismatchSince = 0L
    private var groupTextSet = false
    private var groupTextSetAt = 0L
    private val handler = Handler(Looper.getMainLooper())
    private val recheck = Runnable {
        val current = service ?: return@Runnable
        runCatching { inspect(current.rootInActiveWindow) }
    }

    fun attach(service: WhatsAppAccessibilityService) {
        this.service = service
        if (!connected.isCompleted) connected.complete(Unit)
    }

    fun detach(service: WhatsAppAccessibilityService) {
        if (this.service !== service) return
        this.service = null
        connected = CompletableDeferred()
        failPending("OpenCode’s WhatsApp accessibility service stopped, so nothing was sent.")
    }

    suspend fun awaitConnected(): Boolean {
        if (service != null) return true
        return withTimeoutOrNull(3_000L) { connected.await(); true } ?: false
    }

    fun hasPending(): Boolean = pending != null

    fun begin(expected: String, mode: Mode): Long? {
        if (pending != null) return null
        val id = ++nextID
        pending = Pending(id, expected, mode, CompletableDeferred())
        clicked = false
        clickedAt = 0L
        mismatchSince = 0L
        groupTextSet = false
        groupTextSetAt = 0L
        handler.removeCallbacks(recheck)
        return id
    }

    suspend fun await(id: Long): Outcome {
        val current = pending?.takeIf { it.id == id } ?: return Outcome.Failed("The WhatsApp request was cancelled before it was sent.")
        return current.outcome.await()
    }

    fun cancel(id: Long) {
        if (pending?.id != id) return
        pending = null
        clicked = false
        mismatchSince = 0L
        groupTextSet = false
        groupTextSetAt = 0L
        handler.removeCallbacks(recheck)
    }

    fun inspect(root: AccessibilityNodeInfo?) {
        val active = pending ?: return
        val window = root ?: return
        if (window.packageName?.toString() != PACKAGE) return

        val composer = findComposer(window)
        val text = composer?.text?.toString().orEmpty()
        if (!clicked) {
            if (active.mode == Mode.Group && composer != null && text.isEmpty() && !groupTextSet) {
                val now = SystemClock.uptimeMillis()
                if (setText(composer, active.expected)) {
                    groupTextSet = true
                    groupTextSetAt = now
                    scheduleInspect(TEXT_RETRY_MS)
                } else {
                    failPending("WhatsApp wouldn’t accept the message in its composer, so nothing was sent.")
                }
                return
            }
            if (text == active.expected) {
                mismatchSince = 0L
                val send = findSend(window)
                if (send == null) {
                    scheduleInspect(TEXT_RETRY_MS)
                    return
                }
                if (click(send)) {
                    clicked = true
                    clickedAt = SystemClock.uptimeMillis()
                    scheduleInspect(VERIFY_DELAY_MS)
                } else {
                    failPending("WhatsApp’s Send button didn’t respond, so nothing was sent.")
                }
                return
            }
            val now = SystemClock.uptimeMillis()
            if (active.mode == Mode.Group && groupTextSet && text.isEmpty()) {
                if (now - groupTextSetAt >= TEXT_SETTLE_MS) {
                    failPending("WhatsApp didn’t keep the message in the composer, so nothing was sent.")
                } else {
                    scheduleInspect(TEXT_RETRY_MS)
                }
                return
            }
            if (text.isNotEmpty() && text != active.expected) {
                if (mismatchSince == 0L) {
                    mismatchSince = now
                    scheduleInspect(MISMATCH_GRACE_MS)
                } else if (now - mismatchSince >= MISMATCH_GRACE_MS) {
                    failPending("WhatsApp already had a different draft open, so nothing was sent.")
                }
            } else if (text.isEmpty()) {
                mismatchSince = 0L
            }
            return
        }

        // Clicked: WhatsApp clears the composer once the send is accepted. Never report success
        // until that is visible; the root can be gone during the transition.
        val now = SystemClock.uptimeMillis()
        if (composer != null && text != active.expected) {
            completeSent()
        } else if (now - clickedAt >= VERIFY_LIMIT_MS) {
            failPending("Tapped Send in WhatsApp, but couldn’t confirm the message was sent. Check WhatsApp before trying again.")
        } else {
            scheduleInspect(VERIFY_DELAY_MS)
        }
    }

    private fun findComposer(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        for (id in INPUT_IDS) {
            val nodes = root.findAccessibilityNodeInfosByViewId(id) ?: continue
            nodes.firstOrNull { it.isVisibleToUser && isEditor(it) }?.let { return it }
        }
        return findNode(root) { it.isVisibleToUser && isEditor(it) }
    }

    private fun isEditor(node: AccessibilityNodeInfo): Boolean =
        node.isEditable || node.className?.toString()?.endsWith("EditText") == true

    private fun findSend(root: AccessibilityNodeInfo): AccessibilityNodeInfo? {
        for (id in SEND_IDS) {
            val nodes = root.findAccessibilityNodeInfosByViewId(id) ?: continue
            nodes.firstOrNull { it.isVisibleToUser && it.isEnabled && it.isClickable }?.let { return it }
        }
        for (id in SEND_IDS) {
            val nodes = root.findAccessibilityNodeInfosByViewId(id) ?: continue
            nodes.firstOrNull { it.isVisibleToUser && it.isEnabled }?.let { return it }
        }
        return findNode(root) { node ->
            node.isClickable && node.isEnabled && node.isVisibleToUser &&
                node.contentDescription?.toString()?.trim()?.equals("Send", ignoreCase = true) == true
        }
    }

    private fun findNode(node: AccessibilityNodeInfo, predicate: (AccessibilityNodeInfo) -> Boolean): AccessibilityNodeInfo? {
        if (predicate(node)) return node
        for (index in 0 until node.childCount) {
            val child = node.getChild(index) ?: continue
            findNode(child, predicate)?.let { return it }
        }
        return null
    }

    private fun setText(node: AccessibilityNodeInfo, text: String): Boolean {
        val args = Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
        }
        if (node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) return true
        node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        return node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
    }

    /** Clicks the Send control itself, or its clickable wrapper if WhatsApp makes the wrapper handle taps. */
    private fun click(node: AccessibilityNodeInfo): Boolean {
        if (node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
        var parent = node.parent
        while (parent != null) {
            if (parent.isClickable && parent.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return true
            parent = parent.parent
        }
        return false
    }

    private fun scheduleInspect(delayMs: Long) {
        handler.removeCallbacks(recheck)
        handler.postDelayed(recheck, delayMs)
    }

    private fun completeSent() {
        val active = pending ?: return
        pending = null
        clicked = false
        mismatchSince = 0L
        groupTextSet = false
        handler.removeCallbacks(recheck)
        active.outcome.complete(Outcome.Sent)
    }

    private fun failPending(message: String) {
        val active = pending ?: return
        pending = null
        clicked = false
        mismatchSince = 0L
        groupTextSet = false
        handler.removeCallbacks(recheck)
        active.outcome.complete(Outcome.Failed(message))
    }
}
