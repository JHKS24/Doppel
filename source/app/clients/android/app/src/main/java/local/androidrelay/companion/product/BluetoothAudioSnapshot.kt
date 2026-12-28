package local.androidrelay.companion.product

import android.bluetooth.BluetoothClass
import java.util.Locale

internal data class BluetoothAudioDevice(
    val address: String, val name: String, val profiles: List<String> = emptyList(),
    val callCapable: Boolean = false, val audioConnected: Boolean = false,
    val majorClass: Int? = null,
) {
    val answerProfiles: List<String> get() = if (majorClass == BluetoothClass.Device.Major.WEARABLE)
        profiles.filterNot { it == "hfp" || it == "le_audio" } else profiles
}

internal class BluetoothAudioSnapshot(
    private val supported: Set<String>,
    private val now: () -> Long = { System.nanoTime() / 1_000_000 },
) {
    enum class Readiness(val wire: String) { READY("ready"), PENDING("pending"), UNAVAILABLE("unavailable"), UNSUPPORTED("unsupported"), PERMISSION("permission") }
    data class Profile(val readiness: Readiness, val observed: Long, val devices: List<BluetoothAudioDevice>)
    private val profiles = mutableMapOf<String, Profile>()
    private val knownCallCapable = mutableSetOf<String>()
    private var mediaOnlySince: Long? = null
    var revision = 0L; private set
    fun update(profile: String, devices: List<BluetoothAudioDevice>?) {
        mark(profile, if (devices == null) Readiness.UNAVAILABLE else Readiness.READY, devices.orEmpty())
    }
    fun mark(profile: String, readiness: Readiness, devices: List<BluetoothAudioDevice> = emptyList()) {
        val normalized = devices.map { it.copy(address = normalize(it.address)) }
        normalized.filter { it.callCapable || profile == "hfp" }.forEach { knownCallCapable.add(it.address) }
        val previous = profiles[profile]
        if (previous?.readiness != readiness || previous.devices != normalized) revision++
        profiles[profile] = Profile(readiness, now(), normalized)
        if (readiness != Readiness.READY) mediaOnlySince = null
    }
    fun evidence(): Map<String, Profile> = supported.associateWith {
        profiles[it] ?: Profile(Readiness.PENDING, now(), emptyList())
    }
    fun age(profile: Profile) = (now() - profile.observed).coerceIn(0, 604_800_000)
    fun available(permission: Boolean) = permission && supported.all {
        profiles[it]?.readiness in listOf(Readiness.READY, Readiness.UNSUPPORTED)
    }
    fun devices(permission: Boolean): List<BluetoothAudioDevice> {
        if (!permission) return emptyList()
        val devices = linkedMapOf<String, BluetoothAudioDevice>()
        for (profile in supported) for (device in profiles[profile]?.takeIf { it.readiness == Readiness.READY }?.devices.orEmpty()) {
            val previous = devices[device.address]
            devices[device.address] = device.copy(
                profiles = (previous?.profiles.orEmpty() + profile).distinct(),
                callCapable = device.address in knownCallCapable,
                audioConnected = device.audioConnected || previous?.audioConnected == true,
                majorClass = if (previous != null && previous.majorClass != device.majorClass) null else device.majorClass,
            )
        }
        return devices.values.sortedBy { it.address }
    }
    fun diagnosis(permission: Boolean, selfAddress: String?): String {
        val evidence = evidence()
        if (!available(permission) || evidence.values.any { it.readiness == Readiness.READY && age(it) > 5_000 }) {
            mediaOnlySince = null; return "unknown"
        }
        val external = devices(true).filter { it.address != selfAddress?.let(::normalize) }
        if (external.any { it.audioConnected && "hfp" in it.profiles }) { mediaOnlySince = null; return "callAudioActive" }
        if (external.any { "le_audio" in it.answerProfiles }) { mediaOnlySince = null; return "leAudioAvailable" }
        if (external.any { "hfp" in it.answerProfiles }) { mediaOnlySince = null; return "callAvailable" }
        if (external.any { it.callCapable && "a2dp" in it.profiles && it.majorClass != BluetoothClass.Device.Major.WEARABLE }) {
            val start = mediaOnlySince ?: now().also { mediaOnlySince = it }
            return if (now() - start >= 4_000) "mediaOnly" else "settling"
        }
        mediaOnlySince = null; return "none"
    }
    companion object {
        fun normalize(address: String) = address.trim().uppercase(Locale.ROOT).replace('-', ':')
    }
}

