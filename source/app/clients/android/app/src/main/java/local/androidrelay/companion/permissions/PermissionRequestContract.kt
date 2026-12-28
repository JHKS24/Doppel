package local.androidrelay.companion.permissions

import java.util.UUID

object PermissionRequestContract {
    const val CAPABILITY = "permissionRequestsV1"
    const val ACTION = "permissionRequest"
    const val MAX_LIFETIME_MS = 60_000L
    const val MAX_RECORDS = 32
    const val MAX_REPLAY_SESSIONS = 32
    const val MAX_REQUESTS_PER_SESSION = 4096
}
enum class PermissionCategory(val wire: String, val phone: Boolean = true) {
    PHONE_CALLS("phoneCalls"), PHONE_CONTACTS("phoneContacts"), PHONE_MESSAGES("phoneMessages"),
    PHONE_NOTIFICATIONS("phoneNotifications"), PHONE_PHOTOS("phonePhotos"),
    PHONE_BLUETOOTH("phoneBluetooth"), PHONE_DND("phoneDoNotDisturb"),
    PHONE_FILES("phoneFiles"), PHONE_ACCESSIBILITY("phoneAccessibility"),
    MAC_ACCESSIBILITY("macAccessibility", false), MAC_SCREEN_RECORDING("macScreenRecording", false);
    companion object { fun parse(value: String) = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}
enum class PermissionOperation(val wire: String) {
    REQUEST("request"), STATUS("status"), CANCEL("cancel"), CLOCK("clock");
    companion object { fun parse(value: String) = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}
enum class PermissionRequestStatus(val wire: String) {
    PENDING("pending"), AWAITING_OS("awaitingOS"), GRANTED("granted"), DENIED("denied"),
    CANCELLED("cancelled"), EXPIRED("expired"), UNSUPPORTED("unsupported");
    val pending get() = this == PENDING || this == AWAITING_OS
    companion object { fun parse(value: String) = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}
data class PermissionRequestInput(
    val requestID: String, val category: PermissionCategory, val expiresAtEpochMilliseconds: Long,
    val operation: PermissionOperation = PermissionOperation.REQUEST,
) {
    fun valid() = runCatching { UUID.fromString(requestID).toString() == requestID &&
        expiresAtEpochMilliseconds in 1..9_007_199_254_740_991L &&
        (operation != PermissionOperation.CLOCK || expiresAtEpochMilliseconds == 1L) }.getOrDefault(false)
    fun clockProbe() = copy(operation = PermissionOperation.CLOCK, expiresAtEpochMilliseconds = 1)
    fun toMap(): Map<String, Any> = mapOf("requestID" to requestID, "category" to category.wire,
        "operation" to operation.wire, "expiresAtEpochMilliseconds" to expiresAtEpochMilliseconds)
    companion object {
        private val keys = setOf("requestID", "category", "operation", "expiresAtEpochMilliseconds")
        fun fromMap(value: Map<String, Any?>): PermissionRequestInput {
            require(value.keys == keys) { "invalid" }
            val raw = value["expiresAtEpochMilliseconds"]
            val expiry = if (raw is Int) raw.toLong() else local.androidrelay.companion.protocolv2.v2Long(raw)
            return decode(value, expiry)
        }
        fun fromParameters(value: Map<String, Any?>): PermissionRequestInput {
            require(value.keys == keys) { "invalid" }
            return decode(value, (value["expiresAtEpochMilliseconds"] as? String)?.toLongOrNull() ?: error("invalid"))
        }
        fun fromProductParameters(value: Map<String, Any?>, targetDeviceID: String): PermissionRequestInput {
            check(value["targetDeviceID"] == targetDeviceID && targetDeviceID.isNotEmpty()) { "identity" }
            return fromParameters(value.filterKeys { it != "targetDeviceID" })
        }
        private fun decode(value: Map<String, Any?>, expiry: Long): PermissionRequestInput =
            PermissionRequestInput(value["requestID"] as? String ?: error("invalid"),
                PermissionCategory.parse(value["category"] as? String ?: error("invalid")), expiry,
                PermissionOperation.parse(value["operation"] as? String ?: error("invalid"))).also { require(it.valid()) { "invalid" } }
    }
}
data class PermissionRequestSnapshot(
    val requestID: String, val category: PermissionCategory, val expiresAtEpochMilliseconds: Long,
    val status: PermissionRequestStatus,
    val clockEpochMilliseconds: Long? = null,
) {
    constructor(input: PermissionRequestInput, status: PermissionRequestStatus, clockEpochMilliseconds: Long? = null) :
        this(input.requestID, input.category, input.expiresAtEpochMilliseconds, status, clockEpochMilliseconds)
    init {
        require(clockEpochMilliseconds == null || (status == PermissionRequestStatus.CANCELLED &&
            expiresAtEpochMilliseconds == 1L && clockEpochMilliseconds in 1..9_007_199_254_680_991L)) { "invalid" }
    }
    val permissionGranted get() = status == PermissionRequestStatus.GRANTED
    fun matches(input: PermissionRequestInput) = requestID == input.requestID && category == input.category &&
        expiresAtEpochMilliseconds == input.expiresAtEpochMilliseconds
    fun toMap(): Map<String, Any> = mapOf("requestID" to requestID, "category" to category.wire,
        "expiresAtEpochMilliseconds" to expiresAtEpochMilliseconds, "status" to status.wire, "permissionGranted" to permissionGranted) +
        (clockEpochMilliseconds?.let { mapOf("clockEpochMilliseconds" to it) } ?: emptyMap())
    companion object {
        fun fromMap(value: Map<String, Any?>): PermissionRequestSnapshot {
            require(value.keys - "clockEpochMilliseconds" == setOf("requestID", "category", "expiresAtEpochMilliseconds", "status", "permissionGranted")) { "invalid" }
            val input = PermissionRequestInput.fromMap(value.filterKeys { it != "status" && it != "permissionGranted" && it != "clockEpochMilliseconds" } + ("operation" to "status"))
            val clock = value["clockEpochMilliseconds"]?.let { if (it is Int) it.toLong() else local.androidrelay.companion.protocolv2.v2Long(it) }
            val result = PermissionRequestSnapshot(input, PermissionRequestStatus.parse(value["status"] as? String ?: error("invalid")), clock)
            require(value["permissionGranted"] == result.permissionGranted) { "invalid" }
            return result
        }
    }
}
class PermissionRequestClock(probe: PermissionRequestInput, reply: PermissionRequestSnapshot, startedAt: Long, private val receivedAt: Long) {
    private val peerSample: Long
    val localDeadline: Long
    val requestDeadline: Long
    init {
        require(probe.valid() && probe.operation == PermissionOperation.CLOCK && reply.matches(probe)) { "invalid" }
        peerSample = checkNotNull(reply.clockEpochMilliseconds) { "unsupported_operation" }
        check(startedAt >= 0 && receivedAt >= startedAt && receivedAt - startedAt < PermissionRequestContract.MAX_LIFETIME_MS &&
            startedAt <= Long.MAX_VALUE - PermissionRequestContract.MAX_LIFETIME_MS) { "expired" }
        localDeadline = startedAt + PermissionRequestContract.MAX_LIFETIME_MS
        requestDeadline = peerSample + PermissionRequestContract.MAX_LIFETIME_MS - (receivedAt - startedAt)
    }
    fun commandDeadline(now: Long, operation: PermissionOperation = PermissionOperation.REQUEST): Long {
        check(now >= receivedAt && (now < localDeadline || operation == PermissionOperation.STATUS || operation == PermissionOperation.CANCEL)) { "expired" }
        return deliveryDeadline(now, 5_000)
    }
    fun deliveryDeadline(now: Long, lifetimeMilliseconds: Long): Long {
        check(now >= receivedAt && lifetimeMilliseconds in 1L..PermissionRequestContract.MAX_LIFETIME_MS) { "expired" }
        return Math.addExact(Math.addExact(peerSample, now - receivedAt), lifetimeMilliseconds)
    }
}
data class PermissionRequestOwner(val pairingID: String, val session: String, val route: String, val deviceID: String)
data class PermissionRequestRecord(
    val ticket: String = UUID.randomUUID().toString(), val owner: PermissionRequestOwner,
    val request: PermissionRequestInput, val snapshot: PermissionRequestSnapshot,
)
