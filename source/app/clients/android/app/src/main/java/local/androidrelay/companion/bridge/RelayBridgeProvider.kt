package local.androidrelay.companion.bridge

import local.androidrelay.companion.RelayIdentity

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Intent
import android.content.UriMatcher
import android.database.Cursor
import android.net.Uri
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.util.Base64
import local.androidrelay.companion.EphemeralRelayState
import local.androidrelay.companion.adb.DebuggingPause
import local.androidrelay.companion.device.CallHistoryReader
import local.androidrelay.companion.messages.MessageStoreReader
import local.androidrelay.companion.notifications.NotificationSnapshotReader
import local.androidrelay.companion.notifications.RelayNotificationListenerService
import local.androidrelay.companion.product.ProductAPI
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayForegroundService
import local.androidrelay.companion.relay.RelayRuntimeState
import local.androidrelay.companion.sharing.SharingBridge
import org.json.JSONObject
import java.io.FileNotFoundException

class RelayBridgeProvider : ContentProvider() {
    override fun onCreate(): Boolean {
        context?.let(ProductSignals::install)
        context?.let(local.androidrelay.companion.product.AccessibilityUpdateRecovery::install)
        context?.let(DebuggingPause::start)
        return true
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        val currentContext = requireNotNull(context)
        if (android.os.Binder.getCallingUid() != android.os.Process.myUid()) throw SecurityException("secure_session_required")
        legacyFeature(matcher.match(uri))?.let { requireFeature(it) }
        if (uri.pathSegments.firstOrNull() == "sharing" && uri.pathSegments.size == 3) {
            return SharingBridge(currentContext).file(uri, mode)
        }
        if (mode != "r") throw FileNotFoundException("Read-only bridge")
        if (matcher.match(uri) == OUTBOUND_FILE) {
            val file = OutboundFileStore.payload(currentContext, uri.lastPathSegment.orEmpty())
                ?: throw FileNotFoundException("Unknown outbound file")
            return PolicyBoundFilePipe.open(file) {
                local.androidrelay.companion.product.ProductSettings(currentContext).allows("files")
            }
        }
        val payload = try {
            when (matcher.match(uri)) {
                PRODUCT -> ProductAPI(currentContext).request(uri.lastPathSegment.orEmpty())
                NOTIFICATIONS -> NotificationSnapshotReader.read().toString()
                MESSAGE_THREADS -> MessageStoreReader.threads(currentContext).toString()
                MESSAGES -> MessageStoreReader.messages(currentContext, uri.lastPathSegment.orEmpty()).toString()
                CALL_HISTORY -> CallHistoryReader.snapshot(currentContext).toString()
                SYNC_STATUS -> syncStatus()
                CLIPBOARD -> ClipboardBridgeStore.snapshot(currentContext).toString()
                OUTBOUND_FILES -> OutboundFileStore.json(currentContext).toString()
                else -> SharingBridge(currentContext).json(uri)
                    ?: throw FileNotFoundException("Unknown bridge path")
            }
        } catch (error: FileNotFoundException) {
            throw error
        } catch (_: Exception) {
            if (matcher.match(uri) == PRODUCT) {
                JSONObject().put("ok", false).put("error", "unavailable").put("data", JSONObject.NULL).toString()
            } else {
                throw FileNotFoundException("Bridge data unavailable")
            }
        }
        return BridgePipeWriter.open(payload)
    }

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        val currentContext = requireNotNull(context)
        if (android.os.Binder.getCallingUid() == 2000 && method != "attach_helper_phone_shell" &&
            local.androidrelay.companion.helper.HelperPhoneShellCoordinator.blocksManagementChannels()) {
            throw SecurityException("helper_shell_management_blocked")
        }
        if (method in setOf("secure_bridge_attach", "provision_info_v2", "provision_v2")) {
            if (android.os.Binder.getCallingUid() != 2000) throw SecurityException("shell_only")
            currentContext.enforceCallingPermission(android.Manifest.permission.DUMP, "shell_only")
            val identity = android.os.Binder.clearCallingIdentity()
            try {
                return Bundle().apply {
                    when (method) {
                        "secure_bridge_attach" -> {
                            val pairingID = extras?.getString("pairingID")
                            if (pairingID != null && local.androidrelay.companion.relay.RelayConfigurationStore.isRemoved(currentContext, pairingID))
                                putString("error", BridgeShellMain.PAIRING_MISSING)
                            else putParcelable("pipe", SecureBridgePipe(RelaySecureLocalBridge.open(currentContext,
                                extras?.getBinder("shellBootstrap"), pairingID,
                                LocalBridgeCarrier.parse(extras?.getString("localTransport")))))
                        }
                        "provision_info_v2" -> putByteArray("reply", RelayProvisioning.info(
                            local.androidrelay.companion.relay.RelayDeviceIdentity.read(currentContext)))
                        "provision_v2" -> putByteArray("reply", RelayProvisioning.store(currentContext,
                            checkNotNull(extras?.getByteArray("request"))))
                    }
                }
            } finally { android.os.Binder.restoreCallingIdentity(identity) }
        }
        if (android.os.Binder.getCallingUid() != android.os.Process.myUid() && method !in setOf(
            "attach_native_screen", "prepare_native_clipboard", "attach_native_clipboard", "attach_retained_shell",
            "attach_helper_phone_shell", "start_relay")) {
            throw SecurityException("secure_session_required")
        }
        if (method.startsWith("sharing_")) return SharingBridge(currentContext).call(method, arg)
        val result = Bundle()
        val feature = when (method) {
            "dismiss_notification" -> "notifications"
            "set_clipboard", "acknowledge_clipboard" -> "clipboard"
            "acknowledge_outbound_file" -> "files"
            else -> null
        }
        if (feature != null && !local.androidrelay.companion.product.ProductSettings(currentContext).allows(feature)) {
            return result.apply { putBoolean("success", false); putString("reason", "disabled") }
        }
        when (method) {
            "prepare_guard" -> return local.androidrelay.companion.guard.GuardClient
                .callAsync(currentContext, "prepareRemote").handle { reply, error ->
                    Bundle().apply {
                        if (error == null) putString("response", reply.toString())
                        else putString("error", local.androidrelay.companion.guard.GuardProvider.reason(error) ?: "unavailable")
                    }
                }.join()
            "accessibility_bound" -> {
                local.androidrelay.companion.product.AccessibilityUpdateRecovery.serviceBound(currentContext, requireNotNull(arg))
                DebuggingPause.bound(currentContext, result)
            }
            DebuggingPause.FRONT -> result.putBoolean("success",
                DebuggingPause.front(currentContext, requireNotNull(arg), extras?.getBinder("guard")))
            DebuggingPause.HOME -> { DebuggingPause.restore(currentContext); result.putBoolean("success", true) }
            DebuggingPause.UNBOUND -> DebuggingPause.unbound(currentContext)
            "accessibility_after_disable" -> local.androidrelay.companion.product.AccessibilityUpdateRecovery
                .afterServiceDisable(currentContext, requireNotNull(arg), requireNotNull(extras?.getString("before")))
            "restore_guard_double_tap" -> {
                result.putBoolean("restored", local.androidrelay.companion.adb.RetainedShellBrokerOwner
                    .restoreGuardDoubleTap(currentContext, requireNotNull(arg)))
            }
            "attach_retained_shell" -> {
                val uid = android.os.Binder.getCallingUid()
                if (uid != 2000) throw SecurityException("shell_only")
                currentContext.enforceCallingPermission(android.Manifest.permission.DUMP, "shell_only")
                val binder = requireNotNull(extras?.getBinder("service"))
                val apk = requireNotNull(extras?.getString("apk"))
                val identity = android.os.Binder.clearCallingIdentity()
                try { return local.androidrelay.companion.adb.RetainedShellBrokerOwner.attach(currentContext,
                    arg.orEmpty(), apk, binder) }
                finally { android.os.Binder.restoreCallingIdentity(identity) }
            }
            "attach_helper_phone_shell" -> {
                val uid = android.os.Binder.getCallingUid()
                if (uid != 2000) throw SecurityException("shell_only")
                currentContext.enforceCallingPermission(android.Manifest.permission.DUMP, "shell_only")
                val binder = requireNotNull(extras?.getBinder("monitor"))
                val apk = requireNotNull(extras?.getString("apk"))
                val identity = android.os.Binder.clearCallingIdentity()
                try { return local.androidrelay.companion.helper.HelperPhoneShellCoordinator.attach(
                    currentContext, arg.orEmpty(), apk, binder) }
                finally { android.os.Binder.restoreCallingIdentity(identity) }
            }
            "attach_native_screen" -> {
                if (android.os.Binder.getCallingUid() != 2000) throw SecurityException("shell_only")
                currentContext.enforceCallingPermission(android.Manifest.permission.DUMP, "shell_only")
                val binder = requireNotNull(extras?.getBinder("service"))
                val identity = android.os.Binder.clearCallingIdentity()
                try {
                    result.putBoolean("success", local.androidrelay.companion.relay.RelayScreenCaptureBridge
                        .attach(currentContext, arg.orEmpty(), binder))
                    result.putInt("ownerUid", android.os.Process.myUid())
                } finally { android.os.Binder.restoreCallingIdentity(identity) }
            }
            "prepare_native_clipboard" -> {
                if (android.os.Binder.getCallingUid() != 2000) throw SecurityException("shell_only")
                currentContext.enforceCallingPermission(android.Manifest.permission.DUMP, "shell_only")
                val identity = android.os.Binder.clearCallingIdentity()
                try {
                    check(local.androidrelay.companion.product.ProductSettings(currentContext).run { connected && enabled("clipboard") })
                    if (local.androidrelay.companion.clipboard.NativeClipboardBridge.locallyOwned) result.putBoolean("alreadyActive", true)
                    else result.putString("nonce", local.androidrelay.companion.clipboard.NativeClipboardBridge.beginLocalStart().nonce)
                } finally { android.os.Binder.restoreCallingIdentity(identity) }
            }
            "attach_native_clipboard" -> {
                if (android.os.Binder.getCallingUid() != 2000) throw SecurityException("shell_only")
                currentContext.enforceCallingPermission(android.Manifest.permission.DUMP, "shell_only")
                val binder = requireNotNull(extras?.getBinder("service"))
                val identity = android.os.Binder.clearCallingIdentity()
                try { result.putBoolean("success", local.androidrelay.companion.clipboard.NativeClipboardBridge.attach(currentContext, binder, arg)) }
                finally { android.os.Binder.restoreCallingIdentity(identity) }
            }
            "dismiss_notification" -> {
                val key = decodeArgument(arg)
                result.putBoolean("success", key != null && RelayNotificationListenerService.dismiss(key))
            }
            "start_relay" -> {
                if (android.os.Binder.getCallingUid() !in setOf(2000, 0)) throw SecurityException("shell_only")
                val configured = RelayConfigurationStore.load(currentContext) != null &&
                    !local.androidrelay.companion.product.ProductSettings(currentContext).off
                if (configured) currentContext.startForegroundService(Intent(currentContext, RelayForegroundService::class.java))
                result.putBoolean("success", configured)
            }
            "set_clipboard" -> {
                val text = decodeArgument(arg)
                if (text != null) local.androidrelay.companion.clipboard.IncomingClipboardImage.cancel(currentContext)
                result.putBoolean("success", text != null && ClipboardBridgeStore.setFromMac(currentContext, text))
            }
            "acknowledge_clipboard" -> {
                val revision = decodeArgument(arg)?.toLongOrNull()
                result.putBoolean("success", revision != null && ClipboardBridgeStore.acknowledge(currentContext, revision))
            }
            "acknowledge_outbound_file" -> {
                val id = decodeArgument(arg)
                result.putBoolean("success", id != null && OutboundFileStore.acknowledge(currentContext, id))
            }
            else -> result.putBoolean("success", false)
        }
        return result
    }

    private fun syncStatus(): String {
        val currentContext = requireNotNull(context)
        val settings = local.androidrelay.companion.product.ProductSettings(currentContext)
        return JSONObject()
            .put("schemaVersion", 1)
            .put("notificationRevision", if (settings.allows("notifications")) EphemeralRelayState.notificationRevision() else 0)
            .put("latestSmsTimestamp", if (settings.allows("messages")) MessageStoreReader.latestTimestamp(currentContext) else 0)
            .put("latestCallTimestamp", if (settings.allows("calls")) CallHistoryReader.latestTimestamp(currentContext) else 0)
            .put("clipboardRevision", if (settings.allows("clipboard")) ClipboardBridgeStore.revision(currentContext) else 0)
            .put("fileRevision", if (settings.allows("files")) OutboundFileStore.revision(currentContext) else 0)
            .put("relayConfigured", RelayConfigurationStore.load(currentContext) != null)
            .put("relayConnected", RelayRuntimeState.isConnected)
            .toString()
    }

    private fun legacyFeature(match: Int): String? = when (match) {
        NOTIFICATIONS -> "notifications"
        MESSAGE_THREADS, MESSAGES -> "messages"
        CALL_HISTORY -> "calls"
        CLIPBOARD -> "clipboard"
        OUTBOUND_FILES, OUTBOUND_FILE -> "files"
        else -> null
    }
    private fun requireFeature(feature: String) {
        if (!local.androidrelay.companion.product.ProductSettings(requireNotNull(context)).allows(feature)) {
            throw FileNotFoundException("Feature unavailable")
        }
    }

    private fun decodeArgument(value: String?): String? = try {
        value?.let { String(Base64.decode(it, Base64.URL_SAFE or Base64.NO_WRAP), Charsets.UTF_8) }
    } catch (_: IllegalArgumentException) {
        null
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun getType(uri: Uri): String {
        if (android.os.Binder.getCallingUid() != android.os.Process.myUid()) throw SecurityException("secure_session_required")
        legacyFeature(matcher.match(uri))?.let { requireFeature(it) }
        return when (matcher.match(uri)) {
        OUTBOUND_FILE -> OutboundFileStore.list(requireNotNull(context))
            .firstOrNull { it.id == uri.lastPathSegment }?.mimeType ?: "application/octet-stream"
        else -> "application/json"
        }
    }
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int = 0

    companion object {
        private const val AUTHORITY = RelayIdentity.bridgeAuthority
        private const val NOTIFICATIONS = 1
        private const val MESSAGE_THREADS = 2
        private const val MESSAGES = 3
        private const val CALL_HISTORY = 4
        private const val SYNC_STATUS = 5
        private const val CLIPBOARD = 6
        private const val OUTBOUND_FILES = 7
        private const val OUTBOUND_FILE = 8
        private const val PRODUCT = 9
        private val matcher = UriMatcher(UriMatcher.NO_MATCH).apply {
            addURI(AUTHORITY, "notifications", NOTIFICATIONS)
            addURI(AUTHORITY, "message-threads", MESSAGE_THREADS)
            addURI(AUTHORITY, "messages/*", MESSAGES)
            addURI(AUTHORITY, "call-history", CALL_HISTORY)
            addURI(AUTHORITY, "sync-status", SYNC_STATUS)
            addURI(AUTHORITY, "clipboard", CLIPBOARD)
            addURI(AUTHORITY, "outbound-files", OUTBOUND_FILES)
            addURI(AUTHORITY, "outbound-file/*", OUTBOUND_FILE)
            addURI(AUTHORITY, "product/*", PRODUCT)
        }
    }
}
