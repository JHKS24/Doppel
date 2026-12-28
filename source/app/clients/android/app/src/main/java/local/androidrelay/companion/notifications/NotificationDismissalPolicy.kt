package local.androidrelay.companion.notifications

object NotificationDismissalPolicy {
    private const val AUTO_CANCEL = 0x00000010
    private const val ONGOING_EVENT = 0x00000002
    private const val FOREGROUND_SERVICE = 0x00000040
    private const val BUBBLE = 0x00001000
    private const val LIFETIME_EXTENDED_BY_DIRECT_REPLY = 0x00010000

    fun canDismiss(sdk: Int, flags: Int): Boolean {
        var protected = ONGOING_EVENT
        if (sdk < 33) protected = protected or FOREGROUND_SERVICE
        if (sdk < 30) protected = protected or BUBBLE
        if (sdk >= 35) protected = protected or LIFETIME_EXTENDED_BY_DIRECT_REPLY
        return flags and protected == 0
    }

    fun shouldCancelAfterOpen(sdk: Int, flags: Int): Boolean =
        flags and AUTO_CANCEL != 0 && canDismiss(sdk, flags)

    fun opens(screen: Boolean, foreground: Boolean, accessibility: () -> Boolean): Boolean =
        !screen || foreground || accessibility()
}
