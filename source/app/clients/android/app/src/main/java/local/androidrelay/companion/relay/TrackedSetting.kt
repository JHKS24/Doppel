package local.androidrelay.companion.relay
internal class TrackedSetting<T>(private val load: () -> Value<T>) : AutoCloseable {
 data class Value<T>(val value:T, val current: () -> Boolean, val close: () -> Unit = {})
 private var cached: Value<T>? = null
 @Synchronized fun read(): T {
  cached?.let { if(it.current()) return it.value; it.close(); cached=null }
  return load().also { cached=it }.value
 }
 @Synchronized override fun close() { cached?.close?.invoke(); cached=null }
}
