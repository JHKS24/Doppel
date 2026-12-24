package local.androidrelay.companion.protocolv2

import local.androidrelay.companion.relay.V2ReplayWindow
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

object V2Capabilities {
    const val SECURE = "secureSessionV2"
    const val READ_DELTA = "readDeltaV1"
    const val REFUSAL_NAMES = "refusalNamesV1"
    const val TRAFFIC_EPOCH = "trafficKeyEpochV1"
    const val MAC_FIND = "macFindV1"
    const val MAC_SYSTEM_MEDIA = "macSystemMediaV1"
    const val MAC_MEDIA_ARTWORK = "macMediaArtworkV1"
    const val MAC_PERMISSION_STATE = "macPermissionStateV1"
    const val GUARD_REASONS = "remoteGuardReasonsV1"
    const val RELAY_CONTROL_SOCKET = "relayControlSocketV1"
    const val RELIABLE_VIDEO_LANE = "reliableVideoLaneV1"
    const val RELAY_REBOOTSTRAP = "relayRebootstrapV1"
    const val RETAINED_SELF_UPDATE = "retainedSelfUpdateV2"
    val known = setOf("phoneNumberIdentityV1","phoneHoldV1","remoteResumeV1",TRAFFIC_EPOCH,SECURE,RELAY_REBOOTSTRAP,RETAINED_SELF_UPDATE,"sequencedSnapshots","pagedLists","bulkV2","relayPresence","typedDiagnostics","messageFieldsV2","notificationFieldsV2", "notificationRetentionV1","latencyProbeV1","clipboardResultsV2","bluetoothAudioV2","callFieldsV2","contactsRevisionV2","mmsLimitsV2", "helperGatewayV2", "helperSyncV1", "helperSyncV1Minor1", "helperSyncV1Minor2", "remoteGuardV1", "screenAdaptationV1", "screenResolutionV1", "updateCleanupV1", "catalogFolderFailuresV1", "macControlV1", "macTrackpadV1", "macMediaV1", "macNotificationsV1", "doppChatV1", "phoneFeatureEnableV1", "phoneMediaRangesV1", "contentSyncSettingsV1", local.androidrelay.companion.relay.NativeLANPromotion.CAPABILITY, RealtimeScreenV2Adapter.CAPABILITY, local.androidrelay.companion.relay.GatewayRealtimeControl.CAPABILITY, "compositedCaptureV1", "independentVideoV1", "reverseScreenV1", "reverseScreenInputV1", "galaxyWebcamV1", "phoneControlV1", "adbUserEnableV1", "connectionDebuggingV1", "wirelessAdbRestoreConsentV1")
        .plus(local.androidrelay.companion.relay.InputCoordinateTrace.CAPABILITY)
        .plus(local.androidrelay.companion.relay.ResumableVideo.CAPABILITY)
        .plus("helperSyncV1Minor3")
        .plus(RealtimeScreenV2Adapter.BITRATE_CAPABILITY)
        .plus(local.androidrelay.companion.relay.ScreenVideoSuspension.CAPABILITY)
        .plus(local.androidrelay.companion.relay.ScreenVideoSuspension.OWNER_CAPABILITY)
        .plus(MAC_SYSTEM_MEDIA)
        .plus(MAC_MEDIA_ARTWORK)
        .plus(MAC_PERMISSION_STATE)
        .plus(MAC_FIND)
        .plus(setOf(GUARD_REASONS, RELAY_CONTROL_SOCKET, RELIABLE_VIDEO_LANE, READ_DELTA, REFUSAL_NAMES))
        .plus(local.androidrelay.companion.permissions.PermissionRequestContract.CAPABILITY)
        .plus(local.androidrelay.companion.relay.ReverseScreenText.CAPABILITY)
        .plus(local.androidrelay.companion.relay.RelayNativeReadySignal.CAPABILITY)
        .plus(local.androidrelay.companion.relay.NativeLANPromotion.ATTACHMENT_CAPABILITY)
        .plus(local.androidrelay.companion.maccontrol.MacControlPolicy.QUICK_CONTROLS_CAPABILITY)
        .plus(local.androidrelay.companion.product.DoppReminders.CAPABILITY)
        .plus(local.androidrelay.companion.maccontrol.ClipboardHistoryQuery.CAPABILITY)
    fun negotiate(mac: V2Hello, phone: V2Hello): List<String> {
        mac.validate(); phone.validate()
        require(mac.role == V2Role.MAC && phone.role == V2Role.PHONE && mac.pairingID == phone.pairingID)
        require(maxOf(mac.versions.min,phone.versions.min) <= 2 && minOf(mac.versions.max,phone.versions.max) >= 2L) { "unsupported_version" }
        val values = mac.capabilities.intersect(phone.capabilities.toSet()).intersect(known)
            .minus(V2CapabilityOffer.extensionOnly).toMutableSet()
        if (mac.extendedCapabilities != null && phone.extendedCapabilities != null) {
            values.addAll(mac.extendedCapabilities.intersect(phone.extendedCapabilities.toSet()).intersect(known))
        }
        require("inputCoordinateTraceV1" !in values || "helperGatewayV2" in values) { "capability_required" }
        require("screenVideoSuspensionV1" !in values || "helperGatewayV2" in values) { "capability_required" }
        require("screenVideoOwnerSuspensionV1" !in values || "helperGatewayV2" in values) { "capability_required" }
        require(SECURE in values) { "capability_required" }
        require("screenVideoResumeV1" !in values || values.containsAll(setOf("helperGatewayV2", "screenAdaptationV1", "screenResolutionV1"))) { "capability_required" }
        require("doppChatV1" !in values || "macControlV1" in values) { "capability_required" }
        require(local.androidrelay.companion.maccontrol.ClipboardHistoryQuery.CAPABILITY !in values || "macControlV1" in values) { "capability_required" }
        require("phoneFeatureEnableV1" !in values || "macControlV1" in values) { "capability_required" }
        require(MAC_FIND !in values || "macControlV1" in values) { "capability_required" }
        require(MAC_SYSTEM_MEDIA !in values || values.containsAll(setOf("macControlV1", "macMediaV1"))) { "capability_required" }
        require(MAC_MEDIA_ARTWORK !in values || MAC_SYSTEM_MEDIA in values) { "capability_required" }
        require(MAC_PERMISSION_STATE !in values || "macControlV1" in values) { "capability_required" }
        require(local.androidrelay.companion.permissions.PermissionRequestContract.CAPABILITY !in values || "macControlV1" in values) { "capability_required" }
        require("reverseScreenV1" !in values || values.containsAll(listOf("helperGatewayV2", "independentVideoV1"))) { "capability_required" }
        require("reverseScreenInputV1" !in values || "reverseScreenV1" in values) { "capability_required" }
        require("reverseScreenTextV1" !in values || "reverseScreenInputV1" in values) { "capability_required" }
        require("galaxyWebcamV1" !in values || values.containsAll(setOf("helperGatewayV2", "independentVideoV1"))) { "capability_required" }
        val ordered = setOf("pagedLists","messageFieldsV2","notificationFieldsV2", "notificationRetentionV1","bluetoothAudioV2","callFieldsV2","contactsRevisionV2")
        require(values.intersect(ordered).isEmpty() || "sequencedSnapshots" in values) { "capability_required" }
        require("bluetoothAudioV2" !in values || "callFieldsV2" in values) { "capability_required" }
        require("catalogFolderFailuresV1" !in values || "pagedLists" in values) { "capability_required" }
        require(RealtimeScreenV2Adapter.CAPABILITY !in values || "helperGatewayV2" in values) { "capability_required" }
        require("helperSyncV1Minor1" !in values || "helperSyncV1" in values) { "capability_required" }
        require("helperSyncV1Minor2" !in values || "helperSyncV1Minor1" in values) { "capability_required" }
        require("helperSyncV1Minor3" !in values || "helperSyncV1Minor2" in values) { "capability_required" }
        require("independentVideoV1" !in values || values.containsAll(setOf("helperGatewayV2", "screenAdaptationV1", "screenResolutionV1"))) { "capability_required" }
        require(local.androidrelay.companion.relay.GatewayRealtimeControl.CAPABILITY !in values || RealtimeScreenV2Adapter.CAPABILITY in values) { "capability_required" }
        require("compositedCaptureV1" !in values || RealtimeScreenV2Adapter.CAPABILITY in values) { "capability_required" }
        require(RETAINED_SELF_UPDATE !in values || "helperGatewayV2" in values) { "capability_required" }
        require(local.androidrelay.companion.relay.RelayNativeReadySignal.CAPABILITY !in values || "helperGatewayV2" in values) { "capability_required" }
        require("notificationRetentionV1" !in values || "notificationFieldsV2" in values) { "capability_required" }
        return values.sorted()
    }
}

