package local.androidrelay.companion.product.v4

import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import local.androidrelay.companion.UiText
import local.androidrelay.companion.maccontrol.MacArtworkSize
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.maccontrol.MacControlRemoteError
import local.androidrelay.companion.maccontrol.MacControlReply
import local.androidrelay.companion.maccontrol.MacControlUiState
import local.androidrelay.companion.maccontrol.MacMediaInput
import local.androidrelay.companion.maccontrol.MacMediaObservationLease
import local.androidrelay.companion.maccontrol.MacMediaPlayer
import local.androidrelay.companion.product.MacMediaOutputs
import local.androidrelay.companion.product.MacMediaPresentation

internal interface V4PlayerLink {
    val now: Long
    fun read(reply: (MacControlReply?) -> Unit)
    fun send(input: MacMediaInput, reply: (MacControlReply?) -> Unit)
    fun later(ms: Long, task: Runnable)
    fun cancel(task: Runnable)

    class Mac : V4PlayerLink {
        private val handler = Handler(Looper.getMainLooper())
        override val now get() = SystemClock.elapsedRealtime()
        override fun read(reply: (MacControlReply?) -> Unit) = MacControlClient.mediaState(MacArtworkSize.PLAYER, reply)
        override fun send(input: MacMediaInput, reply: (MacControlReply?) -> Unit) = MacControlClient.mediaCommand(input, MacArtworkSize.PLAYER, reply)
        override fun later(ms: Long, task: Runnable) { handler.postDelayed(task, ms) }
        override fun cancel(task: Runnable) = handler.removeCallbacks(task)
    }
}

internal data class V4SongMark(val id: String, val revision: String?)

