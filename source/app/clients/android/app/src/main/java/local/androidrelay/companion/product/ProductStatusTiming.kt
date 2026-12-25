package local.androidrelay.companion.product

import android.os.SystemClock
import android.util.Log

internal object ProductStatusTiming {
    enum class Action(val wire: String) { STATUS("status"), WATCH("watch") }
    enum class Scope(val wire: String) { DEVICE("device"), API("api") }
    enum class Phase(val wire: String) {
        STARTUP("startup"), NOTIFICATIONS("notifications"), PASSIVE_READ("passiveRead"),
        BATTERY("battery"), DATA_USAGE("dataUsage"), PACKAGE("package"), NETWORK("network"),
        CONFIGURATION("configuration"), LOCAL_ADB("localAdb"), ADB_PAIRED("adbPaired"),
        ADB_READY("adbReady"), MESSAGE_PERMISSIONS("messagePermissions"), BLUETOOTH("bluetooth"),
        CALL_PERMISSIONS("callPermissions"), DND("dnd"), DND_CONTROL("dndControl"),
        FIND_PHONE("findPhone"), CLIPBOARD("clipboard"), API_DISPATCH("apiDispatch"),
        WATCH_WAIT("watchWait"), API_AUGMENT("apiAugment"), API_ENCODE("apiEncode"),
        SCREEN_GUARD("screenGuard")
    }
    private val active = ThreadLocal<ProductStatusTrace?>()
    fun <T> forAction(action: String, block: () -> T): T = when (action) {
        "status" -> trace(Action.STATUS, Scope.API, block = block)
        "watch" -> trace(Action.WATCH, Scope.API, block = block)
        else -> block()
    }
    fun <T> trace(action: Action, scope: Scope,
        clock: () -> Long = SystemClock::elapsedRealtimeNanos,
        emit: (String) -> Unit = { Log.i("RelayStatusTiming", it) }, block: () -> T): T {
        if (active.get() != null) return block()
        val sample = ProductStatusTrace(action, scope, clock, emit)
        active.set(sample)
        try { return block() }
        finally { active.remove(); sample.finish() }
    }
    fun <T> measure(phase: Phase, block: () -> T): T {
        val sample = active.get()
        return if (sample != null) sample.measure(phase, block) else block()
    }
}

internal class ProductStatusTrace(
    private val action: ProductStatusTiming.Action,
    private val scope: ProductStatusTiming.Scope,
    private val clock: () -> Long,
    private val emit: (String) -> Unit,
) {
    private val start = clock()
    private val durations = LongArray(ProductStatusTiming.Phase.entries.size)
    private var failedPhase = 0
    private var finished = false
    fun <T> measure(phase: ProductStatusTiming.Phase, block: () -> T): T {
        val began = clock()
        try { return block() }
        catch (error: Throwable) { if (failedPhase == 0) failedPhase = phase.ordinal + 1; throw error }
        finally { durations[phase.ordinal] = (durations[phase.ordinal] + elapsed(began)).coerceAtMost(MAX_NANOS) }
    }
    fun finish() {
        if (finished) return
        finished = true
        val total = elapsed(start)
        if (total < 250_000_000L) return
        val line = buildString {
            append("action=").append(action.wire).append(" scope=").append(scope.wire)
            append(" totalMs=").append(total / 1_000_000).append(" failedPhase=").append(failedPhase)
            ProductStatusTiming.Phase.entries.forEach { phase ->
                append(' ').append(phase.wire).append("Ms=").append(durations[phase.ordinal] / 1_000_000)
            }
        }
        runCatching { emit(line) }
    }
    private fun elapsed(began: Long) = (clock() - began).coerceIn(0, MAX_NANOS)
    companion object { private const val MAX_NANOS = 60_000_000_000L }
}
