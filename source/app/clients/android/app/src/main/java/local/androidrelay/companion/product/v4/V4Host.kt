package local.androidrelay.companion.product.v4

import android.app.Activity
import local.androidrelay.companion.product.HomeAlert
import local.androidrelay.companion.product.ProductComponents
import local.androidrelay.companion.product.ProductConnectionActions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.UiShellCallbacks

internal interface V4Host {
    val activity: Activity
    val settings: ProductSettings
    val ui: ProductComponents
    val callbacks: UiShellCallbacks
    fun frame(): ProductConnectionActions.Frame
    fun face(): V4HomeFace
    fun primaryMac(): String?
    fun alerts(): List<HomeAlert>
    fun run(action: ProductConnectionActions.Action)
    fun go(destination: String)
    fun addMac()
    fun showToday()
    fun askHelper()
    fun say(message: String, action: String? = null, run: (() -> Unit)? = null)
    fun refresh()
}