internal class V4PlayerDesk(
    private val link: V4PlayerLink,
    private val changed: () -> Unit,
    private val refused: (words: String, turned: Boolean) -> Unit,
) {
    private class Order(val operation: String, val place: Double? = null, val song: V4SongMark? = null) {
        val turns get() = operation == "next" || operation == "previous"
        val runs get() = operation == "play" || operation == "pause"
    }

    val outputs = MacMediaOutputs()
    private val lease = MacMediaObservationLease()
    private val orders = ArrayDeque<Order>()
    private val poll = Runnable { refresh() }
    private val send = Runnable { sendPlace() }
    private var takenAt = 0L
    private var loaded = false
    private var chosen: String? = null
    private var wantsPlaying: Boolean? = null
    private var wantsPlace: Double? = null
    private var wantsPlaceAt = 0L
    private var unsent: Order? = null
    var mac = MacControlUiState(message = "")
        private set
    var players: List<MacMediaPlayer> = emptyList()
        private set
    var player: MacMediaPlayer? = null
        private set
    var working = false
        private set
    var turning = false
        private set

    val playing get() = wantsPlaying ?: (player?.playing == true)
    val keys get() = V4PlayerKey.of(player)
    val timed get() = player?.supports("seek") == true && !idle
    val idle get() = player?.let(V4Songs::idle) == true
    val length get() = player?.duration ?: 0.0
    val choices get() = V4Songs.choices(players)
    val mark get() = player?.let { V4SongMark(it.id, it.revision) }
    val session get() = mac.connected && mac.supported
    val status get() = MacMediaPresentation.status(null, mac.connected, mac.mediaSupported, loaded, player)
        ?: if (idle) UiText.text(MacMediaPresentation.NOTHING) else null
    val trouble get() = lease.failure
    private val usable get() = mac.connected && mac.mediaSupported

    fun seed(players: List<MacMediaPlayer>, at: Long, chosen: String?) {
        this.chosen = chosen
        if (players.isNotEmpty()) take(players, at)
    }

    fun start() {
        working = true
        if (!lease.active) lease.resume()
        refresh()
    }

    fun stop() {
        working = false
        sendPlace()
        link.cancel(poll)
        stopIfDrained()
    }

    private fun stopIfDrained() {
        if (orders.isNotEmpty() || lease.busy) return
        lease.pause()
        forget()
    }

    fun observe(next: MacControlUiState): Boolean {
        val routed = lease.route(if (next.connected) next.connectionToken else "")
        val ready = usable
        if (routed) {
            val known = mac.connected
            forget()
            if (known || !next.connected) {
                players = emptyList()
                player = null
                loaded = false
            }
        }
        mac = next
        changed()
        if (routed || !loaded || usable && !ready) refresh()
        return outputs.observe(next)
    }

    fun choose(id: String) {
        if (player?.id == id) return
        lease.beginMutation()
        chosen = id
        forget()
        select()
        changed()
        refresh()
    }

    fun place(): Double {
        val player = player ?: return 0.0
        val held = wantsPlace
        val from = held ?: player.position ?: 0.0
        val rate = player.playbackRate?.takeIf { it > 0 } ?: 1.0
        val passed = if (playing) (link.now - if (held == null) takenAt else wantsPlaceAt).coerceAtLeast(0) / 1_000.0 * rate else 0.0
        return (from + passed).coerceIn(0.0, length.coerceAtLeast(0.0))
    }

    fun toggle() {
        val next = !playing
        want(place())
        wantsPlaying = next
        orders.removeAll { it.runs }
        order(Order(if (next) "play" else "pause"))
    }

    fun turn(direction: Int, restart: Boolean = false) {
        val player = player ?: return
        val operation = if (direction > 0) "next" else if (restart) V4Songs.previous(player, place()) else "previous"
        if (operation == "seek") { move(0.0); return }
        dropPlace()
        want(0.0)
        turning = true
        order(Order(operation))
    }

    fun turns(direction: Int, restart: Boolean = false): Boolean {
        val player = player ?: return false
        return if (direction > 0) player.supports("next") else player.supports("previous") &&
            (!restart || V4Songs.previous(player, place()) == "previous")
    }

    fun move(to: Double, song: V4SongMark? = mark) {
        if (song == null || song != mark) return changed()
        want(to.coerceIn(0.0, length))
        dropPlace()
        order(Order("seek", wantsPlace, song))
    }

    fun jump(seconds: Int): Double {
        val from = place()
        val target = V4Jump.land(from, seconds, length)
        aim(target)
        return target - from
    }

    fun aim(to: Double) {
        if (!timed) return
        want(to)
        unsent = Order("seek", to, mark)
        link.cancel(send)
        link.later(V4Jump.SEND_MS, send)
        changed()
    }

    fun refresh() {
        link.cancel(poll)
        if (!working || lease.reading || lease.busy || !usable) return
        lease.reading = true
        val asked = lease.epoch
        link.read { reply ->
            if (!lease.observed(asked, reply?.ok == true,
                    UiText.text(if (reply?.error == MacControlRemoteError.PERMISSION_DENIED) "Mac에서 자동화 권한을 허용해 주세요" else "미디어 상태 확인 실패"))) return@read
            lease.reading = false
            if (reply?.ok == true) {
                take(reply.state?.mediaPlayers?.value.orEmpty())
                if (orders.isEmpty() && unsent == null) forget()
            }
            changed()
            later()
        }
    }

    private fun sendPlace() {
        val held = unsent ?: return
        dropPlace()
        if (held.song == mark) order(held) else changed()
    }

    private fun dropPlace() {
        link.cancel(send)
        unsent = null
        orders.removeAll { it.operation == "seek" }
    }

    private fun want(at: Double) {
        wantsPlace = at
        wantsPlaceAt = link.now
    }

    private fun order(order: Order) {
        orders.addLast(order)
        next()
        changed()
    }

    private fun next() {
        if (lease.busy || !lease.active) return
        val order = orders.removeFirstOrNull() ?: return
        if (order.song != null && order.song != mark) return next()
        val shown = player
        val revision = shown?.revision
        if (shown == null || revision == null || !usable || !shown.supports(order.operation)) {
            forget()
            return
        }
        lease.beginMutation()
        lease.busy = true
        link.cancel(poll)
        val asked = lease.epoch
        link.send(MacMediaInput(shown.id, revision, order.operation, order.place?.coerceIn(0.0, length))) { reply ->
            if (!lease.observed(asked, true, null)) return@send
            lease.busy = false
            if (reply?.ok == true) {
                take(reply.state?.mediaPlayers?.value.orEmpty())
                while (orders.firstOrNull()?.let { it.turns && player?.supports(it.operation) == false } == true) orders.removeFirst()
                val still = order.turns && player?.revision == shown.revision
                if (player?.id != shown.id || !still && orders.isEmpty() && unsent == null) forget()
                else if (!still && orders.none { it.turns }) turning = false
                next()
                changed()
                if (!working) return@send stopIfDrained()
                if (!lease.busy) later(still)
            } else {
                forget()
                if (!working) return@send stopIfDrained()
                refused(UiText.text(when {
                    reply == null -> "Mac이 응답하지 않아요"
                    reply.error == MacControlRemoteError.STALE -> "곡이 바뀌었어요. 다시 확인해 주세요"
                    else -> "재생을 조작하지 못했어요. 다시 시도해 주세요."
                }), order.turns)
                changed()
                refresh()
            }
        }
    }

    private fun take(next: List<MacMediaPlayer>, at: Long = link.now) {
        players = next
        takenAt = at
        loaded = true
        select()
        dropMoved()
    }

    private fun dropMoved() {
        val now = mark
        val moved = unsent?.let { it.song != now } == true || orders.any { it.song != null && it.song != now }
        if (!moved) return
        dropPlace()
        wantsPlace = null
    }

    private fun select() {
        player = players.firstOrNull { it.id == chosen && it.error != MacControlRemoteError.UNSUPPORTED }
            ?: MacMediaPresentation.initialPlayer(V4Songs.choices(players))
        chosen = player?.id ?: chosen
    }

    private fun forget() {
        orders.clear()
        link.cancel(send)
        unsent = null
        wantsPlaying = null
        wantsPlace = null
        turning = false
    }

    private fun later(soon: Boolean = false) {
        link.cancel(poll)
        if (!lease.active) return
        if (soon) return link.later(SOONEST_MS, poll)
        val rate = player?.playbackRate?.takeIf { it > 0 } ?: 1.0
        val left = if (playing && length > 0) ((length - place()) / rate * 1_000).toLong() + AFTER_END_MS else POLL_MS
        link.later(left.coerceIn(SOONEST_MS, POLL_MS), poll)
    }

    private companion object {
        const val POLL_MS = 2_000L
        const val SOONEST_MS = 500L
        const val AFTER_END_MS = 300L
    }
}
