package local.androidrelay.companion.protocolv2

enum class V2Role(val wire: String) {
    MAC("mac"),
    PHONE("phone");
    companion object { fun fromWire(value: String): V2Role = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2Domain(val wire: String) {
    DEVICE("device"),
    CALLS("calls"),
    MESSAGES("messages"),
    CONTACTS("contacts"),
    NOTIFICATIONS("notifications"),
    MEDIA("media"),
    APPS("apps"),
    FILES("files"),
    PHOTOS("photos"),
    CLIPBOARD("clipboard");
    companion object { fun fromWire(value: String): V2Domain = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2Delivery(val wire: String) {
    LIVE("live"),
    CACHE("cache");
    companion object { fun fromWire(value: String): V2Delivery = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2TransferPurpose(val wire: String) {
    FILE("file"),
    MMSATTACHMENT("mmsAttachment"),
    CLIPBOARDIMAGE("clipboardImage"),
    NOTIFICATIONIMAGE("notificationImage"),
    COMPANIONUPDATE("companionUpdate");
    companion object { fun fromWire(value: String): V2TransferPurpose = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2Transport(val wire: String) {
    RELAY("relay"),
    NATIVE("native"),
    LOCAL("local");
    companion object { fun fromWire(value: String): V2Transport = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2TransferState(val wire: String) {
    OFFERED("offered"),
    RECEIVING("receiving"),
    PAUSED("paused"),
    COMMITTING("committing"),
    COMPLETED("completed"),
    CANCELLED("cancelled"),
    EXPIRED("expired"),
    FAILED("failed");
    companion object { fun fromWire(value: String): V2TransferState = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2ErrorCode(val wire: String) {
    INVALID("invalid"),
    UNSUPPORTED_VERSION("unsupported_version"),
    CAPABILITY_REQUIRED("capability_required"),
    UPDATE_PHONE("update_phone"),
    DOWNGRADE_REFUSED("downgrade_refused"),
    AUTHENTICATION("authentication"),
    REPLAY("replay"),
    HANDSHAKE_REQUIRED("handshake_required"),
    HANDSHAKE_TIMEOUT("handshake_timeout"),
    REKEY_REQUIRED("rekey_required"),
    EXPIRED("expired"),
    SIZE("size"),
    CURSOR_EXPIRED("cursor_expired"),
    SOURCE_CHANGED("source_changed"),
    BUSY("busy"),
    SPACE("space"),
    CORRUPT("corrupt"),
    NOT_FOUND("not_found"),
    CANCELLED("cancelled"),
    PERMISSION("permission"),
    STALE_CALL("stale_call"),
    GROUP_REPLY_UNSUPPORTED("group_reply_unsupported"),
    UNSUPPORTED_OPERATION("unsupported_operation"),
    UNAVAILABLE("unavailable"),
    FOLDER_PERMISSION_LOST("folder_permission_lost"),
    FOLDER_MISSING("folder_missing"),
    FOLDER_PROVIDER_ERROR("folder_provider_error"),
    SHELL_BOOTSTRAP_REQUIRED("shell_bootstrap_required"),
    NAME_TAKEN("name_taken");
    companion object { fun fromWire(value: String): V2ErrorCode = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2DiagnosticCategory(val wire: String) {
    AUTHENTICATION("authentication"),
    REPLAY("replay"),
    FORMAT("format"),
    CLOCK("clock"),
    TRANSPORT("transport"),
    BRIDGE("bridge"),
    BLUETOOTH("bluetooth"),
    STORAGE("storage"),
    PERMISSION("permission"),
    TIMEOUT("timeout"),
    LIFECYCLE("lifecycle");
    companion object { fun fromWire(value: String): V2DiagnosticCategory = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2DiagnosticEvent(val wire: String) {
    FAILURE("failure"),
    RECOVERED("recovered"),
    RETRY("retry"),
    DROPPED("dropped"),
    CLOSED("closed"),
    COUNTER("counter");
    companion object { fun fromWire(value: String): V2DiagnosticEvent = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2CleanupOwner(val wire: String) {
    CONNECTIONS("connections"),
    CREDENTIALS("credentials"),
    PREVIEWS("previews"),
    CLIPBOARD("clipboard"),
    DRAFTS("drafts"),
    RECEIPTS("receipts"),
    DIAGNOSTICS("diagnostics"),
    TRANSFERS("transfers");
    companion object { fun fromWire(value: String): V2CleanupOwner = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2CleanupResult(val wire: String) {
    COMPLETE("complete"),
    RETRYABLE("retryable"),
    BLOCKED("blocked");
    companion object { fun fromWire(value: String): V2CleanupResult = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2MessageBox(val wire: String) {
    INBOX("inbox"),
    SENT("sent"),
    DRAFT("draft"),
    OUTBOX("outbox"),
    FAILED("failed"),
    QUEUED("queued"),
    UNKNOWN("unknown");
    companion object { fun fromWire(value: String): V2MessageBox = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2MessageStatus(val wire: String) {
    RECEIVED("received"),
    PENDING("pending"),
    SENDING("sending"),
    SENT("sent"),
    DELIVERED("delivered"),
    PARTIALLY_SENT("partially_sent"),
    FAILED("failed"),
    UNKNOWN("unknown");
    companion object { fun fromWire(value: String): V2MessageStatus = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2ReceiptState(val wire: String) {
    ACCEPTED("accepted"),
    SUBMITTED("submitted"),
    SENT("sent"),
    DELIVERED("delivered"),
    PARTIALLY_SENT("partially_sent"),
    FAILED("failed"),
    UNKNOWN("unknown");
    companion object { fun fromWire(value: String): V2ReceiptState = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2Visibility(val wire: String) {
    PUBLIC("public"),
    PRIVATE("private"),
    SECRET("secret");
    companion object { fun fromWire(value: String): V2Visibility = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2ImageStatus(val wire: String) {
    ABSENT("absent"),
    AVAILABLE("available"),
    LOADING("loading"),
    FAILED("failed"),
    RESTRICTED("restricted");
    companion object { fun fromWire(value: String): V2ImageStatus = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2ClearOutcome(val wire: String) {
    DISMISSED("dismissed"),
    ALREADY_ABSENT("already_absent"),
    NOT_CLEARABLE("not_clearable"),
    STALE("stale"),
    PERMISSION("permission"),
    FAILED("failed");
    companion object { fun fromWire(value: String): V2ClearOutcome = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2ClipboardOutcome(val wire: String) {
    APPLIED("applied"),
    SUPERSEDED("superseded"),
    EXPIRED("expired"),
    REJECTED("rejected");
    companion object { fun fromWire(value: String): V2ClipboardOutcome = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2CallDisposition(val wire: String) {
    UNKNOWN("unknown"),
    RINGING("ringing"),
    DIALING("dialing"),
    ACTIVE("active"),
    HELD("held"),
    ENDED("ended"),
    ANSWERED_ELSEWHERE("answered_elsewhere"),
    REJECTED("rejected"),
    MISSED("missed"),
    BUSY("busy");
    companion object { fun fromWire(value: String): V2CallDisposition = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2CallAction(val wire: String) {
    ANSWER("answer"),
    REJECT("reject"),
    END("end"),
    DIAL("dial");
    companion object { fun fromWire(value: String): V2CallAction = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2HelperOperation(val wire: String) {
    SCREENSTART("screenStart"),
    SCREENSTOP("screenStop"),
    SCREENCONTROL("screenControl"),
    AUDIOSTART("audioStart"),
    AUDIOSTOP("audioStop"),
    COMPANIONUPDATE("companionUpdate"),
    PROVISION("provision"),
    GUARDACQUIRE("guardAcquire"),
    GUARDRENEW("guardRenew"),
    GUARDRELEASE("guardRelease"),
    SCREENQUALITY("screenQuality"),
    UPDATECLEANUP("updateCleanup");
    companion object { fun fromWire(value: String): V2HelperOperation = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2GuardPhase(val wire: String) {
    PROBE_VISIBLE("probe_visible"),
    PROBE_PHYSICAL("probe_physical"),
    PROBE_HIDDEN("probe_hidden"),
    ACTIVE("active"),
    RELEASED("released");
    companion object { fun fromWire(value: String): V2GuardPhase = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2InputCommitState(val wire: String) {
    DISPATCHED("dispatched"),
    SELECTIONUPDATED("selectionUpdated");
    companion object { fun fromWire(value: String): V2InputCommitState = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2PresenceState(val wire: String) {
    PRESENT("present"),
    ABSENT("absent");
    companion object { fun fromWire(value: String): V2PresenceState = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2DepartureReason(val wire: String) {
    NONE("none"),
    CLOSED("closed"),
    REPLACED("replaced"),
    IDLE("idle"),
    OVERLOADED("overloaded"),
    REVOKED("revoked"),
    SERVER_SHUTDOWN("server_shutdown");
    companion object { fun fromWire(value: String): V2DepartureReason = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2VersionRange(
    val `min`: Long,
    val `max`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`min` in 1L..65535L)
        require(`max` in 1L..65535L)
        require(min <= max)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "min" to `min`,
        "max" to `max`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2VersionRange = V2VersionRange(
            `min` = v2Long(m["min"]),
            `max` = v2Long(m["max"])
        )
    }
}

data class V2Hello(
    val `type`: String = "hello",
    val `role`: V2Role,
    val `pairingID`: String,
    val `versions`: V2VersionRange,
    val `capabilities`: List<String>,
    val `nonce`: String,
    val `sourceEpoch`: String,
    val `extendedCapabilities`: List<String>? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "hello")
        require(`pairingID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`pairingID`))
        `versions`.validate()
        require(`capabilities`.size in 1..32)
        require(`capabilities`.distinct().size == `capabilities`.size)
        `capabilities`.forEach { item -> require(item.toByteArray(Charsets.UTF_8).size in 1..48); require(Regex("^[a-z][A-Za-z0-9.]*$").matches(item)) }
        require(`nonce`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`nonce`))
        require(`sourceEpoch`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`sourceEpoch`))
        if (`extendedCapabilities` != null) { require(`extendedCapabilities`.size in 0..64); require(`extendedCapabilities`.distinct().size == `extendedCapabilities`.size); `extendedCapabilities`.forEach { item -> require(item.toByteArray(Charsets.UTF_8).size in 1..48); require(Regex("^[a-z][A-Za-z0-9.]*$").matches(item)) } }
        require(capabilities == capabilities.sorted())
        require(capabilities.contains("capabilityExtensionsV1") == (extendedCapabilities != null))
        require(extendedCapabilities == null || extendedCapabilities == extendedCapabilities.sorted())
        require(capabilities.toSet().intersect((extendedCapabilities ?: emptyList()).toSet()).isEmpty())
        require(capabilities.size + (extendedCapabilities?.size ?: 0) <= 96)
        require(capabilities.toSet().intersect(V2CapabilityOffer.extensionOnly).isEmpty())
        require((extendedCapabilities ?: emptyList()).toSet().intersect((V2Capabilities.known - V2CapabilityOffer.extensionOnly) + V2CapabilityOffer.MARKER).isEmpty())
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "role" to `role`.wire,
        "pairingID" to `pairingID`,
        "versions" to `versions`.toMap(),
        "capabilities" to `capabilities`.map { item -> item },
        "nonce" to `nonce`,
        "sourceEpoch" to `sourceEpoch`,
        "extendedCapabilities" to `extendedCapabilities`?.let { it.map { item -> item } }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Hello = V2Hello(
            `type` = v2String(m["type"]),
            `role` = V2Role.fromWire(v2String(m["role"])),
            `pairingID` = v2String(m["pairingID"]),
            `versions` = V2VersionRange.fromMap(v2Object(m["versions"])),
            `capabilities` = v2List(m["capabilities"]).map { item -> v2String(item) },
            `nonce` = v2String(m["nonce"]),
            `sourceEpoch` = v2String(m["sourceEpoch"]),
            `extendedCapabilities` = m["extendedCapabilities"]?.let { v2List(it).map { item -> v2String(item) } }
        )
    }
}

data class V2Finished(
    val `type`: String = "finished",
    val `role`: V2Role,
    val `sessionID`: String,
    val `proof`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "finished")
        require(`sessionID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`sessionID`))
        require(`proof`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`proof`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "role" to `role`.wire,
        "sessionID" to `sessionID`,
        "proof" to `proof`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Finished = V2Finished(
            `type` = v2String(m["type"]),
            `role` = V2Role.fromWire(v2String(m["role"])),
            `sessionID` = v2String(m["sessionID"]),
            `proof` = v2String(m["proof"])
        )
    }
}

data class V2Ready(
    val `type`: String = "ready",
    val `sessionID`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "ready")
        require(`sessionID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`sessionID`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sessionID" to `sessionID`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Ready = V2Ready(
            `type` = v2String(m["type"]),
            `sessionID` = v2String(m["sessionID"])
        )
    }
}

data class V2ReadyAck(
    val `type`: String = "readyAck",
    val `sessionID`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "readyAck")
        require(`sessionID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`sessionID`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sessionID" to `sessionID`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ReadyAck = V2ReadyAck(
            `type` = v2String(m["type"]),
            `sessionID` = v2String(m["sessionID"])
        )
    }
}

data class V2Ping(
    val `type`: String = "ping",
    val `sequence`: String,
    val `leaseForMs`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "ping")
        require(`sequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`sequence`))
        require(`sequence`.toLongOrNull() != null)
        if (`leaseForMs` != null) { require(`leaseForMs` in 1000L..30000L) }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sequence" to `sequence`,
        "leaseForMs" to `leaseForMs`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Ping = V2Ping(
            `type` = v2String(m["type"]),
            `sequence` = v2String(m["sequence"]),
            `leaseForMs` = m["leaseForMs"]?.let { v2Long(it) }
        )
    }
}

data class V2Pong(
    val `type`: String = "pong",
    val `sequence`: String,
    val `leaseID`: String? = null,
    val `leaseForMs`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "pong")
        require(`sequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`sequence`))
        require(`sequence`.toLongOrNull() != null)
        if (`leaseID` != null) { require(`leaseID`.toByteArray(Charsets.UTF_8).size in 32..32); require(Regex("^[0-9a-f]{32}$").matches(`leaseID`)) }
        if (`leaseForMs` != null) { require(`leaseForMs` in 1000L..30000L) }
        require((leaseID == null) == (leaseForMs == null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sequence" to `sequence`,
        "leaseID" to `leaseID`?.let { it },
        "leaseForMs" to `leaseForMs`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Pong = V2Pong(
            `type` = v2String(m["type"]),
            `sequence` = v2String(m["sequence"]),
            `leaseID` = m["leaseID"]?.let { v2String(it) },
            `leaseForMs` = m["leaseForMs"]?.let { v2Long(it) }
        )
    }
}

enum class V2RekeyReason(val wire: String) {
    RECORDS("records"),
    BYTES("bytes"),
    ROUTE_RESET("route_reset");
    companion object { fun fromWire(value: String): V2RekeyReason = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2Rekey(
    val `type`: String = "rekey",
    val `reason`: V2RekeyReason
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "rekey")
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "reason" to `reason`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Rekey = V2Rekey(
            `type` = v2String(m["type"]),
            `reason` = V2RekeyReason.fromWire(v2String(m["reason"]))
        )
    }
}

data class V2SessionClose(
    val `type`: String = "close",
    val `code`: V2ErrorCode
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "close")
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "code" to `code`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2SessionClose = V2SessionClose(
            `type` = v2String(m["type"]),
            `code` = V2ErrorCode.fromWire(v2String(m["code"]))
        )
    }
}

data class V2Failure(
    val `type`: String = "error",
    val `requestID`: String? = null,
    val `code`: V2ErrorCode,
    val `limitBytes`: Long? = null,
    val `actualBytes`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "error")
        if (`requestID` != null) { require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36); require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`)) }
        if (`limitBytes` != null) { require(`limitBytes` in 1L..737280L) }
        if (`actualBytes` != null) { require(`actualBytes` >= 0L) }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`?.let { it },
        "code" to `code`.wire,
        "limitBytes" to `limitBytes`?.let { it },
        "actualBytes" to `actualBytes`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Failure = V2Failure(
            `type` = v2String(m["type"]),
            `requestID` = m["requestID"]?.let { v2String(it) },
            `code` = V2ErrorCode.fromWire(v2String(m["code"])),
            `limitBytes` = m["limitBytes"]?.let { v2Long(it) },
            `actualBytes` = m["actualBytes"]?.let { v2Long(it) }
        )
    }
}

data class V2ProductRequest(
    val `type`: String = "productRequest",
    val `requestID`: String,
    val `action`: String,
    val `leaseID`: String,
    val `parameters`: Map<String, Any?>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "productRequest")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`action`.toByteArray(Charsets.UTF_8).size in 1..64)
        require(Regex("^[a-zA-Z][a-zA-Z0-9]*$").matches(`action`))
        require(`leaseID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`leaseID`))
        require(`parameters`.size <= 256)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "action" to `action`,
        "leaseID" to `leaseID`,
        "parameters" to `parameters`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ProductRequest = V2ProductRequest(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `action` = v2String(m["action"]),
            `leaseID` = v2String(m["leaseID"]),
            `parameters` = v2Object(m["parameters"])
        )
    }
}

data class V2ProductReply(
    val `type`: String = "productReply",
    val `requestID`: String,
    val `ok`: Boolean,
    val `result`: Map<String, Any?>? = null,
    val `code`: V2ErrorCode? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "productReply")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        if (`result` != null) { require(`result`.size <= 256) }
        require(if (ok) (result != null && code == null) else (result == null && code != null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "ok" to `ok`,
        "result" to `result`?.let { it },
        "code" to `code`?.let { it.wire }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ProductReply = V2ProductReply(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `ok` = v2Boolean(m["ok"]),
            `result` = m["result"]?.let { v2Object(it) },
            `code` = m["code"]?.let { V2ErrorCode.fromWire(v2String(it)) }
        )
    }
}

data class V2Observation(
    val `sourceEpoch`: String,
    val `domain`: V2Domain,
    val `sequence`: String,
    val `observedAtMs`: Long,
    val `observedElapsedMs`: Long,
    val `ageAtSendMs`: Long,
    val `delivery`: V2Delivery,
    val `callGeneration`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`sourceEpoch`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`sourceEpoch`))
        require(`sequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`sequence`))
        require(`sequence`.toLongOrNull() != null)
        require(`observedAtMs` in 0L..9007199254740991L)
        require(`observedElapsedMs` in 0L..9007199254740991L)
        require(`ageAtSendMs` in 0L..604800000L)
        if (`callGeneration` != null) { require(`callGeneration`.toByteArray(Charsets.UTF_8).size in 1..19); require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`callGeneration`)); require(`callGeneration`.toLongOrNull() != null) }
        require((domain == V2Domain.CALLS) == (callGeneration != null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "sourceEpoch" to `sourceEpoch`,
        "domain" to `domain`.wire,
        "sequence" to `sequence`,
        "observedAtMs" to `observedAtMs`,
        "observedElapsedMs" to `observedElapsedMs`,
        "ageAtSendMs" to `ageAtSendMs`,
        "delivery" to `delivery`.wire,
        "callGeneration" to `callGeneration`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Observation = V2Observation(
            `sourceEpoch` = v2String(m["sourceEpoch"]),
            `domain` = V2Domain.fromWire(v2String(m["domain"])),
            `sequence` = v2String(m["sequence"]),
            `observedAtMs` = v2Long(m["observedAtMs"]),
            `observedElapsedMs` = v2Long(m["observedElapsedMs"]),
            `ageAtSendMs` = v2Long(m["ageAtSendMs"]),
            `delivery` = V2Delivery.fromWire(v2String(m["delivery"])),
            `callGeneration` = m["callGeneration"]?.let { v2String(it) }
        )
    }
}

data class V2Snapshot(
    val `type`: String = "snapshot",
    val `observation`: V2Observation,
    val `payload`: Map<String, Any?>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "snapshot")
        `observation`.validate()
        require(`payload`.size <= 256)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "observation" to `observation`.toMap(),
        "payload" to `payload`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Snapshot = V2Snapshot(
            `type` = v2String(m["type"]),
            `observation` = V2Observation.fromMap(v2Object(m["observation"])),
            `payload` = v2Object(m["payload"])
        )
    }
}

data class V2Event(
    val `type`: String = "event",
    val `observation`: V2Observation,
    val `eventID`: String,
    val `payload`: Map<String, Any?>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "event")
        `observation`.validate()
        require(`eventID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`eventID`))
        require(`payload`.size <= 256)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "observation" to `observation`.toMap(),
        "eventID" to `eventID`,
        "payload" to `payload`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Event = V2Event(
            `type` = v2String(m["type"]),
            `observation` = V2Observation.fromMap(v2Object(m["observation"])),
            `eventID` = v2String(m["eventID"]),
            `payload` = v2Object(m["payload"])
        )
    }
}

data class V2PageRequest(
    val `type`: String = "pageRequest",
    val `requestID`: String,
    val `domain`: V2Domain,
    val `query`: Map<String, Any?>,
    val `cursor`: String? = null,
    val `budgetBytes`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "pageRequest")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`query`.size <= 256)
        if (`cursor` != null) { require(`cursor`.toByteArray(Charsets.UTF_8).size in 16..512); require(Regex("^[A-Za-z0-9_-]+$").matches(`cursor`)) }
        require(`budgetBytes` in 4096L..720896L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "domain" to `domain`.wire,
        "query" to `query`,
        "cursor" to `cursor`?.let { it },
        "budgetBytes" to `budgetBytes`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2PageRequest = V2PageRequest(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `domain` = V2Domain.fromWire(v2String(m["domain"])),
            `query` = v2Object(m["query"]),
            `cursor` = m["cursor"]?.let { v2String(it) },
            `budgetBytes` = v2Long(m["budgetBytes"])
        )
    }
}

data class V2Page(
    val `type`: String = "page",
    val `requestID`: String,
    val `observation`: V2Observation,
    val `snapshotID`: String,
    val `items`: List<Map<String, Any?>>,
    val `complete`: Boolean,
    val `nextCursor`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "page")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        `observation`.validate()
        require(`snapshotID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`snapshotID`))
        require(`items`.size in 0..1000)
        `items`.forEach { item -> require(item.size <= 256) }
        if (`nextCursor` != null) { require(`nextCursor`.toByteArray(Charsets.UTF_8).size in 16..512); require(Regex("^[A-Za-z0-9_-]+$").matches(`nextCursor`)) }
        require(complete == (nextCursor == null))
        require(complete || items.isNotEmpty())
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "observation" to `observation`.toMap(),
        "snapshotID" to `snapshotID`,
        "items" to `items`.map { item -> item },
        "complete" to `complete`,
        "nextCursor" to `nextCursor`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Page = V2Page(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `observation` = V2Observation.fromMap(v2Object(m["observation"])),
            `snapshotID` = v2String(m["snapshotID"]),
            `items` = v2List(m["items"]).map { item -> v2Object(item) },
            `complete` = v2Boolean(m["complete"]),
            `nextCursor` = m["nextCursor"]?.let { v2String(it) }
        )
    }
}

data class V2TransferOffer(
    val `type`: String = "transferOffer",
    val `transferID`: String,
    val `purpose`: V2TransferPurpose,
    val `size`: Long,
    val `sha256`: String,
    val `chunkBytes`: Long,
    val `windowBytes`: Long,
    val `transport`: V2Transport,
    val `name`: String? = null,
    val `mime`: String? = null,
    val `folderToken`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferOffer")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
        require(`size` >= 0L)
        require(`sha256`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`sha256`))
        require(`chunkBytes` in 32768L..32768L)
        require(`windowBytes` in 32768L..262144L)
        if (`name` != null) { require(`name`.toByteArray(Charsets.UTF_8).size in 1..240) }
        if (`mime` != null) { require(`mime`.toByteArray(Charsets.UTF_8).size in 1..127) }
        if (`folderToken` != null) { require(`folderToken`.toByteArray(Charsets.UTF_8).size in 1..6000) }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`,
        "purpose" to `purpose`.wire,
        "size" to `size`,
        "sha256" to `sha256`,
        "chunkBytes" to `chunkBytes`,
        "windowBytes" to `windowBytes`,
        "transport" to `transport`.wire,
        "name" to `name`?.let { it },
        "mime" to `mime`?.let { it },
        "folderToken" to `folderToken`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferOffer = V2TransferOffer(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"]),
            `purpose` = V2TransferPurpose.fromWire(v2String(m["purpose"])),
            `size` = v2Long(m["size"]),
            `sha256` = v2String(m["sha256"]),
            `chunkBytes` = v2Long(m["chunkBytes"]),
            `windowBytes` = v2Long(m["windowBytes"]),
            `transport` = V2Transport.fromWire(v2String(m["transport"])),
            `name` = m["name"]?.let { v2String(it) },
            `mime` = m["mime"]?.let { v2String(it) },
            `folderToken` = m["folderToken"]?.let { v2String(it) }
        )
    }
}

data class V2TransferStatusRequest(
    val `type`: String = "transferStatusRequest",
    val `transferID`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferStatusRequest")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferStatusRequest = V2TransferStatusRequest(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"])
        )
    }
}

data class V2TransferStatus(
    val `type`: String = "transferStatus",
    val `transferID`: String,
    val `state`: V2TransferState,
    val `durableOffset`: Long,
    val `size`: Long,
    val `sha256`: String,
    val `windowBytes`: Long,
    val `bindingID`: String? = null,
    val `retentionSeconds`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferStatus")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
        require(`durableOffset` >= 0L)
        require(`size` >= 0L)
        require(`sha256`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`sha256`))
        require(`windowBytes` in 32768L..262144L)
        if (`bindingID` != null) { require(`bindingID`.toByteArray(Charsets.UTF_8).size in 32..32); require(Regex("^[0-9a-f]{32}$").matches(`bindingID`)) }
        if (`retentionSeconds` != null) { require(`retentionSeconds` in 0L..86400L) }
        require(durableOffset <= size)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`,
        "state" to `state`.wire,
        "durableOffset" to `durableOffset`,
        "size" to `size`,
        "sha256" to `sha256`,
        "windowBytes" to `windowBytes`,
        "bindingID" to `bindingID`?.let { it },
        "retentionSeconds" to `retentionSeconds`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferStatus = V2TransferStatus(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"]),
            `state` = V2TransferState.fromWire(v2String(m["state"])),
            `durableOffset` = v2Long(m["durableOffset"]),
            `size` = v2Long(m["size"]),
            `sha256` = v2String(m["sha256"]),
            `windowBytes` = v2Long(m["windowBytes"]),
            `bindingID` = m["bindingID"]?.let { v2String(it) },
            `retentionSeconds` = m["retentionSeconds"]?.let { v2Long(it) }
        )
    }
}

data class V2TransferAck(
    val `type`: String = "transferAck",
    val `transferID`: String,
    val `bindingID`: String,
    val `durableOffset`: Long,
    val `windowBytes`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferAck")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
        require(`bindingID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`bindingID`))
        require(`durableOffset` >= 0L)
        require(`windowBytes` in 32768L..262144L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`,
        "bindingID" to `bindingID`,
        "durableOffset" to `durableOffset`,
        "windowBytes" to `windowBytes`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferAck = V2TransferAck(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"]),
            `bindingID` = v2String(m["bindingID"]),
            `durableOffset` = v2Long(m["durableOffset"]),
            `windowBytes` = v2Long(m["windowBytes"])
        )
    }
}

data class V2TransferResume(
    val `type`: String = "transferResume",
    val `transferID`: String,
    val `size`: Long,
    val `sha256`: String,
    val `transport`: V2Transport
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferResume")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
        require(`size` >= 0L)
        require(`sha256`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`sha256`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`,
        "size" to `size`,
        "sha256" to `sha256`,
        "transport" to `transport`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferResume = V2TransferResume(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"]),
            `size` = v2Long(m["size"]),
            `sha256` = v2String(m["sha256"]),
            `transport` = V2Transport.fromWire(v2String(m["transport"]))
        )
    }
}

data class V2TransferCancel(
    val `type`: String = "transferCancel",
    val `transferID`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferCancel")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferCancel = V2TransferCancel(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"])
        )
    }
}

data class V2TransferCommit(
    val `type`: String = "transferCommit",
    val `transferID`: String,
    val `bindingID`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "transferCommit")
        require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`))
        require(`bindingID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`bindingID`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "transferID" to `transferID`,
        "bindingID" to `bindingID`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2TransferCommit = V2TransferCommit(
            `type` = v2String(m["type"]),
            `transferID` = v2String(m["transferID"]),
            `bindingID` = v2String(m["bindingID"])
        )
    }
}

enum class V2EnrollmentOperation(val wire: String) {
    CREATE("create"),
    ROTATE("rotate"),
    REVOKE("revoke");
    companion object { fun fromWire(value: String): V2EnrollmentOperation = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2Enrollment(
    val `type`: String = "enrollment",
    val `channelID`: String,
    val `bearerSHA256`: String,
    val `generation`: Long,
    val `operation`: V2EnrollmentOperation
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "enrollment")
        require(`channelID`.toByteArray(Charsets.UTF_8).size in 16..128)
        require(Regex("^[A-Za-z0-9_-]+$").matches(`channelID`))
        require(`bearerSHA256`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`bearerSHA256`))
        require(`generation` in 1L..9007199254740991L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "channelID" to `channelID`,
        "bearerSHA256" to `bearerSHA256`,
        "generation" to `generation`,
        "operation" to `operation`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Enrollment = V2Enrollment(
            `type` = v2String(m["type"]),
            `channelID` = v2String(m["channelID"]),
            `bearerSHA256` = v2String(m["bearerSHA256"]),
            `generation` = v2Long(m["generation"]),
            `operation` = V2EnrollmentOperation.fromWire(v2String(m["operation"]))
        )
    }
}

enum class V2EnrollmentState(val wire: String) {
    ENROLLED("enrolled"),
    REVOKED("revoked");
    companion object { fun fromWire(value: String): V2EnrollmentState = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2EnrollmentResult(
    val `type`: String = "enrollmentResult",
    val `channelID`: String,
    val `generation`: Long,
    val `state`: V2EnrollmentState
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "enrollmentResult")
        require(`channelID`.toByteArray(Charsets.UTF_8).size in 16..128)
        require(Regex("^[A-Za-z0-9_-]+$").matches(`channelID`))
        require(`generation` in 1L..9007199254740991L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "channelID" to `channelID`,
        "generation" to `generation`,
        "state" to `state`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2EnrollmentResult = V2EnrollmentResult(
            `type` = v2String(m["type"]),
            `channelID` = v2String(m["channelID"]),
            `generation` = v2Long(m["generation"]),
            `state` = V2EnrollmentState.fromWire(v2String(m["state"]))
        )
    }
}

data class V2RelayHello(
    val `type`: String = "relayHello",
    val `version`: Long,
    val `heartbeatSeconds`: Long,
    val `idleSeconds`: Long,
    val `presenceSequence`: String,
    val `peer`: V2PresenceState
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "relayHello")
        require(`version` in 2L..2L)
        require(`heartbeatSeconds` in 300L..600L)
        require(`idleSeconds` in 930L..1830L)
        require(`presenceSequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`presenceSequence`))
        require(`presenceSequence`.toLongOrNull() != null)
        require(idleSeconds == 3 * heartbeatSeconds + 30)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "version" to `version`,
        "heartbeatSeconds" to `heartbeatSeconds`,
        "idleSeconds" to `idleSeconds`,
        "presenceSequence" to `presenceSequence`,
        "peer" to `peer`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2RelayHello = V2RelayHello(
            `type` = v2String(m["type"]),
            `version` = v2Long(m["version"]),
            `heartbeatSeconds` = v2Long(m["heartbeatSeconds"]),
            `idleSeconds` = v2Long(m["idleSeconds"]),
            `presenceSequence` = v2String(m["presenceSequence"]),
            `peer` = V2PresenceState.fromWire(v2String(m["peer"]))
        )
    }
}

data class V2RelayPolicy(
    val `type`: String = "relayPolicy",
    val `heartbeatSeconds`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "relayPolicy")
        require(`heartbeatSeconds` in 300L..600L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "heartbeatSeconds" to `heartbeatSeconds`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2RelayPolicy = V2RelayPolicy(
            `type` = v2String(m["type"]),
            `heartbeatSeconds` = v2Long(m["heartbeatSeconds"])
        )
    }
}

data class V2RelayPresence(
    val `type`: String = "relayPresence",
    val `sequence`: String,
    val `role`: V2Role,
    val `state`: V2PresenceState,
    val `reason`: V2DepartureReason
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "relayPresence")
        require(`sequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`sequence`))
        require(`sequence`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sequence" to `sequence`,
        "role" to `role`.wire,
        "state" to `state`.wire,
        "reason" to `reason`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2RelayPresence = V2RelayPresence(
            `type` = v2String(m["type"]),
            `sequence` = v2String(m["sequence"]),
            `role` = V2Role.fromWire(v2String(m["role"])),
            `state` = V2PresenceState.fromWire(v2String(m["state"])),
            `reason` = V2DepartureReason.fromWire(v2String(m["reason"]))
        )
    }
}

data class V2RelayKeepalive(
    val `type`: String = "relayKeepalive",
    val `sequence`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "relayKeepalive")
        require(`sequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`sequence`))
        require(`sequence`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sequence" to `sequence`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2RelayKeepalive = V2RelayKeepalive(
            `type` = v2String(m["type"]),
            `sequence` = v2String(m["sequence"])
        )
    }
}

data class V2RelayKeepaliveAck(
    val `type`: String = "relayKeepaliveAck",
    val `sequence`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "relayKeepaliveAck")
        require(`sequence`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`sequence`))
        require(`sequence`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "sequence" to `sequence`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2RelayKeepaliveAck = V2RelayKeepaliveAck(
            `type` = v2String(m["type"]),
            `sequence` = v2String(m["sequence"])
        )
    }
}

data class V2HelperHandoff(
    val `type`: String = "helperHandoff",
    val `version`: Long,
    val `operation`: V2HelperOperation,
    val `nonce`: String? = null,
    val `expiresAfterMs`: Long,
    val `descriptor`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "helperHandoff")
        require(`version` in 2L..2L)
        if (`nonce` != null) { require(`nonce`.toByteArray(Charsets.UTF_8).size in 64..64); require(Regex("^[0-9a-f]{64}$").matches(`nonce`)) }
        require(`expiresAfterMs` in 1000L..5000L)
        if (`descriptor` != null) { require(`descriptor` in 3L..1024L) }
        require((nonce == null) != (descriptor == null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "version" to `version`,
        "operation" to `operation`.wire,
        "nonce" to `nonce`?.let { it },
        "expiresAfterMs" to `expiresAfterMs`,
        "descriptor" to `descriptor`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2HelperHandoff = V2HelperHandoff(
            `type` = v2String(m["type"]),
            `version` = v2Long(m["version"]),
            `operation` = V2HelperOperation.fromWire(v2String(m["operation"])),
            `nonce` = m["nonce"]?.let { v2String(it) },
            `expiresAfterMs` = v2Long(m["expiresAfterMs"]),
            `descriptor` = m["descriptor"]?.let { v2Long(it) }
        )
    }
}

data class V2Provisioning(
    val `type`: String = "provisioning",
    val `version`: Long,
    val `pairingID`: String,
    val `expectedDeviceID`: String,
    val `channelID`: String,
    val `relayURL`: String,
    val `bearer`: String,
    val `psk`: String,
    val `macID`: String? = null,
    val `macName`: String? = null,
    val `localOnly`: Boolean? = null,
    val `fallbackRelayURL`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "provisioning")
        require(`version` in 2L..2L)
        require(`pairingID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`pairingID`))
        require(`expectedDeviceID`.toByteArray(Charsets.UTF_8).size in 1..128)
        require(`channelID`.toByteArray(Charsets.UTF_8).size in 16..128)
        require(Regex("^[A-Za-z0-9_-]+$").matches(`channelID`))
        require(`relayURL`.toByteArray(Charsets.UTF_8).size in 1..2048)
        require(`bearer`.toByteArray(Charsets.UTF_8).size in 43..43)
        require(Regex("^[A-Za-z0-9_-]{43}$").matches(`bearer`))
        require(`psk`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`psk`))
        if (`macID` != null) { require(`macID`.toByteArray(Charsets.UTF_8).size in 36..36); require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`macID`)) }
        if (`macName` != null) { require(`macName`.toByteArray(Charsets.UTF_8).size in 1..256) }
        if (`fallbackRelayURL` != null) { require(`fallbackRelayURL`.toByteArray(Charsets.UTF_8).size in 1..2048) }
    }
    override fun toString(): String = "V2Provisioning([redacted])"
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "version" to `version`,
        "pairingID" to `pairingID`,
        "expectedDeviceID" to `expectedDeviceID`,
        "channelID" to `channelID`,
        "relayURL" to `relayURL`,
        "bearer" to `bearer`,
        "psk" to `psk`,
        "macID" to `macID`?.let { it },
        "macName" to `macName`?.let { it },
        "localOnly" to `localOnly`?.let { it },
        "fallbackRelayURL" to `fallbackRelayURL`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Provisioning = V2Provisioning(
            `type` = v2String(m["type"]),
            `version` = v2Long(m["version"]),
            `pairingID` = v2String(m["pairingID"]),
            `expectedDeviceID` = v2String(m["expectedDeviceID"]),
            `channelID` = v2String(m["channelID"]),
            `relayURL` = v2String(m["relayURL"]),
            `bearer` = v2String(m["bearer"]),
            `psk` = v2String(m["psk"]),
            `macID` = m["macID"]?.let { v2String(it) },
            `macName` = m["macName"]?.let { v2String(it) },
            `localOnly` = m["localOnly"]?.let { v2Boolean(it) },
            `fallbackRelayURL` = m["fallbackRelayURL"]?.let { v2String(it) }
        )
    }
}

data class V2ProvisioningResult(
    val `type`: String = "provisioningResult",
    val `pairingID`: String,
    val `deviceID`: String,
    val `stored`: Boolean,
    val `code`: V2ErrorCode? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "provisioningResult")
        require(`pairingID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`pairingID`))
        require(`deviceID`.toByteArray(Charsets.UTF_8).size in 1..128)
        require(stored == (code == null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "pairingID" to `pairingID`,
        "deviceID" to `deviceID`,
        "stored" to `stored`,
        "code" to `code`?.let { it.wire }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ProvisioningResult = V2ProvisioningResult(
            `type` = v2String(m["type"]),
            `pairingID` = v2String(m["pairingID"]),
            `deviceID` = v2String(m["deviceID"]),
            `stored` = v2Boolean(m["stored"]),
            `code` = m["code"]?.let { V2ErrorCode.fromWire(v2String(it)) }
        )
    }
}

data class V2HelperAuthenticate(
    val `type`: String = "helperAuthenticate",
    val `nonce`: String,
    val `operation`: V2HelperOperation
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "helperAuthenticate")
        require(`nonce`.toByteArray(Charsets.UTF_8).size in 64..64)
        require(Regex("^[0-9a-f]{64}$").matches(`nonce`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "nonce" to `nonce`,
        "operation" to `operation`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2HelperAuthenticate = V2HelperAuthenticate(
            `type` = v2String(m["type"]),
            `nonce` = v2String(m["nonce"]),
            `operation` = V2HelperOperation.fromWire(v2String(m["operation"]))
        )
    }
}

data class V2HelperResult(
    val `type`: String = "helperResult",
    val `ok`: Boolean,
    val `code`: V2ErrorCode? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "helperResult")
        require(ok == (code == null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "ok" to `ok`,
        "code" to `code`?.let { it.wire }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2HelperResult = V2HelperResult(
            `type` = v2String(m["type"]),
            `ok` = v2Boolean(m["ok"]),
            `code` = m["code"]?.let { V2ErrorCode.fromWire(v2String(it)) }
        )
    }
}

data class V2GatewayOperation(
    val `type`: String = "gatewayOperation",
    val `requestID`: String,
    val `operation`: V2HelperOperation,
    val `resourceID`: String? = null,
    val `parameters`: Map<String, Any?>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "gatewayOperation")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        if (`resourceID` != null) { require(`resourceID`.toByteArray(Charsets.UTF_8).size in 32..32); require(Regex("^[0-9a-f]{32}$").matches(`resourceID`)) }
        require(`parameters`.size <= 256)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "operation" to `operation`.wire,
        "resourceID" to `resourceID`?.let { it },
        "parameters" to `parameters`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2GatewayOperation = V2GatewayOperation(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `operation` = V2HelperOperation.fromWire(v2String(m["operation"])),
            `resourceID` = m["resourceID"]?.let { v2String(it) },
            `parameters` = v2Object(m["parameters"])
        )
    }
}

enum class V2GuardPowerOutcome(val wire: String) {
    APPLIED("applied"),
    UNAVAILABLE("unavailable");
    companion object { fun fromWire(value: String): V2GuardPowerOutcome = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2GatewayResult(
    val `type`: String = "gatewayResult",
    val `requestID`: String,
    val `ok`: Boolean,
    val `resourceID`: String? = null,
    val `code`: V2ErrorCode? = null,
    val `guardPhase`: V2GuardPhase? = null,
    val `guardReason`: String? = null,
    val `guardPowerOutcome`: V2GuardPowerOutcome? = null,
    val `bitRate`: Long? = null,
    val `backpressureMs`: Long? = null,
    val `admittedMaxSize`: Long? = null,
    val `inputCommit`: V2InputCommitState? = null,
    val `inputFocusEpoch`: Long? = null,
    val `independentTiming`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "gatewayResult")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        if (`resourceID` != null) { require(`resourceID`.toByteArray(Charsets.UTF_8).size in 32..32); require(Regex("^[0-9a-f]{32}$").matches(`resourceID`)) }
        if (`guardReason` != null) { require(`guardReason`.toByteArray(Charsets.UTF_8).size in 1..64); require(Regex("^[a-z_]+$").matches(`guardReason`)) }
        if (`bitRate` != null) { require(`bitRate` in 64000L..20000000L) }
        if (`backpressureMs` != null) { require(`backpressureMs` in 0L..60000L) }
        if (`admittedMaxSize` != null) { require(`admittedMaxSize` in 320L..2560L) }
        if (`inputFocusEpoch` != null) { require(`inputFocusEpoch` in 1L..2147483647L) }
        if (`independentTiming` != null) { require(`independentTiming`.toByteArray(Charsets.UTF_8).size in 32..5836) }
        require(ok == (code == null))
        require((inputCommit == null) == (inputFocusEpoch == null))
        require(inputCommit == null || ok)
        require(independentTiming == null || ok)
        require(guardPowerOutcome == null || (ok && guardPhase == V2GuardPhase.RELEASED))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "ok" to `ok`,
        "resourceID" to `resourceID`?.let { it },
        "code" to `code`?.let { it.wire },
        "guardPhase" to `guardPhase`?.let { it.wire },
        "guardReason" to `guardReason`?.let { it },
        "guardPowerOutcome" to `guardPowerOutcome`?.let { it.wire },
        "bitRate" to `bitRate`?.let { it },
        "backpressureMs" to `backpressureMs`?.let { it },
        "admittedMaxSize" to `admittedMaxSize`?.let { it },
        "inputCommit" to `inputCommit`?.let { it.wire },
        "inputFocusEpoch" to `inputFocusEpoch`?.let { it },
        "independentTiming" to `independentTiming`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2GatewayResult = V2GatewayResult(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `ok` = v2Boolean(m["ok"]),
            `resourceID` = m["resourceID"]?.let { v2String(it) },
            `code` = m["code"]?.let { V2ErrorCode.fromWire(v2String(it)) },
            `guardPhase` = m["guardPhase"]?.let { V2GuardPhase.fromWire(v2String(it)) },
            `guardReason` = m["guardReason"]?.let { v2String(it) },
            `guardPowerOutcome` = m["guardPowerOutcome"]?.let { V2GuardPowerOutcome.fromWire(v2String(it)) },
            `bitRate` = m["bitRate"]?.let { v2Long(it) },
            `backpressureMs` = m["backpressureMs"]?.let { v2Long(it) },
            `admittedMaxSize` = m["admittedMaxSize"]?.let { v2Long(it) },
            `inputCommit` = m["inputCommit"]?.let { V2InputCommitState.fromWire(v2String(it)) },
            `inputFocusEpoch` = m["inputFocusEpoch"]?.let { v2Long(it) },
            `independentTiming` = m["independentTiming"]?.let { v2String(it) }
        )
    }
}

data class V2Diagnostic(
    val `type`: String = "diagnostic",
    val `category`: V2DiagnosticCategory,
    val `event`: V2DiagnosticEvent,
    val `code`: Long,
    val `count`: Long,
    val `lane`: Long,
    val `byteCount`: Long,
    val `lastFailureAgeSeconds`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "diagnostic")
        require(`code` in -2147483648L..2147483647L)
        require(`count` in 0L..2147483647L)
        require(`lane` in -1L..3L)
        require(`byteCount` in 0L..16777216L)
        require(`lastFailureAgeSeconds` in 0L..604800L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "category" to `category`.wire,
        "event" to `event`.wire,
        "code" to `code`,
        "count" to `count`,
        "lane" to `lane`,
        "byteCount" to `byteCount`,
        "lastFailureAgeSeconds" to `lastFailureAgeSeconds`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Diagnostic = V2Diagnostic(
            `type` = v2String(m["type"]),
            `category` = V2DiagnosticCategory.fromWire(v2String(m["category"])),
            `event` = V2DiagnosticEvent.fromWire(v2String(m["event"])),
            `code` = v2Long(m["code"]),
            `count` = v2Long(m["count"]),
            `lane` = v2Long(m["lane"]),
            `byteCount` = v2Long(m["byteCount"]),
            `lastFailureAgeSeconds` = v2Long(m["lastFailureAgeSeconds"])
        )
    }
}

enum class V2BluetoothPhase(val wire: String) {
    INTENT("intent"),
    POLICY("policy"),
    PROFILE("profile"),
    HFP("hfp"),
    SCO("sco"),
    TEARDOWN("teardown"),
    QUARANTINE("quarantine");
    companion object { fun fromWire(value: String): V2BluetoothPhase = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2BluetoothReason(val wire: String) {
    NONE("none"),
    STALE("stale"),
    EXTERNAL("external"),
    DISABLED("disabled"),
    NOCALL("noCall"),
    QUARANTINED("quarantined"),
    OWNER("owner"),
    INSTABILITY("instability"),
    TIMEOUT("timeout"),
    CANCELLED("cancelled"),
    UNAVAILABLE("unavailable");
    companion object { fun fromWire(value: String): V2BluetoothReason = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2BluetoothReadiness(val wire: String) {
    UNKNOWN("unknown"),
    PENDING("pending"),
    READY("ready"),
    UNAVAILABLE("unavailable"),
    UNSUPPORTED("unsupported"),
    PERMISSION("permission");
    companion object { fun fromWire(value: String): V2BluetoothReadiness = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

enum class V2BluetoothOwner(val wire: String) {
    NONE("none"),
    MAIN("main"),
    FORWARDEDHELPER("forwardedHelper"),
    PHONE("phone");
    companion object { fun fromWire(value: String): V2BluetoothOwner = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2BluetoothTransition(
    val `phase`: V2BluetoothPhase,
    val `reason`: V2BluetoothReason,
    val `elapsedMs`: Long,
    val `callAgeMs`: Long,
    val `profileAgeMs`: Long,
    val `readiness`: V2BluetoothReadiness,
    val `hfpCount`: Long,
    val `a2dpCount`: Long,
    val `leCount`: Long,
    val `selfPresent`: Boolean,
    val `externalPresent`: Boolean,
    val `sharedPresent`: Boolean,
    val `hfpConnected`: Boolean,
    val `scoConnected`: Boolean,
    val `owner`: V2BluetoothOwner,
    val `attempts`: Long,
    val `nativeCode`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`elapsedMs` in 0L..604800000L)
        require(`callAgeMs` in -1L..604800000L)
        require(`profileAgeMs` in -1L..604800000L)
        require(`hfpCount` in 0L..64L)
        require(`a2dpCount` in 0L..64L)
        require(`leCount` in 0L..64L)
        require(`attempts` in 0L..3L)
        require(`nativeCode` in -2147483648L..2147483647L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "phase" to `phase`.wire,
        "reason" to `reason`.wire,
        "elapsedMs" to `elapsedMs`,
        "callAgeMs" to `callAgeMs`,
        "profileAgeMs" to `profileAgeMs`,
        "readiness" to `readiness`.wire,
        "hfpCount" to `hfpCount`,
        "a2dpCount" to `a2dpCount`,
        "leCount" to `leCount`,
        "selfPresent" to `selfPresent`,
        "externalPresent" to `externalPresent`,
        "sharedPresent" to `sharedPresent`,
        "hfpConnected" to `hfpConnected`,
        "scoConnected" to `scoConnected`,
        "owner" to `owner`.wire,
        "attempts" to `attempts`,
        "nativeCode" to `nativeCode`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2BluetoothTransition = V2BluetoothTransition(
            `phase` = V2BluetoothPhase.fromWire(v2String(m["phase"])),
            `reason` = V2BluetoothReason.fromWire(v2String(m["reason"])),
            `elapsedMs` = v2Long(m["elapsedMs"]),
            `callAgeMs` = v2Long(m["callAgeMs"]),
            `profileAgeMs` = v2Long(m["profileAgeMs"]),
            `readiness` = V2BluetoothReadiness.fromWire(v2String(m["readiness"])),
            `hfpCount` = v2Long(m["hfpCount"]),
            `a2dpCount` = v2Long(m["a2dpCount"]),
            `leCount` = v2Long(m["leCount"]),
            `selfPresent` = v2Boolean(m["selfPresent"]),
            `externalPresent` = v2Boolean(m["externalPresent"]),
            `sharedPresent` = v2Boolean(m["sharedPresent"]),
            `hfpConnected` = v2Boolean(m["hfpConnected"]),
            `scoConnected` = v2Boolean(m["scoConnected"]),
            `owner` = V2BluetoothOwner.fromWire(v2String(m["owner"])),
            `attempts` = v2Long(m["attempts"]),
            `nativeCode` = v2Long(m["nativeCode"])
        )
    }
}

data class V2DiagnosticExport(
    val `version`: Long,
    val `events`: List<V2Diagnostic>,
    val `bluetooth`: List<V2BluetoothTransition>? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`version` in 2L..2L)
        require(`events`.size in 0..256)
        `events`.forEach { item -> item.validate() }
        if (`bluetooth` != null) { require(`bluetooth`.size in 0..96); `bluetooth`.forEach { item -> item.validate() } }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "version" to `version`,
        "events" to `events`.map { item -> item.toMap() },
        "bluetooth" to `bluetooth`?.let { it.map { item -> item.toMap() } }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2DiagnosticExport = V2DiagnosticExport(
            `version` = v2Long(m["version"]),
            `events` = v2List(m["events"]).map { item -> V2Diagnostic.fromMap(v2Object(item)) },
            `bluetooth` = m["bluetooth"]?.let { v2List(it).map { item -> V2BluetoothTransition.fromMap(v2Object(item)) } }
        )
    }
}

data class V2CleanupRequest(
    val `type`: String = "cleanupRequest",
    val `deviceNamespace`: String,
    val `generation`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "cleanupRequest")
        require(`deviceNamespace`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`deviceNamespace`))
        require(`generation`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`generation`))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "deviceNamespace" to `deviceNamespace`,
        "generation" to `generation`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2CleanupRequest = V2CleanupRequest(
            `type` = v2String(m["type"]),
            `deviceNamespace` = v2String(m["deviceNamespace"]),
            `generation` = v2String(m["generation"])
        )
    }
}

data class V2CleanupReceipt(
    val `type`: String = "cleanupReceipt",
    val `generation`: String,
    val `owner`: V2CleanupOwner,
    val `result`: V2CleanupResult,
    val `removedCount`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "cleanupReceipt")
        require(`generation`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`generation`))
        require(`removedCount` in 0L..1000000L)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "generation" to `generation`,
        "owner" to `owner`.wire,
        "result" to `result`.wire,
        "removedCount" to `removedCount`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2CleanupReceipt = V2CleanupReceipt(
            `type` = v2String(m["type"]),
            `generation` = v2String(m["generation"]),
            `owner` = V2CleanupOwner.fromWire(v2String(m["owner"])),
            `result` = V2CleanupResult.fromWire(v2String(m["result"])),
            `removedCount` = v2Long(m["removedCount"])
        )
    }
}

data class V2PhoneNumberIdentity(
    val `number`: String,
    val `countryISO`: String,
    val `e164`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`number`.toByteArray(Charsets.UTF_8).size in 1..320)
        require(`countryISO`.toByteArray(Charsets.UTF_8).size in 0..2)
        if (`e164` != null) { require(`e164`.toByteArray(Charsets.UTF_8).size in 4..16); require(Regex("^[+][0-9]{3,15}$").matches(`e164`)) }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "number" to `number`,
        "countryISO" to `countryISO`,
        "e164" to `e164`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2PhoneNumberIdentity = V2PhoneNumberIdentity(
            `number` = v2String(m["number"]),
            `countryISO` = v2String(m["countryISO"]),
            `e164` = m["e164"]?.let { v2String(it) }
        )
    }
}

data class V2Participant(
    val `address`: String,
    val `displayName`: String? = null,
    val `isSelf`: Boolean,
    val `phoneNumberIdentity`: V2PhoneNumberIdentity? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`address`.toByteArray(Charsets.UTF_8).size in 1..320)
        if (`displayName` != null) { require(`displayName`.toByteArray(Charsets.UTF_8).size in 0..256) }
        if (`phoneNumberIdentity` != null) { `phoneNumberIdentity`.validate() }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "address" to `address`,
        "displayName" to `displayName`?.let { it },
        "isSelf" to `isSelf`,
        "phoneNumberIdentity" to `phoneNumberIdentity`?.let { it.toMap() }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2Participant = V2Participant(
            `address` = v2String(m["address"]),
            `displayName` = m["displayName"]?.let { v2String(it) },
            `isSelf` = v2Boolean(m["isSelf"]),
            `phoneNumberIdentity` = m["phoneNumberIdentity"]?.let { V2PhoneNumberIdentity.fromMap(v2Object(it)) }
        )
    }
}

data class V2MessageFields(
    val `box`: V2MessageBox,
    val `status`: V2MessageStatus,
    val `participants`: List<V2Participant>,
    val `group`: Boolean,
    val `providerID`: String,
    val `subscriptionID`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`participants`.size in 1..100)
        `participants`.forEach { item -> item.validate() }
        require(`providerID`.toByteArray(Charsets.UTF_8).size in 1..128)
        if (`subscriptionID` != null) { require(`subscriptionID` in 0L..2147483647L) }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "box" to `box`.wire,
        "status" to `status`.wire,
        "participants" to `participants`.map { item -> item.toMap() },
        "group" to `group`,
        "providerID" to `providerID`,
        "subscriptionID" to `subscriptionID`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2MessageFields = V2MessageFields(
            `box` = V2MessageBox.fromWire(v2String(m["box"])),
            `status` = V2MessageStatus.fromWire(v2String(m["status"])),
            `participants` = v2List(m["participants"]).map { item -> V2Participant.fromMap(v2Object(item)) },
            `group` = v2Boolean(m["group"]),
            `providerID` = v2String(m["providerID"]),
            `subscriptionID` = m["subscriptionID"]?.let { v2Long(it) }
        )
    }
}

data class V2MessageReceipt(
    val `type`: String = "messageReceipt",
    val `requestID`: String,
    val `state`: V2ReceiptState,
    val `actualSubscriptionID`: Long? = null,
    val `providerID`: String? = null,
    val `partsTotal`: Long,
    val `partsSent`: Long,
    val `partsDelivered`: Long
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "messageReceipt")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        if (`actualSubscriptionID` != null) { require(`actualSubscriptionID` in 0L..2147483647L) }
        if (`providerID` != null) { require(`providerID`.toByteArray(Charsets.UTF_8).size in 1..128) }
        require(`partsTotal` in 1L..255L)
        require(`partsSent` in 0L..255L)
        require(`partsDelivered` in 0L..255L)
        require(partsDelivered <= partsSent && partsSent <= partsTotal)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "state" to `state`.wire,
        "actualSubscriptionID" to `actualSubscriptionID`?.let { it },
        "providerID" to `providerID`?.let { it },
        "partsTotal" to `partsTotal`,
        "partsSent" to `partsSent`,
        "partsDelivered" to `partsDelivered`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2MessageReceipt = V2MessageReceipt(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `state` = V2ReceiptState.fromWire(v2String(m["state"])),
            `actualSubscriptionID` = m["actualSubscriptionID"]?.let { v2Long(it) },
            `providerID` = m["providerID"]?.let { v2String(it) },
            `partsTotal` = v2Long(m["partsTotal"]),
            `partsSent` = v2Long(m["partsSent"]),
            `partsDelivered` = v2Long(m["partsDelivered"])
        )
    }
}

data class V2ContactsRevision(
    val `type`: String = "contactsRevision",
    val `observation`: V2Observation,
    val `revision`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "contactsRevision")
        `observation`.validate()
        require(`revision`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`revision`))
        require(`revision`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "observation" to `observation`.toMap(),
        "revision" to `revision`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ContactsRevision = V2ContactsRevision(
            `type` = v2String(m["type"]),
            `observation` = V2Observation.fromMap(v2Object(m["observation"])),
            `revision` = v2String(m["revision"])
        )
    }
}

data class V2MmsLimit(
    val `subscriptionID`: Long,
    val `maxMessageBytes`: Long,
    val `maxAttachmentBytes`: Long,
    val `maxWidth`: Long,
    val `maxHeight`: Long,
    val `known`: Boolean
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`subscriptionID` in 0L..2147483647L)
        require(`maxMessageBytes` in 1L..20971520L)
        require(`maxAttachmentBytes` in 1L..20971520L)
        require(`maxWidth` in 1L..8192L)
        require(`maxHeight` in 1L..8192L)
        require(maxAttachmentBytes <= maxMessageBytes)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "subscriptionID" to `subscriptionID`,
        "maxMessageBytes" to `maxMessageBytes`,
        "maxAttachmentBytes" to `maxAttachmentBytes`,
        "maxWidth" to `maxWidth`,
        "maxHeight" to `maxHeight`,
        "known" to `known`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2MmsLimit = V2MmsLimit(
            `subscriptionID` = v2Long(m["subscriptionID"]),
            `maxMessageBytes` = v2Long(m["maxMessageBytes"]),
            `maxAttachmentBytes` = v2Long(m["maxAttachmentBytes"]),
            `maxWidth` = v2Long(m["maxWidth"]),
            `maxHeight` = v2Long(m["maxHeight"]),
            `known` = v2Boolean(m["known"])
        )
    }
}

data class V2MmsLimits(
    val `type`: String = "mmsLimits",
    val `revision`: String,
    val `limits`: List<V2MmsLimit>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "mmsLimits")
        require(`revision`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`revision`))
        require(`revision`.toLongOrNull() != null)
        require(`limits`.size in 0..8)
        `limits`.forEach { item -> item.validate() }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "revision" to `revision`,
        "limits" to `limits`.map { item -> item.toMap() }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2MmsLimits = V2MmsLimits(
            `type` = v2String(m["type"]),
            `revision` = v2String(m["revision"]),
            `limits` = v2List(m["limits"]).map { item -> V2MmsLimit.fromMap(v2Object(item)) }
        )
    }
}

