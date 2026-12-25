package local.androidrelay.companion.adb

import local.androidrelay.companion.RelayIdentity

import org.json.JSONObject
import java.io.InputStream
import java.io.OutputStream
import java.security.MessageDigest

internal data class RetainedSelfUpdateProfile(val version: Long, val bytes: Long, val hash: String,
    val successorNonce: String, val principal: String, val grantGeneration: Long, val expires: Long) {
    fun encode() = JSONObject().put("packageName", PACKAGE).put("versionCode", version).put("byteCount", bytes)
        .put("sha256", hash).put("successorNonce", successorNonce).put("principal", principal)
        .put("grantGeneration", grantGeneration).put("expiresElapsedMs", expires).toString().toByteArray()
    companion object {
        const val PACKAGE = RelayIdentity.packageName
        const val MAX_BYTES = 256L * 1024 * 1024
        const val BUDGET_MS = 120_000L
        fun decode(bytes: ByteArray, now: Long): RetainedSelfUpdateProfile {
            require(bytes.size in 1..2048) { "size" }
            val value = JSONObject(String(bytes, Charsets.UTF_8))
            require(value.keys().asSequence().toSet() == setOf("packageName", "versionCode", "byteCount", "sha256",
                "successorNonce", "principal", "grantGeneration", "expiresElapsedMs")) { "invalid" }
            require(value.getString("packageName") == PACKAGE) { "permission" }
            fun number(key: String): Long {
                val n = value.get(key); require(n is Long || n is Int) { "invalid" }; return (n as Number).toLong()
            }
            val profile = RetainedSelfUpdateProfile(number("versionCode"), number("byteCount"), value.getString("sha256"),
                value.getString("successorNonce"), value.getString("principal"), number("grantGeneration"), number("expiresElapsedMs"))
            require(profile.version in 1..Int.MAX_VALUE.toLong() && profile.bytes in 1..MAX_BYTES && profile.grantGeneration >= 0) { "invalid" }
            require(profile.hash.matches(Regex("[0-9a-f]{64}")) && profile.principal.matches(Regex("[0-9a-f]{64}"))) { "invalid" }
            RetainedShellProtocol.nonce(profile.successorNonce)
            require(profile.expires > now && profile.expires - now <= BUDGET_MS) { "expired" }
            return profile
        }
    }
}
internal data class RetainedPackageIdentity(val packageName: String, val uid: Int, val version: Long,
    val apk: String, val signers: Set<String>)
internal object RetainedSelfUpdateContract {
    fun verifyReplacement(installed: RetainedPackageIdentity, proposed: RetainedPackageIdentity,
        ownerUid: Int, sourceAPK: String, profile: RetainedSelfUpdateProfile) {
        require(installed.packageName == RetainedSelfUpdateProfile.PACKAGE && proposed.packageName == installed.packageName &&
            installed.uid == ownerUid && installed.apk == sourceAPK) { "permission" }
        require(installed.signers.isNotEmpty() && installed.signers == proposed.signers) { "authentication" }
        require(proposed.version == profile.version && proposed.version > installed.version) { "invalid" }
    }
    fun verifySuccessor(installed: RetainedPackageIdentity, ownerUid: Int, signers: Set<String>, profile: RetainedSelfUpdateProfile) {
        require(installed.packageName == RetainedSelfUpdateProfile.PACKAGE && installed.uid == ownerUid &&
            installed.version == profile.version && installed.signers == signers) { "authentication" }
        RetainedShellProtocol.apk(installed.apk)
    }
    fun copy(input: InputStream, output: OutputStream, profile: RetainedSelfUpdateProfile, live: () -> Boolean): String {
        val digest = MessageDigest.getInstance("SHA-256");val buffer = ByteArray(32768);var remaining = profile.bytes
        while (remaining > 0) {
            check(live()) { "expired" }
            val n = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
            require(n > 0) { "corrupt" };digest.update(buffer, 0, n);output.write(buffer, 0, n);remaining -= n
        }
        check(live()) { "expired" };require(input.read() == -1) { "size" }
        val hash = digest.digest().joinToString("") { "%02x".format(it) }
        require(hash == profile.hash) { "corrupt" };return hash
    }
}

internal class RetainedSuccessorPermit(private val now: () -> Long) {
    private var profile: RetainedSelfUpdateProfile? = null
    private var consumed = false
    private var revoked = false
    private var successorUntil = Long.MAX_VALUE
    @Synchronized fun arm(value: RetainedSelfUpdateProfile) {
        check(profile == null && !revoked && !consumed && value.expires > now()) { "closed" };profile = value
    }
    @Synchronized fun ownerDied(): Boolean {
        val value = profile ?: return false
        if (revoked || consumed || now() >= value.expires) return false
        successorUntil = minOf(successorUntil, value.expires, now() + 30_000)
        return now() < successorUntil
    }
    @Synchronized fun live(): Boolean = !revoked && !consumed && profile?.let { now() < minOf(it.expires, successorUntil) } == true
    @Synchronized fun expires(): Long = minOf(profile?.expires ?: 0, successorUntil)
    @Synchronized fun consumeSuccessor(): RetainedSelfUpdateProfile {
        check(live()) { "expired" };consumed = true;return checkNotNull(profile)
    }
    @Synchronized fun revoke() { revoked = true }
}

internal object RetainedHandoffScope {
    fun valid(savedBoot: Int, boot: Int, savedGrant: Long, grant: Long): Boolean =
        savedBoot >= 0 && savedBoot == boot && savedGrant >= 0 && savedGrant == grant
}
