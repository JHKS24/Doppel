package local.androidrelay.companion.helper

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONArray
import org.json.JSONObject

internal data class HelperModelAccount(val route:HelperBilling,val reason:HelperError?) {
    val usable get()=reason==null
}

internal sealed class HelperRouteModel {
    data class Key(val model:HelperModel):HelperRouteModel()
    data class Plan(val model:HelperPlanModel):HelperRouteModel()
    val billing get()=if (this is Key) HelperBilling.API_KEY else HelperBilling.CHATGPT_PLAN
    val id get()=when(this) {is Key->model.id;is Plan->model.id}
    val inputLimit get()=when(this) {is Key->minOf(HelperLimits.INPUT_TOKENS,model.maxInput,model.context-4000);is Plan->minOf(HelperLimits.INPUT_TOKENS,model.maxInput ?: HelperLimits.INPUT_TOKENS,model.context?.minus(4000) ?: HelperLimits.INPUT_TOKENS)}
    val defaultEffort get()=when(this) {is Key->model.defaultEffort;is Plan->model.defaultEffort}
    fun effort(requested:String?):String? {
        val efforts=when(this) {is Key->model.efforts;is Plan->model.efforts}
        if (requested.isNullOrEmpty() || efforts.isEmpty()) return null
        return requested.takeIf {it in efforts} ?: defaultEffort?.takeIf {it in efforts}
            ?: "medium".takeIf {it in efforts} ?: efforts.first()
    }
    fun body(builder:HelperRequestBuilder,effort:String?,history:List<Any>,output:Long=12000,finalOnly:Boolean=false,replay:HelperReplay=HelperReplay())=when(this) {
        is Key->builder.build(model,effort,history,output,finalOnly,replay)
        is Plan->builder.build(model,effort,history,finalOnly,replay)
    }
}

