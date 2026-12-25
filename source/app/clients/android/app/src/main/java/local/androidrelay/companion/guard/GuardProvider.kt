package local.androidrelay.companion.guard

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Intent
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.Process
import android.util.Base64
import local.androidrelay.companion.adb.DebuggingPause
import local.androidrelay.companion.helper.HelperPhoneShellManagementDoor
import org.json.JSONObject
import java.io.FileNotFoundException
import java.util.concurrent.Executors
import java.util.concurrent.Semaphore

class GuardProvider : ContentProvider() {
    private val executor = Executors.newFixedThreadPool(2)
    private val slots = Semaphore(4)
    override fun onCreate() = true
    override fun call(method: String, arg: String?, extras: Bundle?): Bundle {
        authorize()
        val caller = Binder.getCallingUid()
        @Suppress("DEPRECATION")
        val completion = extras?.getParcelable<android.os.ResultReceiver>("completion")
        if (completion != null) {
            if (method in setOf("prepareRemote", "cover", "arm", "releasePower", "phoneControlState")) {
                executor.execute { completion.send(0, executeCall(method, arg, extras, caller)) }
            } else GuardRuntime.post { completion.send(0, executeCall(method, arg, extras, caller)) }
            return Bundle.EMPTY
        }
        return executeCall(method, arg, extras, caller)
    }
    private fun executeCall(method: String, arg: String?, extras: Bundle?, caller: Int): Bundle {
        val context = requireNotNull(context)
        return try {
            when(method) {
                "doubleTapObserver" -> GuardSettingsObserver.call(context, caller, requireNotNull(arg),
                    requireNotNull(extras?.getBinder("observer")), extras.getString("session"))
                "languageChanged" -> {
                    check(caller == Process.myUid()) { "unauthorized" }
                    local.androidrelay.companion.UiText.acceptLanguage(requireNotNull(arg))
                    Bundle.EMPTY
                }
                "phoneControlState", "phoneControl" -> {
                    check(caller == Process.myUid()) { "unauthorized" }
                    response(if (method == "phoneControlState") PhoneControlAccessibilityOwner.state(context)
                        else PhoneControlAccessibilityOwner.execute(context, requireNotNull(arg)))
                }
                SecurePromptButtons.PARAMETER -> {
                    check(caller == Process.myUid()) { "unauthorized" }
                    response(PhoneControlAccessibilityOwner.secureButtons(context))
                }
                "prepareRemote" -> {
                    check(caller == Process.myUid()) { "unauthorized" }
                    response(GuardRuntime.prepare(context))
                }
                "surface" -> GuardRuntime.surface(requireNotNull(arg))
                "cover" -> response(GuardRuntime.cover(context, requireNotNull(arg)))
                "arm" -> response(GuardRuntime.arm(context, requireNotNull(arg)))
                "releasePower" -> response(GuardRuntime.claimReleasePower(context, requireNotNull(arg), requireNotNull(extras?.getString("action"))))
                "pulse" -> response(GuardRuntime.pulse(context, requireNotNull(arg), requireNotNull(extras).getLong("sequence")))
                "stop" -> { GuardRuntime.release("desktop_stop", requireNotNull(arg)); response(GuardRuntime.status(context)) }
                "localRelease" -> { check(caller == Process.myUid()); GuardRuntime.release("local_release"); response(GuardRuntime.status(context)) }
                "allowed" -> { check(caller == Process.myUid()); GuardRuntime.setAllowed(context, arg == "true"); response(GuardRuntime.status(context)) }
                "status" -> response(GuardRuntime.status(context))
                DebuggingPause.PLAN -> {
                    check(caller == Process.myUid()) { "unauthorized" }
                    val service = GuardRuntime.service
                    service?.debuggingPause?.plan(requireNotNull(arg))
                    response(JSONObject().put("connected", service != null))
                }
                "windowMetadata" -> {
                    check(caller == 2000) { "unauthorized" }
                    GuardRuntime.bindWindowMetadata(requireNotNull(arg), requireNotNull(extras?.getBinder("bridge")))
                    Bundle().apply { putInt("ownerUid", Process.myUid()) }
                }
                "panelPower" -> {
                    check(caller == 2000) { "unauthorized" }
                    GuardRuntime.bindPanelPower(requireNotNull(arg), requireNotNull(extras?.getBinder("bridge")))
                    Bundle().apply { putInt("ownerUid", Process.myUid()) }
                }
                "panelActive" -> {
                    check(caller == 2000) { "unauthorized" }
                    response(GuardRuntime.panelActive(context, requireNotNull(arg)))
                }
                "physicalInput" -> {
                    check(caller == 2000) { "unauthorized" }
                    val events = GuardRuntime.bindPhysicalInput(requireNotNull(arg), requireNotNull(extras?.getBinder("bridge")))
                    Bundle().apply { putInt("ownerUid", Process.myUid()); putBinder("events", events) }
                }
                "diagnostics" -> Bundle().apply { putString("log", GuardLog.read(context)) }
                "diagnosticsTrace" -> {
                    check(caller == 2000) { "unauthorized" }
                    val duration = requireNotNull(arg?.toLongOrNull()).coerceIn(0, 120_000)
                    checkNotNull(GuardRuntime.service).setMetadataTrace(duration)
                    Bundle().apply { putLong("durationMs", duration) }
                }
                else -> error("unsupported")
            }
        } catch (error: Exception) {
            val site = error.stackTrace.take(5).joinToString(" <- ") { "${it.className}.${it.methodName}:${it.lineNumber}" }
            android.util.Log.w("RelayGuardFailure", "method=$method type=${error.javaClass.simpleName} code=${safeError(error)} site=$site")
            Bundle().apply { putString("error", safeError(error)) }
        }
    }
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        authorize(); if (mode != "r" || !slots.tryAcquire()) throw FileNotFoundException("busy")
        val pipe = try { ParcelFileDescriptor.createPipe() } catch (error: Exception) { slots.release(); throw error }
        kotlin.concurrent.thread(name = "guard-pipe") {
                var preparing = false
                val value = try {
                    val encoded = uri.lastPathSegment ?: error("malformed")
                    check(encoded.length in 1..2_048)
                    val request = JSONObject(String(Base64.decode(encoded, Base64.URL_SAFE or Base64.NO_WRAP), Charsets.UTF_8))
                    val action = request.getString("action")
                    check(requestIsFresh(action, request.getLong("expiry"), System.currentTimeMillis())) { "expired" }
                    when(action) {
                        "prepare" -> {
                            preparing = true
                            val reply = requireNotNull(context).contentResolver.call(
                                Uri.parse("content://${local.androidrelay.companion.RelayIdentity.bridgeAuthority}"),
                                "prepare_guard", null, null) ?: error("unavailable")
                            reply.getString("error")?.let { throw GuardProviderRefusal(it) }
                            JSONObject(requireNotNull(reply.getString("response")))
                        }
                        "status" -> GuardRuntime.status(requireNotNull(context))
                        "recheck", "rechecked" -> GuardRuntime.continuityProbe(requireNotNull(context),
                            request.getString("session"), request.getString("action") == "recheck")
                        "stop" -> { GuardRuntime.release("desktop_stop", request.getString("session")); GuardRuntime.status(requireNotNull(context)) }
                        else -> error("unsupported")
                    }.put("ok", true)
                } catch (error: Exception) {
                    val reason = reason(error) ?: safeError(error)
                    if (preparing && reason == "overlay_unavailable") {
                        val app = requireNotNull(context)
                        app.sendBroadcast(Intent(app, PhysicalGuardCommandReceiver::class.java)
                            .setAction(REPAIR_GUARD_OVERLAY)
                            .putExtra(HelperPhoneShellManagementDoor.INTERNAL_TOKEN_EXTRA,
                                HelperPhoneShellManagementDoor.internalCommandToken(app)))
                    }
                    JSONObject().put("ok", false).put("error", reason)
                }
            try { ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { output ->
                output.write(value.toString().toByteArray(Charsets.UTF_8))
            } } catch (_: Exception) { }
            finally { slots.release() }
        }
        return pipe[0]
    }
    private fun authorize() {
        val uid = Binder.getCallingUid()
        check(uid == 2000 || uid == 0 || uid == Process.myUid()) { "unauthorized" }
        check(!HelperPhoneShellManagementDoor.blocks(requireNotNull(context), uid)) { "helper_shell_active" }
    }
    private fun response(json: JSONObject) = Bundle().apply { putString("response", json.toString()) }
    companion object {
        internal fun requestIsFresh(action: String, expiry: Long, now: Long) =
            action != "prepare" || expiry - now in 0..30_000
        internal val reasons = setOf(
        "guard_disabled", "accessibility_required", "unsupported_android", "unlock_required", "phone_permission", "call",
        "phone_permission_revoked", "call_state_unavailable", "surface_unavailable", "system_interruption",
        "accessibility_conflict", "screen_not_on", "stale_session", "already_active", "ui_timeout", "expired", "replayed_pulse",
        "permission", "busy", "invalid", "replay", "size", "unsupported_operation")
        internal fun safeError(error: Exception): String = when {
            error is android.view.WindowManager.BadTokenException -> "overlay_unavailable"
            error.message in reasons -> error.message!!
            else -> "unavailable"
        }
        internal fun reason(error: Throwable): String? {
            var cause = error
            while (cause is java.util.concurrent.CompletionException) cause = cause.cause ?: break
            return (cause as? GuardProviderRefusal)?.message?.takeIf { it in reasons || it == "overlay_unavailable" || it == "unavailable" }
        }
    }
    override fun shutdown() { GuardRuntime.release("provider_shutdown"); executor.shutdownNow(); super.shutdown() }
    override fun getType(uri: Uri) = "application/json"
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = null
    override fun delete(uri: Uri, selection: String?, args: Array<out String>?) = 0
    override fun update(uri: Uri, values: ContentValues?, selection: String?, args: Array<out String>?) = 0
}
