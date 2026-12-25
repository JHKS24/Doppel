package local.androidrelay.companion.relay

import android.content.Context
import java.net.Socket
import java.net.InetSocketAddress
import local.androidrelay.companion.adb.RetainedShellBrokerOwner
import local.androidrelay.companion.adb.RetainedShellProtocol
import local.androidrelay.companion.guard.GuardClient
import local.androidrelay.companion.protocolv2.*
import org.json.JSONObject
import java.io.Closeable
import java.nio.ByteBuffer
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal class GatewayGuard(private val context: Context, private val admitted: () -> Boolean = { false },
    private val shellApproved: () -> Boolean = { false },
    private val prepareRemote: () -> java.util.concurrent.CompletableFuture<JSONObject> = {
        GuardClient.callAsync(context, "prepareRemote")
    }, private val stopRemote: (String) -> Unit = { GuardClient.call(context, "stop", it); Unit }) : PhoneGateway.Resource {
    private val owned = CopyOnWriteArrayList<Closeable>()
    private val closed = AtomicBoolean()
    private val completion = GatewayGuardCompletion { close() }
    private val session = AtomicReference<String?>()
    private var socket: Socket? = null
    private var protocol: GatewayGuardProtocol? = null
    private val commands = RelayTargetQueues(RelayExecution.gatewayReaders)
    private fun <T : Closeable> own(value: T): T {
        owned.add(value)
        if (closed.get()) { value.close(); error("cancelled") }
        return value
    }
    private fun config(value: JSONObject): ByteArray {
        val body = value.toString().toByteArray(Charsets.UTF_8)
        return ByteBuffer.allocate(body.size + 4).putInt(body.size).put(body).array()
    }
    private fun begin(ready: JSONObject) {
        try {
            val id = ready.getString("session")
            session.set(id)
            if (closed.get()) { stopSession(); error("cancelled") }
            val token = ByteArray(32).also(java.security.SecureRandom()::nextBytes)
            val body = config(JSONObject().put("session", id)
                .put("gatewayToken", token.joinToString("") { "%02x".format(it) })
                .put("physicalRoot", ready.optBoolean("physicalRootProbe")))
            val child = RetainedShellBrokerOwner.open(context, RetainedShellProtocol.GUARD, body, { !closed.get() && admitted() }, owner = { own(it) }, callerApproval = shellApproved)
            val announced = java.util.concurrent.CompletableFuture<Int>()
            RelayExecution.gatewayReaders.execute {
                try {
                    val output = StringBuilder()
                    child.read { chunk ->
                        if (!announced.isDone) {
                            check(output.length + chunk.size <= 8192) { "size" }
                            output.append(String(chunk, Charsets.UTF_8))
                            Regex("\\{\"gatewayPort\":([0-9]{1,5})\\}").find(output)?.groupValues?.get(1)?.toInt()?.let {
                                require(it in 1..65535) { "invalid" }; announced.complete(it)
                            }
                        }
                        false
                    }
                } catch (_: Exception) { } finally {
                    announced.completeExceptionally(IllegalStateException("unavailable")); completion.helperEnded()
                }
            }
            val peer = own(Socket())
            peer.connect(InetSocketAddress("127.0.0.1", announced.get(6, TimeUnit.SECONDS)), 2000)
            peer.tcpNoDelay = true; peer.soTimeout = 20000
            GatewayGuardProtocol.authenticate(peer.inputStream, peer.outputStream, token)
            socket = peer
            protocol = GatewayGuardProtocol(peer.inputStream, peer.outputStream)
        } catch (error: Exception) { throw error }
    }
    override fun guardAsync(command: V2GatewayOperation, completed: (Result<V2GatewayResult>) -> Unit) {
        val cancelled = { completed(Result.failure(IllegalStateException("cancelled"))) }
        if (!commands.submit("cover", cancelled) { done ->
            fun finish(ready: JSONObject?, error: Throwable?) {
                RelayExecution.gatewayReaders.execute {
                    try { completed(runCatching {
                        if (error != null) throw error
                        if (ready != null) begin(ready)
                        exchange(command)
                    }) } finally { done() }
                }
            }
            if (command.operation == V2HelperOperation.GUARDACQUIRE && command.resourceID == null)
                prepareRemote().whenComplete(::finish)
            else finish(null, null)
        }) cancelled()
    }
    override fun guard(command: V2GatewayOperation): V2GatewayResult {
        if (command.operation == V2HelperOperation.GUARDACQUIRE && command.resourceID == null) begin(GuardClient.call(context, "prepareRemote"))
        return exchange(command)
    }
    private fun exchange(command: V2GatewayOperation): V2GatewayResult {
        check(!closed.get()) { "unavailable" }
        socket?.soTimeout = if (command.operation == V2HelperOperation.GUARDACQUIRE) 20000 else 4000
        return completion.exchange(command, {
            val reply = checkNotNull(protocol) { "not_found" }.exchange(command)
            if (reply.guardPhase == V2GuardPhase.RELEASED) {
                socket?.close()
                socket = null
            }
            reply
        }) {
            val child = RetainedShellBrokerOwner.open(context, RetainedShellProtocol.GUARD_RELEASE,
                config(JSONObject().put("session", session.get()).put("action", command.parameters["action"])),
                { !closed.get() && admitted() }, owner = { own(it) }, callerApproval = shellApproved)
            val deadline = timer.schedule({ child.close() }, 3, TimeUnit.SECONDS)
            val output = StringBuilder()
            try { child.read { check(output.length + it.size <= 1024) { "size" }; output.append(String(it, Charsets.UTF_8)); false } }
            finally { deadline.cancel(false); child.close() }
            check(JSONObject(output.toString()).optBoolean("ok")) { "unavailable" }
        }
    }
    override fun prepare(command: V2GatewayOperation) { error("unsupported_operation") }
    override fun start(emit: (Int, ByteArray, Boolean) -> Boolean) { error("unsupported_operation") }
    override fun control(bytes: ByteArray) { error("unsupported_operation") }
    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        commands.close()
        owned.forEach { runCatching { it.close() } }; owned.clear()
        stopSession()
    }
    private fun stopSession() {
        session.getAndSet(null)?.let { id -> timer.execute { runCatching { stopRemote(id) } } }
    }
    companion object {
        private val timer = Executors.newScheduledThreadPool(2) { Thread(it, "gateway-guard-deadline").apply { isDaemon = true } }
    }
}
