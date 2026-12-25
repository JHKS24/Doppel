package local.androidrelay.companion.helper

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal
import java.util.Base64
import java.util.UUID
import java.security.MessageDigest

internal data class HelperPeerInferenceResult(val terminal:JSONObject,val metadata:JSONObject,val effort:String?,val payer:String,val outputCeiling:Long?,val request:JSONObject,val attemptsUsed:Long?=null)

internal fun peerFailureDetail(code:HelperError,detail:JSONObject?,attemptsUsed:Long?):JSONObject=(detail?.copy() ?: JSONObject()).apply {
    if(!has("eventType")) put("eventType","peer.inference")
    if(!has("errorKind")) put("errorKind","helper."+code.wireCode)
    if(!has("codingPath")) put("codingPath","$.peer.error")
    attemptsUsed?.let {put("attemptsUsed",it)}
}

internal class HelperRawNumber(val token:String):Number() {
    private val decimal by lazy {BigDecimal(token)}
    override fun toByte()=decimal.toByte()
    override fun toDouble()=decimal.toDouble()
    override fun toFloat()=decimal.toFloat()
    override fun toInt()=decimal.toInt()
    override fun toLong()=decimal.toLong()
    override fun toShort()=decimal.toShort()
    override fun toString()=token
}

internal object HelperPeerNumbers {
    const val NUMBER_MARKER="\u001edoppel.helper.number.4f70e52c-v1:"
    const val STRING_MARKER="\u001edoppel.helper.string.4f70e52c-v1:"
    private val jsonNumber=Regex("-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?(?:[eE][+-]?[0-9]+)?")

    private fun wireNumber(value:Number):Any {
        if(value is HelperRawNumber) return NUMBER_MARKER+value.token
        if(value is Int || value is Long) return value
        return NUMBER_MARKER+JSONObject.numberToString(value)
    }
    fun encode(value:Any?):Any?=when(value) {
        null,JSONObject.NULL->value
        is JSONObject->JSONObject().also {out->value.keys().forEach {key->out.put(key,encode(value.get(key)))}}
        is JSONArray->JSONArray(value.values().map(::encode))
        is String->if(value.startsWith(NUMBER_MARKER) || value.startsWith(STRING_MARKER))
            STRING_MARKER+Base64.getEncoder().encodeToString(value.toByteArray(Charsets.UTF_8)) else value
        is Number->wireNumber(value)
        else->value
    }
    fun decode(value:Any?):Any?=when(value) {
        null,JSONObject.NULL->value
        is JSONObject->JSONObject().also {out->value.keys().forEach {key->out.put(key,decode(value.get(key)))}}
        is JSONArray->JSONArray(value.values().map(::decode))
        is String->when {
            value.startsWith(NUMBER_MARKER)-> {
                val raw=value.removePrefix(NUMBER_MARKER)
                require(jsonNumber.matches(raw));HelperRawNumber(raw)
            }
            value.startsWith(STRING_MARKER)-> {
                val bytes=Base64.getDecoder().decode(value.removePrefix(STRING_MARKER))
                String(bytes,Charsets.UTF_8)
            }
            else->value
        }
        else->value
    }
}

