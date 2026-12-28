package local.androidrelay.companion.product.v4

import android.content.Context
import local.androidrelay.companion.adb.AdbSetupGuide
import local.androidrelay.companion.adb.OnDeviceAdb
import local.androidrelay.companion.adb.adbSetupState
import local.androidrelay.companion.clipboard.BackgroundClipboard
import local.androidrelay.companion.product.CallCapabilityPresentation
import local.androidrelay.companion.product.CallCapabilityReadiness
import local.androidrelay.companion.product.ClipboardHealthPresentation
import local.androidrelay.companion.product.FileAccessPresentation
import local.androidrelay.companion.product.FileAccessSummary
import local.androidrelay.companion.product.ProductPermissions
import local.androidrelay.companion.product.ProductSettings
import local.androidrelay.companion.product.ProductState
import local.androidrelay.companion.relay.CompositedCaptureProvider
import local.androidrelay.companion.relay.PathManager
import local.androidrelay.companion.relay.RelayPhoneSessions
import local.androidrelay.companion.sharing.RecentShareCatalog
import org.json.JSONObject

internal class V4FeatureAccess(private val context: Context, private val settings: ProductSettings) {
    fun status(feature: String): ProductState = when {
        !settings.enabled(feature) -> ProductState.OFF
        needsAccess(feature) || (feature == "screen" && !screenReady()) -> ProductState.REQUIRED
        else -> ProductState.ON
    }

    fun needsAccess(feature: String): Boolean = when (feature) {
        "notifications" -> !ProductPermissions.hasNotificationAccess(context)
        "messages" -> !ProductPermissions.hasMessagesAccess(context)
        "calls" -> CallCapabilityPresentation.missing(CallCapabilityPresentation.ready(CallCapabilityReadiness.snapshot(context))).isNotEmpty()
        "photos" -> !ProductPermissions.hasPhotoAccess(context)
        "files" -> FileAccessPresentation.isProblem(files())
        "clipboard" -> ClipboardHealthPresentation.needsAccess(BackgroundClipboard.health.state)
        else -> false
    }

    fun screenReady() = screenReady(AdbSetupGuide.ready(adbSetupState(context)) ||
        (OnDeviceAdb.gatewayApproved(context) && OnDeviceAdb.isScreenReady(context)) || reachedByAdb())

    fun files(): FileAccessSummary = FileAccessPresentation.summary(RecentShareCatalog.fileAccess(context),
        RecentShareCatalog.chosenScope(context), RecentShareCatalog.hasRememberedFolder(context))

    fun missing(): List<String> = missing(::status)

    fun report(adbReady: Boolean): JSONObject = JSONObject().apply {
        V4Features.order.forEach { put(it, if (it == "screen") screenReady(adbReady) else !needsAccess(it)) }
    }

    companion object {
        val asked = listOf("notifications", "messages", "calls", "photos", "files")
        const val LISTED = 2

        fun reachedByAdb(kind: PathManager.Kind? = RelayPhoneSessions.current()?.paths?.kind) =
            kind == PathManager.Kind.USB || kind == PathManager.Kind.WIRELESS_ADB

        fun screenReady(adbReady: Boolean) = adbReady || CompositedCaptureProvider.ready

        fun missing(status: (String) -> ProductState) = V4Features.order.filter { status(it) == ProductState.REQUIRED }
    }
}