class V2KeyMaterial internal constructor(
    internal val sessionID: ByteArray, internal val transcriptHash: ByteArray,
    internal val macKey: ByteArray, internal val phoneKey: ByteArray,
    internal val macIV: ByteArray, internal val phoneIV: ByteArray,
    internal val macFinished: ByteArray, internal val phoneFinished: ByteArray,
) {
    fun erase() { listOf(macKey,phoneKey,macIV,phoneIV,macFinished,phoneFinished).forEach { it.fill(0) } }
}
object V2KeySchedule {
    fun freshNonce(): ByteArray = ByteArray(32).also(SecureRandom()::nextBytes)
    internal fun hash(bytes: ByteArray): ByteArray = MessageDigest.getInstance("SHA-256").digest(bytes)
    internal fun hmac(key: ByteArray, message: ByteArray): ByteArray = Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key,"HmacSHA256")); doFinal(message) }
    fun transcript(mac: V2Hello, phone: V2Hello): ByteArray {
        val selected = V2Capabilities.negotiate(mac,phone)
        fun caps(values: List<String>): ByteArray = V2Bytes.be(values.size.toULong(),2) + values.fold(byteArrayOf()) { bytes, value -> bytes + V2Bytes.be(value.length.toULong(),2) + value.toByteArray(Charsets.US_ASCII) }
        fun hello(h: V2Hello): ByteArray = byteArrayOf(if(h.role == V2Role.MAC) 0 else 1) + V2Bytes.unhex(h.pairingID.replace("-","")) + V2Bytes.be(h.versions.min.toULong(),2) + V2Bytes.be(h.versions.max.toULong(),2) + V2Bytes.unhex(h.nonce) + V2Bytes.unhex(h.sourceEpoch) + caps(h.capabilities)
        val baseSelected = mac.capabilities.intersect(phone.capabilities.toSet()).intersect(V2Capabilities.known)
            .minus(V2CapabilityOffer.extensionOnly).sorted()
        var transcript = "AndroidRelay/v2/transcript\u0000".toByteArray() + hello(mac) + hello(phone) + V2Bytes.be(2u,2) + caps(baseSelected)
        if (mac.extendedCapabilities != null && phone.extendedCapabilities != null) {
            transcript += "AndroidRelay/v2/capability-extensions-v1\u0000".toByteArray() + caps(mac.extendedCapabilities) + caps(phone.extendedCapabilities) + caps(selected)
        }
        return transcript
    }
    fun derive(psk: ByteArray, mac: V2Hello, phone: V2Hello): V2KeyMaterial {
        require(psk.size == 32)
        val hash = hash(transcript(mac,phone))
        val salt = hash("AndroidRelay/v2/salt\u0000".toByteArray() + V2Bytes.unhex(mac.nonce) + V2Bytes.unhex(phone.nonce))
        val prk = hmac(salt,psk)
        fun expand(label: String, count: Int): ByteArray = hmac(prk,("AndroidRelay/v2/"+label+"\u0000").toByteArray()+hash+byteArrayOf(1)).copyOf(count)
        return try { V2KeyMaterial(expand("session-id",16),hash,expand("mac-key",32),expand("phone-key",32),expand("mac-iv",12),expand("phone-iv",12),expand("mac-finished",32),expand("phone-finished",32)) } finally { prk.fill(0) }
    }
    fun finished(role: V2Role, keys: V2KeyMaterial): ByteArray = hmac(if(role == V2Role.MAC)keys.macFinished else keys.phoneFinished,
        "AndroidRelay/v2/finished\u0000".toByteArray()+byteArrayOf(if(role == V2Role.MAC)0 else 1)+keys.transcriptHash)
}

