package local.androidrelay.companion.relay

import android.os.SystemClock
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.product.CallStateAuthority
import local.androidrelay.companion.product.ProductCalls
import java.util.UUID

object RelayObservations {
    val publisher = V2ObservationPublisher()
    val calls = RelayCallObservations(publisher, System::currentTimeMillis, SystemClock::elapsedRealtime)
    fun begin(domain: V2Domain): V2Observation = publisher.observe(domain, System.currentTimeMillis(),
        SystemClock.elapsedRealtime(), if (domain == V2Domain.CALLS) calls.generation.toString() else null)
    fun snapshot(observation: V2Observation, payload: Map<String, Any?>, cached: Boolean = false): V2Snapshot =
        V2Snapshot(observation = publisher.delivery(observation, SystemClock.elapsedRealtime(), cached), payload = payload)
}

class RelayCallObservations(private val publisher: V2ObservationPublisher,
    private val wallMs: () -> Long, private val elapsedMs: () -> Long) {
    internal val authority = CallStateAuthority(publisher.sourceEpoch)
    data class Call(val subscriptionID: Int, val state: Int, val number: String?)
    private val subscriptions = linkedMapOf<Int, Call>()
    val generation: Long get() = authority.snapshot().generation
    @Volatile var latest: V2Event? = null
        private set

    fun observe(subscriptionID: Int, state: Int, number: String?, control: Boolean, dial: Boolean): V2Event = synchronized(authority) {
        val next = Call(subscriptionID, state, number?.takeIf { state == 1 && it.isNotBlank() }?.take(300))
        val previous = liveSubscriptions()
        subscriptions[subscriptionID] = next
        capture(subscriptionID, control, dial, previous != liveSubscriptions())
    }
    fun retain(ids: Set<Int>?, control: Boolean, dial: Boolean): V2Event? = synchronized(authority) {
        if (ids == null || (ids.isNotEmpty() && subscriptions.keys.none { it in ids })) {
            subscriptions.clear()
            if (latest?.payload?.get("state") == "unavailable") return null
            val observed = authority.observe(CallStateAuthority.State.UNAVAILABLE, null, elapsedMs())
            return publish(observed, null, null, false, false)
        }
        if (subscriptions.keys.all { it in ids } &&
            latest?.payload?.get("controlReady") == (control && authority.controlIsUnambiguous()) &&
            latest?.payload?.get("dialReady") == dial) return null
        val previous = liveSubscriptions()
        subscriptions.keys.retainAll(ids)
        capture(null, control, dial, previous != liveSubscriptions())
    }
    fun payload(): Map<String, Any?>? = latest?.payload
    fun number(subscriptionID: Int, state: Int): String? = synchronized(authority) { subscriptions[subscriptionID]?.takeIf { it.state == state }?.number }
    fun read(expectedGeneration: Long, states: Map<Int, Int>, control: Boolean, dial: Boolean): V2Event = synchronized(authority) {
        check(generation == expectedGeneration) { "stale_call" }
        val previous = liveSubscriptions()
        val next = states.mapValues { (id, state) -> Call(id, state, number(id, state)) }
        subscriptions.clear(); subscriptions.putAll(next)
        capture(null, control, dial, previous != liveSubscriptions())
    }
    fun readAggregate(expectedGeneration: Long, state: Int, control: Boolean, dial: Boolean): V2Event = synchronized(authority) {
        check(generation == expectedGeneration) { "stale_call" }
        if (state == 0) subscriptions.clear()
        val observed = authority.observe(ProductCalls.aggregate(state), null, elapsedMs(), identityCallback = false)
        val subscription = if (state == 1 && observed.generation == expectedGeneration)
            latest?.payload?.get("subscriptionID") as? Int else null
        publish(observed, subscription, null, control, dial, aggregateOnly = true)
    }
    private fun liveSubscriptions() = subscriptions.values.filter { it.state != 0 }.map { it.subscriptionID }.toSet()
    private fun capture(changedSubscription: Int?, control: Boolean, dial: Boolean, identityChanged: Boolean): V2Event {
        val ringing = subscriptions.values.filter { it.state == 1 }
        val active = subscriptions.values.filter { it.state == 2 }
        val sole = ringing.singleOrNull()
        val state = if (ringing.isNotEmpty()) CallStateAuthority.State.RINGING else if (active.isNotEmpty()) CallStateAuthority.State.OFFHOOK else CallStateAuthority.State.IDLE
        val observed = authority.observe(state, sole?.number, elapsedMs(), identityChanged = identityChanged,
            multipleCalls = ringing.size + active.size > 1)
        return publish(observed, sole?.subscriptionID ?: active.singleOrNull()?.subscriptionID, changedSubscription, control, dial)
    }
    private fun publish(observed: CallStateAuthority.Observation, subscription: Int?, changedSubscription: Int?,
                        control: Boolean, dial: Boolean, aggregateOnly: Boolean = false): V2Event {
        val fields = linkedMapOf<String, Any?>("generation" to observed.generation.toString(),
            "disposition" to observed.disposition.wire, "waiting" to observed.waiting, "identityKnown" to (observed.incoming != null))
        subscription?.takeIf { it >= 0 }?.let { fields["subscriptionID"] = it }
        val payload = linkedMapOf<String, Any?>("state" to when (observed.state) {
                CallStateAuthority.State.RINGING -> "ringing"; CallStateAuthority.State.OFFHOOK -> "active"
                CallStateAuthority.State.IDLE -> "idle"; else -> "unavailable"
            }, "incomingNumber" to observed.incoming?.takeIf { observed.state == CallStateAuthority.State.RINGING },
            "sourceEpoch" to authority.sourceEpoch, "fieldsV2" to fields,
            "subscriptionID" to subscription, "changedSubscriptionID" to changedSubscription,
            "identityKnown" to (observed.incoming != null), "controlReady" to (control && authority.controlIsUnambiguous()),
            "dialReady" to dial, "subscriptions" to if (aggregateOnly) emptyList() else subscriptions.values.map {
                mapOf("subscriptionID" to it.subscriptionID, "state" to when (it.state) { 1 -> "ringing"; 2 -> "active"; else -> "idle" }) })
        if (aggregateOnly) payload["subscriptionStateAvailability"] = "aggregate_only"
        return V2Event(observation = publisher.observe(V2Domain.CALLS, wallMs(), elapsedMs(), observed.generation.toString()),
            eventID = UUID.randomUUID().toString(), payload = payload).also { latest = it }
    }
}

internal fun V2Event.forCapabilities(capabilities: Collection<String>): V2Event =
    if ("callFieldsV2" in capabilities) this else copy(payload = payload - setOf("fieldsV2", "sourceEpoch"))
