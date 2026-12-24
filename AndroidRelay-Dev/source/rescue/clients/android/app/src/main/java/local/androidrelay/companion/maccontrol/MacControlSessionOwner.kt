package local.androidrelay.companion.maccontrol

internal class MacControlSessionOwner {
    var authority: Any? = null
    fun accepts(retired: Any?): Boolean = retired == null || authority === retired
}
