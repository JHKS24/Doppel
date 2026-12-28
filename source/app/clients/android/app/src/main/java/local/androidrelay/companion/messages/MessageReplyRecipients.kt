package local.androidrelay.companion.messages

internal object MessageReplyRecipients {
    fun normalized(value: String): String {
        return PhoneNumberFormatting.withoutDisplayFormatting(value).also {
            require(it.matches(Regex("[+#]?[0-9]{3,20}"))) { "invalid" }
        }
    }
    fun validate(number: String, participants: List<String>?, mms: Boolean, countryISO: String? = null,
        formatToE164: (String, String) -> String? = android.telephony.PhoneNumberUtils::formatNumberToE164): List<String> {
        val numbers = number.split(',').map(::normalized)
        fun key(value: String) = countryISO?.let { PhoneNumberIdentity.key(value, it, formatToE164) } ?: value
        val keys = numbers.map(::key)
        require(numbers.size in 1..20 && keys.distinct().size == keys.size) { "invalid" }
        if (numbers.size > 1) check(mms && participants != null) { "group_reply_unsupported" }
        if (participants != null) {
            val expected = participants.map(::normalized).map(::key)
            check(expected.isNotEmpty() && expected.size == expected.distinct().size && expected.toSet() == keys.toSet()) { "group_reply_unsupported" }
        }
        return numbers
    }
}
