package local.androidrelay.companion.bridge

import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.*

internal class NearCallAnnouncements(private val route: String, private val session: () -> RelayPhoneSession,
    private val permitted: () -> Boolean, private val read: () -> V2Event,
    private val later: (Long, () -> Unit) -> Unit = ::schedule) {
    private val pass = RelayPublicationPass(RelayPublicationHealth::failed)

    fun changed(event: V2Event) = announce { event }
    fun routeSelected() { if (session().paths?.isCurrent(route) == true) announce(read) }

    private fun reaches(session: RelayPhoneSession): Boolean {
        val current = session.paths?.current
        return permitted() && session.ready && (current == null || current == route) &&
            "sequencedSnapshots" in session.channel.negotiatedCapabilities
    }
    private fun announce(event: () -> V2Event) {
        val session = session()
        if (!reaches(session)) return
        session.queues.event {
            if (!reaches(session)) return@event
            var refused = false
            pass.run(V2Domain.CALLS) {
                val value = event().forCapabilities(session.channel.negotiatedCapabilities)
                refused = !session.send(V2JSON.encode(value.copy(observation = RelayObservations.publisher.delivery(
                    value.observation, android.os.SystemClock.elapsedRealtime(), false))), V2RecordKind.EVENT, RelaySendPriority.EVENT)
                check(!refused) { "busy" }
            }
            if (refused) later(RETRY_MILLISECONDS) { announce(read) }
        }
    }

    companion object {
        const val RETRY_MILLISECONDS = 250L
        private val timer = Executors.newSingleThreadScheduledExecutor { task ->
            Thread(task, "near-call-announcements").apply { isDaemon = true }
        }
        private fun schedule(delay: Long, task: () -> Unit) { timer.schedule(task, delay, TimeUnit.MILLISECONDS) }
    }
}
