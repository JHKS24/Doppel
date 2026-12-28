package local.androidrelay.companion.product

import android.content.ComponentName
import android.content.Context
import android.media.MediaMetadata
import android.media.session.MediaController
import android.media.session.MediaSession
import android.media.session.MediaSessionManager
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import local.androidrelay.companion.notifications.RelayNotificationListenerService

object ProductMediaObserver {
    internal data class Snapshot(val controller: MediaController, val metadata: MediaMetadata?, val playback: PlaybackState?,
                                 val trackChangeCount: Long, val notificationCover: MediaNotificationCover)
    private data class Observed(val controller: MediaController, val callback: MediaController.Callback,
                                var metadata: MediaMetadata?, var playback: PlaybackState?,
                                val publication: MediaStatePublication) {
        val tracks = MediaTrackChanges(ProductMedia.text(metadata))
        val notificationCover = MediaNotificationCover()
        fun updateMetadata(next: MediaMetadata?) {
            tracks.update(ProductMedia.text(next))
            metadata = next
        }
    }
    private val handler = Handler(Looper.getMainLooper())
    private var manager: MediaSessionManager? = null
    private val sessions = mutableMapOf<MediaSession.Token, Observed>()
    @Volatile private var published: List<Snapshot> = emptyList()
    private var listener: MediaSessionManager.OnActiveSessionsChangedListener? = null
    private var generation = 0L

    internal fun snapshot(): List<Snapshot> = if (RelayNotificationListenerService.isConnected()) published else emptyList()
    private fun publish() {
        published = sessions.values.map { Snapshot(it.controller, it.metadata, it.playback, it.tracks.count, it.notificationCover) }
    }

    fun commandDispatched(controller: MediaController) = handler.post {
        val current = sessions[controller.sessionToken] ?: return@post
        current.publication.commandDispatched {
            current.playback = controller.playbackState
            current.updateMetadata(controller.metadata)
            publish()
        }
    }

    fun start(context: Context) = handler.post {
        if (manager != null) return@post
        val service = context.getSystemService(MediaSessionManager::class.java)
        val component = ComponentName(context, RelayNotificationListenerService::class.java)
        val epoch = ++generation
        val callback = MediaSessionManager.OnActiveSessionsChangedListener {
            if (generation == epoch && manager === service) reconcile(it.orEmpty())
        }
        runCatching {
            service.addOnActiveSessionsChangedListener(callback, component, handler)
            manager = service
            listener = callback
            reconcile(service.getActiveSessions(component))
        }.onFailure { stop() }
    }
    fun stop() = handler.post {
        generation++
        manager?.let { service -> listener?.let { callback -> runCatching { service.removeOnActiveSessionsChangedListener(callback) } } }
        manager = null; listener = null
        sessions.values.forEach { value ->
            value.publication.stop()
            runCatching { value.controller.unregisterCallback(value.callback) }
        }
        sessions.clear()
        publish()
    }
    private fun reconcile(current: List<MediaController>) {
        val bounded = current.distinctBy { it.sessionToken }.take(16)
        val tokens = bounded.map { it.sessionToken }.toSet()
        sessions.keys.filter { it !in tokens }.forEach { token ->
            sessions.remove(token)?.let { value ->
                value.publication.stop()
                runCatching { value.controller.unregisterCallback(value.callback) }
            }
        }
        bounded.filter { it.sessionToken !in sessions }.forEach { controller ->
            val publication = MediaStatePublication(
                schedule = { task, delay -> handler.postDelayed(task, delay); Unit },
                cancel = { handler.removeCallbacks(it) },
                now = android.os.SystemClock::elapsedRealtime,
                push = ProductSignals::mediaChanged,
            )
            val callback = object : MediaController.Callback() {
                override fun onMetadataChanged(metadata: MediaMetadata?) {
                    val current = sessions[controller.sessionToken]?.takeIf { it.callback === this } ?: return
                    publication.metadataChanged { current.updateMetadata(metadata); publish() }
                }
                override fun onPlaybackStateChanged(state: PlaybackState?) {
                    val current = sessions[controller.sessionToken]?.takeIf { it.callback === this } ?: return
                    publication.playbackChanged(state?.state, state?.position ?: 0, state?.playbackSpeed ?: 0f,
                        state?.lastPositionUpdateTime ?: 0, state?.actions ?: 0,
                        nowMilliseconds = android.os.SystemClock.elapsedRealtime()) {
                        current.playback = state
                        publish()
                    }
                }
                override fun onSessionDestroyed() {
                    val current = sessions[controller.sessionToken]?.takeIf { it.callback === this } ?: return
                    sessions.remove(controller.sessionToken)
                    current.publication.stop()
                    runCatching { current.controller.unregisterCallback(current.callback) }
                    publish()
                    ProductSignals.mediaChanged()
                }
            }
            runCatching { controller.registerCallback(callback, handler) }.onSuccess {
                ProductReadMetrics.mediaMetadata.incrementAndGet()
                val metadata = runCatching { controller.metadata }.getOrNull()
                val playback = runCatching { controller.playbackState }.getOrNull()
                sessions[controller.sessionToken] = Observed(controller, callback, metadata, playback, publication)
            }
        }
        publish()
        ProductSignals.mediaChanged()
    }
}

