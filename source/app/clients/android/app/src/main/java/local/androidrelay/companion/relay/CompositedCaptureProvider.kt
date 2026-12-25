package local.androidrelay.companion.relay

import android.content.Context
import android.media.projection.MediaProjection
import java.io.Closeable

internal object CompositedCaptureProvider {
    private data class Source(val owner: Any, val capture: IScreenCaptureService, val projection: MediaProjection?)
    private class Binding(val token: String, val source: Source, val current: () -> Boolean, val ended: () -> Unit) {
        @Volatile var retired = false
        var geometryChanged: (() -> Unit)? = null
    }
    private val lock = Any()
    private var source: Source? = null
    private var binding: Binding? = null
    val ready: Boolean get() = synchronized(lock) { source != null }

    fun install(owner: Any, capture: IScreenCaptureService, projection: MediaProjection? = null): Boolean = synchronized(lock) {
        if (source != null) false else { source = Source(owner, capture, projection); true }
    }
    fun audioProjection(): MediaProjection = synchronized(lock) {
        checkNotNull(source?.projection) { "projection_consent_required" }
    }
    fun bind(context: Context, token: String, current: () -> Boolean, ended: () -> Unit): Closeable {
        val previous = synchronized(lock) { binding }
        if (previous != null && !previous.current()) release(previous)
        val lease = synchronized(lock) {
            check(binding == null) { "capture_busy" }
            Binding(token, checkNotNull(source) { "projection_consent_required" }, current, ended).also { binding = it }
        }
        try {
            val binder = lease.source.capture.asBinder()
            synchronized(lease) {
                check(!lease.retired) { "projection_revoked" }
                check(RelayScreenCaptureBridge.attach(context, token, binder)) { "projection_unavailable" }
                val current = synchronized(lock) { source === lease.source && binding === lease }
                check(current) { "projection_revoked" }
            }
        } catch (error: Exception) {
            release(lease); throw error
        }
        return Closeable { release(lease) }
    }
    fun observeGeometry(token: String, changed: () -> Unit): Closeable {
        val lease = synchronized(lock) {
            checkNotNull(binding?.takeIf { it.token == token && !it.retired }) { "projection_revoked" }
                .also { it.geometryChanged = changed }
        }
        return Closeable { synchronized(lock) {
            if (lease.geometryChanged === changed) lease.geometryChanged = null
        } }
    }
    fun geometryChanged(owner: Any) {
        val callback = synchronized(lock) {
            binding?.takeIf { source?.owner === owner && it.source === source && !it.retired }?.geometryChanged
        }
        callback?.invoke()
    }
    private fun release(lease: Binding) {
        synchronized(lease) {
            if (lease.retired) return
            lease.retired = true
            RelayScreenCaptureBridge.detach(lease.token)
            synchronized(lock) {
                lease.geometryChanged = null
                if (binding === lease) binding = null
            }
        }
    }
    fun revoke(owner: Any) {
        val lease = synchronized(lock) {
            if (source?.owner !== owner) return
            source = null
            binding
        }
        if (lease != null) { release(lease); lease.ended() }
    }
}