enum class V2RecordKind(val code: Int, val channel: Int = 0) {
    READY(1), READY_ACK(2), PING(3), PONG(4), PRODUCT_REQUEST(16), PRODUCT_REPLY(17), SNAPSHOT(18), EVENT(19),
    BULK(32,1), TRANSFER_CONTROL(33), DIAGNOSTIC(48), REKEY(49), CLOSE(50), ERROR(51), PEER_SIGNAL(64), SCREEN_CONTROL(65), SCREEN_DATA(66,2),
    MAC_CONTROL_REQUEST(67), MAC_CONTROL_REPLY(68), SCREEN_SIGNAL(69);
    companion object { fun fromCode(code: Int): V2RecordKind = entries.firstOrNull { it.code == code } ?: error("invalid") }
}
class V2OpenedRecord(val kind: V2RecordKind, val counter: ULong, val plaintext: ByteArray, val message: V2Wire? = null,
    internal val screenControl: Map<String, Any?>? = null)

internal object V2RecordCodec {
    fun nonce(iv: ByteArray, counter: ULong): ByteArray {
        val mask=ByteArray(4)+V2Bytes.be(counter,8)
        return ByteArray(12) { (iv[it].toInt() xor mask[it].toInt()).toByte() }
    }
    fun header(keys: V2KeyMaterial, role: V2Role, kind: V2RecordKind, counter: ULong, length: Int, epoch: ULong = 0u): ByteArray =
        byteArrayOf(65,82,86,50,2,if(role==V2Role.MAC)0 else 1,kind.channel.toByte(),kind.code.toByte()) + keys.sessionID + V2Bytes.be(counter,8) + V2Bytes.be(length.toULong(),4) + V2Bytes.be(epoch,4)
    fun seal(plaintext: ByteArray, keys: V2KeyMaterial, role: V2Role, kind: V2RecordKind, counter: ULong, epoch: ULong = 0u,
        cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")): ByteArray {
        val head=header(keys,role,kind,counter,plaintext.size,epoch)
        cipher.init(Cipher.ENCRYPT_MODE,SecretKeySpec(if(role==V2Role.MAC)keys.macKey else keys.phoneKey,"AES"),GCMParameterSpec(128,nonce(if(role==V2Role.MAC)keys.macIV else keys.phoneIV,counter)))
        cipher.updateAAD(head)
        val frame = head.copyOf(head.size + cipher.getOutputSize(plaintext.size))
        cipher.doFinal(plaintext, 0, plaintext.size, frame, head.size)
        return frame
    }
    fun open(frame: ByteArray, keys: V2KeyMaterial, receiver: V2Role, epoch: ULong = 0u,
        cipher: Cipher = Cipher.getInstance("AES/GCM/NoPadding")): V2OpenedRecord {
        require(frame.size in 56..(V2JSON.MAXIMUM_BYTES+56)) { "invalid" }
        require(frame.copyOfRange(0,5).contentEquals(byteArrayOf(65,82,86,50,2))) { "record_magic" }
        require(frame[5].toInt() == if(receiver==V2Role.MAC)1 else 0) { "record_direction" }
        require(frame.copyOfRange(8,24).contentEquals(keys.sessionID)) { "record_session" }
        require(V2Bytes.uint(frame,36,4)==epoch) { "record_reserved" }
        val kind=V2RecordKind.fromCode(frame[7].toInt() and 255)
        require((frame[6].toInt() and 255)==kind.channel) { "record_channel" }
        require(V2Bytes.uint(frame,32,4)==(frame.size-56).toULong()) { "record_length" }
        val counter=V2Bytes.uint(frame,24,8)
        require(counter < V2SecureSession.RECORD_BUDGET) { "rekey_required" }
        val fromMac=receiver==V2Role.PHONE
        cipher.init(Cipher.DECRYPT_MODE,SecretKeySpec(if(fromMac)keys.macKey else keys.phoneKey,"AES"),GCMParameterSpec(128,nonce(if(fromMac)keys.macIV else keys.phoneIV,counter)))
        cipher.updateAAD(frame, 0, 40)
        val plaintext = try { cipher.doFinal(frame, 40, frame.size - 40) } catch (_: javax.crypto.AEADBadTagException) { throw SecurityException("authentication") }
        return V2OpenedRecord(kind,counter,plaintext)
    }
}

