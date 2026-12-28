package local.androidrelay.companion.helper

import android.app.Application
import android.content.Context
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.os.Build
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayConfigurationStore
import local.androidrelay.companion.relay.RelayFailureDiagnostics
import org.json.JSONObject
import java.io.File
import java.util.UUID
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

internal class HelperRuntime internal constructor(private val app: Context,
    val scope: CoroutineScope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
    private val createComponents: (suspend () -> Components)? = null,
    private val primaryPairing: () -> String = { RelayConfigurationStore.primaryPairingID(app) ?: "" },
    private val peerState: suspend (String) -> Pair<Boolean,Boolean> = { binding ->
        withContext(Dispatchers.Main.immediate) { MacControlClient.helperConnected(binding) to MacControlClient.helperAvailable(binding) }
    }) {
    @Volatile private var credentialPeer:Pair<String,JSONObject>?=null
    val keyOffers=HelperKeyOffers()
    private val workers=HelperInferenceWorkers()
    private val codes = HelperCodeTable { app.assets.open("helper/codes.json").use { it.readBytes() } }
    val state: HelperStateHolder = HelperStateHolder(scope, { components.await() }, { target() }, { peerChanged() },
        { peerState(primaryPairing()) },keyOffers,workers,judgeEvaluator={request,model,effort->components.await().engine.evaluateJudge(request,model,effort)})
    data class Components(val store: HelperStore, val engine: HelperEngine, val actions: ActionRegistry, val sync: HelperSync, val catalog: ModelCatalog, val backend: HelperBackend,
        val keys:HelperAndroidKeyStore?=null,val keyHTTP:HelperTransport?=null,val planProvider:HelperChatGPTProvider?=null,
        val attachmentStore:HelperAttachmentStore?=null)
    val components: kotlinx.coroutines.Deferred<Components> = scope.async(start = CoroutineStart.LAZY) {
        createComponents?.invoke() ?: buildComponents()
    }
    private suspend fun buildComponents(): Components {
        val rules = withContext(Dispatchers.IO) { HelperRules { app.assets.open("helper/$it").use { input -> input.readBytes() } } }
        val shellPolicyBytes=withContext(Dispatchers.IO) {app.assets.open("helper/shell-policy.json").use {it.readBytes()}}
        val clock = HelperClock(monotonic = android.os.SystemClock::elapsedRealtime, bootId = { android.provider.Settings.Global.getInt(app.contentResolver, "boot_count", -1).takeIf { it >= 0 }?.toString() ?: "unknown" })
        val helperRoot=File(app.filesDir,"helper")
        val store = withContext(Dispatchers.IO) { HelperStore(HelperDisk(helperRoot), rules, clock) }
        val attachmentStore=HelperAttachmentStore(helperRoot,HelperContentResolverAttachmentReader(app.contentResolver))
        val backend = PhoneHelperBackend(app, rules, store.installationID, codes)
        store.prune(starting=true).forEach {runCatching {attachmentStore.deleteConversation(it)}}
        attachmentStore.pruneOrphans(store.conversationAttachmentReferences())
        state.resume(store.conversationID())
        val actions = ActionRegistry(store, rules, backend, scope, clock)
        val http = OpenAIClient(); val keyStore=HelperAndroidKeyStore(HelperDisk(File(app.filesDir,"helper")))
        val keys: HelperKeyProvider = keyStore
        val planStore=HelperChatGPTProvider(HelperDisk(File(app.filesDir,"helper")),scope,authorityStore=store)
        val plan:HelperPlanProvider=planStore
        planStore.changed={state.reload()}
        val catalog = ModelCatalog(store, keys, http, OpenAIClient(documentation = true), scope, withContext(Dispatchers.IO) { app.assets.open("helper/catalog-seed.json").use { it.readBytes() } }, clock,plan,workers)
        catalog.load()
        val localTarget: suspend () -> HelperTarget = {
            val binding = RelayConfigurationStore.primaryPairingID(app) ?: ""
            HelperTarget(store.installationID, "phone", binding)
        }
        val sync = HelperSync(store, rules, actions, backend, scope, clock, localTarget,
            peer = {
                val binding = RelayConfigurationStore.primaryPairingID(app) ?: ""
                val id = store.peerInstallation(binding)
                if (id != null && withContext(Dispatchers.Main.immediate) { MacControlClient.helperAvailable(binding) }) HelperPeer(id, HelperTarget(id, "mac", binding),withContext(Dispatchers.Main.immediate) {MacControlClient.helperMinor(binding)}) else null
            }, collectLocal = { invocation, start, end -> backend.collectLocal(invocation, "today", requestedBounds = start to end) }, send = { request ->
                withContext(Dispatchers.Main.immediate) {
                    suspendCancellableCoroutine { continuation ->
                        MacControlClient.helperRequest(request) { result ->
                            if (continuation.isActive) { if (result != null) continuation.resume(result) else continuation.resumeWithException(HelperFailure(HelperError.UNAVAILABLE)) }
                        }
                    }
                }
            },plan=planStore)
        val engine = HelperEngine(store, rules, keys, http, backend, scope, clock,plan,resolvePlanModel={catalog.planModel(it)},workers=workers,
            attachmentParts={conversationID,attachmentIDs,model->attachmentStore.providerParts(conversationID,attachmentIDs,model)}) { catalog.model(it) }
        engine.peerInference=HelperPeerInferenceClient(rules,sync,clock,searchPreference={store.setting("webSearchEnabled") as Boolean}) {peerCredentials()}
        val shell=HelperShell(JSONObject(String(shellPolicyBytes,Charsets.UTF_8)))
        val shellBindings={HelperShellBindings(mapOf("package" to listOf(app.packageName),
            "userId" to listOf((android.os.Process.myUid()/100000).toString())))}
        val shellService=HelperPhoneShellService(rules,store,{state.requestShellApproval(it)},state::shellApprovalRecord,
            {runID,kind->state.requestRunAllowance(runID,kind)},shell,shellBindings) { live ->
            HelperPhoneShellExecutor(app,shell,rules.shellPolicyHash,shellBindings,live)::prepare
        }
        engine.localShell={q,runID,callID,args,reason,expected->shellService.run(q,runID,callID,args,reason,expected)}
        engine.awaitAllowance={runID,kind->state.requestRunAllowance(runID,kind)}
        engine.sync = { sync.exchange() }; engine.applyProposal = { p, intent -> sync.apply(p, intent) }; engine.undoOperation = { id, expected -> sync.undo(id, expected) }
        engine.localAction={p,runID->actions.submit(p,"auto",runID=runID,fullAuthority=true)}
        engine.peerActionsAvailable={sync.peerActionsAvailable()}
        engine.peerAction={id,value,conversation,runID->sync.applyLoop(id,value,conversation,runID)}
        engine.cancelPeerOperations={sync.cancelRun(it)}
        engine.cancelShellOperations={state.cancelShellWork()}
        engine.probeSource={target->PhoneHelperProbeSource(app,target)}
        backend.peerContext = { _, start, end, timeoutMs -> sync.peerContext(start, end, timeoutMs) }
        actions.recover(); actions.changed = { state.operationChanged(it) }
        return Components(store, engine, actions, sync, catalog, backend,keyStore,http,planStore,attachmentStore)
    }
    private val wakeReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { resume() }
    }
    private val pairingListener: () -> Unit = { peerChanged() }
    init {
        val filter = IntentFilter(Intent.ACTION_SCREEN_ON)
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(wakeReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        else app.registerReceiver(wakeReceiver, filter)
        ProductSignals.addPairingListener(pairingListener)
        scope.coroutineContext[Job]?.invokeOnCompletion { ProductSignals.removePairingListener(pairingListener) }
        components.start()
        scope.launch {
            try {
                val c = components.await()
                suspend fun reload() {
                    try { state.reload() } catch (_: Exception) {
                        ensureActive()
                        RelayFailureDiagnostics.lifecycle(RelayFailureDiagnostics.Lifecycle.HELPER_RELOAD_FAILED)
                    }
                }
                reload()
                while (true) {
                    runCatching {
                        c.store.prune().forEach {id->runCatching {c.attachmentStore?.deleteConversation(id)}}
                        val retained=c.store.conversationAttachmentReferences().toMutableMap()
                        state.attachmentReferences().forEach {(conversation,ids)->retained[conversation]=retained.getOrDefault(conversation,emptySet())?.plus(ids)}
                        c.attachmentStore?.pruneOrphans(retained)
                    }
                    runCatching { c.catalog.refresh() }
                    reload()
                    delay(86_400_000)
                }
            } catch (_: Exception) { }
        }
    }
    private suspend fun peerCredentials():JSONObject {
        val c=components.await();val binding=RelayConfigurationStore.primaryPairingID(app) ?: ""
        val connected=withContext(Dispatchers.Main.immediate) {MacControlClient.helperConnected(binding)}
        val minor=withContext(Dispatchers.Main.immediate) {MacControlClient.helperMinor(binding)}
        val flags=credentialPeer?.takeIf {it.first==binding}?.second
        return obj("enabled" to c.store.usePeerCredentials(),"connected" to connected,"accepts" to (connected && minor>=1 && flags?.optBoolean("accepts")==true),"apiKey" to (flags?.optBoolean("apiKey")==true),"plan" to (flags?.optBoolean("plan")==true))
    }
    suspend fun target(): HelperTarget {
        val c = components.await(); return HelperTarget(c.store.installationID, "phone", primaryPairing())
    }
    suspend fun receive(request: HelperWireRequest, pairing: String, authorized: () -> Boolean): HelperWireReply {
        val c = components.await()
        if (!authorized() || RelayConfigurationStore.primaryPairingID(app) != pairing || request.value.getString("recipient") != c.store.installationID) throw HelperFailure(HelperError.WRONG_PEER)
        c.store.learnPeer(request.value.getString("sender"), pairing)
        return c.sync.receive(request) { authorized() && RelayConfigurationStore.primaryPairingID(app) == pairing }.also { scope.launch { state.reload() } }
    }
    suspend fun receiveKeyOffer(payload:String,pairing:String,authorized:()->Boolean):String {
        if (!authorized() || RelayConfigurationStore.primaryPairingID(app)!=pairing) return "refused"
        val value=runCatching {JSONObject(payload)}.getOrNull() ?: return "refused"
        if (value.keySet()!=setOf("offerID","senderName","key","createdAtUtcMs")) return "refused"
        val id=runCatching {UUID.fromString(value.getString("offerID")).toString()}.getOrNull() ?: return "refused"
        val sender=runCatching {value.getString("senderName")}.getOrNull()?.takeIf {it.isNotBlank() && it.length<=128} ?: return "refused"
        val key=runCatching {value.getString("key")}.getOrNull()?.takeIf {it.startsWith("sk-") && it.length<=8192} ?: return "refused"
        if (!authorized() || RelayConfigurationStore.primaryPairingID(app)!=pairing) return "refused"
        val result=keyOffers.receive(id,sender,key,pairing)
        scope.launch {delay(300_000);keyOffers.expire()}
        return result
    }
    fun connectionChanged() = scope.launch { try {
        val binding=primaryPairing()
        components.await().engine.pairingChanged(binding)
        keyOffers.clearUnlessPairing(binding)
        if (!peerState(binding).first) keyOffers.clear()
        state.refreshBudget()
    } catch (_: Exception) { } }
    fun peerConnected() = scope.launch {
        runCatching { components.await().sync.schedule.connected() }
        peerChanged()
    }
    fun peerChanged() = scope.launch { try {
        val binding=primaryPairing()
        components.await().engine.pairingChanged(binding)
        keyOffers.clearUnlessPairing(binding)
        if (!peerState(binding).first) keyOffers.clear()
        runCatching { components.await().sync.exchange() }; state.reload()
    } catch (_: Exception) { } }
    fun resume() = scope.launch { try { components.await().actions.reconcileWatches(); state.reload() }
        catch (_: Exception) { } }
    companion object {
        @Volatile private var instance: HelperRuntime? = null
        private val startupScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        @OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
        fun installationIfReady(context: Context): String? {
            val runtime = instance
            if (runtime == null) {
                startupScope.launch { runCatching { get(context) } }
                return null
            }
            if (!runtime.components.isCompleted) return null
            return runCatching { runtime.components.getCompleted().store.installationID }.getOrNull()
        }
        fun permitsProcess(process: String, packageName: String) = process == packageName
        fun get(context: Context): HelperRuntime {
            val app = context.applicationContext
            val process = if (Build.VERSION.SDK_INT >= 28) Application.getProcessName() else File("/proc/self/cmdline").readText().substringBefore('\u0000')
            check(permitsProcess(process, app.packageName)) { "helper_main_process_only" }
            return instance ?: synchronized(this) { instance ?: HelperRuntime(app).also { instance = it } }
        }
        fun existing(): HelperRuntime? = instance
        fun onPeerStatus(context: Context, binding: String, installation: String, digest: String,credentials:String?=null) {
            startupScope.launch { runCatching {
                if (RelayConfigurationStore.primaryPairingID(context) != binding) return@launch
                if (installation.isEmpty()) { onPeerHint(digest); return@launch }
                val runtime = get(context)
                val flags=readPeerCredentials(binding,RelayConfigurationStore.primaryPairingID(context),credentials)
                val credentialChanged=flags!=null && (runtime.credentialPeer?.first!=binding || !same(runtime.credentialPeer?.second,flags))
                if (flags!=null) runtime.credentialPeer=binding to flags
                val c = runtime.components.await()
                if (c.sync.learnPeer(installation, binding)) {
                    if (c.sync.exchange() && digest.matches(Regex("1:[0-9a-f]{64}"))) c.sync.schedule.settle(digest)
                    runtime.state.reload()
                } else if (RelayConfigurationStore.primaryPairingID(context) == binding) {
                    onPeerHint(digest)
                    if (credentialChanged) runtime.state.reload()
                }
            } }
        }
        internal fun readPeerCredentials(binding:String,primary:String?,value:String?):JSONObject? {
            if (binding!=primary || value==null) return null
            return runCatching {
                val flags=JSONObject(value);HelperWire.closed(flags,"accepts","apiKey","plan")
                require(flags.keys().asSequence().all {flags.get(it) is Boolean});flags
            }.getOrNull()
        }
        fun onPeerHint(digest: String) {
            if (!digest.matches(Regex("1:[0-9a-f]{64}"))) return
            instance?.let { runtime -> runtime.scope.launch { runCatching {
                val sync = runtime.components.await().sync
                if (!sync.schedule.due(digest)) return@launch
                if (sync.exchange()) sync.schedule.settle(digest)
                runtime.state.reload()
            } } }
        }
    }
}
