package local.androidrelay.companion.bridge
import java.util.concurrent.atomic.AtomicBoolean
internal class BridgeStatusSignal(private val queue: (() -> Unit) -> Unit, private val publish: () -> Unit) {
 private val dirty=AtomicBoolean()
 private val closed=AtomicBoolean()
 fun changed() {
  if (closed.get() || !dirty.compareAndSet(false,true)) return
  try { queue { dirty.set(false); if(!closed.get()) publish() } }
  catch(error: java.util.concurrent.RejectedExecutionException) { dirty.set(false) }
 }
 fun close() { closed.set(true) }
}
