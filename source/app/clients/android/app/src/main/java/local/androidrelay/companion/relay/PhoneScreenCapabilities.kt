package local.androidrelay.companion.relay

import local.androidrelay.companion.protocolv2.V2GatewayOperation
import local.androidrelay.companion.protocolv2.V2HelperOperation

internal object PhoneScreenCapabilities {
    fun video(nativeAvailable: Boolean): List<String> = if (nativeAvailable)
        listOf(IndependentH264.CAPABILITY, "reverseScreenV1", "reverseScreenInputV1", ReverseScreenText.CAPABILITY)
        else emptyList()

    fun requireCapture(command: V2GatewayOperation) {
        if (command.operation == V2HelperOperation.SCREENSTART)
            check(command.parameters["media"] != IndependentH264.FORMAT &&
                command.parameters["captureBackend"] != "proprietaryShellCaptureV1") { "unsupported_operation" }
    }
}
