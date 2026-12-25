package local.androidrelay.companion.relay

internal object ExactSessionRetirement {
    fun schedule(transports: List<() -> Unit>, resources: List<() -> Unit>) {
        transports.forEach { close ->
            Thread({
                runCatching(close)
            }, "exact-session-transport").apply { isDaemon = true; start() }
        }
        resources.forEach { cleanup ->
            Thread({
                RelaySocketCleanup.execute(cleanup)
            }, "exact-session-retirement").apply { isDaemon = true; start() }
        }
    }
}