internal class HelperCredentials(private val keys:HelperKeyProvider,private val plan:HelperPlanProvider=HelperNoPlanProvider,private val clock:HelperClock=HelperClock()) {
    private val gate=Mutex()
    private var keyState=HelperKeyState.MISSING
    private var keyDetails=HelperKeyDetails(HelperKeyState.MISSING)
    private var lastPlan:HelperPlanStatus?=null
    private var rejectedKey:String?=null
    private var pausedAt:Long?=null
    private var notEligible=false
    suspend fun refresh(startingQuestion:Boolean=false):Boolean=gate.withLock {
        keyDetails=(keys as? HelperKeyDetailsProvider)?.details() ?: HelperKeyDetails(keys.status())
        keyState=keyDetails.state
        if (keyState==HelperKeyState.MISSING) rejectedKey=null
        if (keyState==HelperKeyState.AVAILABLE && rejectedKey!=null) {
            try {if (digest(keys.authorizationHeader())!=rejectedKey) rejectedKey=null} catch (_:Exception) {currentCoroutineContext().ensureActive();keyState=HelperKeyState.UNREADABLE}
        }
        val status=plan.status()
        if (status!=lastPlan) {pausedAt=null;notEligible=false;lastPlan=status}
        if (startingQuestion && pausedAt?.let {clock.monotonic()-it>=3_600_000}==true) {pausedAt=null;true} else false
    }
    suspend fun retryPlan()=gate.withLock {pausedAt=null}
    private fun failureValue(route:HelperBilling):HelperError? {
        if (route==HelperBilling.API_KEY) return when {keyState==HelperKeyState.MISSING->HelperError.CREDENTIAL_REQUIRED;keyState==HelperKeyState.UNREADABLE->HelperError.KEY_UNAVAILABLE;rejectedKey!=null->HelperError.UNAUTHORIZED;else->null}
        when (lastPlan?.state ?: HelperPlanState.SIGNED_OUT) {
            HelperPlanState.SIGNED_OUT,HelperPlanState.SIGN_IN_REQUIRED->return HelperError.PLAN_SIGN_IN_REQUIRED
            HelperPlanState.SCOPE_MISSING->return HelperError.PLAN_SCOPE_MISSING
            HelperPlanState.SIGNED_IN->Unit
        }
        return when {notEligible->HelperError.PLAN_NOT_ELIGIBLE;pausedAt!=null->HelperError.PLAN_USAGE_LIMIT;else->null}
    }
    suspend fun failure(route:HelperBilling)=gate.withLock {failureValue(route)}
    suspend fun accounts():List<HelperModelAccount> = gate.withLock {
        listOf(HelperBilling.CHATGPT_PLAN,HelperBilling.API_KEY).map {HelperModelAccount(it,failureValue(it))}
    }
    suspend fun configured(route:HelperBilling)=gate.withLock {if (route==HelperBilling.API_KEY) keyState!=HelperKeyState.MISSING else (lastPlan?.state ?: HelperPlanState.SIGNED_OUT)!=HelperPlanState.SIGNED_OUT}
    suspend fun nothingConfigured()=gate.withLock {keyState==HelperKeyState.MISSING && (lastPlan?.state ?: HelperPlanState.SIGNED_OUT)==HelperPlanState.SIGNED_OUT}
    suspend fun authorization(route:HelperBilling):String {
        failure(route)?.let {throw HelperFailure(it)}
        if (route==HelperBilling.CHATGPT_PLAN) return plan.authorizationHeader()
        return try {keys.authorizationHeader()} catch (e:Exception) {currentCoroutineContext().ensureActive();throw HelperFailure(if ((e as? HelperFailure)?.code==HelperError.NO_KEY) HelperError.CREDENTIAL_REQUIRED else HelperError.KEY_UNAVAILABLE)}
    }
    suspend fun unauthorizedPlan()=plan.unauthorized()
    suspend fun failed(code:HelperError,route:HelperBilling,authorization:String?=null)=gate.withLock {
        if (route==HelperBilling.API_KEY && code==HelperError.UNAUTHORIZED && authorization!=null) rejectedKey=digest(authorization)
        if (route==HelperBilling.CHATGPT_PLAN) {
            if (code==HelperError.PLAN_USAGE_LIMIT) pausedAt=clock.monotonic()
            if (code==HelperError.PLAN_NOT_ELIGIBLE) notEligible=true
        }
    }
    suspend fun snapshot(order:String)=gate.withLock {
        val status=lastPlan ?: HelperPlanStatus(HelperPlanState.SIGNED_OUT)
        obj("order" to order,"apiKey" to obj("state" to if (keyState==HelperKeyState.AVAILABLE && rejectedKey!=null) "rejected" else keyState.wire,
            "suffix" to keyDetails.suffix,"checkedAtUtcMs" to keyDetails.checkedAtUtcMs,"modelCount" to keyDetails.modelCount,
            "fromMac" to keyDetails.fromMac,"validationRejected" to keyDetails.validationRejected),
            "plan" to obj("state" to status.state.wire,"email" to status.email,"paused" to (pausedAt!=null),"notEligible" to notEligible),"peer" to null)
    }
    companion object {
        fun canFallBack(code:HelperError,from:HelperBilling)=code in if (from==HelperBilling.CHATGPT_PLAN)
            setOf(HelperError.PLAN_SIGN_IN_REQUIRED,HelperError.PLAN_SCOPE_MISSING,HelperError.PLAN_NOT_ELIGIBLE,HelperError.PLAN_USAGE_LIMIT,HelperError.MODEL_UNAVAILABLE)
            else setOf(HelperError.CREDENTIAL_REQUIRED,HelperError.KEY_UNAVAILABLE,HelperError.UNAUTHORIZED,HelperError.MONTHLY_LIMIT,HelperError.QUESTION_LIMIT,HelperError.CREDIT_EXHAUSTED,HelperError.PROVIDER_LIMIT,HelperError.PRICE_UNKNOWN,HelperError.MODEL_UNAVAILABLE)
    }
}

