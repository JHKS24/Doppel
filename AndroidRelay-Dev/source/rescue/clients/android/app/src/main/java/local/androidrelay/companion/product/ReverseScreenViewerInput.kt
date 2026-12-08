package local.androidrelay.companion.product

import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import android.view.View
import local.androidrelay.companion.relay.ReverseScreenInputDraft
import local.androidrelay.companion.relay.ReverseScreenInputDisposition
import local.androidrelay.companion.relay.ReverseScreenInputPort
import local.androidrelay.companion.relay.ReverseScreenText

internal interface ReverseScreenUnicodeText {
    fun supported(): Boolean
    fun commit(port: ReverseScreenInputPort, text: String, done: (ReverseScreenInputDisposition) -> Unit): Boolean
    object Unavailable : ReverseScreenUnicodeText {
        override fun supported() = false
        override fun commit(port: ReverseScreenInputPort, text: String, done: (ReverseScreenInputDisposition) -> Unit) = false
    }
    class Negotiated(private val supportsText: () -> Boolean) : ReverseScreenUnicodeText {
        override fun supported() = supportsText()
        override fun commit(port: ReverseScreenInputPort, text: String, done: (ReverseScreenInputDisposition) -> Unit): Boolean {
            if (!supported()) return false
            return ReverseScreenUnicodeCommit.send(port, text, done)
        }
    }
}

internal class ReverseScreenViewerInput(private val area: View, private val content: View, density: Float,
    send: (ReverseScreenInputDraft, Long, (ReverseScreenInputDisposition) -> Unit) -> Boolean, failed: () -> Unit,
    cursorMoved: (Long, Long) -> Unit = { _, _ -> }, private val unicode: ReverseScreenUnicodeText = ReverseScreenUnicodeText.Unavailable) {
    private val main = Handler(Looper.getMainLooper())
    private val port = ReverseScreenInputPort(send, schedule = { main.post(it) }, after = { delay, action ->
        val task = Runnable(action); main.postDelayed(task, delay); { main.removeCallbacks(task) }
    }, failed = failed, cancelled = { if (::engine.isInitialized) engine.forget() })
    private val gesture = ReverseScreenGestureState()
    lateinit var engine: ReverseScreenPointerEngine
        private set
    private val touch: ReverseScreenTouchController
    private var closed = false
    private val layout = View.OnLayoutChangeListener { _, left, top, right, bottom, oldLeft, oldTop, oldRight, oldBottom ->
        if (right - left != oldRight - oldLeft || bottom - top != oldBottom - oldTop) engine.cancel()
    }
    init {
        engine = ReverseScreenPointerEngine(ReverseScreenPortPointerSink(port), gesture, slop = 8 * density, cursorMoved = cursorMoved)
        touch = ReverseScreenTouchController(engine, content)
        area.setOnTouchListener(touch); area.addOnLayoutChangeListener(layout); content.addOnLayoutChangeListener(layout)
    }
    val ready get() = !closed && port.ready
    val unicodeSupported get() = !closed && unicode.supported()
    fun presented(generation: Long) { engine.forget(); port.configure(generation) }
    fun foreground(value: Boolean) { if (!value) engine.forget(); port.enable(value) }
    fun release() { if (!closed) engine.cancel() }
    fun key(event: KeyEvent): Boolean {
        val code = ReverseScreenKeyboardKeys.hardware(event.keyCode) ?: return false
        if (closed || !port.ready || event.action !in listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) return false
        if (event.repeatCount > 0) return true
        val modifiers = (if (event.isShiftPressed) 1 else 0) or (if (event.isCtrlPressed) 2 else 0) or
            (if (event.isAltPressed) 4 else 0) or (if (event.isMetaPressed) 8 else 0)
        val down = event.action == KeyEvent.ACTION_DOWN
        if (!gesture.key(code, down)) return true
        port.key(code, down, modifiers)
        if (!down && engine.idle) port.finish()
        return true
    }
    fun text(value: String, done: (ReverseScreenInputDisposition) -> Unit): Boolean {
        if (value.length > ReverseScreenTextPlan.KEY_LIMIT || closed || !port.ready || !engine.idle) return false
        return ReverseScreenKeyText.send(port, value, done)
    }
    fun send(value: String, done: (ReverseScreenInputDisposition) -> Unit): ReverseScreenTextResult {
        if (closed || !port.ready) return ReverseScreenTextResult.UNAVAILABLE
        if (!engine.idle) return ReverseScreenTextResult.BUSY
        return when (val plan = ReverseScreenTextPlan.of(value, unicode.supported())) {
            is ReverseScreenTextPlan.Unicode -> {
                if (!unicode.commit(port, plan.text, done)) return ReverseScreenTextResult.UNAVAILABLE
                ReverseScreenTextResult.PENDING
            }
            is ReverseScreenTextPlan.Keys -> if (text(plan.text, done)) ReverseScreenTextResult.PENDING else ReverseScreenTextResult.UNAVAILABLE
            is ReverseScreenTextPlan.Refused -> plan.reason
        }
    }
    fun close() {
        if (!closed) {
            closed = true; engine.forget(); port.close()
            area.setOnTouchListener(null); area.removeOnLayoutChangeListener(layout); content.removeOnLayoutChangeListener(layout)
        }
    }
}

