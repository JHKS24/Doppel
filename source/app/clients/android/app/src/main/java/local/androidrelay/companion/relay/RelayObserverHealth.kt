package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2Domain

enum class RelayObserverStatus { REGISTERED, PERMISSION, UNAVAILABLE, STOPPED }
data class RelayObserverRegistration(val domain: V2Domain, val status: RelayObserverStatus,
    val failures: Int = 0, val retryAtElapsedMs: Long? = null)

internal class RelayObserverRegistrations(private val now: () -> Long,
    private val changed: (Map<String, RelayObserverRegistration>) -> Unit) {
    class Source(val domain: V2Domain, val allowed: Boolean?, val register: () -> (() -> Unit))
    private class Entry(var state: RelayObserverRegistration, var close: (() -> Unit)? = null, var retiring: Boolean = false)
    private val entries = linkedMapOf<String, Entry>()
    private var published = emptyMap<String, RelayObserverRegistration>()
    private var lastImmediateRetry: Long? = null

    fun reconcileNow(sources: Map<String, Source>): Boolean {
        val time = now()
        if (lastImmediateRetry?.let { time - it < 1_000 } == true) return false
        lastImmediateRetry = time
        entries.values.filter { it.retiring || it.close == null }.forEach {
            it.state = it.state.copy(retryAtElapsedMs = null)
        }
        reconcile(sources)
        return true
    }

    fun reconcile(sources: Map<String, Source>) {
        for (key in entries.keys.toList()) if (key !in sources) {
            val entry = entries.getValue(key)
            if (entry.close == null || (entry.state.retryAtElapsedMs ?: 0) <= now() && release(entry)) entries.remove(key)
        }
        for ((key, source) in sources) {
            val entry = entries.getOrPut(key) { Entry(RelayObserverRegistration(source.domain, RelayObserverStatus.STOPPED)) }
            if (entry.retiring && ((entry.state.retryAtElapsedMs ?: 0) > now() || !release(entry))) continue
            if (source.allowed != true) {
                if (!release(entry)) continue
                entry.state = RelayObserverRegistration(source.domain,
                    if (source.allowed == null) RelayObserverStatus.UNAVAILABLE else RelayObserverStatus.PERMISSION)
            } else if (entry.close == null && (entry.state.retryAtElapsedMs ?: 0) <= now()) {
                try {
                    entry.close = source.register()
                    entry.state = RelayObserverRegistration(source.domain, RelayObserverStatus.REGISTERED)
                } catch (error: Exception) {
                    val failures = (entry.state.failures + 1).coerceAtMost(16)
                    val delay = (1_000L shl failures.coerceAtMost(8)).coerceAtMost(300_000)
                    entry.state = RelayObserverRegistration(source.domain,
                        if (error is SecurityException) RelayObserverStatus.PERMISSION else RelayObserverStatus.UNAVAILABLE,
                        failures, now() + delay)
                }
            }
        }
        publish()
    }
    fun retryReady(key: String) {
        entries[key]?.takeIf { it.close == null && !it.retiring }?.let {
            it.state = it.state.copy(retryAtElapsedMs = null)
        }
    }
    fun nextRetry(): Long? = entries.values.mapNotNull { it.state.retryAtElapsedMs }.minOrNull()
    fun invalidate(key: String) {
        entries[key]?.let { entry ->
            if (entry.close != null && release(entry)) {
                entry.state = entry.state.copy(status = RelayObserverStatus.UNAVAILABLE, retryAtElapsedMs = now()) }
        }
    }
    fun close() {
        entries.values.forEach { entry ->
            if (release(entry)) entry.state = entry.state.copy(status = RelayObserverStatus.STOPPED, retryAtElapsedMs = null)
        }
        publish()
        entries.values.removeAll { !it.retiring }
    }
    private fun release(entry: Entry): Boolean = try {
        entry.close?.invoke(); entry.close = null; entry.retiring = false; true
    } catch (_: Exception) {
        entry.retiring = true
        entry.state = entry.state.copy(status = RelayObserverStatus.UNAVAILABLE,
            failures = (entry.state.failures + 1).coerceAtMost(16), retryAtElapsedMs = now() + 5_000)
        false
    }
    private fun publish() {
        val next = entries.mapValues { it.value.state }
        if (next != published) { published = next; changed(next) }
    }
}

object RelayObserverHealth {
    @Volatile var registrations: Map<String, RelayObserverRegistration> = emptyMap()
        private set
    private val generations = mutableMapOf<V2Domain, Long>()
    private var callHistoryGeneration = 0L
    @Synchronized fun generation(domain: V2Domain): Long = generations[domain] ?: 0
    @Synchronized fun providerGeneration(domain: V2Domain): Long =
        if (domain == V2Domain.CALLS) callHistoryGeneration else generation(domain)
    fun providerHealthy(domain: V2Domain): Boolean = if (domain == V2Domain.CALLS)
        registrations["call_log"]?.status == RelayObserverStatus.REGISTERED else healthy(domain)
    @Synchronized fun update(value: Map<String, RelayObserverRegistration>) {
        if (registrations["call_log"]?.status != value["call_log"]?.status) callHistoryGeneration++
        for (domain in V2Domain.values()) {
            val states = value.values.filter { it.domain == domain }
            val nextHealthy = states.isNotEmpty() && states.all { it.status == RelayObserverStatus.REGISTERED }
            val previousSources = registrations.filterValues { it.domain == domain && it.status == RelayObserverStatus.REGISTERED }.keys
            val nextSources = value.filterValues { it.domain == domain && it.status == RelayObserverStatus.REGISTERED }.keys
            if (previousSources != nextSources || healthy(domain) != nextHealthy) generations[domain] = generation(domain) + 1
        }
        val resumedContacts = registrations["contacts"]?.status != RelayObserverStatus.REGISTERED &&
            value["contacts"]?.status == RelayObserverStatus.REGISTERED
        registrations = value.toMap()
        if (resumedContacts) RelayEventObserver.contactsChanged() else local.androidrelay.companion.product.ProductSignals.changed()
    }
    fun healthy(domain: V2Domain): Boolean {
        val states = registrations.values.filter { it.domain == domain }
        return states.isNotEmpty() && states.all { it.status == RelayObserverStatus.REGISTERED }
    }
    fun announcesCalls(): Boolean = announcesCalls(registrations)
    internal fun announcesCalls(values: Map<String, RelayObserverRegistration>): Boolean {
        fun registered(name: String) = values[name]?.status == RelayObserverStatus.REGISTERED
        val lines = values.keys.filter { it.startsWith("sim.") }
        return registered("subscriptions") && registered("subscription_roster") && lines.isNotEmpty() && lines.all(::registered)
    }
}
