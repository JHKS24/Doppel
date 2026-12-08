package local.androidrelay.companion.relay

internal class EventValue<T : Any> {
    private var previous: T? = null
    @Synchronized fun observe(value: T): Boolean {
        if (previous == value) return false
        previous = value
        return true
    }
}