internal class BluetoothProfileMonitor(
    val snapshot: BluetoothAudioSnapshot,
    private val profiles: Set<String>,
    private val now: () -> Long,
    private val bind: (String, Long) -> Boolean,
    private val read: (String) -> List<BluetoothAudioDevice>?,
    private val changed: () -> Unit,
    private val schedule: (Long?) -> Unit = {},
    private val release: (String) -> Unit = {},
) {
    private val requested = mutableSetOf<String>()
    private val connected = mutableSetOf<String>()
    private val tokens = mutableMapOf<String, Long>()
    private val requestedAt = mutableMapOf<String, Long>()
    private var nextToken = 0L
    private val attempts = mutableMapOf<String, Int>()
    private val retryAt = mutableMapOf<String, Long>()
    var epoch = 0L; private set
    fun invalidate(permission: Boolean) {
        epoch++; requested.clear(); connected.clear(); tokens.clear(); requestedAt.clear(); attempts.clear(); retryAt.clear(); schedule(null)
        profiles.forEach { snapshot.mark(it, if (permission) BluetoothAudioSnapshot.Readiness.PENDING else BluetoothAudioSnapshot.Readiness.PERMISSION) }
        changed()
    }
    fun stop() { invalidate(false); profiles.forEach(release) }
    fun refresh(permission: Boolean, asked: Boolean = false) {
        if (!permission) return
        for (profile in profiles) {
            if (snapshot.evidence()[profile]?.readiness == BluetoothAudioSnapshot.Readiness.UNSUPPORTED) {
                requested.remove(profile); connected.remove(profile); tokens.remove(profile); requestedAt.remove(profile); retryAt.remove(profile)
                continue
            }
            if (profile in requested) {
                if (profile in connected) {
                    val devices = read(profile)
                    if (devices == null) failed(profile) else { snapshot.update(profile, devices); attempts.remove(profile) }
                }
                else if (now() - (requestedAt[profile] ?: now()) >= 5_000) failed(profile)
                continue
            }
            if (!asked && now() < (retryAt[profile] ?: 0)) continue
            requested.add(profile); retryAt.remove(profile)
            attempts[profile] = ((attempts[profile] ?: 0) + 1).coerceAtMost(6)
            snapshot.mark(profile, BluetoothAudioSnapshot.Readiness.PENDING)
            val token = ++nextToken
            tokens[profile] = token; requestedAt[profile] = now()
            if (!bind(profile, token)) failed(profile)
            else if (snapshot.evidence()[profile]?.readiness == BluetoothAudioSnapshot.Readiness.UNSUPPORTED) {
                requested.remove(profile); tokens.remove(profile); requestedAt.remove(profile)
            }
        }
        reschedule()
    }
    fun accepts(profile: String, token: Long) = tokens[profile] == token
    fun connected(profile: String, token: Long) {
        if (!accepts(profile, token)) return
        connected.add(profile)
        requested.add(profile)
        val devices = read(profile)
        if (devices == null) { failed(profile); changed(); return }
        snapshot.update(profile, devices); attempts.remove(profile); retryAt.remove(profile)
        reschedule()
        CallBluetoothDiagnostics.record(local.androidrelay.companion.protocolv2.V2DiagnosticEvent.RECOVERED)
        changed()
    }
    fun disconnected(profile: String, token: Long) {
        if (!accepts(profile, token)) return
        failed(profile); changed()
    }
    private fun failed(profile: String) {
        requested.remove(profile); connected.remove(profile); tokens.remove(profile); requestedAt.remove(profile); release(profile)
        snapshot.mark(profile, BluetoothAudioSnapshot.Readiness.UNAVAILABLE)
        CallBluetoothDiagnostics.record(local.androidrelay.companion.protocolv2.V2DiagnosticEvent.FAILURE, -3)
        val attemptsNow = (attempts[profile] ?: 1).coerceIn(1, 6)
        retryAt[profile] = now() + (2_000L shl (attemptsNow - 1)).coerceAtMost(60_000L)
        reschedule()
    }
    private fun reschedule() {
        val deadlines = retryAt.values + requestedAt.filterKeys { it !in connected }.values.map { it + 5_000 }
        schedule(deadlines.minOfOrNull { (it - now()).coerceAtLeast(1) })
    }
}