internal object HelperHistory {
    fun fitted(history:List<Any>,fits:(List<Any>)->Boolean):List<Any> {
        val kept=history.toMutableList()
        if (fits(kept)) return kept.toList()
        val omitted="{\"omitted\":\"inputLimit\"}"
        val results=kept.indices.filter {(kept[it] as? JSONObject)?.optString("type")=="function_call_output"}
        for (index in results.dropLast(1)) {
            val item=kept[index] as JSONObject
            if (item.optString("output")==omitted) continue
            kept[index]=item.copy().put("output",omitted)
            if (fits(kept)) return kept.toList()
        }
        while (kept.indexOfLast {(it as? JSONObject)?.optString("role")=="user"}>0) {
            val next=kept.indices.first {it>0 && (kept[it] as? JSONObject)?.optString("role")=="user"}
            kept.subList(0,next).clear()
            if (fits(kept)) return kept.toList()
        }
        while (true) {
            val current=kept.indexOfLast {(it as? JSONObject)?.optString("role")=="user"}
            val result=kept.indexOfFirst {(it as? JSONObject)?.optString("type")=="function_call_output"}
            if (current<0 || result<=current || result==kept.indexOfLast {(it as? JSONObject)?.optString("type")=="function_call_output"}) break
            kept.subList(current+1,result+1).clear()
            if (fits(kept)) return kept.toList()
        }
        val result=kept.indexOfLast {(it as? JSONObject)?.optString("type")=="function_call_output"}
        if (result>=0 && (kept[result] as JSONObject).optString("output")!=omitted) {
            kept[result]=(kept[result] as JSONObject).copy().put("output",omitted)
            if (fits(kept)) return kept.toList()
        }
        val current=kept.lastOrNull {(it as? JSONObject)?.optString("role")=="user"}
        val repair=kept.lastOrNull {HelperModelRepair.violation(it)!=null}
        val minimum=listOfNotNull(current,repair).distinct()
        if (current!=null && fits(minimum)) return minimum
        throw HelperFailure(HelperError.INPUT_LIMIT)
    }
    fun plain(items:List<Any>):List<JSONObject> {
        val messages=items.filterIsInstance<JSONObject>()
        val user=messages.firstOrNull {it.optString("role")=="user"}
        val answer=messages.lastOrNull {it.optString("role")=="assistant"}
        val redactor=HelperRedactor()
        return listOfNotNull(user,answer).map {item->
            val type=if (item.getString("role")=="user") "input_text" else "output_text"
            val content=item.optJSONArray("content")?.values().orEmpty().filterIsInstance<JSONObject>()
            if(type=="input_text") {
                val texts=content.filter {it.optString("type")==type}
                val selected=content.filter {part->part.optString("type") in setOf("input_image","input_file") ||
                    part.optString("type")==type && (part.optString("text").startsWith("Doppel attachment: ") || part===texts.lastOrNull())}
                HelperAttachmentReference.redactedProviderInput(obj("role" to item.getString("role"),"content" to JSONArray(selected)),redactor) as JSONObject
            } else redactor.redact(obj("role" to item.getString("role"),"content" to JSONArray(content.filter {it.optString("type")==type}.map {obj("type" to type,"text" to it.getString("text"))}))) as JSONObject
        }
    }
    fun displayed(items:List<Any>):List<JSONObject> {
        val messages=items.filterIsInstance<JSONObject>()
        return plain(messages.filter {it.optString("role")=="user"}) + messages.filter {it.optString("role")=="assistant"}
    }
    fun answers(turns:List<JSONObject>)=turns.mapNotNull {turn->
        turn.getJSONArray("items").values().filterIsInstance<JSONObject>().lastOrNull {it.optString("role")=="assistant"}
    }
    fun redacted(items:List<Any>,answers:List<JSONObject>,mask:(Any)->Any):List<Any> {
        val remaining=answers.iterator()
        return items.map {item->
            if(item is JSONObject && item.optString("role")=="assistant" && remaining.asSequence().any {it===item || same(it,item)})
                item.providerCopy() else mask(item)
        }
    }
    fun redactedRequest(body:JSONObject,answers:List<JSONObject>,mask:(Any)->Any):JSONObject {
        val key=if(body.has("input")) "input" else "items"
        val fields=JSONObject()
        body.keys().forEach {if(it!=key) fields.put(it,body.get(it))}
        return (mask(fields) as JSONObject).put(key,JSONArray(redacted(body.getJSONArray(key).values(),answers,mask)))
    }
    fun replay(turns:List<JSONObject>,messages:(List<Any>)->List<JSONObject> = ::plain):List<Any> =
        turns.flatMap {messages(it.getJSONArray("items").values())}
}