data class V2PublicNotification(
    val `title`: String,
    val `body`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`title`.toByteArray(Charsets.UTF_8).size in 0..512)
        require(`body`.toByteArray(Charsets.UTF_8).size in 0..4096)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "title" to `title`,
        "body" to `body`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2PublicNotification = V2PublicNotification(
            `title` = v2String(m["title"]),
            `body` = v2String(m["body"])
        )
    }
}

data class V2NotificationFields(
    val `visibility`: V2Visibility,
    val `localOnly`: Boolean,
    val `publicVersion`: V2PublicNotification? = null,
    val `groupKey`: String? = null,
    val `groupSummary`: Boolean,
    val `alertOnce`: Boolean,
    val `logicalRevision`: String,
    val `imageStatus`: V2ImageStatus
) : V2Wire {
    init { validate() }
    override fun validate() {
        if (`publicVersion` != null) { `publicVersion`.validate() }
        if (`groupKey` != null) { require(`groupKey`.toByteArray(Charsets.UTF_8).size in 1..256) }
        require(`logicalRevision`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`logicalRevision`))
        require(`logicalRevision`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "visibility" to `visibility`.wire,
        "localOnly" to `localOnly`,
        "publicVersion" to `publicVersion`?.let { it.toMap() },
        "groupKey" to `groupKey`?.let { it },
        "groupSummary" to `groupSummary`,
        "alertOnce" to `alertOnce`,
        "logicalRevision" to `logicalRevision`,
        "imageStatus" to `imageStatus`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2NotificationFields = V2NotificationFields(
            `visibility` = V2Visibility.fromWire(v2String(m["visibility"])),
            `localOnly` = v2Boolean(m["localOnly"]),
            `publicVersion` = m["publicVersion"]?.let { V2PublicNotification.fromMap(v2Object(it)) },
            `groupKey` = m["groupKey"]?.let { v2String(it) },
            `groupSummary` = v2Boolean(m["groupSummary"]),
            `alertOnce` = v2Boolean(m["alertOnce"]),
            `logicalRevision` = v2String(m["logicalRevision"]),
            `imageStatus` = V2ImageStatus.fromWire(v2String(m["imageStatus"]))
        )
    }
}

