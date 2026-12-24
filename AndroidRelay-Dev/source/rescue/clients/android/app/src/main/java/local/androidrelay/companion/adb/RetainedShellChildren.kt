package local.androidrelay.companion.adb

import java.io.Closeable
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

internal class RetainedShellChildren(private val ownerUid: Int, private val nonce: String) {
    class Ticket internal constructor(val id: String) {
        internal var child: Closeable? = null
        internal var cancelled = false
        private val completed = CountDownLatch(1)
        internal fun complete() = completed.countDown()
        fun awaitCompletion() = completed.await()
        internal fun awaitCompletion(milliseconds: Long) = completed.await(milliseconds, TimeUnit.MILLISECONDS)
    }
    private val children = linkedMapOf<String, Ticket>()
    private var retired = false
    private var preservedUpdate: Ticket? = null
    private val consumed = java.util.TreeMap<Long, Long>()
    @Synchronized fun authorize(uid: Int, token: String) {
        check(!retired && uid == ownerUid && token == nonce) { "owner_only" }
    }
    private fun used(sequence: Long) = consumed.floorEntry(sequence)?.value?.let { it >= sequence } == true
    private fun consume(sequence: Long) {
        check(!used(sequence)) { "replay" }
        var first = sequence
        var last = sequence
        consumed.floorEntry(sequence)?.let {
            if (it.value < Long.MAX_VALUE && it.value + 1 == sequence) {
                first = it.key; consumed.remove(it.key)
            }
        }
        consumed.ceilingEntry(sequence)?.let {
            if (sequence < Long.MAX_VALUE && it.key == sequence + 1) {
                last = it.value; consumed.remove(it.key)
            }
        }
        consumed[first] = last
    }
    @Synchronized fun reserve(uid: Int, token: String, id: String): Ticket {
        authorize(uid, token)
        val sequence = RetainedShellProtocol.child(id)
        check(id !in children) { "busy" }
        consume(sequence)
        return Ticket(id).also { children[id] = it }
    }
    fun publish(ticket: Ticket, child: Closeable): Boolean {
        val accepted = synchronized(this) {
            if (retired || children[ticket.id] !== ticket) false
            else { ticket.child = child; !ticket.cancelled }
        }
        if (!accepted) child.close()
        return accepted
    }
    fun close(uid: Int, token: String, id: String) {
        val child = synchronized(this) {
            authorize(uid, token)
            val sequence = RetainedShellProtocol.child(id)
            val ticket = children[id]
            if (ticket == null) {
                if (!used(sequence)) consume(sequence)
                null
            } else { ticket.cancelled = true; ticket.child }
        }
        child?.close()
    }
    fun failed(ticket: Ticket) {
        val child = synchronized(this) {
            if (children[ticket.id] !== ticket) return
            children.remove(ticket.id)?.child
        }
        child?.close()
        ticket.complete()
    }
    fun retire() { retireAndCollect() }
    fun retireAndCollect(preserve: Ticket? = null): List<Ticket> {
        val closing = synchronized(this) {
            if (retired) {
                if (preserve != null || preservedUpdate == null) return emptyList()
                listOf(checkNotNull(preservedUpdate)).also { preservedUpdate = null;it.forEach { ticket -> ticket.cancelled = true } }
            } else {
                require(preserve == null || children[preserve.id] === preserve) { "owner_only" }
                retired = true;preservedUpdate = preserve
                children.values.filter { it !== preserve }.also { tickets -> tickets.forEach { it.cancelled = true } }
            }
        }
        closing.forEach { ticket -> ticket.child?.let { runCatching { it.close() } } }
        return closing
    }
    @Synchronized fun current(ticket: Ticket) = !retired && !ticket.cancelled && children[ticket.id] === ticket
    @Synchronized fun lookup(uid: Int, token: String, id: String): Closeable? {
        authorize(uid, token)
        return children[id]?.takeIf { !it.cancelled }?.child
    }
    @Synchronized fun snapshot(): List<Closeable> = children.values.mapNotNull { it.child }
    @Synchronized fun pendingCompletion(): List<Ticket> = children.values.toList()
    @Synchronized fun activeCount() = children.size
    @Synchronized fun sequenceMemoryCount() = consumed.size
}
