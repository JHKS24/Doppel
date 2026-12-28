package local.androidrelay.companion.helper

import org.json.JSONArray
import org.json.JSONObject

internal enum class HelperShellResultState(val wire:String) {
    FINISHED("finished"), TIMED_OUT("timedOut"), CANCELLED_BEFORE_START("cancelledBeforeStart"), REFUSED("refused"), EXPIRED("expired"), UNKNOWN("unknown")
}
internal enum class HelperShellResultFact(val wire:String) {
    REMOTE_END_UNKNOWN("remoteEndUnknown"), CLEANUP_UNCONFIRMED("cleanupUnconfirmed"),
    PROTECTED_CONTENT_WITHHELD("protectedContentWithheld"), BULK_DATA_WITHHELD("bulkDataWithheld")
}
internal data class HelperShellResultMetadata(
    val state:HelperShellResultState,val exitCode:Long?=null,
    val observedSignal:Long?=null,val timedOut:Boolean=false,val truncated:Boolean=false,val elapsedMs:Long=0,
    val stageExitCodes:List<Long?> = emptyList(),val facts:List<HelperShellResultFact> = emptyList()
)

internal data class HelperShellResult private constructor(val metadata:HelperShellResultMetadata,val stdout:String,val stderr:String,val shortened:Boolean) {
    val json:JSONObject get()=obj(
        "state" to metadata.state.wire,"exitCode" to metadata.exitCode,"observedSignal" to metadata.observedSignal,
        "timedOut" to metadata.timedOut,"truncated" to metadata.truncated,"elapsedMs" to metadata.elapsedMs,
        "stageExitCodes" to JSONArray(metadata.stageExitCodes.map {it ?: JSONObject.NULL}),
        "facts" to JSONArray(HelperShellResultFact.entries.filter {it in metadata.facts}.map {it.wire}),
        "stdout" to stdout,"stderr" to stderr,"shortened" to shortened
    )
    val worstJSONBytes:Int get()=worstJSONBytes(json)
    companion object {
        fun make(stdout:ByteArray,stderr:ByteArray,metadata:HelperShellResultMetadata,mask:HelperShellMask):HelperShellResult {
            if(stdout.size>65536 || stderr.size>65536-stdout.size || metadata.stageExitCodes.size>4) throw HelperFailure(HelperError.INVALID)
            val filtered = HelperShellContentPolicy.filter(stdout, stderr)
            val facts = buildList {
                addAll(metadata.facts)
                if (filtered.protectedContentWithheld) add(HelperShellResultFact.PROTECTED_CONTENT_WITHHELD)
                if (filtered.bulkDataWithheld) add(HelperShellResultFact.BULK_DATA_WITHHELD)
            }
            val safe = metadata.copy(facts = facts.distinct())
            val out=mask.tokens(HelperShellMask.decodeUTF8(filtered.stdout));val err=mask.tokens(HelperShellMask.decodeUTF8(filtered.stderr))
            val full=HelperShellResult(safe,out.joinToString("") {it.text},err.joinToString("") {it.text},false)
            if(full.worstJSONBytes<=16384) return full
            val overhead=HelperShellResult(safe,"","",false).worstJSONBytes
            val available=16384-overhead;val outCost=out.sumOf {stringContentCost(it.text)};val errCost=err.sumOf {stringContentCost(it.text)}
            var outBudget=(available+1)/2;var errBudget=available/2
            if(outCost<=outBudget) {outBudget=outCost;errBudget=available-outCost}
            else if(errCost<=errBudget) {errBudget=errCost;outBudget=available-errCost}
            return HelperShellResult(safe,middleCut(out,outBudget),middleCut(err,errBudget),true)
        }
        private fun middleCut(tokens:List<HelperShellMaskToken>,budget:Int):String {
            val costs=tokens.map {stringContentCost(it.text)}
            if(costs.sum()<=budget) return tokens.joinToString("") {it.text}
            val bytes=tokens.map {it.text.toByteArray(Charsets.UTF_8).size};val total=bytes.sum()
            fun marker(removed:Int)="\n[가운데 ${removed}바이트 줄임]\n"
            val markerCost=stringContentCost(marker(total))
            if(budget<markerCost) throw HelperFailure(HelperError.INVALID)
            val remainder=budget-markerCost;val headBudget=(remainder+1)/2;val tailBudget=remainder/2
            var head=0;var tail=tokens.size;var headCost=0;var tailCost=0;var keptBytes=0
            while(head<tail && headCost+costs[head]<=headBudget) {headCost+=costs[head];keptBytes+=bytes[head];head++}
            while(tail>head && tailCost+costs[tail-1]<=tailBudget) {tail--;tailCost+=costs[tail];keptBytes+=bytes[tail]}
            return tokens.take(head).joinToString("") {it.text}+marker(total-keptBytes)+tokens.drop(tail).joinToString("") {it.text}
        }
        fun stringContentCost(text:String):Int=text.codePoints().toArray().fold(0) {sum,point->
            sum+when {
                point in listOf(34,92,47,8,9,10,12,13)->2
                point<32 || point in 0x80..0x9f || point in 0x2000..0x20ff->6
                point<0x80->1
                point<0x800->2
                point<0x10000->3
                else->4
            }
        }
        fun worstJSONBytes(value:Any?):Int=when(value) {
            null,JSONObject.NULL->4
            is Boolean->if(value) 4 else 5
            is Int,is Long->value.toString().length
            is String->2+stringContentCost(value)
            is JSONArray->2+maxOf(0,value.length()-1)+(0 until value.length()).sumOf {worstJSONBytes(value.get(it))}
            is JSONObject->2+maxOf(0,value.length()-1)+value.keys().asSequence().sumOf {3+stringContentCost(it)+worstJSONBytes(value.get(it))}
            else->throw HelperFailure(HelperError.INVALID)
        }
    }
}
