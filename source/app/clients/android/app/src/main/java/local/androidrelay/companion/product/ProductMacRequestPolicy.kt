package local.androidrelay.companion.product

internal interface ProductPrimaryMacSelection {
    fun isPrimary(pairingID: String): Boolean
    fun withPrimary(pairingID: String, commit: () -> Unit): Boolean
}

internal object ProductMacRequestPolicy {
    private val primaryActions = setOf(
        MacWallpaper.ACTION,
        "helperSync", "helperContext", "helperApply", "helperInference", "helperInferenceResult", "helperInferenceCancel", "helperKeyOffer",
        "adbUserEnable", "connectionDebugging", "connectionDebuggingState", "wirelessAdbRestoreState", "wirelessAdbRestoreConsent", "phoneFilePickerRequest", "phoneFeatureEnable", "doppReminders",
        "files", "photos", "get", "ackFile", "folderAccess", "createFolder", "offerInFolder", "offer", "put", "finish", "transferStatus", "cancel",
        "clipboardGet", "clipboardAck", "clipboardSet", "clipboardImageGet", "clipboardImageRead",
        "clipboardImageAck", "clipboardImageBegin", "clipboardImagePut", "clipboardImageFinish", "clipboardImageCancel",
    )
    fun requiresPrimary(action: String): Boolean = action in primaryActions
    fun serializesPrimaryMutation(action: String): Boolean = action in setOf(
        "ackFile", "cancel", "offerInFolder", "offer", "put", "clipboardAck", "clipboardSet", "clipboardImageAck",
        "clipboardImageBegin", "clipboardImagePut", "clipboardImageCancel",
    )

    fun <T> execute(action: String, primary: () -> Boolean, operation: () -> T): T {
        if (requiresPrimary(action)) check(primary()) { "permission" }
        val result = operation()
        if (requiresPrimary(action)) check(primary()) { "permission" }
        return result
    }

    fun telemetry(primary: () -> Boolean, update: () -> Unit) {
        if (primary()) update()
    }
}