class V2SecureSession(psk: ByteArray, mac: V2Hello, phone: V2Hello, private val role: V2Role, private val monotonicNanos: () -> Long = System::nanoTime,
    private val handshakeDeadlineNanos: Long = monotonicNanos() + HANDSHAKE_TIMEOUT_NANOS) : AutoCloseable {
    private var keys: V2KeyMaterial?=V2KeySchedule.derive(psk,mac,phone)
    private var sendCipher: Cipher? = Cipher.getInstance("AES/GCM/NoPadding")
    private var receiveCipher: Cipher? = Cipher.getInstance("AES/GCM/NoPadding")
    private val capabilities = V2Capabilities.negotiate(mac, phone)
    private val trafficEpochs = V2Capabilities.TRAFFIC_EPOCH in capabilities
    private var sendEpoch = 0uL; private var receiveEpoch = 0uL
    private var sentFinished=false; private var receivedFinished=false
    private var readySent=false; private var readyReceived=false; private var established=false
    private var sendBudget=V2SendBudget(); private var receivedBytes=0uL
    private var replay=V2ReplayWindow()
    private class PreviousReceive(val epoch: ULong, val keys: V2KeyMaterial, val replay: V2ReplayWindow,
        var bytes: ULong, val until: Long, var remaining: Int = 4096)
    private var previousReceive: PreviousReceive? = null
    private fun retirePrevious() { previousReceive?.keys?.erase(); previousReceive = null }
    private fun openPrevious(frame: ByteArray, epoch: ULong): V2OpenedRecord {
        val previous = previousReceive?.takeIf { it.epoch == epoch } ?: throw V2PreviousTrafficEpoch()
        val record = V2RecordCodec.open(frame, previous.keys, role, epoch, checkNotNull(receiveCipher))
        if (record.kind !in setOf(V2RecordKind.PRODUCT_REQUEST, V2RecordKind.PRODUCT_REPLY, V2RecordKind.EVENT, V2RecordKind.SNAPSHOT, V2RecordKind.BULK,
            V2RecordKind.TRANSFER_CONTROL, V2RecordKind.MAC_CONTROL_REQUEST, V2RecordKind.MAC_CONTROL_REPLY,
            V2RecordKind.SCREEN_CONTROL, V2RecordKind.SCREEN_SIGNAL, V2RecordKind.PEER_SIGNAL, V2RecordKind.DIAGNOSTIC,
            V2RecordKind.CLOSE, V2RecordKind.ERROR) &&
            !(V2Capabilities.RELAY_CONTROL_SOCKET in capabilities &&
                record.kind in setOf(V2RecordKind.SCREEN_DATA, V2RecordKind.PING, V2RecordKind.PONG))) throw V2PreviousTrafficEpoch()
        require(previous.replay.permits(record.counter)) { "replay" }
        require(record.kind != V2RecordKind.BULK || record.plaintext.size <= 32832) { "size" }
        check(record.plaintext.size.toULong() <= BYTE_BUDGET - previous.bytes) { "rekey_required" }
        previous.replay.commit(record.counter); previous.bytes += record.plaintext.size.toULong()
        if (--previous.remaining == 0) retirePrevious()
        return V2OpenedRecord(record.kind, epoch * RECORD_BUDGET + record.counter, record.plaintext, record.message)
    }
    @get:Synchronized val isEstablished: Boolean get()=established && keys!=null
    @get:Synchronized val needsRekey: Boolean get() {
        if (trafficEpochs && established && sendEpoch < UInt.MAX_VALUE.toULong() && receiveEpoch < UInt.MAX_VALUE.toULong()) return false
        return sendBudget.needsRekey || receivedBytes >= BYTE_BUDGET-1048576u || (replay.highest?.let { it >= RECORD_BUDGET-1025u } ?: false)
    }
    @get:Synchronized val sessionID: String? get()=keys?.let { V2Bytes.hex(it.sessionID) }
    private fun activeKeys(): V2KeyMaterial {
        if (previousReceive?.let { monotonicNanos() - it.until >= 0 } == true) retirePrevious()
        val k=keys ?: error("closed")
        check(established || monotonicNanos() - handshakeDeadlineNanos < 0) { "handshake_timeout" }; return k
    }
    @Synchronized fun finished(): V2Finished {
        val k=activeKeys(); check(!sentFinished) { "handshake_required" }; sentFinished=true
        return V2Finished(role=role,sessionID=V2Bytes.hex(k.sessionID),proof=V2Bytes.hex(V2KeySchedule.finished(role,k)))
    }
    @Synchronized fun acceptFinished(f: V2Finished) {
        val k=activeKeys(); f.validate()
        require(!receivedFinished && f.role != role && f.sessionID==V2Bytes.hex(k.sessionID) && MessageDigest.isEqual(V2Bytes.unhex(f.proof),V2KeySchedule.finished(f.role,k))) { "authentication" }
        receivedFinished=true
    }
    @Synchronized fun readyRecord(): ByteArray {
        val k=activeKeys(); check(role==V2Role.PHONE && sentFinished && receivedFinished && !readySent) { "handshake_required" }
        val frame=sealLocked(V2JSON.encode(V2Ready(sessionID=V2Bytes.hex(k.sessionID))),V2RecordKind.READY,k); readySent=true; return frame
    }
    @Synchronized fun readyAcknowledgement(): ByteArray {
        val k=activeKeys(); check(role==V2Role.MAC && sentFinished && receivedFinished && readyReceived && !established) { "handshake_required" }
        val frame=sealLocked(V2JSON.encode(V2ReadyAck(sessionID=V2Bytes.hex(k.sessionID))),V2RecordKind.READY_ACK,k); established=true; return frame
    }
    @Synchronized fun seal(plaintext: ByteArray, kind: V2RecordKind): ByteArray {
        val k=activeKeys(); check(established && kind !in listOf(V2RecordKind.READY,V2RecordKind.READY_ACK)) { "handshake_required" }
        return sealLocked(plaintext,kind,k)
    }
    private fun sealLocked(plaintext: ByteArray, kind: V2RecordKind, k: V2KeyMaterial): ByteArray {
        require(plaintext.size <= V2JSON.MAXIMUM_BYTES && (kind!=V2RecordKind.BULK || plaintext.size<=32832)) { "size" }
        var sending = k
        if (trafficEpochs && established && sendBudget.needsRekey) {
            check(sendEpoch < UInt.MAX_VALUE.toULong()) { "rekey_required" }
            sendEpoch++
            sending = k.advancingTraffic(role, sendEpoch)
            keys = sending; k.erase(); sendBudget = V2SendBudget()
        }
        val reserved=sendBudget.reserve(plaintext.size)
        return V2RecordCodec.seal(plaintext,sending,role,kind,reserved,sendEpoch,checkNotNull(sendCipher))
    }
    @Synchronized fun open(frame: ByteArray): V2OpenedRecord {
        val active = activeKeys()
        require(frame.size in 56..(V2JSON.MAXIMUM_BYTES + 56)) { "invalid" }
        val epoch = V2Bytes.uint(frame,36,4)
        var receiving = active; var nextReplay = replay; var nextBytes = receivedBytes
        if (epoch != receiveEpoch) {
            require(trafficEpochs && established && frame.copyOfRange(0,5).contentEquals(byteArrayOf(65,82,86,50,2)) &&
                frame[5].toInt() == (if (role == V2Role.MAC) 1 else 0) && frame.copyOfRange(8,24).contentEquals(active.sessionID) &&
                V2Bytes.uint(frame,32,4) == (frame.size - 56).toULong()) { "invalid" }
            if (epoch < receiveEpoch) return openPrevious(frame, epoch)
            require(epoch == receiveEpoch + 1u) { "invalid" }
            receiving = active.advancingTraffic(if (role == V2Role.MAC) V2Role.PHONE else V2Role.MAC, epoch)
            nextReplay = V2ReplayWindow(); nextBytes = 0u
        }
        var committed = false
        try {
            val record = V2RecordCodec.open(frame,receiving,role,epoch,checkNotNull(receiveCipher))
            require(nextReplay.permits(record.counter)) { "replay" }
            check(record.plaintext.size.toULong() <= BYTE_BUDGET-nextBytes) { "rekey_required" }
            require(record.kind != V2RecordKind.BULK || record.plaintext.size <= 32832) { "size" }
            if (!established) {
                check(sentFinished && receivedFinished && record.counter == 0uL) { "handshake_required" }
                if (role == V2Role.MAC && record.kind == V2RecordKind.READY && !readyReceived) {
                    val ready = V2JSON.decode("Ready",record.plaintext) as V2Ready
                    require(ready.sessionID == V2Bytes.hex(active.sessionID)); readyReceived = true
                } else if (role == V2Role.PHONE && record.kind == V2RecordKind.READY_ACK && readySent) {
                    val ack = V2JSON.decode("ReadyAck",record.plaintext) as V2ReadyAck
                    require(ack.sessionID == V2Bytes.hex(active.sessionID)); established = true
                } else error("handshake_required")
            } else require(record.kind !in listOf(V2RecordKind.READY,V2RecordKind.READY_ACK))
            nextReplay.commit(record.counter)
            if (epoch != receiveEpoch) {
                retirePrevious()
                previousReceive = PreviousReceive(receiveEpoch, active.copyForDrain(), replay, receivedBytes,
                    monotonicNanos() + 30_000_000_000L)
            }
            keys = receiving; receiveEpoch = epoch; replay = nextReplay
            receivedBytes = nextBytes + record.plaintext.size.toULong()
            if (receiving !== active) active.erase()
            committed = true
            return V2OpenedRecord(record.kind, epoch * RECORD_BUDGET + record.counter, record.plaintext, record.message)
        } finally { if (!committed && receiving !== active) receiving.erase() }
    }
    @Synchronized override fun close() { retirePrevious(); keys?.erase(); keys=null; sendCipher=null; receiveCipher=null; established=false; replay=V2ReplayWindow() }
    companion object {
        const val HANDSHAKE_TIMEOUT_NANOS = 10_000_000_000L
        const val RECORD_BUDGET=1048576uL; const val BYTE_BUDGET=1073741824uL }
}

internal class V2SendBudget(counter: ULong=0u, bytes: ULong=0u) {
    var counter=counter;private set
    var bytes=bytes;private set
    val needsRekey: Boolean get()=counter>=V2SecureSession.RECORD_BUDGET-1024u || bytes>=V2SecureSession.BYTE_BUDGET-1048576u
    fun reserve(length: Int): ULong {
        check(length>=0 && counter<V2SecureSession.RECORD_BUDGET && bytes<=V2SecureSession.BYTE_BUDGET && length.toULong()<=V2SecureSession.BYTE_BUDGET-bytes) { "rekey_required" }
        val reserved=counter++;bytes+=length.toULong();return reserved
    }
}
