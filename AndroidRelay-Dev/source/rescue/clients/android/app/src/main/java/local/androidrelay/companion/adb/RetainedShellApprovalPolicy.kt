package local.androidrelay.companion.adb

import local.androidrelay.companion.relay.RelayConfiguration
import local.androidrelay.companion.relay.RelayPairingProfile
import java.security.MessageDigest

internal object RetainedShellApprovalPolicy {
    private fun digest(value: String) = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    fun legacyIdentity(configuration: RelayConfiguration) = configuration.legacyShellIdentity
    fun identity(configuration: RelayConfiguration) = configuration.shellApprovalIdentity
    fun sameAuthority(expected: RelayConfiguration?, current: RelayConfiguration?) =
        expected != null && current != null && identity(expected) == identity(current)
    fun approved(configuration: RelayConfiguration, profiles: List<RelayPairingProfile>, approvals: Set<String>, legacy: String?): Boolean =
        profiles.any { it.enabled && identity(it.configuration) == identity(configuration) } &&
            (identity(configuration) in approvals || configuration.previousShellIdentity in approvals || legacyIdentity(configuration) == legacy)
    fun migrated(profiles: List<RelayPairingProfile>, approvals: Set<String>, legacy: String?): Set<String> =
        approvals + profiles.filter { it.configuration.previousShellIdentity in approvals || legacyIdentity(it.configuration) == legacy }
            .map { identity(it.configuration) }
    fun retained(profiles: List<RelayPairingProfile>, approvals: Set<String>) =
        migrated(profiles, approvals, null).intersect(profiles.map { identity(it.configuration) }.toSet())
    fun retainedLegacy(profiles: List<RelayPairingProfile>, legacy: String?) =
        legacy?.takeIf { value -> profiles.any { legacyIdentity(it.configuration) == value } }
    fun brokerPrincipal(packageName: String) = digest(packageName + "\u0000app-owned-shell-v1")
}

internal class RetainedShellApprovalCache {
    private val generation = java.util.concurrent.atomic.AtomicLong()
    @Volatile private var cached: Pair<Long, Set<String>>? = null
    fun invalidate() { generation.incrementAndGet() }
    fun allows(configuration: RelayConfiguration, load: () -> Set<String>): Boolean {
        val identity = RetainedShellApprovalPolicy.identity(configuration)
        cached?.takeIf { it.first == generation.get() }?.let { return identity in it.second }
        val epoch = generation.get()
        val authorities = load().toSet()
        if (generation.get() != epoch) return false
        cached = epoch to authorities
        return generation.get() == epoch && identity in authorities
    }
}
