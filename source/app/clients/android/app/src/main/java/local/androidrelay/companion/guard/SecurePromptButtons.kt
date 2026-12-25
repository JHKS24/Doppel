package local.androidrelay.companion.guard

import android.content.res.Resources
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.util.DisplayMetrics
import android.view.Display
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import org.json.JSONArray
import org.json.JSONObject

internal object SecurePromptButtons {
    const val CAPABILITY = "secureButtonsV1"
    const val PARAMETER = "secureButtons"
    private const val SYSTEM_UI = "com.android.systemui"
    private const val SETTINGS = "com.android.settings"
    private const val SAMSUNG_BIOMETRICS = "com.samsung.android.biometrics.app.setting"
    private const val WINDOWS = 32
    private const val NODES = 256
    private const val BUTTONS = 8
    private const val NAME_LENGTH = 40
    private const val LEAST_SIDE = 8
    private const val TEXT = "android.widget.TextView"
    private val packages = setOf(SYSTEM_UI, SETTINGS, SAMSUNG_BIOMETRICS)
    private val promptIDs = setOf("biometric_icon", "button_use_credential", "button_negative", "lockPassword", "lockPattern")
    private val settingsIDs = setOf("password_entry", "lockPattern")
    private val buttonClasses = setOf("android.widget.Button", "android.widget.ImageButton")
    private val spaces = Regex("\\s+")
    private val digitID = Regex("key_?[0-9]|digit_text")

    data class Box(val left: Int, val top: Int, val right: Int, val bottom: Int) {
        val width get() = right - left
        val height get() = bottom - top
        fun joined(other: Box) = Box(minOf(left, other.left), minOf(top, other.top), maxOf(right, other.right), maxOf(bottom, other.bottom))
        fun clipped(width: Int, height: Int) = Box(maxOf(left, 0), maxOf(top, 0), minOf(right, width), minOf(bottom, height))
        fun holdsCenterOf(other: Box) = (other.left + other.right) / 2 in left..right && (other.top + other.bottom) / 2 in top..bottom
    }

    interface Node {
        val packageName: String?
        val viewID: String?
        val className: String?
        val visible: Boolean
        val clickable: Boolean
        val input: Boolean
        val name: CharSequence?
        val box: Box
        val childCount: Int
        fun child(index: Int): Node?
        fun recycle()
    }

    class Spot(val name: String, val box: Box) {
        override fun toString() = "SecurePromptButton(redacted)"
    }

    class Reading(val width: Int, val height: Int, val buttons: List<Spot>) {
        override fun toString() = "SecurePromptReading(redacted)"
        fun wire(): JSONObject = JSONObject().put("width", width).put("height", height)
            .put("buttons", JSONArray(buttons.map {
                JSONObject().put("name", it.name).put("x", it.box.left).put("y", it.box.top)
                    .put("width", it.box.width).put("height", it.box.height)
            }))
    }

    fun observe(service: GuardAccessibilityService, locked: Boolean): Reading {
        val metrics = DisplayMetrics()
        @Suppress("DEPRECATION")
        service.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)?.getRealMetrics(metrics)
        if (!service.windowMetadataReady()) return Reading(metrics.widthPixels, metrics.heightPixels, emptyList())
        service.restWindows(false)
        return try {
            val roots = service.windows.take(WINDOWS).asSequence()
                .filter { it.type == AccessibilityWindowInfo.TYPE_SYSTEM || it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
                .mapNotNull { it.root?.let(::AccessibilityNode) }
            scan(roots, locked, metrics.widthPixels, metrics.heightPixels, emergencyNames())
        } finally { service.debuggingPause.rest() }
    }

    internal fun scan(roots: Sequence<Node>, locked: Boolean, width: Int, height: Int, emergencyNames: Set<String> = emptySet()): Reading {
        for (root in roots) {
            val buttons = window(root, locked, width, height, emergencyNames)
            if (buttons.isNotEmpty()) return Reading(width, height, buttons)
        }
        return Reading(width, height, emptyList())
    }

