package local.androidrelay.companion.product

import local.androidrelay.companion.device.CallHistoryReader
import org.json.JSONObject

internal fun ProductAPI.dispatchCalls(action:String,p:JSONObject):JSONObject = when(action){
        "contacts"->ProductDevice.contacts(context,p)
        "contactProfile"->ProductDevice.contactProfile(context,p.getString("number"))
        "calls"->CallHistoryReader.snapshot(context)
        "callState"->ProductCalls.state(context)
        "callAnswer"->ProductCalls.answer(context)
        "callReject"->ProductCalls.reject(context)
        "callEnd"->ProductCalls.end(context)
        "callDial"->ProductCalls.dial(context,p.getString("number"))
        else->error("unsupported")
    }

internal fun ProductAPI.dispatchCallsV2(
    request: local.androidrelay.companion.protocolv2.V2ProductRequest,
    channel: local.androidrelay.companion.relay.RelaySecureChannel,
    observed: (local.androidrelay.companion.protocolv2.V2Observation) -> Unit = {},
): JSONObject {
    val capabilities = channel.negotiatedCapabilities.toSet()
    check(ProductSettings(context).allows("calls")) { "disabled" }
    val p = JSONObject(request.parameters)
    return when (request.action) {
        "contacts" -> {
            check("contactsRevisionV2" in capabilities) { "capability_required" }
            ProductDevice.contacts(context, p, stable = true)
        }
        "callState" -> {
            check("callFieldsV2" in capabilities) { "capability_required" }
            val event = platform.callRead()
            observed(event.observation)
            JSONObject(event.payload).also { result ->
                if ("bluetoothAudioV2" in capabilities) {
                    result.put("bluetoothAudio", platform.bluetooth(event.observation.sourceEpoch,
                        p.optString("audioEvidenceRequestID", request.requestID), p.optString("localAdapterAddress").takeIf { it.isNotEmpty() }))
                }
            }
        }
        "callContactEditor" -> {
            check("callFieldsV2" in capabilities) { "capability_required" }
            val number = PhoneDialPolicy.normalize(p.optString("number"))
            require(number != null && '*' !in number && '#' !in number) { "invalid" }
            CallEditorPrompt.contact(context, number)
        }
        "bluetoothSettings" -> {
            check("bluetoothAudioV2" in capabilities) { "capability_required" }
            CallEditorPrompt.bluetooth(context)
        }
        "callAnswer", "callReject", "callEnd", "callDial" -> {
            check("callFieldsV2" in capabilities) { "capability_required" }
            @Suppress("UNCHECKED_CAST")
            val body = local.androidrelay.companion.protocolv2.V2CallActionRequest.fromMap(
                request.parameters["body"] as? Map<String, Any?> ?: error("invalid"))
            require(body.requestID == request.requestID && body.leaseID == request.leaseID &&
                request.action == "call" + body.action.wire.replaceFirstChar { it.uppercaseChar() }) { "invalid" }
            val result = ProductCalls.execute(context, body, { check(channel.state == local.androidrelay.companion.relay.RelaySecureChannelState.ESTABLISHED) { "handshake_required" } },
                { platform.callRead(); Unit })
            JSONObject(result.toMap())
        }
        else -> dispatchCalls(request.action, p)
    }
}

internal fun ProductAPI.appendCallStatusV2(status: JSONObject, capabilities: Set<String>,
    contactsObservation: local.androidrelay.companion.protocolv2.V2Observation, localAdapterAddress: String? = null): JSONObject {
    if ("bluetoothAudioV2" in capabilities) status.put("bluetoothAudio",
        platform.bluetooth(ProductCalls.sourceEpoch, null, localAdapterAddress))
    if ("callFieldsV2" in capabilities) {
        status.put("callCapabilities", CallCapabilityReadiness.snapshot(context))
        status.put("callContactEditorAvailable", true)
    }
    if ("contactsRevisionV2" in capabilities) status.put("contactsRevisionV2", JSONObject(
        local.androidrelay.companion.protocolv2.V2ContactsRevision(observation = contactsObservation,
            revision = ProductSignals.contactsRevision().toString()).toMap()))
    return status
}
