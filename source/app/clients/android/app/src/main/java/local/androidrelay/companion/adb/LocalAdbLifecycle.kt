package local.androidrelay.companion.adb

import java.util.concurrent.Executor

internal class LocalAdbReadiness(private val changed: () -> Unit = {}) {
    @Volatile private var tcp = false
    @Volatile private var tlsPort = 0
    fun ready(wireless: Boolean) = tcp || wirelessPort(wireless) != 0
    fun wirelessPort(wireless: Boolean) = if (wireless) tlsPort else 0
    private fun set(endpoint: PhoneAdbEndpoint, ready: Boolean) {
        if (endpoint.tcp) {
            val previous = tcp
            tcp = ready
            if (previous != ready) changed()
        } else {
            val previous = tlsPort
            tlsPort = if (ready) endpoint.port else 0
            if (previous != tlsPort) changed()
        }
    }
    fun authenticate(endpoint: PhoneAdbEndpoint, action: () -> Unit) {
        try { action(); set(endpoint, true) }
        catch (error: Exception) { set(endpoint, false); throw error }
    }
    fun wirelessChanged() {
        if (tlsPort != 0) { tlsPort = 0; changed() }
    }
    fun clear() {
        if (tcp || tlsPort != 0) { tcp = false; tlsPort = 0; changed() }
    }
    fun networkAvailable(wireless: Boolean, recover: () -> Unit) {
        if (wireless) { wirelessChanged(); recover() }
    }
}

internal data class LocalAdbSituation(
    val wireless: Boolean, val wifi: Boolean, val adbReady: Boolean, val configured: Boolean,
    val trustRefused: Boolean, val screenAllowed: Boolean, val brokerAlive: Boolean, val clipboardMissing: Boolean,
) {
    val canSearch get() = wireless && wifi
    val screenWaits get() = screenAllowed && !brokerAlive && configured && canSearch && !trustRefused
    fun retries(success: Boolean) = screenWaits || (!success || clipboardMissing) &&
        (clipboardMissing || !configured || canSearch && !adbReady && !trustRefused)
}

internal class LocalAdbRecovery(
    private val approved: () -> Boolean,
    private val broker: () -> Boolean,
    private val helper: () -> Boolean,
    private val prepare: () -> Unit,
    private val clipboard: () -> Boolean,
    private val adb: () -> Unit,
    private val requireBroker: () -> Boolean = { false },
    private val refreshAdb: () -> Boolean = { false },
) {
    fun hasRetainedRoute() = approved() && (broker() || helper())
    fun needsRecovery(explicit: Boolean, clipboardReady: Boolean): Boolean =
        explicit || !clipboardReady || refreshAdb() || (requireBroker() && (!approved() || !broker()))
    fun schedule(worker: Executor, prepareWireless: () -> Unit, withinOperation: (() -> Unit) -> Unit) {
        worker.execute { withinOperation { run(prepareWireless) } }
    }
    fun run(prepareWireless: () -> Unit) {
        if (approved()) {
            if (broker()) {
                val refused = refreshed()
                recoverRetained()
                refused?.let { throw it }
                return
            }
            if (helper()) {
                val refused = refreshed()
                prepare()
                recoverRetained()
                refused?.let { throw it }
                return
            }
        }
        prepareWireless()
        adb()
        if (requireBroker()) {
            check(approved()) { "permission" }
            prepare()
            check(approved()) { "permission" }
            check(broker()) { "unavailable" }
        }
    }
    private fun refreshed(): Exception? {
        if (!refreshAdb()) return null
        return try { adb(); null } catch (error: Exception) {
            if (error.message == "operation_cancelled") throw error
            error
        }
    }
    private fun recoverRetained() {
        check(approved()) { "permission" }
        check(broker()) { "unavailable" }
        val clipboardReady = clipboard()
        check(approved()) { "permission" }
        check(broker()) { "unavailable" }
        if (!clipboardReady) throw LocalAdbClipboardUnavailable()
    }
}

internal class LocalAdbClipboardUnavailable(cause: Exception? = null) : IllegalStateException("clipboard", cause)

internal fun completeLocalAdbPairing(authorize: () -> Unit, checkpoint: () -> Unit, prepare: () -> Unit) {
    authorize()
    checkpoint()
    prepare()
}

internal class LocalAdbRecoverySignals {
    private var pending: Long? = null
    private var explicit: Pair<Long, () -> Unit>? = null
    fun defer(generation: Long) { pending = generation }
    fun deferExplicit(generation: Long, action: () -> Unit) { explicit = generation to action }
    fun cancel(generation: Long) {
        if (pending?.let { it < generation } == true) pending = null
        if (explicit?.first?.let { it < generation } == true) explicit = null
    }
    fun complete(ticket: Long, current: () -> Long, busy: () -> Boolean,
                 done: () -> Unit, recover: () -> Unit) {
        if (ticket == current()) done()
        val requested = explicit
        if (requested != null) {
            if (requested.first != current()) explicit = null
            else if (!busy()) {
                explicit = null; pending = null
                requested.second()
                return
            }
        }
        if (pending != current()) {
            pending = null
            return
        }
        if (!busy()) {
            pending = null
            recover()
        }
    }
}
