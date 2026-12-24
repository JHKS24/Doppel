package local.androidrelay.companion.guard

import local.androidrelay.companion.product.ProductScreenGuardStatus

internal object GuardAccessibilityRequest {
    const val EXTRA = "local.androidrelay.companion.guard.extra.OPEN_ACCESSIBILITY"

    fun opens(asked: Boolean, accessibilityEnabled: Int, services: String?): Boolean =
        asked && !ProductScreenGuardStatus.serviceEnabled(accessibilityEnabled, services)
}