data class V2ClearItem(
    val `id`: String,
    val `logicalRevision`: String
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`id`.toByteArray(Charsets.UTF_8).size in 1..256)
        require(`logicalRevision`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`logicalRevision`))
        require(`logicalRevision`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "id" to `id`,
        "logicalRevision" to `logicalRevision`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ClearItem = V2ClearItem(
            `id` = v2String(m["id"]),
            `logicalRevision` = v2String(m["logicalRevision"])
        )
    }
}

data class V2ClearAllRequest(
    val `type`: String = "clearAllRequest",
    val `requestID`: String,
    val `items`: List<V2ClearItem>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "clearAllRequest")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`items`.size in 1..200)
        `items`.forEach { item -> item.validate() }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "items" to `items`.map { item -> item.toMap() }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ClearAllRequest = V2ClearAllRequest(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `items` = v2List(m["items"]).map { item -> V2ClearItem.fromMap(v2Object(item)) }
        )
    }
}

data class V2ClearItemResult(
    val `id`: String,
    val `outcome`: V2ClearOutcome
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`id`.toByteArray(Charsets.UTF_8).size in 1..256)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "id" to `id`,
        "outcome" to `outcome`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ClearItemResult = V2ClearItemResult(
            `id` = v2String(m["id"]),
            `outcome` = V2ClearOutcome.fromWire(v2String(m["outcome"]))
        )
    }
}

