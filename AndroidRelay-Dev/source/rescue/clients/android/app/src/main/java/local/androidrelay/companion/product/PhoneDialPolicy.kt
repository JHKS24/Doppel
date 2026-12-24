package local.androidrelay.companion.product

internal object PhoneDialPolicy {
    fun normalize(number: String): String? {
        val value = local.androidrelay.companion.messages.PhoneNumberFormatting.withoutDisplayFormatting(number)
        return value.takeIf { it.length in 3..32 && it.count { c -> c in '0'..'9' } >= 3 &&
            it.withIndex().all { (index, c) -> c in '0'..'9' || c in "*#" || (c == '+' && index == 0) } }
    }
    fun place(number: String, canCall: Boolean, canRead: Boolean, idle: Boolean,
              isEmergency: (String) -> Boolean, placeCall: (String) -> Unit) {
        if (!canCall || !canRead) throw SecurityException("permission")
        val normalized = normalize(number) ?: throw IllegalArgumentException("invalid_number")
        check(!isEmergency(normalized)) { "emergency_unsupported" }
        check(idle) { "call_in_progress" }
        placeCall(normalized)
    }
}
