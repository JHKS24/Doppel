package local.androidrelay.companion.product

import java.util.Base64
import android.content.Context
import local.androidrelay.companion.sharing.PhoneMediaFileSource
import local.androidrelay.companion.sharing.PhoneMediaLeaseStore
import local.androidrelay.companion.sharing.PhoneMediaSource
import local.androidrelay.companion.sharing.PhoneMediaLeaseExpiry
import local.androidrelay.companion.relay.RelayProviderReadRegistration
import org.json.JSONObject

internal class ProductPhoneMedia(scheduleExpiry: (Long, () -> Unit) -> (() -> Unit) = PhoneMediaLeaseExpiry::scheduleTimer,
    private val openSource: (Context, String, String, Long, Long) -> PhoneMediaSource = PhoneMediaFileSource::open) : AutoCloseable {
    companion object {
        const val CAPABILITY = "phoneMediaRangesV1"
        val actions = setOf("phoneMediaOpen", "phoneMediaRead", "phoneMediaClose")
    }
    private val leases: PhoneMediaLeaseStore = PhoneMediaLeaseStore(onActivity = { expiry.update() })
    private val expiry: PhoneMediaLeaseExpiry = PhoneMediaLeaseExpiry({ leases.hasLive }, leases::sweep, scheduleExpiry, leases::closeAll)
    fun retire(owner: String) = leases.retire(owner)
    override fun close() { expiry.close(); leases.closeAll() }
    fun execute(api: ProductAPI, action: String, p: JSONObject, owner: String, authorized: () -> Boolean,
        registerRead: RelayProviderReadRegistration?): JSONObject {
        val allowed = when (action) {
            "phoneMediaOpen" -> setOf("leaseID", "kind", "id", "size", "modifiedAtMilliseconds")
            "phoneMediaRead" -> setOf("leaseID", "revision", "offset", "length")
            "phoneMediaClose" -> setOf("leaseID")
            else -> error("unsupported")
        }
        require(p.keys().asSequence().toSet() == allowed) { "invalid" }
        require(java.util.UUID.fromString(p.getString("leaseID")).toString() == p.getString("leaseID").lowercase()) { "invalid" }
        check(authorized()) { "permission" }
        return when (action) {
            "phoneMediaOpen" -> {
                val source = openSource(api.context, p.getString("id"), p.getString("kind"), p.getString("size").toLong(), p.getString("modifiedAtMilliseconds").toLong())
                val lease = leases.open(owner, source, p.getString("leaseID")) { authorized() && ProductSettings(api.context).allows("files") }
                val unregister = registerRead?.invoke(lease.id) { leases.close(lease.id, owner) } ?: { }
                leases.attach(lease.id, owner, unregister)
                try { leases.read(lease.id, owner, lease.revision, lease.size, 1) } catch (error: Exception) { leases.close(lease.id, owner); throw error }
                JSONObject().put("leaseID", lease.id).put("size", lease.size).put("mime", lease.mime).put("revision", lease.revision)
            }
            "phoneMediaRead" -> {
                val offset = p.getString("offset").toLong()
                val bytes = leases.read(p.getString("leaseID"), owner, p.getString("revision"), offset, p.getString("length").toInt())
                JSONObject().put("offset", offset).put("data", Base64.getEncoder().encodeToString(bytes)).put("sha256", SafeTransferStore.hash(bytes))
            }
            else -> { leases.close(p.getString("leaseID"), owner); JSONObject().put("closed", true) }
        }
    }
}
