package ai.opencode.core.native

import java.lang.ref.Cleaner
import java.lang.ref.Reference

/**
 * Status codes matching `CoreStatus` in `opencode_core.h`.
 */
enum class CoreStatus(val code: Int) {
    OK(0),
    INVALID_ARGUMENT(1),
    INVALID_JSON(2),
    INVALID_INPUT(3),
    NOT_FOUND(4),
    LIMIT_EXCEEDED(5),
    INTERNAL(6);

    companion object {
        fun fromCode(code: Int): CoreStatus =
            entries.firstOrNull { it.code == code } ?: INTERNAL
    }
}

/**
 * Exception thrown when a native `opencode_core` call fails.
 *
 * The status and error message are captured immediately from the calling thread's
 * thread-local error slots.
 */
class OpenCodeCoreException(
    val status: CoreStatus,
    override val message: String,
) : RuntimeException("${status.name}: $message")

private fun throwLastError(): Nothing {
    val status = CoreStatus.fromCode(Native.lastStatus())
    val message = Native.lastError()
    throw OpenCodeCoreException(status, message)
}

private inline fun requireResult(block: () -> String?): String {
    Native.load()
    return block() ?: throwLastError()
}

private fun checkStatusCode(code: Int) {
    if (code != CoreStatus.OK.code) {
        val status = CoreStatus.fromCode(code)
        val message = Native.lastError()
        throw OpenCodeCoreException(status, message)
    }
}

/**
 * Idiomatic Kotlin facade over the stateless `opencode_core` functions.
 */
object OpenCodeCore {
    fun abiVersion(): Int {
        Native.load()
        return Native.abiVersion()
    }

    fun normalizeOrigin(input: String): String =
        requireResult { Native.normalizeOrigin(input) }

    fun classifyRoute(input: String): String =
        requireResult { Native.classifyRoute(input) }

    fun allowsInsecureHttp(url: String): Boolean {
        Native.load()
        return Native.allowsInsecureHttp(url)
    }

    fun parsePairingLink(input: String): String =
        requireResult { Native.parsePairingLink(input) }

    fun serverPersistenceId(profileJson: String): String =
        requireResult { Native.serverPersistenceId(profileJson) }

    fun evaluateRetry(requestJson: String): String =
        requireResult { Native.evaluateRetry(requestJson) }

    fun mergeTranscript(requestJson: String): String =
        requireResult { Native.mergeTranscript(requestJson) }

    fun buildTranscriptEntries(requestJson: String): String =
        requireResult { Native.buildTranscriptEntries(requestJson) }

    fun summarizeToolCall(toolJson: String): String =
        requireResult { Native.summarizeToolCall(toolJson) }

    fun dedupeFileRefs(refsJson: String): String =
        requireResult { Native.dedupeFileRefs(refsJson) }

    fun formatModelPrompt(inputJson: String): String =
        requireResult { Native.formatModelPrompt(inputJson) }

    fun parseMarkdown(input: String): String =
        requireResult { Native.parseMarkdown(input) }

    fun healMarkdownTail(input: String): String =
        requireResult { Native.healMarkdownTail(input) }

    fun highlightCode(code: String, language: String? = null): String =
        requireResult { Native.highlightCode(code, language) }

    fun parseUnifiedDiff(patch: String): String =
        requireResult { Native.parseUnifiedDiff(patch) }

    fun diffPreviewLines(patch: String, limit: Int): String =
        requireResult { Native.diffPreviewLines(patch, limit) }

    fun projectInbox(requestJson: String): String =
        requireResult { Native.projectInbox(requestJson) }

    fun contextUsage(requestJson: String): String =
        requireResult { Native.contextUsage(requestJson) }

    fun classifyRunError(requestJson: String): String =
        requireResult { Native.classifyRunError(requestJson) }

    fun parseMachinePath(input: String): String =
        requireResult { Native.parseMachinePath(input) }

    fun pickModels(requestJson: String): String =
        requireResult { Native.pickModels(requestJson) }

    fun decodeCopied(input: String): String =
        requireResult { Native.decodeCopied(input) }

    fun redeemOrigins(requestJson: String): String =
        requireResult { Native.redeemOrigins(requestJson) }

    fun unwrapErrorMessage(input: String): String =
        requireResult { Native.unwrapErrorMessage(input) }

    fun repairMermaid(input: String): String =
        requireResult { Native.repairMermaid(input) }

    fun parsePushMessage(requestJson: String): String =
        requireResult { Native.parsePushMessage(requestJson) }

    fun pushLedgerStep(requestJson: String): String =
        requireResult { Native.pushLedgerStep(requestJson) }

    fun replyWatchStep(requestJson: String): String =
        requireResult { Native.replyWatchStep(requestJson) }

    fun rankModels(requestJson: String): String =
        requireResult { Native.rankModels(requestJson) }

    fun fuzzySearch(requestJson: String): String =
        requireResult { Native.fuzzySearch(requestJson) }

    fun detectAutocomplete(requestJson: String): String =
        requireResult { Native.detectAutocomplete(requestJson) }

    fun selectCacheEvictions(requestJson: String): String =
        requireResult { Native.selectCacheEvictions(requestJson) }
}

private val coreCleaner: Cleaner = Cleaner.create()

private enum class HandleKind(val label: String) {
    SSE("SseDecoder"),
    BATCHER("EventBatcher"),
    MARKDOWN("MarkdownStream"),
    OUTBOX("PromptOutbox"),
    SERVER_LINK("ServerLink"),
}