data class V2ClearAllResult(
    val `type`: String = "clearAllResult",
    val `requestID`: String,
    val `results`: List<V2ClearItemResult>
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "clearAllResult")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`results`.size in 1..200)
        `results`.forEach { item -> item.validate() }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "results" to `results`.map { item -> item.toMap() }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ClearAllResult = V2ClearAllResult(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `results` = v2List(m["results"]).map { item -> V2ClearItemResult.fromMap(v2Object(item)) }
        )
    }
}

enum class V2ActionReceiptState(val wire: String) {
    ACCEPTED("accepted"),
    SUBMITTED("submitted"),
    FAILED("failed"),
    UNKNOWN("unknown");
    companion object { fun fromWire(value: String): V2ActionReceiptState = entries.firstOrNull { it.wire == value } ?: error("invalid") }
}

data class V2NotificationActionReceipt(
    val `type`: String = "notificationActionReceipt",
    val `requestID`: String,
    val `notificationID`: String,
    val `logicalRevision`: String,
    val `state`: V2ActionReceiptState
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "notificationActionReceipt")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`notificationID`.toByteArray(Charsets.UTF_8).size in 1..256)
        require(`logicalRevision`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`logicalRevision`))
        require(`logicalRevision`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "notificationID" to `notificationID`,
        "logicalRevision" to `logicalRevision`,
        "state" to `state`.wire
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2NotificationActionReceipt = V2NotificationActionReceipt(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `notificationID` = v2String(m["notificationID"]),
            `logicalRevision` = v2String(m["logicalRevision"]),
            `state` = V2ActionReceiptState.fromWire(v2String(m["state"]))
        )
    }
}

