package local.androidrelay.companion.relay

internal class InstalledApkDigest {
    private var saved: Pair<String, String>? = null
    @Synchronized fun get(identity: () -> String, hash: () -> String): String {
        val before = identity()
        saved?.takeIf { it.first == before }?.let { return it.second }
        val digest = hash()
        check(identity() == before) { "installation_changed" }
        saved = before to digest
        return digest
    }
}