    private fun window(root: Node, locked: Boolean, width: Int, height: Int, emergencyNames: Set<String>): List<Spot> {
        val owner = root.packageName
        val nodes = ArrayDeque<Node>()
        nodes.add(root)
        try {
            if (owner !in packages) return emptyList()
            var secure = owner == SAMSUNG_BIOMETRICS
            var digits: Box? = null
            var budget = NODES
            val found = mutableListOf<Spot>()
            while (nodes.isNotEmpty() && budget-- > 0) {
                val node = nodes.removeFirst()
                try {
                    val fullID = node.viewID.orEmpty()
                    val id = fullID.substringAfterLast('/')
                    if (id.contains("notification", ignoreCase = true)) continue
                    if (node.visible) {
                        val credential = node.input || node.className?.endsWith("LockPatternView") == true
                        secure = secure || when (owner) {
                            SYSTEM_UI -> id in promptIDs || locked && credential
                            SETTINGS -> id in settingsIDs
                            else -> false
                        }
                    }
                    if (node.input) continue
                    val button = button(node, id)
                    val name = if (node.visible && node.clickable && (button || node.className != TEXT) && !digitID.matches(id))
                        node.name?.trim()?.replace(spaces, " ").orEmpty() else ""
                    if (digitID.matches(id) || name.firstOrNull()?.isDigit() == true) {
                        if (node.visible) digits = digits?.joined(node.box) ?: node.box
                        continue
                    }
                    if (button && name.any(Char::isLetter)
                        && (owner != SYSTEM_UI || fullID.startsWith("$SYSTEM_UI:id/")) && !emergency(id, name, emergencyNames)) {
                        val box = node.box.clipped(width, height)
                        if (box.width >= LEAST_SIDE && box.height >= LEAST_SIDE
                            && box.width.toLong() * box.height * 5 <= width.toLong() * height * 2) found.add(Spot(name.take(NAME_LENGTH).trimEnd { it.isHighSurrogate() || it.isWhitespace() }, box))
                    }
                    for (index in 0 until node.childCount) node.child(index)?.let(nodes::add)
                } finally { node.recycle() }
            }
            if (!secure || nodes.isNotEmpty()) return emptyList()
            return found.filterNot { digits?.holdsCenterOf(it.box) == true }
                .sortedWith(compareBy({ it.box.top }, { it.box.left })).take(BUTTONS)
        } finally { nodes.forEach { it.recycle() } }
    }

    private fun button(node: Node, id: String) = node.className in buttonClasses
        || id.contains("button", ignoreCase = true) || id.contains("btn", ignoreCase = true)

    private fun emergency(id: String, name: String, names: Set<String>) = id.contains("emergency", ignoreCase = true)
        || name in names || name.contains("emergency", ignoreCase = true) || name.contains("긴급")

    private fun emergencyNames(): Set<String> = runCatching {
        val system = Resources.getSystem()
        val id = system.getIdentifier("lockscreen_emergency_call", "string", "android")
        if (id == 0) emptySet() else setOf(system.getString(id))
    }.getOrDefault(emptySet())

    @Suppress("DEPRECATION")
    private class AccessibilityNode(private val value: AccessibilityNodeInfo) : Node {
        override val packageName get() = value.packageName?.toString()
        override val viewID get() = value.viewIdResourceName
        override val className get() = value.className?.toString()
        override val visible get() = value.isVisibleToUser
        override val clickable get() = value.isClickable
        override val input get() = value.isPassword || value.isEditable
        override val name get() = value.text?.takeIf { it.isNotBlank() } ?: value.contentDescription
        override val box get() = Rect().also(value::getBoundsInScreen).let { Box(it.left, it.top, it.right, it.bottom) }
        override val childCount get() = value.childCount
        override fun child(index: Int) = value.getChild(index)?.let(::AccessibilityNode)
        override fun recycle() = value.recycle()
    }
}