private class HandleState(
    private val kind: HandleKind,
    private var handle: Long,
) : Runnable {
    private val lock = Any()

    fun <T> withOpen(block: (Long) -> T): T = synchronized(lock) {
        val current = handle
        if (current == 0L) {
            throw OpenCodeCoreException(CoreStatus.INVALID_ARGUMENT, "${kind.label} has been closed")
        }
        block(current)
    }

    fun <T> withHandleOrClosed(closedValue: T, block: (Long) -> T): T = synchronized(lock) {
        val current = handle
        if (current == 0L) closedValue else block(current)
    }

    override fun run() {
        synchronized(lock) {
            val current = handle
            if (current != 0L) {
                handle = 0L
                when (kind) {
                    HandleKind.SSE -> Native.sseFree(current)
                    HandleKind.BATCHER -> Native.batcherFree(current)
                    HandleKind.MARKDOWN -> Native.markdownStreamFree(current)
                    HandleKind.OUTBOX -> Native.outboxFree(current)
                    HandleKind.SERVER_LINK -> Native.serverLinkFree(current)
                }
            }
        }
    }
}

/**
 * Stateful Server-Sent Events decoder handle. Must be closed when no longer needed.
 */
class SseDecoder(
    maxFrameBytes: Long = 1_048_576L,
    requireConnectedFirst: Boolean = false,
) : AutoCloseable {
    private val state: HandleState
    private val cleanable: Cleaner.Cleanable

    init {
        Native.load()
        val ptr = Native.sseNew(maxFrameBytes, requireConnectedFirst)
        if (ptr == 0L) throwLastError()
        state = HandleState(HandleKind.SSE, ptr)
        cleanable = coreCleaner.register(this, state)
    }

    fun push(chunk: ByteArray): String {
        try {
            return state.withOpen { handle ->
                Native.ssePush(handle, chunk) ?: throwLastError()
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    fun push(chunk: String): String = push(chunk.toByteArray(Charsets.UTF_8))

    override fun close() {
        try {
            cleanable.clean()
        } finally {
            Reference.reachabilityFence(this)
        }
    }
}

/**
 * Stateful event batcher handle. Must be closed when no longer needed.
 */
class EventBatcher(
    flushIntervalMs: Long,
    maxBatchEvents: Int,
    bufferCapacity: Int,
) : AutoCloseable {
    private val state: HandleState
    private val cleanable: Cleaner.Cleanable

    init {
        Native.load()
        val ptr = Native.batcherNew(flushIntervalMs, maxBatchEvents, bufferCapacity)
        if (ptr == 0L) throwLastError()
        state = HandleState(HandleKind.BATCHER, ptr)
        cleanable = coreCleaner.register(this, state)
    }

    fun setActiveSession(sessionId: String?) {
        try {
            state.withOpen { handle ->
                checkStatusCode(Native.batcherSetActiveSession(handle, sessionId))
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    fun push(eventJson: String, nowMs: Long): Int {
        try {
            return state.withOpen { handle ->
                val outcome = Native.batcherPush(handle, eventJson, nowMs)
                if (outcome < 0) throwLastError()
                outcome
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    fun shouldFlush(nowMs: Long): Boolean {
        try {
            return state.withHandleOrClosed(false) { handle ->
                Native.batcherShouldFlush(handle, nowMs)
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    fun drain(nowMs: Long): String {
        try {
            return state.withOpen { handle ->
                Native.batcherDrain(handle, nowMs) ?: throwLastError()
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    override fun close() {
        try {
            cleanable.clean()
        } finally {
            Reference.reachabilityFence(this)
        }
    }
}

/**
 * Incremental streaming Markdown parser handle. Must be closed when no longer needed.
 */
class MarkdownStream : AutoCloseable {
    private val state: HandleState
    private val cleanable: Cleaner.Cleanable

    init {
        Native.load()
        val ptr = Native.markdownStreamNew()
        if (ptr == 0L) throwLastError()
        state = HandleState(HandleKind.MARKDOWN, ptr)
        cleanable = coreCleaner.register(this, state)
    }

    fun update(text: String, streaming: Boolean): String {
        try {
            return state.withOpen { handle ->
                Native.markdownStreamUpdate(handle, text, streaming) ?: throwLastError()
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    override fun close() {
        try {
            cleanable.clean()
        } finally {
            Reference.reachabilityFence(this)
        }
    }
}

/**
 * Stateful prompt outbox state machine handle. Must be closed when no longer needed.
 */
class PromptOutbox : AutoCloseable {
    private val state: HandleState
    private val cleanable: Cleaner.Cleanable

    init {
        Native.load()
        val ptr = Native.outboxNew()
        if (ptr == 0L) throwLastError()
        state = HandleState(HandleKind.OUTBOX, ptr)
        cleanable = coreCleaner.register(this, state)
    }

    fun dispatch(commandJson: String): String {
        try {
            return state.withOpen { handle ->
                Native.outboxDispatch(handle, commandJson) ?: throwLastError()
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    override fun close() {
        try {
            cleanable.clean()
        } finally {
            Reference.reachabilityFence(this)
        }
    }
}

/**
 * Stateful server link state machine handle. Must be closed when no longer needed.
 */
class ServerLink : AutoCloseable {
    private val state: HandleState
    private val cleanable: Cleaner.Cleanable

    init {
        Native.load()
        val ptr = Native.serverLinkNew()
        if (ptr == 0L) throwLastError()
        state = HandleState(HandleKind.SERVER_LINK, ptr)
        cleanable = coreCleaner.register(this, state)
    }

    fun dispatch(commandJson: String): String {
        try {
            return state.withOpen { handle ->
                Native.serverLinkDispatch(handle, commandJson) ?: throwLastError()
            }
        } finally {
            Reference.reachabilityFence(this)
        }
    }

    override fun close() {
        try {
            cleanable.clean()
        } finally {
            Reference.reachabilityFence(this)
        }
    }
}
