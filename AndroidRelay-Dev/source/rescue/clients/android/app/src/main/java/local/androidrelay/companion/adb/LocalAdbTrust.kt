package local.androidrelay.companion.adb

internal object LocalAdbTrust {
    private val alert = Regex("ALERT_(CERTIFICATE_UNKNOWN|BAD_CERTIFICATE|UNKNOWN_CA|ACCESS_DENIED|CERTIFICATE_REQUIRED)")

    fun refusal(error: Throwable): String? = generateSequence(error) { it.cause }.take(8)
        .filterIsInstance<javax.net.ssl.SSLException>()
        .firstNotNullOfOrNull { failure -> failure.message?.let(alert::find)?.groupValues?.get(1) }

    fun shown(refused: Boolean, error: String): String =
        if (refused && error != "pairing") AdbSetupGuide.UNTRUSTED_FAILURE else error
}

internal class LocalAdbRefusedPort(private val changed: () -> Unit = {}) {
    @Volatile private var port = 0
    fun refused(endpoint: PhoneAdbEndpoint) { if (!endpoint.tcp) set(endpoint.port) }
    fun relocated(found: Int) { if (found in 1..65535) set(found) }
    fun forget() = set(0)
    fun reported(wireless: Boolean) = if (wireless) port else 0
    private fun set(value: Int) {
        val next = if (value in 1..65535) value else 0
        if (port != next) { port = next; changed() }
    }
}