internal class HelperPeerInferenceClient(private val rules:HelperRules,private val sync:HelperSync,private val clock:HelperClock,
    private val searchPreference:suspend ()->Boolean={true},
    private val flags:suspend ()->JSONObject) {
    private class Attachment(val kind:String,val filename:String,val mimeType:String,val size:Long,val bytes:()->ByteArray) {
        val id=UUID.randomUUID().toString()
        fun preview()=when(kind) {
            "image"->obj("type" to "input_image")
            "text"->obj("type" to "input_text","text" to "Doppel attachment: $filename")
            else->obj("type" to "input_file","filename" to filename)
        }
    }
    private class Fitted(val envelope:JSONObject,val attachments:List<Attachment>) {
        val body get()=envelope.getJSONObject("body")
        fun preview():JSONObject {
            val shown=body.providerCopy()
            if(attachments.isEmpty()) return shown
            val byID=attachments.associateBy {it.id}
            for(item in shown.getJSONArray("items").values().filterIsInstance<JSONObject>()) {
                val content=item.optJSONArray("content") ?: continue
                for(i in 0 until content.length()) {
                    val part=content.optJSONObject(i) ?: continue
                    if(part.optString("type")=="doppel_attachment") byID[part.optString("attachment_id")]?.let {content.put(i,it.preview())}
                }
            }
            return shown
        }
    }
    suspend fun status()=flags()
    suspend fun payer()=sync.currentPeer()?.installation
    suspend fun supportsBudget()=(sync.currentPeer()?.minor ?: 0)>=2
    suspend fun requestBudgetMaximum()=when(val minor=sync.currentPeer()?.minor ?: 0) {in 3..Int.MAX_VALUE->24;2->16;else->0}
    suspend fun supportsBudgetContinuation()=(sync.currentPeer()?.minor ?: 0)>=3
    suspend fun supportsAttachments()=(sync.currentPeer()?.minor ?: 0)>=2
    suspend fun supportsJudge()=(sync.currentPeer()?.minor ?: 0)>=3
    suspend fun available():Boolean {
        val status=flags();return status.optBoolean("enabled") && status.optBoolean("connected") && status.optBoolean("accepts") && (sync.currentPeer()?.minor ?: 0)>=1
    }
    private fun bodyItems(q:HelperQuestion,items:List<Any>,finalOnly:Boolean,attempt:String,outputCeiling:Long?,requestBudget:JSONObject?,webSearchEnabled:Boolean)=obj(
        "questionID" to q.id,"conversationID" to q.conversationID,"attempt" to attempt,"purpose" to q.purpose,"model" to q.model,"effort" to q.effort.takeIf {it.isNotEmpty()},
        "finalOnly" to finalOnly,"webSearchEnabled" to webSearchEnabled,"capNanoUSD" to q.capNanoUSD,"rulesHash" to rules.rulesHash,
        "items" to JSONArray(items.map(HelperModelRepair::peerSafe).map(HelperPeerNumbers::encode)),"outputCeiling" to outputCeiling).apply {requestBudget?.let {put("requestBudget",it.copy())}}
    fun body(q:HelperQuestion,history:List<Any>,finalOnly:Boolean,attempt:String=UUID.randomUUID().toString(),outputCeiling:Long?=null,replay:HelperReplay=HelperReplay(),requestBudget:JSONObject?=null,webSearchEnabled:Boolean=true)=
        bodyItems(q,replay.input(history,rules),finalOnly,attempt,outputCeiling,requestBudget,webSearchEnabled)
    private fun externalize(items:List<Any>):Pair<List<Any>,List<Attachment>> {
        val byContent=linkedMapOf<Pair<String,String>,Attachment>()
        val changed=items.map itemMap@ {raw->
            val item=(raw as? JSONObject)?.providerCopy() ?: return@itemMap raw
            val content=item.optJSONArray("content") ?: return@itemMap item
            val values=content.values()
            val lastText=values.indexOfLast {(it as? JSONObject)?.optString("type")=="input_text"}
            val next=JSONArray(values.mapIndexed partMap@ {index,value->
                val part=(value as? JSONObject)?.providerCopy() ?: return@partMap value
                if(index!=lastText && part.optString("type")=="input_text" && part.optString("text").startsWith("Doppel attachment: ")) {
                    val text=part.getString("text");val newline=text.indexOf('\n')
                    if(newline<"Doppel attachment: ".length) throw HelperFailure(HelperError.INVALID)
                    val firstLine=text.substring(0,newline).removePrefix("Doppel attachment: ")
                    if(firstLine.isEmpty()) throw HelperFailure(HelperError.INVALID)
                    val attachment=byContent.getOrPut("text" to text) {
                        val data=text.substring(newline+1).toByteArray(Charsets.UTF_8)
                        Attachment("text",helperAttachmentName(firstLine),"text/plain; charset=utf-8",data.size.toLong()) {data}
                    }
                    return@partMap obj("type" to "doppel_attachment","attachment_id" to attachment.id)
                }
                val key=when(part.optString("type")) {"input_image"->"image_url";"input_file"->"file_data";else->null} ?: return@partMap part
                val url=part.getString(key);val comma=url.indexOf(',')
                if(comma<1 || !url.substring(0,comma).endsWith(";base64")) throw HelperFailure(HelperError.INVALID)
                val mime=url.substring(5,comma).removeSuffix(";base64")
                val kind=if(key=="image_url") "image" else "file";val filename=part.stringOrNull("filename") ?: "image.jpg"
                val attachment=byContent.getOrPut("$kind\u0000$filename" to url) {
                    val padding=when {url.endsWith("==")->2;url.endsWith("=")->1;else->0}
                    val size=(url.length-comma-1-padding)*3L/4
                    Attachment(kind,helperAttachmentName(filename),mime,size) {
                        try {Base64.getDecoder().decode(url.substring(comma+1))} catch(_:IllegalArgumentException) {throw HelperFailure(HelperError.INVALID)}
                    }
                }
                obj("type" to "doppel_attachment","attachment_id" to attachment.id)
            })
            item.put("content",next)
        }
        return changed to byContent.values.toList()
    }
    private suspend fun upload(q:HelperQuestion,attempt:String,value:Attachment) {
        val data=value.bytes()
        val sha=MessageDigest.getInstance("SHA-256").digest(data).joinToString("") {"%02x".format(it)}
        val chunkBytes=192*1024;val count=(data.size+chunkBytes-1)/chunkBytes
        for(index in 0 until count) {
            currentCoroutineContext().ensureActive()
            val start=index*chunkBytes;val end=minOf(data.size,start+chunkBytes)
            val chunk=Base64.getEncoder().encodeToString(data.copyOfRange(start,end))
            val body=obj("attachmentChunk" to obj("questionID" to q.id,"attempt" to attempt,"attachmentID" to value.id,
                "kind" to value.kind,"filename" to value.filename,"mimeType" to value.mimeType,"sha256" to sha,
                "size" to data.size,"chunkIndex" to index,"chunkCount" to count,"data" to chunk))
            val reply=sync.request("inference",body)
            if(reply.getString("inference")!="accepted") throw HelperFailure(HelperError.PEER_ROUTE_LOST)
        }
    }
    private fun fit(q:HelperQuestion,history:List<Any>,peer:HelperPeer,finalOnly:Boolean,outputCeiling:Long?,replay:HelperReplay,requestBudget:JSONObject?,webSearchEnabled:Boolean):Fitted {
        val attempt=UUID.randomUUID().toString()
        val envelope=obj("protocol" to 1,"minor" to peer.minor,"requestID" to UUID.randomUUID().toString(),"sender" to q.invocation.target.installation,"recipient" to peer.installation,"kind" to "inference")
        val (items,all)=externalize(replay.input(history,rules))
        val facts=items.drop(history.size)
        var attachments=all
        HelperHistory.fitted(items.take(history.size)) {kept->
            val input=kept+facts
            if(all.isNotEmpty()) {
                val ids=buildSet {
                    for(item in input.filterIsInstance<JSONObject>()) for(part in item.optJSONArray("content")?.values().orEmpty().filterIsInstance<JSONObject>())
                        if(part.optString("type")=="doppel_attachment") part.stringOrNull("attachment_id")?.let(::add)
                }
                attachments=all.filter {it.id in ids}
            }
            if(attachments.sumOf {it.size}>40L*1024*1024) return@fitted false
            envelope.put("body",bodyItems(q,input,finalOnly,attempt,outputCeiling,requestBudget,webSearchEnabled))
            canonical(envelope).toByteArray().size<=HelperWire.INFERENCE_BYTES
        }
        return Fitted(envelope,attachments)
    }
    suspend fun preview(q:HelperQuestion,history:List<Any>,webSearchEnabled:Boolean):JSONObject {
        val peer=sync.currentPeer() ?: throw HelperFailure(HelperError.PEER_ROUTE_UNAVAILABLE)
        return fit(q,history,peer,false,null,HelperReplay(),null,webSearchEnabled).preview()
    }
    suspend fun perform(q:HelperQuestion,history:List<Any>,finalOnly:Boolean,outputCeiling:Long?=null,replay:HelperReplay=HelperReplay(),requestBudget:JSONObject?=null,settleAttempts:suspend (Long)->Unit={}):HelperPeerInferenceResult {
        var sent=false;var attemptsUsed:Long?=null
        try {
            val peer=sync.currentPeer()?.takeIf {it.minor>=1} ?: throw HelperFailure(HelperError.PEER_ROUTE_UNAVAILABLE)
            if (!available()) throw HelperFailure(HelperError.PEER_ROUTE_UNAVAILABLE)
            if(requestBudget!=null && peer.minor<2) throw HelperFailure(HelperError.UNSUPPORTED,obj("attemptsUsed" to 0,"reason" to "versionMismatch"))
            val fitted=fit(q,history,peer,finalOnly,outputCeiling,replay,requestBudget,searchPreference())
            val input=fitted.body;val attachments=fitted.attachments;val attempt=input.getString("attempt")
            if(attachments.isNotEmpty() && peer.minor<2)
                throw HelperFailure(HelperError.UNSUPPORTED,obj("attemptsUsed" to 0,"reason" to "attachmentUnsupported"))
            HelperWireRequest(fitted.envelope)
            if (!sync.exchange() || !available() || sync.currentPeer()?.installation!=peer.installation) throw HelperFailure(HelperError.PEER_ROUTE_UNAVAILABLE,requestBudget?.let {obj("attemptsUsed" to 0)})
            currentCoroutineContext().ensureActive()
            sent=true
            for(attachment in attachments) upload(q,attempt,attachment)
            var result=sync.request("inference",input)
            while (result.getString("inference") in setOf("accepted","pending")) {
                currentCoroutineContext().ensureActive()
                if (!available() || sync.currentPeer()?.installation!=peer.installation) throw HelperFailure(HelperError.PEER_ROUTE_LOST)
                clock.sleep(250)
                result=sync.request("inferenceResult",obj("questionID" to q.id,"attempt" to input.get("attempt")))
            }
            attemptsUsed=if(requestBudget!=null) result.getLong("attemptsUsed").also {require(it in 0..requestBudget.getLong("attemptAllowance"))} else null
            attemptsUsed?.let {withContext(NonCancellable) {settleAttempts(it)}}
            if (result.getString("inference")!="done") throw HelperFailure(HelperError.CANCELLED)
            val value=result.getJSONObject("result")
            val output=HelperPeerNumbers.decode(value.getJSONArray("output")) as JSONArray
            val terminal=obj("status" to value.getString("status"),"output" to output,"usage" to value.opt("usage"),"incomplete_details" to value.stringOrNull("incompleteReason")?.let {obj("reason" to it)})
            listOf("web_search_calls","web_sources").filter(value::has).forEach {terminal.put(it,value.get(it))}
            HelperResponseAccumulator.validateOutput(terminal)
            val meta=obj("route" to value.getString("route"),"viaPeer" to true,"fellBackFrom" to value.opt("fellBackFrom"),"fellBackReason" to value.opt("fellBackReason"),"outputCeiling" to value.opt("outputCeiling"),"incompleteReason" to value.opt("incompleteReason"))
            sync.exchange()
            return HelperPeerInferenceResult(terminal,meta,value.stringOrNull("sentEffort"),peer.installation,value.longOrNull("outputCeiling"),fitted.preview(),attemptsUsed)
        } catch (e:Exception) {
            val detail=(e as? HelperFailure)?.detail?.copy()
            if(attemptsUsed==null) attemptsUsed=detail?.longOrNull("attemptsUsed")
            if(!sent && requestBudget!=null) attemptsUsed=0
            if (sent && attemptsUsed==null) cancel(q.id)
            if(requestBudget!=null && attemptsUsed!=null && attemptsUsed!! in 0..requestBudget.getLong("attemptAllowance")) withContext(NonCancellable) {settleAttempts(attemptsUsed!!)}
            if (e is CancellationException) throw e
            val local=e as? HelperFailure
            val peerData=e is org.json.JSONException || e is IllegalArgumentException || e is ClassCastException
            val code=local?.code ?: if(peerData) HelperError.PROVIDER_DATA_UNREADABLE else HelperError.UNEXPECTED_LOCAL_FAILURE
            val mapped=if(code==HelperError.TOO_LARGE) HelperError.RESPONSE_TOO_LARGE else if(code in setOf(HelperError.UNAVAILABLE,HelperError.WRONG_PEER,HelperError.OFFLINE)) HelperError.PEER_ROUTE_LOST else code
            if(requestBudget!=null && attemptsUsed!=null) require(attemptsUsed!! in 0..requestBudget.getLong("attemptAllowance"))
            val safe=if(local==null) helperFailureDetail("peer.inference",e,"$.body.result").apply {attemptsUsed?.let {put("attemptsUsed",it)}}
                else peerFailureDetail(mapped,detail,attemptsUsed)
            throw HelperFailure(mapped,safe)
        }
    }
    suspend fun cancel(questionID:String) = withContext(NonCancellable) {
        try {sync.request("inferenceCancel",obj("questionID" to questionID))} catch (_:Exception) {}
    }
}
