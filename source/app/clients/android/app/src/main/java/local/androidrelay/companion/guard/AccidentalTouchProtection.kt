package local.androidrelay.companion.guard

import android.os.Build
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo

internal object AccidentalTouchProtection {
    const val CAPABILITY = "accidentalTouchProtectionV1"
    private val titles = setOf("오동작 방지", "Accidental touch protection")
    private val firstScreenClasses = setOf("com.android.keyguard.KeyguardStatusView", "com.android.keyguard.KeyguardClockSwitch")
    private val firstScreenIDs = setOf("com.android.systemui:id/keyguard_status_view", "com.android.systemui:id/keyguard_clock_container")
    private val clockChildIDs = setOf("clock_view", "default_clock_view", "default_clock_view_bold",
        "animatable_clock_view", "animatable_clock_view_large").map { "com.android.systemui:id/$it" }.toSet()
    private val clockClasses = setOf("android.widget.TextClock", "android.widget.TextView", "com.android.keyguard.AnimatableClockView")

    fun matches(packageName: String?, visible: Boolean, password: Boolean, label: CharSequence?): Boolean =
        packageName == "com.android.systemui" && visible && !password && label?.toString() in titles

    fun normalLockControl(packageName: String?, visible: Boolean, password: Boolean, className: CharSequence?, viewID: String? = null): Boolean =
        packageName == "com.android.systemui" && visible &&
            (password || className?.toString() == "com.android.internal.widget.LockPatternView" ||
                className?.toString() in firstScreenClasses || viewID in firstScreenIDs ||
                viewID in clockChildIDs && className?.toString() in clockClasses)

    fun result(protection: Boolean, normalLock: Boolean, complete: Boolean, supportedLocale: Boolean): Boolean? = when {
        protection -> true
        normalLock && complete && supportedLocale -> false
        else -> null
    }

    private const val NOTIFICATION_LIST = "com.android.systemui:id/notification_stack_scroller"

    internal interface Node {
        val packageName: String?
        val visible: Boolean
        val password: Boolean
        val className: CharSequence?
        val viewID: String?
        val label: CharSequence?
        val description: CharSequence?
        val childCount: Int
        fun child(index: Int): Node?
        fun recycle()
    }
    @Suppress("DEPRECATION")
    private class AccessibilityNode(private val value: AccessibilityNodeInfo) : Node {
        override val packageName get() = value.packageName?.toString()
        override val visible get() = value.isVisibleToUser
        override val password get() = value.isPassword
        override val className get() = value.className
        override val viewID get() = value.viewIdResourceName
        override val label get() = value.text
        override val description get() = value.contentDescription
        override val childCount get() = value.childCount
        override fun child(index: Int) = value.getChild(index)?.let(::AccessibilityNode)
        override fun recycle() = value.recycle()
    }

    internal fun scan(roots: Sequence<Node?>, supportedLocale: Boolean, complete: Boolean = true): Boolean? {
        var budget = 1024
        var fullyObserved = complete
        var normalLock = false
        for (root in roots) {
            if (root == null) { fullyObserved = false; continue }
            val nodes = ArrayDeque<Node>()
            nodes.add(root)
            try {
                while (nodes.isNotEmpty() && budget-- > 0) {
                    val node = nodes.removeFirst()
                    try {
                        if (node.packageName != "com.android.systemui") continue
                        normalLock = normalLock || normalLockControl(node.packageName,
                            node.visible, node.password, node.className, node.viewID)
                        if (node.password || node.viewID == NOTIFICATION_LIST) continue
                        if (matches(node.packageName, node.visible, false, node.label) ||
                            matches(node.packageName, node.visible, false, node.description)) return true
                        val count = minOf(node.childCount, (budget - nodes.size).coerceAtLeast(0))
                        if (count < node.childCount) fullyObserved = false
                        for (index in 0 until count) {
                            val child = node.child(index)
                            if (child == null) fullyObserved = false else nodes.add(child)
                        }
                    } finally { node.recycle() }
                }
            } finally { nodes.forEach { it.recycle() } }
            if (budget <= 0) return null
        }
        return result(false, normalLock, fullyObserved, supportedLocale)
    }

    fun supported(manufacturer: String?): Boolean? = manufacturer?.trim()?.takeIf { it.isNotEmpty() }
        ?.equals("samsung", ignoreCase = true)

    fun observe(service: GuardAccessibilityService, locked: Boolean): Boolean? {
        if (!locked || supported(Build.MANUFACTURER) != true || !service.windowMetadataReady()) return null
        service.restWindows(false)
        return runCatching {
            val windows = service.windows
            scan(windows.take(32).asSequence().filter { it.type == AccessibilityWindowInfo.TYPE_SYSTEM }
                .map { it.root?.let(::AccessibilityNode) },
                supportedLocale = service.resources.configuration.locales[0]?.language in setOf("ko", "en"),
                complete = windows.size <= 32)
        }.getOrNull().also { service.debuggingPause.rest() }
    }
}
