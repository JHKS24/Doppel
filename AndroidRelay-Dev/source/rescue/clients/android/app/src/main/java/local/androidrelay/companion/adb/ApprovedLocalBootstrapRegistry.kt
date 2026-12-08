package local.androidrelay.companion.adb

import java.io.Closeable

internal class ApprovedLocalBootstrapRegistry<T>(private val maximum: Int = 4) {
    class Lease<T>(val helper: T, private val owned: () -> Boolean, private val admitted: () -> Boolean) {
        val identity = Any()
        fun current() = owned() && admitted() && owned()
    }
    private val lock = Any()
    private val entries = linkedMapOf<Any, Lease<T>>()
    fun register(helper: T, admitted: () -> Boolean): Closeable {
        val owner = Any()
        synchronized(lock) {
            check(entries.size < maximum) { "busy" }
            entries[owner] = Lease(helper, { synchronized(lock) { entries.containsKey(owner) } }, admitted)
        }
        return Closeable { synchronized(lock) { entries.remove(owner) } }
    }
    fun current(): Lease<T>? = synchronized(lock) { entries.values.toList() }.asReversed().firstOrNull { it.current() }
}
