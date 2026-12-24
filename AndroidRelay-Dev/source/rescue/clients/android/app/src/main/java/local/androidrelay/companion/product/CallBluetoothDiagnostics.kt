package local.androidrelay.companion.product

import local.androidrelay.companion.protocolv2.*

internal object CallBluetoothDiagnostics {
    private val events = linkedMapOf<Pair<V2DiagnosticEvent, Long>, V2Diagnostic>()
    private val transitions = ArrayDeque<V2BluetoothTransition>()
    private val startedAt = System.nanoTime()
    private var previous: V2BluetoothTransition? = null
    @Synchronized fun record(event: V2DiagnosticEvent, nativeCode: Int = 0) {
        val code = nativeCode.toLong()
        val key = event to code
        val previous = events[key]
        if (previous == null && events.size >= 117) {
            val overflow = V2DiagnosticEvent.COUNTER to 0L
            events[overflow] = V2Diagnostic(category = V2DiagnosticCategory.BLUETOOTH, event = overflow.first,
                code = 0, count = ((events[overflow]?.count ?: 0) + 1).coerceAtMost(2_147_483_647),
                lane = -1, byteCount = 0, lastFailureAgeSeconds = 0)
            return
        }
        events[key] = V2Diagnostic(category = V2DiagnosticCategory.BLUETOOTH, event = event, code = code,
            count = ((previous?.count ?: 0) + 1).coerceAtMost(2_147_483_647), lane = -1,
            byteCount = 0, lastFailureAgeSeconds = 0)
    }
    @Synchronized fun profile(snapshot: BluetoothAudioSnapshot, selfAddress: String? = null) {
        val evidence = snapshot.evidence()
        val devices = snapshot.devices(true)
        val own = selfAddress?.let(BluetoothAudioSnapshot::normalize)
        fun count(profile: String) = (evidence[profile]?.devices?.size ?: 0).coerceAtMost(64).toLong()
        val readiness = when {
            evidence.values.any { it.readiness == BluetoothAudioSnapshot.Readiness.PERMISSION } -> V2BluetoothReadiness.PERMISSION
            evidence.values.any { it.readiness == BluetoothAudioSnapshot.Readiness.UNAVAILABLE } -> V2BluetoothReadiness.UNAVAILABLE
            evidence.values.any { it.readiness == BluetoothAudioSnapshot.Readiness.PENDING } -> V2BluetoothReadiness.PENDING
            else -> V2BluetoothReadiness.READY
        }
        val signature = V2BluetoothTransition(phase = V2BluetoothPhase.PROFILE, reason = V2BluetoothReason.NONE,
            elapsedMs = 0, callAgeMs = -1, profileAgeMs = 0, readiness = readiness,
            hfpCount = count("hfp"), a2dpCount = count("a2dp"), leCount = count("le_audio"),
            selfPresent = own != null && devices.any { it.address == own },
            externalPresent = devices.any { it.address != own }, sharedPresent = false,
            hfpConnected = count("hfp") > 0, scoConnected = devices.any { it.audioConnected },
            owner = V2BluetoothOwner.PHONE, attempts = 0, nativeCode = 0)
        if (signature == previous) return
        previous = signature
        transitions.addLast(signature.copy(elapsedMs = ((System.nanoTime() - startedAt) / 1_000_000).coerceIn(0, 604_800_000),
            profileAgeMs = evidence.values.maxOfOrNull(snapshot::age) ?: -1))
        while (transitions.size > 96) transitions.removeFirst()
    }
    @Synchronized fun snapshot() = V2DiagnosticExport(version = 2, events = events.values.toList(), bluetooth = transitions.toList())
}
