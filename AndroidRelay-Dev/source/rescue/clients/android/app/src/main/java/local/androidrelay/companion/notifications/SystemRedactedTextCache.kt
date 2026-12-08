package local.androidrelay.companion.notifications

internal class SystemRedactedTextCache<C : Any>(private val snapshot: (C) -> C) {
    private var configuration: C? = null
    private var value: String? = null
    fun get(current: C, resolve: () -> String?): String? {
        if (configuration != current) {
            value = resolve()
            configuration = snapshot(current)
        }
        return value
    }
}