data class V2ClipboardResult(
    val `type`: String = "clipboardResult",
    val `requestID`: String,
    val `revision`: String,
    val `outcome`: V2ClipboardOutcome,
    val `reason`: V2ErrorCode? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "clipboardResult")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`revision`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`revision`))
        require(`revision`.toLongOrNull() != null)
        require(reason == null || outcome == V2ClipboardOutcome.REJECTED)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "revision" to `revision`,
        "outcome" to `outcome`.wire,
        "reason" to `reason`?.let { it.wire }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2ClipboardResult = V2ClipboardResult(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `revision` = v2String(m["revision"]),
            `outcome` = V2ClipboardOutcome.fromWire(v2String(m["outcome"])),
            `reason` = m["reason"]?.let { V2ErrorCode.fromWire(v2String(it)) }
        )
    }
}

data class V2NotificationImage(
    val `type`: String = "notificationImage",
    val `id`: String,
    val `status`: V2ImageStatus,
    val `transferID`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "notificationImage")
        require(`id`.toByteArray(Charsets.UTF_8).size in 1..256)
        if (`transferID` != null) { require(`transferID`.toByteArray(Charsets.UTF_8).size in 36..36); require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`transferID`)) }
        require((status == V2ImageStatus.AVAILABLE) == (transferID != null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "id" to `id`,
        "status" to `status`.wire,
        "transferID" to `transferID`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2NotificationImage = V2NotificationImage(
            `type` = v2String(m["type"]),
            `id` = v2String(m["id"]),
            `status` = V2ImageStatus.fromWire(v2String(m["status"])),
            `transferID` = m["transferID"]?.let { v2String(it) }
        )
    }
}

