package local.androidrelay.companion.messages

import android.content.Context
import android.telephony.PhoneNumberUtils
import android.telephony.TelephonyManager
import local.androidrelay.companion.protocolv2.V2PhoneNumberIdentity
import org.json.JSONObject
import java.util.Locale

internal object PhoneNumberIdentity {
    const val CAPABILITY = "phoneNumberIdentityV1"
    const val ACTION = "phoneNumberIdentity"

    fun country(context: Context): String {
        val manager = runCatching { context.getSystemService(TelephonyManager::class.java) }.getOrNull()
        return country(runCatching { manager?.networkCountryIso }.getOrNull(),
            runCatching { manager?.simCountryIso }.getOrNull(), Locale.getDefault().country)
    }

    internal fun country(network: String?, sim: String?, locale: String): String =
        listOf(network, sim, locale).firstOrNull { it?.matches(Regex("[a-zA-Z]{2}")) == true }
            ?.uppercase(Locale.ROOT).orEmpty()

    fun resolve(number: String, country: String,
        formatToE164: (String, String) -> String? = PhoneNumberUtils::formatNumberToE164): V2PhoneNumberIdentity {
        val cleaned = PhoneNumberFormatting.withoutDisplayFormatting(number)
        val international = if (cleaned.matches(Regex("\\+?[0-9]{3,20}")))
            formatToE164(cleaned, country) else null
        return V2PhoneNumberIdentity(number = number, countryISO = country, e164 = international)
    }

    fun key(number: String, country: String,
        formatToE164: (String, String) -> String? = PhoneNumberUtils::formatNumberToE164): String = resolve(number, country, formatToE164).e164 ?: number

    fun request(context: Context, parameters: JSONObject): JSONObject =
        JSONObject(resolve(parameters.getString("number"), country(context)).toMap())

    fun augment(context: Context, action: String, value: JSONObject, capabilities: Collection<String>): JSONObject {
        if (action !in setOf("threads", "messages", "search", "contacts", "messageContacts", "calls", "callState")) return value
        return augment(value, if (CAPABILITY in capabilities) country(context) else null)
    }

    fun augmentRows(context: Context, rows: List<Map<String, Any?>>): List<Map<String, Any?>> {
        val value = augment(JSONObject().put("items", org.json.JSONArray(rows)), country(context))
        @Suppress("UNCHECKED_CAST")
        return local.androidrelay.companion.product.ProductJSON.objectValue(value).getValue("items") as List<Map<String, Any?>>
    }

    internal fun augment(value: JSONObject, country: String?,
        formatToE164: (String, String) -> String? = PhoneNumberUtils::formatNumberToE164): JSONObject {
        val identities = mutableMapOf<String, V2PhoneNumberIdentity>()
        fun visit(row: JSONObject) {
            val number = row.optString("address").ifEmpty { row.optString("number") }.ifEmpty { row.optString("incomingNumber") }
            if (country != null && number.isNotEmpty() && number.length <= 320) {
                val identity = identities.getOrPut(number) { resolve(number, country, formatToE164) }
                row.put("phoneNumberIdentity", JSONObject(identity.toMap()))
            } else row.remove("phoneNumberIdentity")
            for (key in listOf("threads", "messages", "contacts", "calls", "items", "participants")) {
                row.optJSONArray(key)?.let { rows ->
                    for (index in 0 until rows.length()) rows.optJSONObject(index)?.let(::visit)
                }
            }
            row.optJSONObject("fieldsV2")?.let(::visit)
        }
        visit(value)
        return value
    }
}
