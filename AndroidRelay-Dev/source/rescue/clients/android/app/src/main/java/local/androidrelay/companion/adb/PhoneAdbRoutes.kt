package local.androidrelay.companion.adb

internal data class PhoneAdbEndpoint(val port: Int, val tcp: Boolean)

internal object PhoneAdbRoutes {
    fun candidates(tcpPort: Int, tlsPorts: List<Int>, wireless: Boolean, explicitTLS: Int = 0): List<PhoneAdbEndpoint> {
        if (explicitTLS > 0) return listOf(PhoneAdbEndpoint(LocalAdbInput.port(explicitTLS), false))
        val result = mutableListOf<PhoneAdbEndpoint>()
        if (wireless) tlsPorts.filter { it in 1..65535 }.distinct().forEach {
            result.add(PhoneAdbEndpoint(it, false))
        }
        result.add(PhoneAdbEndpoint(LocalAdbInput.port(tcpPort), true))
        return result
    }
}
