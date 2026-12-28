package local.androidrelay.companion.product

import local.androidrelay.companion.maccontrol.*
import java.util.UUID

internal class ProductMacTrackpadPort(
    private val observeState: ((MacControlUiState) -> Unit) -> (() -> Unit) = { listener ->
        MacControlClient.addListener(listener); { MacControlClient.removeListener(listener) }
    },
    private val sendInput: (MacTrackpadInput, (MacControlReply?) -> Unit) -> Unit = MacControlClient::trackpad,
    private val schedule: (Long, () -> Unit) -> (() -> Unit) = ::scheduleTrackpadTask,
    private val observeName: ((String) -> Unit) -> (() -> Unit) = ::observeProductMacName,
) : ProductTrackpadPort {
    private var cancelHeartbeat: (() -> Unit)? = null
    private var cancelAcquireRetry: (() -> Unit)? = null
    private var gesture = 0L
    private var sentGestureInput = false
    private val listeners = linkedSetOf<(TrackpadPortState) -> Unit>()
    private var token = UUID.randomUUID().toString().lowercase()
    private var connection = ""
    private var generation = 0L
    private var desired = false
    private var acquiring = false
    private var retiring = false
    private var retryAfterRetire = false
    private var closed = false
    private var inputFailure: String? = null
    private var capabilityFailure: MacControlRemoteError? = null
    private var state = TrackpadPortState(false, false, false, 0, "Mac", "disconnected")
    private fun heartbeat() {
        if (state.active && !closed) {
            send(MacTrackpadInput(token, "heartbeat"))
            if (state.active && !closed) cancelHeartbeat = schedule(1000, ::heartbeat)
        }
    }
    private val observeMac: (MacControlUiState) -> Unit = { mac ->
        val changed = connection != mac.connectionToken
        if (changed) {
            connection = mac.connectionToken; generation += 1; token = UUID.randomUUID().toString().lowercase()
            sentGestureInput = false
            inputFailure = null
            acquiring = false; retiring = false; retryAfterRetire = false; cancelHeartbeat?.invoke(); cancelHeartbeat = null
            gesture++; cancelAcquireRetry?.invoke(); cancelAcquireRetry = null
        }
        if (capabilityFailure != null && mac.trackpadError == null && mac.trackpadSupported == true) inputFailure = null
        capabilityFailure = mac.trackpadError
        val reason = when {
            !mac.connected -> "disconnected"
            !mac.supported || mac.trackpadSupported == false -> "unsupported"
            mac.trackpadError != null -> reason(mac.trackpadError)
            mac.trackpadSupported == null -> "acquiring"
            inputFailure != null -> inputFailure
            else -> null
        }
        state = state.copy(connected = mac.connected, supported = mac.supported && mac.trackpadSupported == true,
            active = !changed && state.active && reason == null, generation = generation,
            reasonKey = reason ?: if (state.active && !changed) null else "acquiring")
        publish()
        if (desired && !closed && !state.active && !acquiring && !retiring && cancelAcquireRetry == null && reason == null) acquire()
    }
    private val stopObserving = observeState(observeMac)
    private val stopObservingName = observeName { name ->
        if (!closed && state.targetName != name) { state = state.copy(targetName = name); publish() }
    }
    override fun observe(listener: (TrackpadPortState) -> Unit): () -> Unit {
        listeners += listener; listener(state); return { listeners -= listener }
    }
    override fun begin() {
        if (closed) return
        desired = true
        if (retiring) { retryAfterRetire = true; return }
        if (state.connected && state.supported && !acquiring && !state.active) acquire()
    }
    private fun acquire() {
        cancelAcquireRetry?.invoke(); cancelAcquireRetry = null
        acquiring = true; inputFailure = null
        sentGestureInput = false
        val expectedToken = token; val expectedConnection = connection
        sendInput(MacTrackpadInput(token, "begin")) reply@{ reply ->
            if (closed || token != expectedToken || connection != expectedConnection) return@reply
            acquiring = false
            val failure = if (reply?.ok == true) null else reason(reply?.error)
            inputFailure = if (reply == null || reply.error == MacControlRemoteError.STALE) null else failure
            state = state.copy(active = failure == null, reasonKey = failure)
            publish()
            cancelHeartbeat?.invoke(); cancelHeartbeat = null
            if (state.active) cancelHeartbeat = schedule(1000, ::heartbeat)
            else if (reply?.error == MacControlRemoteError.LEASE_BUSY) {
                cancelAcquireRetry = schedule(1000) {
                    if (!closed && desired && token == expectedToken && connection == expectedConnection) begin()
                }
            }
        }
    }
    private fun send(input: MacTrackpadInput) {
        if (!state.active || closed) return
        if (input.operation != "heartbeat") sentGestureInput = true
        sendOwned(input)
    }
    private fun sendOwned(input: MacTrackpadInput) {
        val expectedToken = token; val expectedConnection = connection
        val expectedGesture = gesture
        sendInput(input) reply@{ reply ->
            if (closed || token != expectedToken || connection != expectedConnection || gesture != expectedGesture || reply?.ok == true) return@reply
            retireFailedLease(reason(reply?.error))
        }
    }
    private fun retireFailedLease(reason: String) {
        val oldToken = token; val expectedConnection = connection
        token = UUID.randomUUID().toString().lowercase()
        val replacement = token
        acquiring = false; retiring = true; retryAfterRetire = false
        gesture++; cancelAcquireRetry?.invoke(); cancelAcquireRetry = null
        inputFailure = reason
        state = state.copy(active = false, reasonKey = reason)
        cancelHeartbeat?.invoke(); cancelHeartbeat = null; publish()
        sendInput(MacTrackpadInput(oldToken, "end")) {
            if (closed || connection != expectedConnection || token != replacement) return@sendInput
            retiring = false
            if (retryAfterRetire) { retryAfterRetire = false; begin() }
            else if (desired && reason in setOf("expired", "disconnected", "lease_busy")) {
                cancelAcquireRetry = schedule(1000) {
                    if (!closed && desired && connection == expectedConnection && token == replacement) begin()
                }
            }
        }
    }
    override fun move(dx: Double, dy: Double) = send(MacTrackpadInput(token, "move", dx, dy))
    override fun scroll(dx: Double, dy: Double, phase: TrackpadScrollPhase) = send(MacTrackpadInput(token, "scroll", dx, dy, phase = phase.name.lowercase()))
    override fun button(button: TrackpadButton, down: Boolean) = send(MacTrackpadInput(token, "button", button = button.name.lowercase(), down = down))
    override fun click(button: TrackpadButton) = send(MacTrackpadInput(token, "click", button = button.name.lowercase()))
    override fun cancelGesture() {
        if (!closed && state.active && sentGestureInput) {
            gesture++
            sentGestureInput = false
            sendOwned(MacTrackpadInput(token, "cancel"))
        }
    }
    override fun close() {
        if (closed) return
        closed = true; desired = false; gesture++
        if (state.active || acquiring) sendInput(MacTrackpadInput(token, "end")) {}
        cancelHeartbeat?.invoke(); cancelHeartbeat = null
        cancelAcquireRetry?.invoke(); cancelAcquireRetry = null; stopObserving(); stopObservingName()
        state = state.copy(active = false, reasonKey = "disconnected"); publish(); listeners.clear()
    }
    private fun publish() { listeners.toList().forEach { it(state) } }
    private fun reason(error: MacControlRemoteError?) = when (error) {
        MacControlRemoteError.PERMISSION_DENIED -> "permission_denied"
        MacControlRemoteError.UNSUPPORTED -> "unsupported"
        MacControlRemoteError.LEASE_BUSY -> "lease_busy"
        MacControlRemoteError.SECURE_INPUT -> "secure_input"
        MacControlRemoteError.LOCKED -> "locked"
        MacControlRemoteError.STALE -> "expired"
        else -> "disconnected"
    }
}

private fun observeProductMacName(listener: (String) -> Unit): () -> Unit {
    val handler = android.os.Handler(android.os.Looper.getMainLooper())
    var previous = ProductRuntime.macName.ifBlank { "Mac" }
    listener(previous)
    val changed: () -> Unit = {
        handler.post {
            val name = ProductRuntime.macName.ifBlank { "Mac" }
            if (name != previous) { previous = name; listener(name) }
        }
        Unit
    }
    ProductSignals.addLocalListener(changed)
    return { ProductSignals.removeLocalListener(changed) }
}
