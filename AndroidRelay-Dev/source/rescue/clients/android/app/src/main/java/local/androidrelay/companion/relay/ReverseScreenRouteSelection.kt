package local.androidrelay.companion.relay

internal object ReverseScreenRouteSelection {
    fun <T> select(routes: List<T>, live: (T) -> Boolean, primary: (T) -> Boolean): T? = routes.lastOrNull { live(it) && primary(it) }
}
