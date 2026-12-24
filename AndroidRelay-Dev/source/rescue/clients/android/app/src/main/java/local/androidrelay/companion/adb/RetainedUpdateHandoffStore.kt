package local.androidrelay.companion.adb

import android.content.Context
import android.os.SystemClock
import local.androidrelay.companion.relay.PairingStorageCipher
import org.json.JSONObject

internal object RetainedUpdateHandoffStore {
    private const val PREF = "retained-self-update-handoff"
    private const val KEY = "receipt"
    data class Receipt(val profile: RetainedSelfUpdateProfile, val uid: Int, val signers: Set<String>)
    @Synchronized fun generation(context: Context): Long = context.getSharedPreferences(PREF, Context.MODE_PRIVATE).getLong("grantEpoch", 0)
    @Synchronized fun invalidate(context: Context) {
        val prefs=context.getSharedPreferences(PREF, Context.MODE_PRIVATE)
        val old=generation(context)
        check(old < Long.MAX_VALUE && prefs.edit().putLong("grantEpoch", old+1).remove(KEY).commit()) { "space" }
    }
    @Synchronized fun save(context: Context, receipt: Receipt) {
        check(receipt.profile.grantGeneration == generation(context)) { "permission" }
        val value = JSONObject().put("profile", JSONObject(String(receipt.profile.encode())))
            .put("bootCount", android.provider.Settings.Global.getInt(context.contentResolver,"boot_count"))
            .put("uid", receipt.uid).put("signers", org.json.JSONArray(receipt.signers.sorted()))
        check(context.getSharedPreferences(PREF, Context.MODE_PRIVATE).edit()
            .putString(KEY, PairingStorageCipher.sealReceipt(value.toString())).commit()) { "space" }
    }
    @Synchronized fun read(context: Context, now: Long = SystemClock.elapsedRealtime()): Receipt? {
        val stored = context.getSharedPreferences(PREF, Context.MODE_PRIVATE).getString(KEY, null) ?: return null
        return try {
            val value = JSONObject(PairingStorageCipher.openReceipt(stored))
            require(value.keys().asSequence().toSet() == setOf("profile", "uid", "signers", "bootCount"))
            val profile = RetainedSelfUpdateProfile.decode(value.getJSONObject("profile").toString().toByteArray(), now)
            require(RetainedHandoffScope.valid(value.getInt("bootCount"),
                android.provider.Settings.Global.getInt(context.contentResolver,"boot_count"), profile.grantGeneration,generation(context))) { "expired" }
            val list = value.getJSONArray("signers")
            require(list.length() in 1..8)
            val signers = (0 until list.length()).map { list.getString(it) }.toSet()
            require(signers.all { it.matches(Regex("[0-9a-f]{64}")) })
            Receipt(profile, value.getInt("uid"), signers)
        } catch (_: Exception) { clear(context);null }
    }
    @Synchronized fun clear(context: Context) { context.getSharedPreferences(PREF, Context.MODE_PRIVATE).edit().remove(KEY).commit() }
}
