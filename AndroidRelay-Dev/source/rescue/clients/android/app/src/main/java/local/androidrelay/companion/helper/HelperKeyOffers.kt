package local.androidrelay.companion.helper

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

internal data class HelperPendingKeyOffer(val id:String,val senderName:String,val suffix:String,val expiryUtcMs:Long)

internal class HelperKeyOffers(private val now:()->Long = System::currentTimeMillis) {
    private data class Offer(val public:HelperPendingKeyOffer,val value:String,val pairing:String)
    private val gate=Mutex()
    private var offer:Offer?=null
    private val accepted=mutableSetOf<String>()
    private val mutable=MutableStateFlow<HelperPendingKeyOffer?>(null)
    val pending:StateFlow<HelperPendingKeyOffer?> = mutable.asStateFlow()
    private val arrivals=MutableStateFlow(0L)
    val arrivalEvents:StateFlow<Long> = arrivals.asStateFlow()
    suspend fun receive(id:String,senderName:String,key:String,pairing:String=""):String = gate.withLock {
        if (id in accepted) return@withLock "refused"
        val current=Offer(HelperPendingKeyOffer(id,senderName,key.takeLast(4),now()+300_000),key,pairing)
        offer=current;mutable.value=current.public;arrivals.value=arrivals.value+1
        "pending"
    }
    suspend fun decline(id:String):Boolean = gate.withLock {
        if (offer?.public?.id!=id) return@withLock false
        offer=null;mutable.value=null;true
    }
    suspend fun clear()=gate.withLock { offer=null;mutable.value=null }
    suspend fun clearUnlessPairing(pairing:String)=gate.withLock {
        if (offer?.pairing!=pairing) {offer=null;mutable.value=null}
    }
    suspend fun expire()=gate.withLock { if (offer?.public?.expiryUtcMs?.let {it<=now()}==true) {offer=null;mutable.value=null} }
    suspend fun accept(id:String,validate:suspend (String)->Pair<Int?,Int?>,save:suspend (String,String?,Int?)->Unit):String = gate.withLock {
        val current=offer?.takeIf {it.public.id==id && it.public.expiryUtcMs>now() && id !in accepted} ?: return@withLock "refused"
        val (status,count)=validate(current.value)
        if (offer !== current || current.public.expiryUtcMs<=now()) return@withLock "refused"
        if (status==401) {accepted+=id;offer=null;mutable.value=null;return@withLock "rejected"}
        accepted+=id;offer=null;mutable.value=null
        save(current.value,if (count==null) null else now().toString(),count)
        if (count==null) "savedUnchecked" else "savedChecked"
    }
}