internal object ReverseScreenUnicodeCommit {
    private data class Edit(val text: String? = null, val key: Int = 0, val down: Boolean = false)
    fun send(port: ReverseScreenInputPort, text: String, done: (ReverseScreenInputDisposition) -> Unit): Boolean {
        val parts = ReverseScreenText.committedParts(text) ?: return false
        val edits = parts.flatMap { part ->
            val key = when (part) { "\t" -> 48; "\n", "\r", "\r\n" -> 36; else -> null }
            if (key == null) listOf(Edit(text = part)) else listOf(Edit(key = key, down = true), Edit(key = key))
        }
        if (!port.begin()) return false
        fun offer(index: Int) {
            val answer: (ReverseScreenInputDisposition) -> Unit = { result ->
                if (result == ReverseScreenInputDisposition.APPLIED) {
                    if (index + 1 == edits.size) { port.finish(); done(result) } else offer(index + 1)
                } else {
                    if (result == ReverseScreenInputDisposition.REJECTED) port.cancel()
                    done(if (index > 0) ReverseScreenInputDisposition.CLOSED else result)
                }
            }
            val edit = edits[index]
            if (edit.text != null) port.commitText(edit.text, answer) else port.key(edit.key, edit.down, 0, answer)
        }
        offer(0)
        return true
    }
}

internal object ReverseScreenKeyText {
    fun send(port: ReverseScreenInputPort, text: String, done: (ReverseScreenInputDisposition) -> Unit): Boolean {
        val keys = text.map { ReverseScreenKeyboardKeys.character(it) ?: return false }
        if (keys.isEmpty() || !port.begin()) return false
        val total = keys.size * 2
        var applied = 0; var reported = false
        val answer: (Int, ReverseScreenInputDisposition) -> Unit = { index, disposition ->
            if (!reported && index == applied) {
                if (disposition == ReverseScreenInputDisposition.APPLIED) {
                    if (++applied == total) { reported = true; done(disposition) }
                } else {
                    reported = true
                    if (disposition == ReverseScreenInputDisposition.REJECTED) port.cancel()
                    done(if (applied > 0 || disposition == ReverseScreenInputDisposition.CLOSED) ReverseScreenInputDisposition.CLOSED else disposition)
                }
            }
        }
        for ((index, key) in keys.withIndex()) {
            if (reported) break
            val (code, modifiers) = key
            port.key(code, true, modifiers) { answer(index * 2, it) }
            if (reported) break
            port.key(code, false, modifiers) { answer(index * 2 + 1, it) }
        }
        port.finish(); return true
    }
}

internal enum class ReverseScreenTextResult { PENDING, EMPTY, TOO_LONG, INVALID, NEEDS_UNICODE, BUSY, UNAVAILABLE }

internal sealed class ReverseScreenTextPlan {
    class Unicode(val text: String) : ReverseScreenTextPlan()
    class Keys(val text: String) : ReverseScreenTextPlan()
    class Refused(val reason: ReverseScreenTextResult) : ReverseScreenTextPlan()
    companion object {
        const val KEY_LIMIT = 12
        const val UNICODE_LIMIT = ReverseScreenText.MAX_UTF16
        fun of(value: String, unicodeSupported: Boolean): ReverseScreenTextPlan {
            val text = value
            if (text.isEmpty()) return Refused(ReverseScreenTextResult.EMPTY)
            if (unicodeSupported) {
                if (text.length > ReverseScreenText.MAX_UTF16 || text.toByteArray(Charsets.UTF_8).size > ReverseScreenText.MAX_UTF8)
                    return Refused(ReverseScreenTextResult.TOO_LONG)
                if (ReverseScreenText.committedParts(text) == null) return Refused(ReverseScreenTextResult.INVALID)
                return Unicode(text)
            }
            if (text.any { ReverseScreenKeyboardKeys.character(it) == null }) return Refused(ReverseScreenTextResult.NEEDS_UNICODE)
            if (text.length > KEY_LIMIT) return Refused(ReverseScreenTextResult.TOO_LONG)
            return Keys(text)
        }
    }
}

