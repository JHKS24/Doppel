package local.androidrelay.companion.guard

import local.androidrelay.companion.RelayIdentity

import android.content.Context
import android.net.Uri
import android.os.Bundle
import org.json.JSONObject
import java.util.concurrent.Executors

internal class GuardProviderRefusal(reason: String) : IllegalStateException(reason)

object GuardClient {
    private val uri = Uri.parse("content://${RelayIdentity.guardAuthority}")
    private val deadlines = Executors.newSingleThreadScheduledExecutor { Thread(it, "guard-reply-deadlines").apply { isDaemon = true } }
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "guard-settings") }
    fun call(context: Context, method: String, arg: String? = null): JSONObject {
        val result = context.contentResolver.call(uri, method, arg, null)
            ?: error("unavailable")
        if (result.containsKey("error")) throw result.getString("error")?.let(::GuardProviderRefusal)
            ?: IllegalStateException("unavailable")
        return JSONObject(result.getString("response", "{}"))
    }
    internal fun callAsync(context: Context, method: String, arg: String? = null): java.util.concurrent.CompletableFuture<JSONObject> =
        (if (method == "prepareRemote") local.androidrelay.companion.product.AccessibilityUpdateRecovery.ensure(context)
            else java.util.concurrent.CompletableFuture.completedFuture(Unit))
            .thenCompose { bundleAsync(context, method, arg, Bundle()) }
            .handle { value, error ->
                var cause: Throwable? = error
                while (cause is java.util.concurrent.CompletionException) cause = cause.cause
                if (method == "prepareRemote" && cause?.message == "overlay_unavailable") {
                    local.androidrelay.companion.product.AccessibilityUpdateRecovery.ensure(context,
                        setOf(RelayIdentity.component("guard.GuardAccessibilityService")))
                        .thenCompose { bundleAsync(context, method, arg, Bundle()) }
                } else if (error != null) java.util.concurrent.CompletableFuture<Bundle>().apply {
                    completeExceptionally(error)
                } else java.util.concurrent.CompletableFuture.completedFuture(value)
            }.thenCompose { it }
            .thenApply { JSONObject(it.getString("response", "{}")) }
    internal fun bundleAsync(context: Context, method: String, arg: String?, extras: Bundle): java.util.concurrent.CompletableFuture<Bundle> {
        val result = java.util.concurrent.CompletableFuture<Bundle>()
        GuardReplyDeadline.arm(result) { expire ->
            val task = deadlines.schedule({ expire() }, 15, java.util.concurrent.TimeUnit.SECONDS)
            val cancel: () -> Unit = { task.cancel(false); Unit }; cancel
        }
        val callback = object : android.os.ResultReceiver(null) {
            override fun onReceiveResult(code: Int, data: Bundle) {
                val error = data.getString("error")
                if (error == null) result.complete(data) else result.completeExceptionally(GuardProviderRefusal(error))
            }
        }
        val parcel = android.os.Parcel.obtain()
        try {
            callback.writeToParcel(parcel, 0)
            parcel.setDataPosition(0)
            extras.putParcelable("completion", android.os.ResultReceiver.CREATOR.createFromParcel(parcel))
        } finally { parcel.recycle() }
        local.androidrelay.companion.relay.RelayExecution.gatewayReaders.execute {
            if (result.isDone) return@execute
            try {
                val immediate = context.contentResolver.call(uri, method, arg, extras) ?: error("unavailable")
                immediate.getString("error")?.let { result.completeExceptionally(GuardProviderRefusal(it)) }
            } catch (error: Exception) { result.completeExceptionally(error) }
        }
        return result
    }
    fun release(context: Context) {
        val app = context.applicationContext
        worker.execute { try { call(app, "localRelease") } catch (_: Exception) {
            GuardLog.write(app, "local_release_unavailable")
        } }
    }
    fun diagnostics(context: Context): String = context.contentResolver.call(uri, "diagnostics", null, null)?.getString("log")
        ?.takeIf { it.isNotBlank() && it != "log_unavailable" } ?: error("log_unavailable")
}
