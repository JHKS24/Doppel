package local.androidrelay.companion.protocolv2

internal class V2PreviousTrafficEpoch : IllegalStateException("retired_key_epoch")

internal fun V2KeyMaterial.advancingTraffic(sender: V2Role, epoch: ULong): V2KeyMaterial {
    val previous = if (sender == V2Role.MAC) macKey else phoneKey
    val context = sessionID + byteArrayOf(if (sender == V2Role.MAC) 0 else 1) + V2Bytes.be(epoch, 4)
    val prk = V2KeySchedule.hmac(transcriptHash, previous)
    fun expand(label: String, count: Int) = V2KeySchedule.hmac(prk,
        ("AndroidRelay/v2/traffic-epoch/" + label + "\u0000").toByteArray(Charsets.UTF_8) + context + byteArrayOf(1)).copyOf(count)
    return try {
        val key = expand("key",32); val iv = expand("iv",12)
        V2KeyMaterial(sessionID.copyOf(), transcriptHash.copyOf(),
            if (sender == V2Role.MAC) key else macKey.copyOf(), if (sender == V2Role.PHONE) key else phoneKey.copyOf(),
            if (sender == V2Role.MAC) iv else macIV.copyOf(), if (sender == V2Role.PHONE) iv else phoneIV.copyOf(),
            macFinished.copyOf(), phoneFinished.copyOf())
    } finally { prk.fill(0) }
}

internal fun V2KeyMaterial.copyForDrain() = V2KeyMaterial(sessionID.copyOf(), transcriptHash.copyOf(),
    macKey.copyOf(), phoneKey.copyOf(), macIV.copyOf(), phoneIV.copyOf(), macFinished.copyOf(), phoneFinished.copyOf())
