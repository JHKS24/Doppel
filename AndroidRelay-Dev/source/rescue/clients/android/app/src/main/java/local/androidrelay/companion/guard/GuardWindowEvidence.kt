package local.androidrelay.companion.guard

import android.os.IBinder
import android.os.Parcel

object GuardWindowEvidence {
    data class Evidence(val ready: Boolean = false, val pipMenu: Boolean = false,
                        val splitVisible: Boolean = false, val splitDecorVisible: Boolean = false, val splitTransition: Boolean = false,
                        val securityVisible: Boolean = false,
                        val roles: Map<Int, Int> = emptyMap(), val descriptions: Map<Int, String> = emptyMap()) {
        fun volume(id: Int) = ready && roles[id] == 7
        fun panel(id: Int) = ready && roles[id] == 1
        fun pip(id: Int) = ready && roles[id] == 3
        fun chrome(id: Int) = ready && roles[id] == 2
        fun splitDivider(id: Int) = ready && roles[id] == 4
        fun splitDecor(id: Int) = ready && splitVisible && roles[id] == 5
        fun splitMenu(id: Int) = ready && splitVisible && roles[id] == 6
        fun harmless(id: Int) = ready && (roles[id] in 1..4 || splitDecor(id) || splitMenu(id))
    }
    @Volatile private var bridge: IBinder? = null
    @Volatile private var session: String? = null
    fun bind(id: String, value: IBinder) { session = id; bridge = value }
    fun clear() { bridge = null; session = null }
    fun read(id: String?, ids: List<Int>): Evidence {
        if (id == null || id != session || ids.size > 64) return Evidence()
        val owner = bridge ?: return Evidence()
        val request = Parcel.obtain(); val response = Parcel.obtain()
        return try {
            request.writeInterfaceToken("local.androidrelay.guard.WindowMetadata.v1")
            request.writeIntArray(ids.toIntArray())
            request.writeInt(if (GuardLog.metadataTraceEnabled()) 1 else 0)
            if (!owner.transact(IBinder.FIRST_CALL_TRANSACTION, request, response, 0)) return Evidence()
            response.readException()
            val ready = response.readInt() == 1; val pip = response.readInt() == 1
            val split = response.readInt() == 1; val decor = response.readInt() == 1; val transition = response.readInt() == 1
            val security = response.readInt() == 1
            val roles = response.createIntArray() ?: return Evidence()
            val descriptions = response.createStringArray() ?: return Evidence()
            if (roles.size != ids.size) return Evidence()
            Evidence(ready, pip, split, decor, transition, security, ids.zip(roles.toList()).toMap(), ids.zip(descriptions.toList()).toMap())
        } catch (_: Exception) { Evidence() }
        finally { request.recycle(); response.recycle() }
    }
}
