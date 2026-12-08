package local.androidrelay.companion.adb

internal class LocalAdbIdentityAccess<T : Any>(private val read: () -> T?, private val create: () -> T) {
    fun load(createIfMissing: Boolean = false): T {
        read()?.let { return it }
        check(createIfMissing) { "local_adb_identity_missing" }
        return create()
    }
    fun forPairing(beforeReplacement: () -> Unit): T {
        val existing = try { read() } catch (_: Exception) { null }
        if (existing != null) return existing
        beforeReplacement()
        return create()
    }
}
