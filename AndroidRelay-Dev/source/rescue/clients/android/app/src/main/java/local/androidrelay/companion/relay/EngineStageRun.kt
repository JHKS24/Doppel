package local.androidrelay.companion.relay

internal object EngineStageRun {
    fun validRun(value: Any?): Boolean = value is String && value.length in 1..40 &&
        value.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '-' || it == '_' }
}