data class V2CallFields(
    val `generation`: String,
    val `disposition`: V2CallDisposition,
    val `waiting`: Boolean,
    val `identityKnown`: Boolean,
    val `subscriptionID`: Long? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`generation`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`generation`))
        require(`generation`.toLongOrNull() != null)
        if (`subscriptionID` != null) { require(`subscriptionID` in 0L..2147483647L) }
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "generation" to `generation`,
        "disposition" to `disposition`.wire,
        "waiting" to `waiting`,
        "identityKnown" to `identityKnown`,
        "subscriptionID" to `subscriptionID`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2CallFields = V2CallFields(
            `generation` = v2String(m["generation"]),
            `disposition` = V2CallDisposition.fromWire(v2String(m["disposition"])),
            `waiting` = v2Boolean(m["waiting"]),
            `identityKnown` = v2Boolean(m["identityKnown"]),
            `subscriptionID` = m["subscriptionID"]?.let { v2Long(it) }
        )
    }
}

data class V2CallActionRequest(
    val `type`: String = "callActionRequest",
    val `requestID`: String,
    val `action`: V2CallAction,
    val `sourceEpoch`: String,
    val `expectedGeneration`: String,
    val `leaseID`: String,
    val `number`: String? = null
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "callActionRequest")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`sourceEpoch`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`sourceEpoch`))
        require(`expectedGeneration`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`expectedGeneration`))
        require(`expectedGeneration`.toLongOrNull() != null)
        require(`leaseID`.toByteArray(Charsets.UTF_8).size in 32..32)
        require(Regex("^[0-9a-f]{32}$").matches(`leaseID`))
        if (`number` != null) { require(`number`.toByteArray(Charsets.UTF_8).size in 1..64); require(Regex("^[+0-9*#]+$").matches(`number`)) }
        require((action == V2CallAction.DIAL) == (number != null))
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "action" to `action`.wire,
        "sourceEpoch" to `sourceEpoch`,
        "expectedGeneration" to `expectedGeneration`,
        "leaseID" to `leaseID`,
        "number" to `number`?.let { it }
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2CallActionRequest = V2CallActionRequest(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `action` = V2CallAction.fromWire(v2String(m["action"])),
            `sourceEpoch` = v2String(m["sourceEpoch"]),
            `expectedGeneration` = v2String(m["expectedGeneration"]),
            `leaseID` = v2String(m["leaseID"]),
            `number` = m["number"]?.let { v2String(it) }
        )
    }
}

