package local.androidrelay.companion.relay

internal class GatewayRouteBitrate(private var internet: Boolean) {
    private var pending: Int? = null
    @Synchronized fun changed(next: Boolean, current: Int, ceiling: Int = current): Int {
        val entering = next && !internet
        val returning = !next && internet
        internet = next
        if (entering) pending = minOf(current, 4_500_000)
        else if (returning) pending = ceiling
        return pending?.let { if (next) minOf(current, it) else it } ?: current
    }
    @Synchronized fun applied(value: Int, fromMac: Boolean = false) { if (fromMac || pending == value) pending = null }
}