internal class ReverseScreenTextComposer {
    var inFlight = false
        private set
    private var epoch = 0L
    fun submit(value: String, send: (String, (ReverseScreenInputDisposition) -> Unit) -> ReverseScreenTextResult,
        cleared: () -> Unit, feedback: (ReverseScreenTextFeedback) -> Unit) {
        if (inFlight) { feedback(ReverseScreenTextFeedback.WAITING); return }
        val ticket = ++epoch
        val count = value.codePointCount(0, value.length)
        inFlight = true
        val result = send(value) { disposition ->
            if (ticket != epoch || !inFlight) return@send
            inFlight = false
            when (disposition) {
                ReverseScreenInputDisposition.APPLIED -> { cleared(); feedback(ReverseScreenTextFeedback.delivered(count)) }
                ReverseScreenInputDisposition.STALE -> feedback(ReverseScreenTextFeedback.STALE)
                ReverseScreenInputDisposition.BUSY -> feedback(ReverseScreenTextFeedback.REMOTE_BUSY)
                ReverseScreenInputDisposition.CLOSED -> feedback(ReverseScreenTextFeedback.CLOSED)
                ReverseScreenInputDisposition.REJECTED -> feedback(ReverseScreenTextFeedback.REJECTED)
            }
        }
        if (result != ReverseScreenTextResult.PENDING) inFlight = false
        when (result) {
            ReverseScreenTextResult.PENDING -> if (inFlight && ticket == epoch) feedback(ReverseScreenTextFeedback.SENDING)
            ReverseScreenTextResult.EMPTY -> feedback(ReverseScreenTextFeedback.EMPTY)
            ReverseScreenTextResult.TOO_LONG -> feedback(ReverseScreenTextFeedback.TOO_LONG)
            ReverseScreenTextResult.INVALID -> feedback(ReverseScreenTextFeedback.INVALID)
            ReverseScreenTextResult.NEEDS_UNICODE -> feedback(ReverseScreenTextFeedback.NEEDS_UNICODE)
            ReverseScreenTextResult.BUSY -> feedback(ReverseScreenTextFeedback.LOCAL_BUSY)
            ReverseScreenTextResult.UNAVAILABLE -> feedback(ReverseScreenTextFeedback.UNAVAILABLE)
        }
    }
    fun reset() { epoch++; inFlight = false }
}

internal class ReverseScreenTextFeedback private constructor(val kind: Kind, val count: Int = 0) {
    enum class Kind { WAITING, SENDING, DELIVERED, KEYS, STALE, REMOTE_BUSY, CLOSED, REJECTED, EMPTY, TOO_LONG, INVALID, NEEDS_UNICODE, LOCAL_BUSY, UNAVAILABLE }
    val failed get() = kind !in setOf(Kind.SENDING, Kind.DELIVERED, Kind.KEYS)
    companion object {
        val WAITING = ReverseScreenTextFeedback(Kind.WAITING); val SENDING = ReverseScreenTextFeedback(Kind.SENDING)
        val STALE = ReverseScreenTextFeedback(Kind.STALE); val REMOTE_BUSY = ReverseScreenTextFeedback(Kind.REMOTE_BUSY)
        val CLOSED = ReverseScreenTextFeedback(Kind.CLOSED); val EMPTY = ReverseScreenTextFeedback(Kind.EMPTY)
        val REJECTED = ReverseScreenTextFeedback(Kind.REJECTED); val INVALID = ReverseScreenTextFeedback(Kind.INVALID)
        val TOO_LONG = ReverseScreenTextFeedback(Kind.TOO_LONG); val NEEDS_UNICODE = ReverseScreenTextFeedback(Kind.NEEDS_UNICODE)
        val LOCAL_BUSY = ReverseScreenTextFeedback(Kind.LOCAL_BUSY); val UNAVAILABLE = ReverseScreenTextFeedback(Kind.UNAVAILABLE)
        fun delivered(count: Int) = ReverseScreenTextFeedback(Kind.DELIVERED, count)
        fun keys(count: Int) = ReverseScreenTextFeedback(Kind.KEYS, count)
    }
}
