package local.androidrelay.companion.helper

import kotlinx.coroutines.Job
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.transformWhile
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.math.BigDecimal

internal class HelperRetryBudget {
    private val gate=Mutex();private var used=false
    suspend fun take()=gate.withLock {if (used) false else {used=true;true}}
}
internal data class HelperInferenceResult(val terminal:JSONObject,val body:JSONObject,val effort:String?,val outputCeiling:Long?,val refused:Boolean)

internal class HelperInference(private val store:HelperStore,private val rules:HelperRules,keys:HelperKeyProvider,plan:HelperPlanProvider,
    private val http:HelperTransport,private val clock:HelperClock,private val keyModel:suspend (String)->HelperModel,private val planModel:suspend (String)->HelperPlanModel,
    val workers:HelperInferenceWorkers=HelperInferenceWorkers()) {
    val credentials=HelperCredentials(keys,plan,clock)
    var includePeerActions:suspend ()->Boolean={false}
    suspend fun model(route:HelperBilling,id:String):HelperRouteModel {
        credentials.failure(route)?.let {throw HelperFailure(it)}
        if (route==HelperBilling.CHATGPT_PLAN) return HelperRouteModel.Plan(planModel(id))
        return HelperRouteModel.Key(keyModel(id).also {if (!it.available) throw HelperFailure(HelperError.MODEL_UNAVAILABLE)})
    }
    suspend fun choose(q:HelperQuestion,shared:Boolean,starting:Boolean=false,only:HelperBilling?=null,preferred:HelperBilling?=null,
        output:Long=12000,largerThan:Long?=null,finalOnly:Boolean=false,previousRoute:String?=null,previousInput:Long?=null,
        previousTextEstimate:Long?=null,historyReasoning:Long=0,replay:HelperReplay=HelperReplay(),profile:HelperRequestProfile?=null,selected:(HelperBilling?,HelperError?)->Unit={_,_->},items:suspend (HelperRouteModel)->Pair<List<Any>,Long>):HelperRouteModel {
        currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
        val fullAuthority=currentCoroutineContext()[HelperRunContext]?.let {store.run(it.runID).fullAuthority} ?: (store.localAuthority().effectiveMode==HelperEffectiveMode.FULL_AUTHORITY)
        credentials.refresh(starting)
        val first=preferred ?: store.firstAccount()
        val routes=only?.let {listOf(it)} ?: listOf(first,if (first==HelperBilling.API_KEY) HelperBilling.CHATGPT_PLAN else HelperBilling.API_KEY)
        val errors=JSONObject();var admissionError:HelperError?=null
        val waiting=ArrayDeque(routes.map {Triple(it,routes.size>1,null as HelperRouteModel?)});var closest:HelperBilling?=null
        while (waiting.isNotEmpty()) {
            val (route,exact,known)=waiting.removeFirst()
            try {
                val model=known ?: model(route,q.model);val effort=model.effort(q.effort.takeIf {it.isNotEmpty()})
                if(exact && effort!=null && effort!=q.effort) {
                    errors.put(route.wire,HelperError.MODEL_UNAVAILABLE.wireCode);closest=closest ?: route;waiting.addLast(Triple(route,false,model))
                    continue
                }
                val values=items(model)
                val builder=HelperRequestBuilder(rules,rules.actions.map {it.getString("id")}.toSet(),fullAuthority,includePeerActions=includePeerActions(),profile=profile,webSearchEnabled=store.setting("webSearchEnabled") as Boolean)
                val sameRoute=previousRoute==route.wire
                val (_,input)=builder.fitted(model,effort,values.first,reasoning=values.second,historyReasoning=if(sameRoute) historyReasoning else 0,
                    previousInput=if(sameRoute) previousInput else null,previousTextEstimate=if(sameRoute) previousTextEstimate else null,
                    output=output,finalOnly=finalOnly,replay=replay)
                if (model is HelperRouteModel.Key) store.estimate(HelperAttemptPlan(q,model.model,input,shared,output,largerThan,webSearchEnabled=builder.searchesEnabled(finalOnly)))
                val reason=admissionError ?: HelperError.MODEL_UNAVAILABLE.takeIf {closest!=null}
                if(route==routes.first() || reason==null) selected(null,null) else selected(routes.first(),reason)
                return model
            } catch (e:Exception) {
                currentCoroutineContext().ensureActive()
                if(e !is HelperFailure) throw HelperFailure(HelperError.UNEXPECTED_LOCAL_FAILURE,helperFailureDetail("inference.choose",e,"$"))
                val code=e.code
                if(fullAuthority && code==HelperError.QUESTION_LIMIT && waiting.all {it.second}) throw HelperFailure(code)
                errors.put(route.wire,code.wireCode)
                if (admissionError==null && (only!=null || credentials.configured(route))) admissionError=code
                if (!HelperCredentials.canFallBack(code,route) && waiting.none {!it.second}) throw HelperFailure(code,obj("routes" to errors))
            }
        }
        throw HelperFailure(if (credentials.nothingConfigured()) HelperError.CREDENTIAL_REQUIRED else admissionError ?: HelperError.CREDENTIAL_REQUIRED,obj("routes" to errors))
    }
    suspend fun snapshot(q:HelperQuestion?,shared:Boolean):JSONObject {
        credentials.refresh()
        val value=credentials.snapshot(if (store.firstAccount()==HelperBilling.API_KEY) "apiKey" else "plan")
        if (q==null) return value.put("next",JSONObject.NULL).put("blocked",JSONObject.NULL)
        try {val selected=choose(q,shared) {emptyList<Any>() to 0L};value.put("next",selected.billing.wire).put("blocked",JSONObject.NULL)}
        catch (e:Exception) {currentCoroutineContext().ensureActive();value.put("next",JSONObject.NULL).put("blocked",((e as? HelperFailure)?.code ?: HelperError.UNEXPECTED_LOCAL_FAILURE).wireCode)}
        return value
    }
    suspend fun perform(q:HelperQuestion,model:HelperRouteModel,history:List<Any>,initialEffort:String?,shared:Boolean,retries:HelperRetryBudget,
        reasoning:Long=0,previousInput:Long?=null,previousTextEstimate:Long?=null,output:Long=12000,largerThan:Long?=null,finalOnly:Boolean=false,askedBy:String?=null,
        replay:HelperReplay=HelperReplay(),historyReasoning:Long=0,onRequest:suspend (JSONObject,String?)->Unit={_,_->},runID:String?=null,
        profile:HelperRequestProfile?=null,allowance:suspend (String,String)->Unit={_,_->throw HelperFailure(HelperError.AUTO_SLOTS_EXHAUSTED)},emit:suspend (HelperEvent)->Unit):HelperInferenceResult {
        val fullAuthority=runID?.let {store.run(it).fullAuthority}==true
        var effort=initialEffort;var renewed=false;var forceFinalOnly=finalOnly
        while (true) {
            currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
            if(runID!=null) {
                var run=store.run(runID)
                if(fullAuthority && run.count("request")>=run.requestAllowance) {allowance(runID,"request");run=store.checkRun(runID)}
                if(fullAuthority && run.count("request")>=run.requestAllowance) throw HelperFailure(HelperError.AUTO_SLOTS_EXHAUSTED,obj("kind" to "request"))
            }
            val builder=HelperRequestBuilder(rules,rules.actions.map {it.getString("id")}.toSet(),fullAuthority,includePeerActions=includePeerActions(),profile=profile,webSearchEnabled=store.setting("webSearchEnabled") as Boolean)
            val (body,input)=builder.fitted(model,effort,history,reasoning,historyReasoning,previousInput,previousTextEstimate,output,forceFinalOnly,replay)
            val authorization=credentials.authorization(model.billing)
            val reservation=when(model) {
                is HelperRouteModel.Key->store.reserveForInference(HelperAttemptPlan(q.copy(effort=effort.orEmpty()),model.model.copy(price=keyModel(q.model).price.copy()),input,shared,output,largerThan,askedBy,webSearchEnabled=builder.searchesEnabled(forceFinalOnly)),allowTools=!forceFinalOnly)
                is HelperRouteModel.Plan->store.reservePlan(q,input,effort,askedBy)
            }
            if (reservation==null) {forceFinalOnly=true;continue}
            val backgroundEnabled=model is HelperRouteModel.Key && http.supportsBackgroundResponses
            val actual=if (model is HelperRouteModel.Key) body.put("max_output_tokens",reservation.output).apply {
                if(backgroundEnabled) put("background",true) else remove("background")
            } else body
            try {onRequest(actual,effort);emit(HelperEvent("cost",store.questionCost(q.id)))}
            catch(e:Exception) {
                withContext(NonCancellable) {settle(reservation,model,null,"rejectedBeforeGeneration",true)}
                throw e
            }
            var stream:HelperHttpStream?=null
            val operationID=reservation.id
            var attemptFinished=false
            var transportStarted=false
            var receiptDetail:JSONObject?=null
            var backgroundResponseID:String?=null
            var webSearchRejected=false
            val response=HelperResponseAccumulator()
            try {
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                val providerBody=HelperAttachmentReference.providerCopy(actual) as JSONObject
                val request=HelperHttpRequest("https://api.openai.com/v1/responses","POST",canonical(providerBody).toByteArray(),authorization)
                val opened=if(runID==null) {
                    transportStarted=true
                    http.open(request)
                } else {
                    store.prepareRunOperation(runID,"request",operationID)
                    val caller=CoroutineScope(currentCoroutineContext())
                    store.commitRunOperation(runID,operationID) {caller.async(start=CoroutineStart.UNDISPATCHED) {runCatching {
                        currentCoroutineContext().ensureActive()
                        transportStarted=true
                        val opened=http.open(request);stream=opened
                        currentCoroutineContext()[HelperInferenceWorkers.Work]?.attach {opened.cancel()}
                        try {currentCoroutineContext().ensureActive()} catch(e:Exception) {opened.cancel();throw e}
                        opened
                    }}}.await().getOrThrow()
                };stream=opened
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.attach { opened.cancel() }
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                var terminal:JSONObject?=null;var refused=false;var errorBody=JSONObject();var status=opened.status
                if (status!=200) {
                    val bytes=ByteArrayOutputStream();opened.bytes.collect {bytes.write(it);if (bytes.size()>65536) throw HelperFailure(HelperError.RESPONSE_TOO_LARGE)}
                    if (status in 300..499) settle(reservation,model,null,"rejectedBeforeGeneration",true)
                    errorBody=if(bytes.size()==0) JSONObject() else try {JSONObject(bytes.toString("UTF-8"))} catch(e:Exception) {
                        throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail("http.error",e,"$"))
                    }
                } else {
                    var lastSequence:Long?=null
                    var resumeAttempts=0;var lastConnectionError:Exception?=null;var active:HelperHttpStream?=opened
                    while(response.terminal==null) {
                        active?.let {current->
                            val parser=HelperSSEDecoder();val cancel=currentCoroutineContext()[Job]!!.invokeOnCompletion {if(it!=null) current.cancel()}
                            var unreadable:Exception?=null
                            try {
                                current.bytes.transformWhile {emit(it);response.terminal==null}.collect {chunk->
                                    currentCoroutineContext().ensureActive()
                                    try {
                                        val events=try {parser.feed(chunk)} catch(e:HelperFailure) {throw e} catch(e:Exception) {
                                            throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail("sse",e,"$"))
                                        }
                                        events.filter {it.second!="[DONE]"}.forEach {
                                            try {
                                                val value=JSONObject(it.second)
                                                val failed=value.optJSONObject("response")?.takeIf {it.optString("status")=="failed"}
                                                    ?: value.takeIf {it.optString("type")=="error"}?.let {obj("error" to HelperResponseAccumulator.providerError(it))}
                                                if(failed!=null && HelperWebSearch.rejected(status(failed.optJSONObject("error")?.stringOrNull("code")),failed,actual)) webSearchRejected=true
                                                if(value.optString("type")=="response.created") backgroundResponseID=value.optJSONObject("response")?.stringOrNull("id") ?: backgroundResponseID
                                                response.consume(value)
                                                if(value.optString("type")!="keepalive") value.longOrNull("sequence_number")?.let {sequence->lastSequence=maxOf(lastSequence ?: sequence,sequence)}
                                            }
                                            catch (e:HelperFailure) {
                                                if (e.code==HelperError.RESPONSE_TOO_LARGE) response.terminal?.let {value->
                                                    settle(reservation,model,value,if (response.refused) "refused" else value.optString("status","failed"))
                                                    emit(HelperEvent("cost",store.questionCost(q.id)))
                                                }
                                                throw e
                                            }
                                            catch(e:Exception) {throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(it.first,e,"$"))}
                                        }
                                    } catch(e:Exception) {unreadable=e;throw e}
                                    emit(HelperEvent("text",response.text))
                                }
                            } catch(e:Exception) {
                                if(e===unreadable) throw e
                                lastConnectionError=e
                                if(response.terminal!=null) throw e
                            }
                            finally {cancel.dispose();current.cancel();if(stream===current) stream=null;active=null}
                        }
                        if(response.terminal!=null) break
                        val id=backgroundResponseID;val sequence=lastSequence
                        if(!backgroundEnabled || id==null || sequence==null || resumeAttempts>=3)
                            throw lastConnectionError ?: HelperFailure(HelperError.SERVER_UNAVAILABLE)
                        currentCoroutineContext().ensureActive();resumeAttempts++
                        emit(HelperEvent("retrying",obj("code" to HelperError.SERVER_UNAVAILABLE.wireCode,"reason" to "backgroundResume","attempt" to resumeAttempts,"retryAtUtcMs" to null)))
                        clock.sleep(1_000)
                        try {
                            val resumed=http.open(HelperHttpRequest("https://api.openai.com/v1/responses/$id?stream=true&starting_after=$sequence",
                                "GET",authorization=authorization))
                            if(resumed.status!=200) {resumed.cancel();throw HelperFailure(HelperError.SERVER_UNAVAILABLE)}
                            active=resumed;stream=resumed;currentCoroutineContext()[HelperInferenceWorkers.Work]?.attach {resumed.cancel()};lastConnectionError=null
                        } catch(e:Exception) {lastConnectionError=e}
                    }
                    val value=response.terminal ?: throw HelperFailure(HelperError.SERVER_UNAVAILABLE)
                    terminal=value;refused=response.refused
                    validateProviderTerminal(value,model is HelperRouteModel.Key && model.model.explicitCache)
                    settle(reservation,model,value,if (refused) "refused" else value.optString("status","failed"))
                    if (value.optString("status")=="failed") {errorBody=value;status=status(value.optJSONObject("error")?.stringOrNull("code"))}
                }
                opened.cancel();emit(HelperEvent("cost",store.questionCost(q.id)))
                if(runID!=null) {
                    store.finishRunOperation(runID,operationID,obj("operationID" to operationID,"state" to "finished","status" to status,"route" to model.billing.wire,"webSearchCalls" to response.webSearch.callCount))
                    attemptFinished=true
                }
                if (status!=200) {
                    val (code,eligible)=if (model.billing==HelperBilling.CHATGPT_PLAN) HelperRequestBuilder.planFailure(status,errorBody) else HelperRequestBuilder.failure(status,errorBody)
                    if (model.billing==HelperBilling.CHATGPT_PLAN && status==401 && !renewed) {
                        renewed=true
                        if (credentials.unauthorizedPlan()) {emit(HelperEvent("retrying",obj("code" to code.wireCode,"effort" to effort,"retryAtUtcMs" to null)));continue}
                    }
                    credentials.failed(code,model.billing,authorization)
                    val detail=obj("code" to code.wireCode,"retryAtUtcMs" to if (code==HelperError.PLAN_USAGE_LIMIT) null else HelperRequestBuilder.retryAt(opened.headers["retry-after"],clock.utc())?.toString(),"effort" to effort)
                    if(code in setOf(HelperError.REQUEST_INVALID,HelperError.FORBIDDEN) && (webSearchRejected || HelperWebSearch.rejected(status,errorBody,actual))) detail.put("reason",HelperWebSearch.REJECTION_REASON)
                    else if (code==HelperError.REQUEST_INVALID) errorBody.optJSONObject("error")?.stringOrNull("param")?.let {detail.put("param",it)}
                    if (eligible && retries.take()) {
                        if (code==HelperError.UNSUPPORTED_EFFORT) effort=model.defaultEffort.takeIf {it!=effort}
                        detail.put("effort",effort ?: JSONObject.NULL)
                        val wait=if (code==HelperError.UNSUPPORTED_EFFORT) 0 else HelperRequestBuilder.retryDelay(opened.headers["retry-after"],clock.utc(),kotlin.random.Random.nextLong(251))
                        emit(HelperEvent("retrying",detail));if (wait>0) clock.sleep(wait);continue
                    }
                    throw HelperFailure(code,detail)
                }
                currentCoroutineContext()[HelperInferenceWorkers.Work]?.check();currentCoroutineContext().ensureActive()
                val value=terminal ?: throw HelperFailure(HelperError.SERVER_UNAVAILABLE)
                return HelperInferenceResult(value,actual,effort,if (model is HelperRouteModel.Key) reservation.output else null,refused)
            } catch (e:Exception) {
                stream?.cancel()
                if(backgroundEnabled) backgroundResponseID?.let {cancelBackgroundResponse(it,authorization)}
                currentCoroutineContext().ensureActive()
                val mapped=when(e) {
                    is kotlinx.coroutines.CancellationException->throw e
                    is IOException->HelperFailure(OpenAIClient.failure(e,beforeResponse=stream==null))
                    is HelperFailure->e
                    else->HelperFailure(HelperError.UNEXPECTED_LOCAL_FAILURE,helperFailureDetail("inference.local",e,"$"))
                }
                receiptDetail=(mapped as HelperFailure).detail
                val code=mapped.code
                if(code==HelperError.OFFLINE && stream==null && backgroundResponseID==null) transportStarted=false
                val ownsBackgroundResponse=backgroundEnabled && backgroundResponseID!=null
                if (!ownsBackgroundResponse && (code==HelperError.SERVER_UNAVAILABLE && mapped.detail==null || code==HelperError.PROVIDER_DATA_UNREADABLE) && retries.take()) {
                    emit(HelperEvent("retrying",obj("code" to code.wireCode,"retryAtUtcMs" to null,"effort" to effort).apply {
                        mapped.detail?.let {detail->listOf("eventType","errorKind","codingPath").forEach {key->if(detail.has(key)) put(key,detail.get(key))}}
                    }));clock.sleep(1000);continue
                }
                throw mapped
            } finally {
                withContext(NonCancellable) {
                    if(runID!=null && !attemptFinished) {
                        val current=store.run(runID).operations.firstOrNull {it.operationID==operationID}
                        if(current?.state=="ready") store.cancelRunOperation(runID,current.operationID,"cancelled")
                        else if(current?.state=="started") store.finishRunOperation(runID,current.operationID,obj("operationID" to current.operationID,"state" to "unknown","route" to model.billing.wire,"webSearchCalls" to response.webSearch.callCount).apply {
                            receiptDetail?.let {put("detail",it.copy())}
                        },unknown=true)
                    }
                    if(!transportStarted) settle(reservation,model,null,"rejectedBeforeGeneration",true)
                }
            }
        }
    }
    private fun cancelBackgroundResponse(responseID:String,authorization:String) {
        if(!http.supportsBackgroundResponses) return
        CoroutineScope(Dispatchers.IO+SupervisorJob()).launch {
            runCatching {
                http.open(HelperHttpRequest("https://api.openai.com/v1/responses/$responseID/cancel","POST",
                    authorization=authorization,idleTimeoutMilliseconds=30_000)).cancel()
            }
        }
    }
    private suspend fun settle(reservation:HelperReservation,model:HelperRouteModel,response:JSONObject?,outcome:String,rejected:Boolean=false) {
        if (model is HelperRouteModel.Key) {
            val missingFailedUsage=response?.takeIf {it.optString("status")=="failed"}?.let {failed->
                try {
                    validateProviderUsage(failed,"response.failed",model.model.explicitCache)
                    HelperMoney.usage(failed.getJSONObject("usage"),model.model.explicitCache)
                    false
                } catch(_:HelperFailure) {true} catch(_:org.json.JSONException) {true}
            }==true
            if(missingFailedUsage && response?.let {HelperWebSearch().also {search->search.response(it)}.observed}==true) return
            store.settle(reservation.id,response,if(missingFailedUsage) "rejectedBeforeGeneration" else outcome,model.model,rejected || missingFailedUsage)
        } else store.settlePlan(reservation.id,response,outcome)
    }
    private fun providerInteger(value:JSONObject,key:String,eventType:String,path:String):Long {
        val raw=try {value.get(key)} catch(_:Exception) {
            throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(eventType,"MissingField",path))
        }
        if(raw !is Number) throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(eventType,"TypeMismatch",path))
        return try {BigDecimal(raw.toString()).longValueExact()} catch(_:Exception) {
            throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail(eventType,"IntegerOutOfRange",path))
        }
    }
    private fun validateProviderTerminal(value:JSONObject,explicitCache:Boolean) {
        val status=value.optString("status")
        if(status !in setOf("completed","incomplete","failed"))
            throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,helperFailureDetail("response.terminal","InvalidStatus","$.response.status"))
        if(status=="failed") return
        validateProviderUsage(value,"response.$status",explicitCache)
    }
    private fun validateProviderUsage(value:JSONObject,eventType:String,explicitCache:Boolean) {
        val usage=value.optJSONObject("usage") ?: throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
            helperFailureDetail(eventType,"MissingField","$.response.usage"))
        providerInteger(usage,"input_tokens",eventType,"$.response.usage.input_tokens")
        providerInteger(usage,"output_tokens",eventType,"$.response.usage.output_tokens")
        val input=usage.optJSONObject("input_tokens_details") ?: throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
            helperFailureDetail(eventType,"MissingField","$.response.usage.input_tokens_details"))
        providerInteger(input,"cached_tokens",eventType,"$.response.usage.input_tokens_details.cached_tokens")
        if(explicitCache || input.has("cache_write_tokens") && !input.isNull("cache_write_tokens"))
            providerInteger(input,"cache_write_tokens",eventType,"$.response.usage.input_tokens_details.cache_write_tokens")
        input.optJSONObject("cache_write_tokens_details")?.let {details->
            providerInteger(details,"ttl_30m_tokens",eventType,"$.response.usage.input_tokens_details.cache_write_tokens_details.ttl_30m_tokens")
            providerInteger(details,"ttl_12h_tokens",eventType,"$.response.usage.input_tokens_details.cache_write_tokens_details.ttl_12h_tokens")
        }
        val output=usage.optJSONObject("output_tokens_details") ?: throw HelperFailure(HelperError.PROVIDER_DATA_UNREADABLE,
            helperFailureDetail(eventType,"MissingField","$.response.usage.output_tokens_details"))
        providerInteger(output,"reasoning_tokens",eventType,"$.response.usage.output_tokens_details.reasoning_tokens")
    }
    companion object {
        fun status(code:String?)=when(code) {
            "subscription_sharing_usage_limit_exceeded","rate_limit_exceeded"->429
            "subscription_sharing_invalid_user"->401
            "subscription_sharing_unsupported_capability"->400
            "subscription_sharing_usage_unavailable","subscription_sharing_user_unavailable","server_error"->503
            else->403
        }
    }
}
