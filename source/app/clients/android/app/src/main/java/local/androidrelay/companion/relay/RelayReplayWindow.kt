package local.androidrelay.companion.relay

class RelayReplayWindow(private val capacity: Int = 2_048) {
    private val ids = linkedSetOf<String>()

    @Synchronized
    fun accept(id: String, sentAt: Long, now: Long = System.currentTimeMillis()): Boolean {
        if (sentAt < now - MAXIMUM_PAST || sentAt > now + MAXIMUM_FUTURE || !ids.add(id)) return false
        while (ids.size > capacity.coerceAtLeast(32)) ids.remove(ids.first())
        return true
    }

    companion object {
        const val MAXIMUM_PAST = 10 * 60 * 1_000L
        const val MAXIMUM_FUTURE = 2 * 60 * 1_000L
    }
}

internal class V2ReplayWindow {
    var highest: ULong? = null
        private set
    private val words = LongArray(64)
    fun permits(counter: ULong): Boolean {
        val top = highest ?: return true
        if(counter > top)return true
        if(top-counter >= 4096uL)return false
        return words[((counter%4096u)/64u).toInt()] and (1L shl (counter%64u).toInt()) == 0L
    }
    fun commit(counter: ULong) {
        val top = highest
        if(top != null && counter > top) {
            if(counter-top >= 4096uL)words.fill(0)
            else { var c=top+1u; while(c<=counter) { val i=((c%4096u)/64u).toInt(); words[i] = words[i] and (1L shl (c%64u).toInt()).inv(); c++ } }
        }
        if(top == null || counter > top) highest=counter
        val i=((counter%4096u)/64u).toInt(); words[i] = words[i] or (1L shl (counter%64u).toInt())
    }
}
