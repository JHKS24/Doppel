package local.androidrelay.companion.relay

internal class ReverseScreenMediaInbox(val resource: String) {
    private var sequence = 0L; private var ended = false
    private var receiver: ((ByteArray) -> Boolean)? = null
    private var closeReceiver: (() -> Unit)? = null
    private val records = mutableListOf<ByteArray>()
    private val reordered = java.util.TreeMap<Long, GatewayProtocol.Media>()
    var bufferedBytes = 0; private set
    val gapSequence: Long? get() = if (reordered.isEmpty()) null else sequence
    fun receive(media: GatewayProtocol.Media, retain: Boolean, byteBudget: Int): Boolean {
        require(media.resource == resource && media.lane == 0 && media.sequence >= sequence && !ended && !reordered.containsKey(media.sequence)) { "sequence" }
        if (media.sequence > sequence) {
            if (records.size + reordered.size >= 256 || media.bytes.size > byteBudget) return false
            reordered[media.sequence] = media; bufferedBytes += media.bytes.size
            return true
        }
        var remaining = byteBudget
        val before = bufferedBytes
        if (!deliver(media, retain, remaining)) return false
        remaining -= bufferedBytes - before
        while (!ended) {
            val next = reordered.remove(sequence) ?: break
            bufferedBytes -= next.bytes.size
            val retainedBefore = bufferedBytes
            if (!deliver(next, retain, remaining + next.bytes.size)) return false
            remaining += next.bytes.size - (bufferedBytes - retainedBefore)
        }
        return true
    }
    private fun deliver(media: GatewayProtocol.Media, retain: Boolean, byteBudget: Int): Boolean {
        sequence++; ended = media.end
        if (media.end) { discard(); return true }
        val owner = receiver
        if (owner != null) return owner(media.bytes)
        else if (retain) {
            if (records.size + reordered.size >= 256 || media.bytes.size > byteBudget) return false
            records.add(media.bytes); bufferedBytes += media.bytes.size
        }
        return true
    }
    fun bind(offer: (ByteArray) -> Boolean, close: () -> Unit): Boolean {
        if (ended) { close(); discard(); return false }
        receiver = offer; closeReceiver = close
        val accepted = records.all(offer)
        bufferedBytes -= records.sumOf { it.size }; records.clear(); return accepted
    }
    fun discard() { closeReceiver?.invoke(); receiver = null; closeReceiver = null; records.clear(); reordered.clear(); bufferedBytes = 0 }
    val hasEnded get() = ended
}
