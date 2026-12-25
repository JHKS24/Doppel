package local.androidrelay.companion.product

import local.androidrelay.companion.UiText

data class MacBatteryState(val percent: Int?, val charging: Boolean, val externalPower: Boolean) {
    fun chip(): String? = when {
        percent == null -> null
        charging -> UiText.format("{0}%, 충전 중", percent)
        externalPower -> UiText.format("{0}%, 전원 연결", percent)
        else -> "$percent%"
    }

    fun description(): String? = when {
        percent == null -> null
        charging -> UiText.format("Mac 배터리 {0}%, 충전 중", percent)
        externalPower -> UiText.format("Mac 배터리 {0}%, 전원 연결", percent)
        else -> UiText.format("Mac 배터리 {0}%", percent)
    }

    companion object {
        val KEYS = listOf("macBatteryStatus", "macBatteryPercent", "macIsCharging", "macOnExternalPower")

        fun parse(parameters: Map<String, String>): MacBatteryState? = when (parameters["macBatteryStatus"]) {
            "notPresent" -> MacBatteryState(null, charging = false, externalPower = true)
            "available" -> parameters["macBatteryPercent"]?.toIntOrNull()?.takeIf { it in 0..100 }?.let {
                MacBatteryState(it, parameters["macIsCharging"] == "true", parameters["macOnExternalPower"] == "true")
            }
            else -> null
        }
    }
}
