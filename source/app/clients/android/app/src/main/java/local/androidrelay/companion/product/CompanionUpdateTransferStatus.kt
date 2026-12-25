package local.androidrelay.companion.product

import local.androidrelay.companion.protocolv2.V2TransferState
import local.androidrelay.companion.protocolv2.V2TransferStatus

internal object CompanionUpdateTransferStatus {
    @Volatile private var read: ((String) -> V2TransferStatus?)? = null
    fun bind(reader: (String) -> V2TransferStatus?) { read = reader }
    fun snapshot(pairing: String): V2TransferStatus? = read?.invoke(pairing)
    fun phase(status: V2TransferStatus): String? = when (status.state) {
        V2TransferState.OFFERED, V2TransferState.RECEIVING -> "transferring"
        V2TransferState.PAUSED -> "paused_transfer"
        V2TransferState.COMMITTING -> "verifying_transfer"
        V2TransferState.COMPLETED -> "staged"
        else -> null
    }
}
