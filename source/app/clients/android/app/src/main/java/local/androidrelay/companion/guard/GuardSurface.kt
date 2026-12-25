package local.androidrelay.companion.guard

import android.accessibilityservice.AccessibilityService
import android.annotation.TargetApi
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.os.Bundle
import android.view.Display
import android.view.Gravity
import android.view.SurfaceControl
import android.view.WindowManager

@TargetApi(34)
class GuardSurface(private val service: AccessibilityService, private val onInvalidated: () -> Unit = {},
                   private val onGuidanceChanged: (Boolean) -> Unit = {}) : AutoCloseable {
    private val windows = service.getSystemService(WindowManager::class.java)
    private var displayGeometry: GuardDisplayGeometry? = null
    private var layout: WindowManager.LayoutParams? = null
    var control: SurfaceControl? = null; private set
    var view: GuardView? = null; private set

    fun prepare() {
        close()
        val geometry = readDisplay()
        displayGeometry = geometry
        val content = GuardView(service)
        content.guidanceChanged = onGuidanceChanged
        view = content
        content.updateViewport(geometry.width, geometry.height)
        content.surfaceChanged = { destroyed ->
            if (control != null && (destroyed || !hasVerifiedLayer())) {
                GuardLog.write(service, if (destroyed) "surface_destroyed" else "surface_replaced")
                onInvalidated()
            }
        }
        val params = WindowManager.LayoutParams(geometry.extent, geometry.extent,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON,
            PixelFormat.TRANSLUCENT).apply {
            gravity = Gravity.TOP or Gravity.LEFT
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            title = "${local.androidrelay.companion.RelayIdentity.displayName} display-only protection"
            alpha = 0f
        }
        layout = params
        windows.addView(content, params)
    }
    fun showBlackCover() {
        val content = checkNotNull(view)
        content.mode = GuardView.Mode.PROTECTED
        val params = checkNotNull(layout)
        params.alpha = 1f
        windows.updateViewLayout(content, params)
    }

    fun geometry(): Bundle {
        val content = checkNotNull(view)
        val geometry = checkNotNull(displayGeometry)
        check(content.holder.surface.isValid) { "surface_unavailable" }
        check(content.width >= geometry.extent && content.height >= geometry.extent) { "surface_unavailable" }
        control = content.surfaceControl
        check(control?.isValid == true) { "surface_unavailable" }
        return Bundle().apply {
            putParcelable("surface", control); putInt("width", geometry.width); putInt("height", geometry.height)
        }
    }

    fun updateDisplay(): Boolean {
        val previous = displayGeometry ?: return false
        val next = readDisplay()
        if (!previous.canReuseFor(next) || !hasVerifiedLayer()) return false
        displayGeometry = next
        view?.updateViewport(next.width, next.height)
        return hasVerifiedLayer()
    }

    fun captureGeometryUnchanged(): Boolean = runCatching {
        displayGeometry?.canKeepCaptureProbeFor(readDisplay()) == true &&
            (control == null || hasVerifiedLayer())
    }.getOrDefault(false)

    private fun hasVerifiedLayer(): Boolean {
        val content = view ?: return false
        return content.isAttachedToWindow && content.holder.surface.isValid &&
            control?.isValid == true && control === content.surfaceControl
    }

    private fun readDisplay(): GuardDisplayGeometry {
        val display = service.getSystemService(DisplayManager::class.java).getDisplay(Display.DEFAULT_DISPLAY)
        check(display != null && display.state == Display.STATE_ON) { "screen_not_on" }
        val metrics = android.util.DisplayMetrics()
        @Suppress("DEPRECATION") display.getRealMetrics(metrics)
        return GuardDisplayGeometry(metrics.widthPixels, metrics.heightPixels, metrics.densityDpi)
    }

    fun detach() { control?.takeIf { it.isValid }?.let { sc ->
        SurfaceControl.Transaction().use { it.setVisibility(sc, false).reparent(sc, null).apply() }
    } }
    override fun close() {
        view?.surfaceChanged = null
        view?.guidanceChanged = null
        try { detach() } finally {
            view?.let { if (it.isAttachedToWindow) windows.removeViewImmediate(it) }
            view = null; control = null; displayGeometry = null; layout = null
        }
    }
}
