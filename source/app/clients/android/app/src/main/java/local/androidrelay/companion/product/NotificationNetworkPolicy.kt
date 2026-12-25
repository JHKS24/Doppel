package local.androidrelay.companion.product

internal object NotificationNetworkPolicy {
    fun paused(blockOnCellular: Boolean, cellular: Boolean): Boolean = blockOnCellular && cellular
    fun blocks(action: String, paused: Boolean, cost: ContentReadCost, automatic: Boolean): Boolean =
        isNotificationRequest(action) && paused && automatic && cost != ContentReadCost.LOCAL
    fun announces(paused: Boolean, nearbyMac: () -> Boolean): Boolean = !paused || nearbyMac()
    fun isNotificationRequest(action: String): Boolean = action in setOf(
        "notifications", "notificationDetail", "notificationAction", "notification", "notificationClearAll")
}
