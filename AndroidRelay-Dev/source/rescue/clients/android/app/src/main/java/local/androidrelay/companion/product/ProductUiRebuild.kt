package local.androidrelay.companion.product

internal class ProductUiRebuild(private val recreate: () -> Unit) {
    var pending = false
        private set

    fun onChanged(builtAccent: String, currentAccent: String): Boolean {
        if (builtAccent == currentAccent) return false
        pending = true
        recreate()
        return true
    }
}

internal object ProductStartup {
    @Volatile var serviceStartCalls = 0
        private set

    fun startsServices(rebuildForUiChange: Boolean): Boolean = !rebuildForUiChange

    fun begin(rebuildForUiChange: Boolean, restore: () -> Unit, startNotice: () -> Unit): Runnable {
        if (startsServices(rebuildForUiChange)) { serviceStartCalls++; restore() }
        return Runnable { if (startsServices(rebuildForUiChange)) { serviceStartCalls++; startNotice() } }
    }
}
