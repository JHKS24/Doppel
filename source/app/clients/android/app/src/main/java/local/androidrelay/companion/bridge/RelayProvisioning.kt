package local.androidrelay.companion.bridge

import android.content.Context
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.*
import local.androidrelay.companion.product.ProductSettings
import org.json.JSONObject
import java.util.Base64

internal object RelayProvisioning {
    fun info(deviceID: String): ByteArray = JSONObject().put("version", 2).put("multiMac", true).put("localPairing", true)
        .put("localTransport", true)
        .put("fallbackRelayURL", true)
        .put("deviceID", deviceID).toString().toByteArray(Charsets.UTF_8)

    internal fun configuration(proposal: V2Provisioning, identity: String): RelayConfiguration {
        require(proposal.expectedDeviceID == identity) { "authentication" }
        return checkNotNull(RelayConfiguration.fromJSON(JSONObject()
            .put("serverURL", proposal.relayURL).put("channelID", proposal.channelID)
            .put("fallbackServerURL", proposal.fallbackRelayURL)
            .put("authorizationToken", proposal.bearer)
            .put("encryptionKey", Base64.getUrlEncoder().withoutPadding().encodeToString(V2Bytes.unhex(proposal.psk)))
            .put("pairingID", proposal.pairingID).put("macID", proposal.macID)
            .put("localOnly", proposal.localOnly == true)
            .put("minimumPeerProtocol", 2).put("relayProtocolVersion", 2))) { "invalid" }
    }

    fun store(context: Context, bytes: ByteArray): ByteArray {
        require(bytes.size <= 16_384) { "size" }
        val proposal = V2JSON.decode("Provisioning", bytes) as V2Provisioning
        val identity = RelayDeviceIdentity.read(context)
        require(proposal.expectedDeviceID == identity) { "authentication" }
        val profiles = RelayConfigurationStore.loadProfiles(context)
        check(RelayConfigurationStore.readFailure == null) { "pairing_storage_read" }
        val previous = profiles.firstOrNull { it.pairingID == proposal.pairingID ||
            (proposal.macID != null && it.configuration.macID == proposal.macID) }?.configuration
        if (previous != null && previous.pairingID != proposal.pairingID) {
            require(!java.security.MessageDigest.isEqual(Base64.getUrlDecoder().decode(previous.encryptionKey), V2Bytes.unhex(proposal.psk)) &&
                previous.authorizationToken != proposal.bearer) { "authentication" }
        }
        val next = configuration(proposal, identity)
        RelayConfigurationStore.save(context, next, proposal.macName)
        ProductSettings(context).apply {
            if (enableMobileDataForFirstPairing(profiles.isNotEmpty(), prefs.contains("mobileDataEnabled"), next.localOnly, previous?.localOnly == true))
                setMobileData(true, updateService = false)
            resume()
        }
        return V2JSON.encode(V2ProvisioningResult(pairingID = next.pairingID, deviceID = identity, stored = true))
    }
    internal fun enableMobileDataForFirstPairing(hasProfiles: Boolean, hasPreference: Boolean, localOnly: Boolean, previousLocalOnly: Boolean = false) =
        !hasPreference && !localOnly && (!hasProfiles || previousLocalOnly)
}
