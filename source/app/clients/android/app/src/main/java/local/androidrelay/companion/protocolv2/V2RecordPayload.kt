package local.androidrelay.companion.protocolv2

object V2RecordPayload {
    fun decode(bytes: ByteArray, kind: V2RecordKind): V2Wire? = when (kind) {
        V2RecordKind.READY -> V2JSON.decode("Ready", bytes)
        V2RecordKind.READY_ACK -> V2JSON.decode("ReadyAck", bytes)
        V2RecordKind.PING -> V2JSON.decode("Ping", bytes)
        V2RecordKind.PONG -> V2JSON.decode("Pong", bytes)
        V2RecordKind.PRODUCT_REQUEST -> V2JSON.decode("ProductRequest", bytes)
        V2RecordKind.PRODUCT_REPLY -> V2JSON.decode("ProductReply", bytes)
        V2RecordKind.SNAPSHOT -> V2JSON.decode("Snapshot", bytes)
        V2RecordKind.EVENT -> V2JSON.decode("Event", bytes)
        V2RecordKind.DIAGNOSTIC -> V2JSON.decode("Diagnostic", bytes)
        V2RecordKind.REKEY -> V2JSON.decode("Rekey", bytes)
        V2RecordKind.CLOSE -> V2JSON.decode("SessionClose", bytes)
        V2RecordKind.ERROR -> { require(bytes.size <= 1024) { "size" }; V2JSON.decode("Failure", bytes) }
        V2RecordKind.BULK -> { V2BulkHeader.decodeRecord(bytes); null }
        V2RecordKind.SCREEN_DATA -> { require(bytes.size in 1..V2JSON.MAXIMUM_BYTES); null }
        V2RecordKind.TRANSFER_CONTROL -> when (V2JSON.parse(bytes)["type"]) {
            "transferOffer" -> V2JSON.decode("TransferOffer", bytes)
            "transferStatusRequest" -> V2JSON.decode("TransferStatusRequest", bytes)
            "transferStatus" -> V2JSON.decode("TransferStatus", bytes)
            "transferAck" -> V2JSON.decode("TransferAck", bytes)
            "transferResume" -> V2JSON.decode("TransferResume", bytes)
            "transferCancel" -> V2JSON.decode("TransferCancel", bytes)
            "transferCommit" -> V2JSON.decode("TransferCommit", bytes)
            else -> error("invalid")
        }
        V2RecordKind.PEER_SIGNAL, V2RecordKind.SCREEN_CONTROL -> {
            require(V2JSON.parse(bytes).size <= 256); null
        }
        V2RecordKind.MAC_CONTROL_REQUEST, V2RecordKind.MAC_CONTROL_REPLY -> {
            MacControlV2Adapter.envelope(bytes, kind); null
        }
        V2RecordKind.SCREEN_SIGNAL -> { RealtimeScreenV2Adapter.envelope(bytes); null }
    }
}
