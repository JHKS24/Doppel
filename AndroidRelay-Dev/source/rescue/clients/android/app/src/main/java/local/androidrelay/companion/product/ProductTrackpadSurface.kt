package local.androidrelay.companion.product

import android.content.Context
import android.graphics.Color
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo

internal class TrackpadSurface(context: Context) : View(context) {
    var frames: ((TrackpadFrame) -> Unit)? = null
    var sizeChanged: (() -> Unit)? = null
    var onMenuAction: (() -> Unit)? = null
    var onExitAction: (() -> Unit)? = null
    var inputEnabled = true
    var onBlockedDown: (() -> Unit)? = null

    init {
        setBackgroundColor(Color.BLACK)
        isFocusable = true
        isHapticFeedbackEnabled = false
        isSoundEffectsEnabled = false
        setAccessibilityDelegate(object : AccessibilityDelegate() {
            override fun onInitializeAccessibilityNodeInfo(host: View, info: AccessibilityNodeInfo) {
                super.onInitializeAccessibilityNodeInfo(host, info)
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(ACTION_MENU, menuLabel))
                info.addAction(AccessibilityNodeInfo.AccessibilityAction(ACTION_EXIT, exitLabel))
            }

            override fun performAccessibilityAction(host: View, action: Int, args: android.os.Bundle?): Boolean = when (action) {
                ACTION_MENU -> { onMenuAction?.invoke(); true }
                ACTION_EXIT -> { onExitAction?.invoke(); true }
                else -> super.performAccessibilityAction(host, action, args)
            }
        })
    }

    var menuLabel: CharSequence = "menu"
    var exitLabel: CharSequence = "exit"

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (!inputEnabled) {
            if (event.actionMasked == MotionEvent.ACTION_DOWN) onBlockedDown?.invoke()
            return true
        }
        val kind = when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> TrackpadFrameKind.DOWN
            MotionEvent.ACTION_POINTER_DOWN -> TrackpadFrameKind.POINTER_DOWN
            MotionEvent.ACTION_MOVE -> TrackpadFrameKind.MOVE
            MotionEvent.ACTION_POINTER_UP -> TrackpadFrameKind.POINTER_UP
            MotionEvent.ACTION_UP -> TrackpadFrameKind.UP
            MotionEvent.ACTION_CANCEL -> TrackpadFrameKind.CANCEL
            else -> return true
        }
        val pointers = ArrayList<TrackpadPointer>(event.pointerCount)
        for (i in 0 until event.pointerCount) pointers += TrackpadPointer(event.getPointerId(i), event.getX(i), event.getY(i))
        val changed = when (kind) {
            TrackpadFrameKind.DOWN -> event.getPointerId(0)
            TrackpadFrameKind.POINTER_DOWN, TrackpadFrameKind.POINTER_UP -> event.getPointerId(event.actionIndex)
            TrackpadFrameKind.UP -> event.getPointerId(0)
            else -> -1
        }
        frames?.invoke(TrackpadFrame(event.eventTime, kind, pointers, changed))
        return true
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        if (oldw != 0 || oldh != 0) sizeChanged?.invoke()
    }

    private companion object {
        const val ACTION_MENU = 0x7f0f0a01
        const val ACTION_EXIT = 0x7f0f0a02
    }
}
