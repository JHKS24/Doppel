package local.androidrelay.companion.product
import android.media.session.PlaybackState
internal object ProductMediaDispatch {
 enum class Plan { DIRECT, TOGGLE, ALREADY }
 fun isPlaying(state: Int?) = state == PlaybackState.STATE_PLAYING
 fun plan(action: String, actions: Long, state: Int?): Plan {
  val required = when(action) { "play" -> PlaybackState.ACTION_PLAY; "pause" -> PlaybackState.ACTION_PAUSE; "next" -> PlaybackState.ACTION_SKIP_TO_NEXT; "previous" -> PlaybackState.ACTION_SKIP_TO_PREVIOUS; "seek" -> PlaybackState.ACTION_SEEK_TO; else -> error("unsupported") }
  if (actions and required != 0L) return Plan.DIRECT
  check(action in setOf("play", "pause") && actions and PlaybackState.ACTION_PLAY_PAUSE != 0L) { "unsupported" }
  return if (isPlaying(state) == (action == "play")) Plan.ALREADY else Plan.TOGGLE
 }
}
internal object OptionalMediaBinding {
 fun <T> run(bind: () -> Boolean, awaitReady: () -> Boolean, unbind: () -> Unit, bindingDenied: () -> Unit = {}, command: () -> T): T {
  val bound = try { bind() } catch (_: SecurityException) { bindingDenied(); false }
  try { if (bound) awaitReady(); return command() }
  finally { if(bound) unbind() }
 }
}
