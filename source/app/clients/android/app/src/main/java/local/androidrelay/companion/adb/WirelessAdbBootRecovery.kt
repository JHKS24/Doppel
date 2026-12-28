package local.androidrelay.companion.adb

import java.util.concurrent.Executor
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicInteger

internal class WirelessAdbBootProcess {
    private var observed = false
    fun load(saved: WirelessAdbBootRecovery.State, env: WirelessAdbBootRecovery.Environment,
             persist: (WirelessAdbBootRecovery.State) -> Boolean): WirelessAdbBootRecovery.State {
        if (observed) return saved
        val state = WirelessAdbBootRecovery.observe(saved, env, processStarted = true)
        check(persist(state)) { "unavailable" }
        if (env.boot >= 0) observed = true
        return state
    }
}

internal class WirelessAdbBootEvents {
    private val losses = AtomicLong()
    private val handled = AtomicLong()
    private val offBoot = AtomicInteger(-1)
    data class Sample(val environment: WirelessAdbBootRecovery.Environment, val wifiLost: Boolean, val wirelessOff: Boolean)

    fun wirelessOff(boot: Int) { if (boot >= 0) offBoot.set(boot) }
    fun wirelessOffObserved(boot: Int) = boot >= 0 && offBoot.get() == boot

    fun wifiLost(worker: Executor, observe: () -> Unit) {
        val ticket = losses.incrementAndGet()
        worker.execute {
            try { observe() } finally { acknowledge(ticket) }
        }
    }

    fun sample(read: () -> WirelessAdbBootRecovery.Environment): Sample {
        val before = losses.get()
        val environment = read()
        val pending = losses.get() > handled.get()
        if (environment.wifi && environment.wireless) acknowledge(before)
        return Sample(environment, pending, wirelessOffObserved(environment.boot))
    }

    private fun acknowledge(ticket: Long) { handled.updateAndGet { maxOf(it, ticket) } }
}

internal object WirelessAdbBootRecovery {
    data class State(val boot: Int = -1, val armed: Boolean = false, val pending: Boolean = false,
                     val wifiInterrupted: Boolean = false, val blockedThisBoot: Boolean = false)
    data class Environment(
        val boot: Int,
        val paired: Boolean,
        val approved: Boolean,
        val connectionEnabled: Boolean,
        val connected: Boolean,
        val featureEnabled: Boolean,
        val canWriteSettings: Boolean,
        val developerEnabled: Boolean,
        val unlocked: Boolean,
        val wifi: Boolean,
        val wifiAddressReady: Boolean,
        val wireless: Boolean,
        val automaticRestoreConsented: Boolean = false,
    ) {
        val authorized get() = paired && approved && connectionEnabled && canWriteSettings
        val onlyDisconnected get() = !connectionEnabled && copy(connectionEnabled = true).authorized && developerEnabled
        val canRestore get() = authorized && connected && developerEnabled && unlocked && wifi && wifiAddressReady && boot >= 0
    }
    data class Decision(val state: State, val enableWireless: Boolean = false)

    fun observe(saved: State, env: Environment, wifiLost: Boolean = false, wirelessOff: Boolean = false,
                processStarted: Boolean = false): State {
        if (env.boot < 0) return saved.copy(pending = false)
        if (env.onlyDisconnected && saved.boot != env.boot && !env.wireless) return State(saved.boot)
        if (!env.authorized || !env.developerEnabled)
            return State(boot = env.boot, blockedThisBoot = saved.boot == env.boot && saved.blockedThisBoot)
        val state = when {
            saved.boot < 0 -> State(env.boot, armed = env.wireless)
            saved.boot != env.boot -> State(env.boot, saved.armed,
                pending = env.automaticRestoreConsented && !env.wireless)
            else -> saved
        }.let { it.copy(pending = it.pending && env.automaticRestoreConsented, wifiInterrupted = it.armed &&
            (!env.wifi || (it.wifiInterrupted || wifiLost) && !env.wireless)) }
        if (wirelessOff) return state.copy(pending = false, blockedThisBoot = true)
        if (saved.boot != env.boot) return state
        if (env.wireless) return state.copy(armed = true, pending = false)
        if (!env.wireless && !state.pending) return state.copy(
            armed = state.armed && (!env.wifi || state.wifiInterrupted), blockedThisBoot = true)
        return state
    }

    fun settingChanged(saved: State, env: Environment, wifiLost: Boolean = false, wirelessOff: Boolean = false): State {
        val state = observe(saved, env, wifiLost, wirelessOff)
        if (!env.authorized || !env.developerEnabled || env.boot < 0) return state
        if (env.wireless) return state.copy(armed = true, pending = false, wifiInterrupted = !env.wifi)
        if (env.automaticRestoreConsented && saved.boot == env.boot)
            return state.copy(pending = false, blockedThisBoot = true)
        return if (env.wifi && !state.pending && !state.wifiInterrupted) state.copy(armed = false) else state
    }

    fun prepare(saved: State, env: Environment, explicit: Boolean, wifiLost: Boolean = false, wirelessOff: Boolean = false): Decision {
        val state = observe(saved, env, wifiLost, wirelessOff)
        if (!env.canRestore)
            return Decision(state)
        if (!explicit && (!env.automaticRestoreConsented || !state.pending || state.blockedThisBoot)) return Decision(state)
        return Decision(state.copy(armed = true, pending = false, wifiInterrupted = false,
            blockedThisBoot = !explicit), enableWireless = !env.wireless)
    }

    fun restore(saved: State, env: Environment, explicit: Boolean,
                persist: (State) -> Boolean, wifiLost: Boolean = false, wirelessOff: Boolean = false, enable: () -> Unit) {
        val decision = prepare(saved, env, explicit, wifiLost, wirelessOff)
        if (persist(decision.state) && decision.enableWireless) enable()
    }
}