data class V2CallActionResult(
    val `type`: String = "callActionResult",
    val `requestID`: String,
    val `generation`: String,
    val `disposition`: V2CallDisposition,
    val `confirmed`: Boolean
) : V2Wire {
    init { validate() }
    override fun validate() {
        require(`type` == "callActionResult")
        require(`requestID`.toByteArray(Charsets.UTF_8).size in 36..36)
        require(Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$").matches(`requestID`))
        require(`generation`.toByteArray(Charsets.UTF_8).size in 1..19)
        require(Regex("^(0|[1-9][0-9]{0,18})$").matches(`generation`))
        require(`generation`.toLongOrNull() != null)
    }
    override fun toMap(): Map<String, Any?> = linkedMapOf<String, Any?>(
        "type" to `type`,
        "requestID" to `requestID`,
        "generation" to `generation`,
        "disposition" to `disposition`.wire,
        "confirmed" to `confirmed`
    ).filterValues { it != null }
    companion object {
        fun fromMap(m: Map<String, Any?>): V2CallActionResult = V2CallActionResult(
            `type` = v2String(m["type"]),
            `requestID` = v2String(m["requestID"]),
            `generation` = v2String(m["generation"]),
            `disposition` = V2CallDisposition.fromWire(v2String(m["disposition"])),
            `confirmed` = v2Boolean(m["confirmed"])
        )
    }
}

object V2FixtureCodec {
    fun decode(schema: String, value: Map<String, Any?>): V2Wire = when (schema) {
        "VersionRange" -> V2VersionRange.fromMap(value)
        "Hello" -> V2Hello.fromMap(value)
        "Finished" -> V2Finished.fromMap(value)
        "Ready" -> V2Ready.fromMap(value)
        "ReadyAck" -> V2ReadyAck.fromMap(value)
        "Ping" -> V2Ping.fromMap(value)
        "Pong" -> V2Pong.fromMap(value)
        "Rekey" -> V2Rekey.fromMap(value)
        "SessionClose" -> V2SessionClose.fromMap(value)
        "Failure" -> V2Failure.fromMap(value)
        "ProductRequest" -> V2ProductRequest.fromMap(value)
        "ProductReply" -> V2ProductReply.fromMap(value)
        "Observation" -> V2Observation.fromMap(value)
        "Snapshot" -> V2Snapshot.fromMap(value)
        "Event" -> V2Event.fromMap(value)
        "PageRequest" -> V2PageRequest.fromMap(value)
        "Page" -> V2Page.fromMap(value)
        "TransferOffer" -> V2TransferOffer.fromMap(value)
        "TransferStatusRequest" -> V2TransferStatusRequest.fromMap(value)
        "TransferStatus" -> V2TransferStatus.fromMap(value)
        "TransferAck" -> V2TransferAck.fromMap(value)
        "TransferResume" -> V2TransferResume.fromMap(value)
        "TransferCancel" -> V2TransferCancel.fromMap(value)
        "TransferCommit" -> V2TransferCommit.fromMap(value)
        "Enrollment" -> V2Enrollment.fromMap(value)
        "EnrollmentResult" -> V2EnrollmentResult.fromMap(value)
        "RelayHello" -> V2RelayHello.fromMap(value)
        "RelayPolicy" -> V2RelayPolicy.fromMap(value)
        "RelayPresence" -> V2RelayPresence.fromMap(value)
        "RelayKeepalive" -> V2RelayKeepalive.fromMap(value)
        "RelayKeepaliveAck" -> V2RelayKeepaliveAck.fromMap(value)
        "HelperHandoff" -> V2HelperHandoff.fromMap(value)
        "Provisioning" -> V2Provisioning.fromMap(value)
        "ProvisioningResult" -> V2ProvisioningResult.fromMap(value)
        "HelperAuthenticate" -> V2HelperAuthenticate.fromMap(value)
        "HelperResult" -> V2HelperResult.fromMap(value)
        "GatewayOperation" -> V2GatewayOperation.fromMap(value)
        "GatewayResult" -> V2GatewayResult.fromMap(value)
        "Diagnostic" -> V2Diagnostic.fromMap(value)
        "BluetoothTransition" -> V2BluetoothTransition.fromMap(value)
        "DiagnosticExport" -> V2DiagnosticExport.fromMap(value)
        "CleanupRequest" -> V2CleanupRequest.fromMap(value)
        "CleanupReceipt" -> V2CleanupReceipt.fromMap(value)
        "PhoneNumberIdentity" -> V2PhoneNumberIdentity.fromMap(value)
        "Participant" -> V2Participant.fromMap(value)
        "MessageFields" -> V2MessageFields.fromMap(value)
        "MessageReceipt" -> V2MessageReceipt.fromMap(value)
        "ContactsRevision" -> V2ContactsRevision.fromMap(value)
        "MmsLimit" -> V2MmsLimit.fromMap(value)
        "MmsLimits" -> V2MmsLimits.fromMap(value)
        "PublicNotification" -> V2PublicNotification.fromMap(value)
        "NotificationFields" -> V2NotificationFields.fromMap(value)
        "ClearItem" -> V2ClearItem.fromMap(value)
        "ClearAllRequest" -> V2ClearAllRequest.fromMap(value)
        "ClearItemResult" -> V2ClearItemResult.fromMap(value)
        "ClearAllResult" -> V2ClearAllResult.fromMap(value)
        "NotificationActionReceipt" -> V2NotificationActionReceipt.fromMap(value)
        "ClipboardResult" -> V2ClipboardResult.fromMap(value)
        "NotificationImage" -> V2NotificationImage.fromMap(value)
        "CallFields" -> V2CallFields.fromMap(value)
        "CallActionRequest" -> V2CallActionRequest.fromMap(value)
        "CallActionResult" -> V2CallActionResult.fromMap(value)
        else -> error("invalid")
    }
}
