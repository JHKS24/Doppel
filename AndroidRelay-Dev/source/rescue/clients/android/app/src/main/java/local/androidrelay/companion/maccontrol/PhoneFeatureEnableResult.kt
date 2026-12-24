package local.androidrelay.companion.maccontrol

import org.json.JSONObject

data class PhoneFeatureEnableResult(val results: List<Result>) {
    enum class Outcome(val wireValue: String) {
        ENABLED("enabled"), PENDING("pending"), BLOCKED("blocked"), PERMISSION_REQUIRED("permissionRequired")
    }
    data class Result(val featureID: String, val outcome: Outcome)
    fun valid(): Boolean = results.size == featureIDs.size && results.map { it.featureID }.toSet() == featureIDs
    companion object {
        private val featureIDs = setOf("connection", "feature.notifications", "feature.messages", "feature.calls",
            "feature.photos", "feature.files", "feature.clipboard", "feature.screen")
        fun decode(value: JSONObject): PhoneFeatureEnableResult {
            require(value.keys().asSequence().toSet() == setOf("results"))
            val rows = value.getJSONArray("results")
            require(rows.length() == featureIDs.size)
            return PhoneFeatureEnableResult((0 until rows.length()).map { index ->
                val row = rows.getJSONObject(index)
                require(row.keys().asSequence().toSet() == setOf("featureID", "outcome"))
                Result(row.getString("featureID"), requireNotNull(Outcome.entries.firstOrNull { it.wireValue == row.getString("outcome") }))
            }).also { require(it.valid()) }
        }
    }
}
