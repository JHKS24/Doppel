package local.androidrelay.companion.messages

internal object PhoneNumberFormatting {
    private const val separators = " -().\u00a0\u2007\u202f\u2010\u2011\u2012\u2013\u2014\u2212\u061c\u200e\u200f\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069"
    fun withoutDisplayFormatting(value: String): String = value.filterNot { it in separators }
}
