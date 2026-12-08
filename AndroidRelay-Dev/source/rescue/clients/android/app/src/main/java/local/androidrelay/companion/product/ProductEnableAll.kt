package local.androidrelay.companion.product

internal object ProductEnableAll {
    val features: List<String> get() = ProductSettings.FEATURES

    fun run(settings: ProductSettings, requestAccess: (String?) -> Unit) = run(
        settings::enabled, { settings.set(it, true) },
        local.androidrelay.companion.maccontrol.MacControlClient::enableAllFeatures, requestAccess)

    internal fun run(enabled: (String) -> Boolean, enable: (String) -> Unit,
                     enableMac: () -> Unit, requestAccess: (String?) -> Unit) {
        features.forEach { if (!enabled(it)) enable(it) }
        enableMac()
        requestAccess(null)
    }

    fun progress(position: Int, total: Int): String = if (total <= 1) "" else "$position/$total"
}