internal class MediaNotificationCover {
    private var revision: String? = null

    @Synchronized fun read(load: () -> String?) = load().also { revision = it }

    @Synchronized fun changed(mayShowCover: Boolean, load: () -> String?): Boolean {
        val previous = revision
        return (mayShowCover || previous != null) && read(load) != previous
    }
}

internal class MediaTrackChanges(private var last: ProductMediaText.Lines) {
    var count = 0L
        private set

    fun update(track: ProductMediaText.Lines) {
        if (track.title.isBlank() || track == last) return
        last = track
        count++
    }
}

internal class MediaPlaybackChanges {
    private data class Sample(val state: Int?, val position: Long, val speed: Float, val time: Long, val actions: Long)
    private var previous: Sample? = null
    private var lastPush: Long? = null
    var deferredUntil: Long? = null
        private set
    fun changed(state: Int?, position: Long, speed: Float, time: Long, actions: Long = 0,
                nowMilliseconds: Long = time, force: Boolean = false): Boolean {
        val old = previous
        deferredUntil = null
        val structural = old == null || old.state != state || old.speed != speed || old.actions != actions
        if (!force && !structural && old != null) {
            val expected = old.position.toDouble() +
                (if (old.state == 3) (time - old.time).coerceAtLeast(0) * old.speed.toDouble() else 0.0)
            if (kotlin.math.abs(position - expected) < 500) return false
            if (lastPush?.let { nowMilliseconds - it < 1_000 } == true) {
                deferredUntil = lastPush!! + 1_000
                return false
            }
        }
        previous = Sample(state, position, speed, time, actions)
        lastPush = nowMilliseconds
        return true
    }
}

internal class MediaStatePublication(
    private val schedule: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val now: () -> Long,
    private val push: () -> Unit,
) {
    private data class Sample(val state: Int?, val position: Long, val speed: Float, val time: Long, val actions: Long)
    private val playback = MediaPlaybackChanges()
    private var awaitingCommandCallback = false
    private var latest: Sample? = null
    private var scheduled = false
    private var stopped = false
    private val delivery = Runnable {
        scheduled = false
        if (!stopped) latest?.let { sample ->
            val changed = playback.changed(sample.state, sample.position, sample.speed, sample.time, sample.actions, now())
            if (changed) publish() else deferPush()
        }
    }
    fun commandDispatched(update: () -> Unit) {
        if (stopped) return
        update()
        awaitingCommandCallback = true
        publish()
    }
    fun metadataChanged(update: () -> Unit) {
        if (stopped) return
        update(); awaitingCommandCallback = true; publish()
    }
    fun playbackChanged(state: Int?, position: Long, speed: Float, time: Long, actions: Long,
                        nowMilliseconds: Long = now(), update: () -> Unit) {
        if (stopped) return
        update()
        latest = Sample(state, position, speed, time, actions)
        val changed = playback.changed(state, position, speed, time, actions, nowMilliseconds,
            force = awaitingCommandCallback)
        awaitingCommandCallback = false
        if (changed) publish() else deferPush()
    }
    private fun publish() {
        clearDelivery()
        push()
    }
    private fun deferPush() {
        val deadline = playback.deferredUntil
        if (deadline == null) { clearDelivery(); return }
        if (!scheduled) {
            scheduled = true
            schedule(delivery, (deadline - now()).coerceAtLeast(0))
        }
    }
    private fun clearDelivery() {
        if (scheduled) cancel(delivery)
        scheduled = false
    }
    fun stop() {
        stopped = true
        clearDelivery()
        latest = null
    }
}
