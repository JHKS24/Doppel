package local.androidrelay.companion.product.v4

import android.app.Application
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.merge
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import local.androidrelay.companion.UiText
import local.androidrelay.companion.helper.HelperApprovalMode
import local.androidrelay.companion.helper.HelperAttachmentDescriptor
import local.androidrelay.companion.helper.HelperBilling
import local.androidrelay.companion.helper.HelperEffectiveMode
import local.androidrelay.companion.helper.HelperError
import local.androidrelay.companion.helper.HelperKeySaveResult
import local.androidrelay.companion.helper.HelperModelAccount
import local.androidrelay.companion.helper.HelperModelRepair
import local.androidrelay.companion.helper.HelperPhase
import local.androidrelay.companion.helper.HelperSignInException
import local.androidrelay.companion.helper.HelperSignInPhase
import local.androidrelay.companion.helper.HelperSignOutResult
import local.androidrelay.companion.helper.HelperProposal
import local.androidrelay.companion.helper.HelperRuntime
import local.androidrelay.companion.helper.HelperStateHolder
import local.androidrelay.companion.maccontrol.MacControlClient
import local.androidrelay.companion.relay.RelayConfigurationStore
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.math.BigDecimal
import java.time.YearMonth
import java.time.ZoneOffset
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import local.androidrelay.companion.helper.HelperFailure as EngineFailure
import local.androidrelay.companion.helper.HelperKeyStatus as EngineKeyStatus

internal fun List<JSONObject>.firstJournalRows(field: String): Map<String, JSONObject> = buildMap {
    for (row in this@firstJournalRows) {
        val id = row.opt(field) as? String ?: continue
        putIfAbsent(id, row)
    }
}

internal class V4HelperAdapter private constructor(private val app: Context, private val runtime: HelperRuntime) : HelperScreenActions {
    companion object {
        @Volatile private var current: V4HelperAdapter? = null
        private const val MENU_PREFS = "helper_menu"

        fun accounts(models: List<HelperModelOption>, states: List<HelperModelAccount>,
            unoffered: Map<HelperRoute, List<HelperUnofferedModel>> = emptyMap()): List<HelperAccountModels> =
            HelperRoute.values().map { account ->
                val reason = states.firstOrNull { routeOf(it.route) == account }?.reason
                val offered = if (account == HelperRoute.CHATGPT_PLAN) models.filter { it.onPlan } else models.filter { !it.planOnly }
                HelperAccountModels(account, reason?.let(HelperWords::accountProblem), offered, unoffered[account].orEmpty())
            }

        fun routeOf(billing: HelperBilling) = if (billing == HelperBilling.CHATGPT_PLAN) HelperRoute.CHATGPT_PLAN else HelperRoute.API_KEY
        fun billingOf(route: HelperRoute) = if (route == HelperRoute.CHATGPT_PLAN) HelperBilling.CHATGPT_PLAN else HelperBilling.API_KEY

        fun loadMenuHidden(context: Context): Map<HelperRoute, Set<String>> {
            val prefs = context.getSharedPreferences(MENU_PREFS, Context.MODE_PRIVATE)
            return HelperRoute.values().associateWith { prefs.getStringSet("hidden." + it.name, null)?.toSet().orEmpty() }
                .filterValues { it.isNotEmpty() }
        }

        fun saveMenuHidden(context: Context, hidden: Map<HelperRoute, Set<String>>) {
            val edit = context.getSharedPreferences(MENU_PREFS, Context.MODE_PRIVATE).edit()
            HelperRoute.values().forEach { edit.putStringSet("hidden." + it.name, HashSet(hidden[it].orEmpty())) }
            edit.apply()
        }

        fun install(context: Context) {
            val app = context.applicationContext
            val process = if (Build.VERSION.SDK_INT >= 28) Application.getProcessName()
                else runCatching { File("/proc/self/cmdline").readText().substringBefore('\u0000') }.getOrDefault("")
            if (!HelperRuntime.permitsProcess(process, app.packageName)) return
            synchronized(this) {
                if (current != null) return
                val adapter = V4HelperAdapter(app, HelperRuntime.get(app))
                current = adapter
                HelperScreenModel.actions = adapter
                V4HelperNotice.undo = { _, operation, done -> adapter.undo(operation, done) }
                adapter.start()
            }
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val engine: HelperStateHolder get() = runtime.state
    private val renderPending = AtomicBoolean(false)
    private var installation = ""

    private val turns = ArrayList<HelperTurn>()
    private var chips: List<HelperContextChip> = emptyList()
    private var preview: HelperPreview? = null
    private var previewLoading = false
    private var previewText = ""
    private var origin: HelperOrigin? = null
    private var lastScreen: HelperOrigin.Screen? = null
    private var opening: Job? = null

    private var liveTurn: String? = null
    private var starting = false
    private var phaseAtStart: HelperPhase? = null
    private var generation = 0
    private var questionJob: Job? = null
    private var liveAnswer: JSONObject? = null
    private val turnProposals = HashMap<String, List<HelperProposal>>()
    private val answerJobs = HashMap<String, Job>()
    private val sentPreviews = HashMap<String, JSONObject>()
    private val questionTexts = HashMap<String, String>()
    private val knownQuestions = HashSet<String>()
    private var knownLoaded = false
    private val applying = HashSet<String>()
    private val applyProblems = HashMap<String, HelperApplyProblem>()
    private val samples = HelperSampleCosts()
    private var refreshing = false
    private var questionRoute = HelperNextRoute.API_KEY
    private var routeRows: Map<HelperRoute, List<JSONObject>> = emptyMap()
    private var routeRowsCatalog: JSONObject? = null
    private var menuHidden: Map<HelperRoute, Set<String>> = loadMenuHidden(app)

    private var keyWork: HelperKeyWork? = null
    private var keyOperation = 0L
    private var keyOfferResult: HelperKeyOfferResult? = null
    private var noticedOffer: String? = null
    private var openedSignInURL: String? = null
    private var staleSignInURL: String? = null
    private var signInStarting = false
    private var cancelledSignInHere = false
    private var signInStartProblem: HelperSignInProblem? = null
    private var signOutUnconfirmed = false
    private var planNoticeRead = false

    private var runTurn: String? = null
    private var staleSteps: Set<String> = emptySet()
    private val undoStates = HashMap<String, HelperUndoState>()
    private var authorityProblem = false
    private var noticedCard: String? = null

    private val credentials: JSONObject? get() = engine.credentials.value
    private val noticed = HashSet<String>()
    private val turnPurposes = HashMap<String, String>()

    @Volatile private var askedAttachmentTurn: String? = null
    private val turnAttachmentSource = HashMap<String, String>()
    private var attachmentWork: Job? = null
    private var attachmentsAdding = 0
    private val attachmentsRemoving = HashSet<String>()
    private var attachmentProblem: HelperAttachmentProblem? = null

    private fun hasAnswer() = turns.any { it.body is HelperTurnBody.Answer }

    private fun start() {
        val e = engine
        val flows: List<Flow<Any?>> = listOf(e.phase, e.keyStatus, e.preview, e.answer, e.answerMeta, e.retrying, e.repairing, e.failureDetail,
            e.proposals, e.operations, e.checks, e.readResults, e.partialAnswer, e.budgetSummary, e.spendNanoUSD, e.reservedNanoUSD,
            e.costCertainty, e.usageQuestions, e.sharedSettings, e.catalog, e.usage, e.journal, e.notificationChanges, e.credentials,
            e.pendingShellApproval, e.pendingOffer, e.keyOfferEvents, e.signIn, e.signInURL, e.planNoticePending, e.attachments,
            e.judgeReviewInProgress, e.pendingRunAllowance, e.runSteps, e.currentRunState, e.currentRunEndReason, e.localAuthority,
            e.standingGrants, e.webSearchEnabled, e.answerReferences, e.knownCases, e.defaultModelSelection, e.modelAccounts)
        runtime.scope.launch { merge(*flows.toTypedArray()).collect { scheduleRender() } }
        HelperScreenModel.onFront = { scheduleRender() }
        V4HelperNotice.clearKeyOffer(app)
        runtime.scope.launch {
            val id = runCatching { runtime.components.await().store.installationID }.getOrDefault("")
            main.post { installation = id; render() }
        }
    }

    private fun scheduleRender() {
        if (renderPending.compareAndSet(false, true)) main.post { renderPending.set(false); render() }
    }

    private fun render() {
        try {
            renderNow()
        } catch (failure: RuntimeException) {
            android.util.Log.w("DoppelHelper", "render skipped: ${failure.javaClass.simpleName}")
        }
    }

    private fun launch(block: suspend () -> Unit) = runtime.scope.launch { block() }

    private fun renderNow() {
        val e = engine
        val summary = e.budgetSummary.value
        val webSearch = e.webSearchEnabled.value
        samples.follow(webSearch)
        val settings = HelperEngineMapping.withCredentials(HelperEngineMapping.settings(e.sharedSettings.value, summary, e.usage.value,
            reopensAt(summary), e.catalog.value, keyStatus(), refreshing, installation, budgetMode()), credentials, summary).let {
            it.copy(plan = HelperEngineMapping.withSignIn(it.plan, e.signIn.value, signInStartProblem, cancelledSignInHere, signOutUnconfirmed),
                applyMode = if (e.localAuthority.value?.effectiveMode == HelperEffectiveMode.FULL_AUTHORITY) HelperApplyChoice.FULL_AUTHORITY
                    else it.applyMode,
                webSearch = webSearch)
        }
        val authority = HelperEngineMapping.authority(e.localAuthority.value)
        val grants = HelperEngineMapping.grants(e.standingGrants.value)
        val pause = HelperEngineMapping.pause(e.pendingRunAllowance.value)
        noticeCard(e.pendingShellApproval.value?.id, pause?.id)
        val shellApproval = HelperEngineMapping.shellApproval(e.pendingShellApproval.value)
        val offer = HelperEngineMapping.keyOffer(e.pendingOffer.value)
        noticeKeyOffer(offer)
        followSignInPage()
        val notice = e.planNoticePending.value && !planNoticeRead
        val work = keyWork
        val offerResult = keyOfferResult
        learnQuestionIDs()
        renderLiveTurn(settings)
        renderRun()
        refreshProposalStates()
        val shared = e.sharedSettings.value?.optJSONObject("defaultModelEffort")?.optJSONObject("value")
        val selected = shared?.opt("model") as? String
        val effort = HelperEngineMapping.effort(shared?.opt("effort") as? String) ?: HelperEffort.MEDIUM
        val catalog = e.catalog.value
        val suffix = ":" + HelperEngineMapping.token(effort)
        val models = HelperEngineMapping.models(catalog, samples.forEffort(suffix))
        val accounts = accounts(models, e.modelAccounts.value, HelperEngineMapping.unoffered(catalog))
        val account = e.defaultModelSelection.value?.account?.let(::routeOf)
        readRouteRows(catalog)
        val checked = HelperScreenState(models = models, selectedModelId = selected, accounts = accounts, selectedAccount = account,
            settings = settings).checkedAccount
        val row = checked?.let { routeRows[it] }?.firstOrNull { it.opt("id") == selected }
            ?: catalog?.optJSONArray("models")?.let { list -> (0 until list.length()).mapNotNull { list.optJSONObject(it) }.firstOrNull { it.opt("id") == selected } }
        val hidden = menuHidden
        val efforts = HelperEngineMapping.efforts(row).map { HelperEffortOption(it, samples["$selected:${HelperEngineMapping.token(it)}"]) }
        val effortSource = HelperEngineMapping.effortSource(catalog, checked, selected)
        sample(models.filter { !it.planOnly }.map { it.id }, listOf(effort))
        if (selected != null && models.firstOrNull { it.id == selected }?.planOnly != true) sample(listOf(selected), efforts.map { it.effort })
        val usage = HelperEngineMapping.usageRows(e.usageQuestions.value, e.usage.value, installation, HelperDevice.PHONE, questionTexts)
        val journal = HelperEngineMapping.journalRows(e.journal.value, installation, HelperDevice.PHONE)
        val prices = HelperEngineMapping.priceChanges(catalog)
        val allow = HelperActionWords.actions.map { HelperAllowRow(it, HelperActionWords.title(it), HelperActionWords.device(it), automatic = true) }
        val block = block(settings)
        val shownTurns = turns.toList()
        val shownChips = chips
        val shownPreview = preview
        val loading = previewLoading
        val attachments = shownAttachments().map(HelperEngineMapping::attachment)
        val adding = attachmentsAdding
        val problem = attachmentProblem
        val judges = HelperEngineMapping.judgeChoices(catalog)
        val failedChange = authorityProblem
        HelperScreenModel.update {
            it.copy(turns = shownTurns, block = block, chips = shownChips, models = models, selectedModelId = selected, effort = effort,
                accounts = accounts, selectedAccount = account, menuHidden = hidden,
                efforts = if (row == null) HelperEffort.values().map { value -> HelperEffortOption(value, null) } else efforts,
                effortSource = effortSource,
                maxCost = settings.perQuestionCap, preview = shownPreview, previewLoading = loading, settings = settings,
                usage = usage, journal = journal, allowlist = allow, priceChanges = prices, shellApproval = shellApproval,
                keyOffer = offer, keyWork = work,
                keyOfferResult = offerResult, planNoticePending = notice, attachments = attachments, attachmentsAdding = adding,
                attachmentProblem = problem, authority = authority, judgeChoices = judges, grants = grants,
                authorityProblem = failedChange, runPause = pause)
        }
        postNotices()
    }

    private fun composing(): List<HelperAttachmentDescriptor> = engine.attachments.value.filter { it.turnID != askedAttachmentTurn }

    private fun shownAttachments(): List<HelperAttachmentDescriptor> = composing().filter { it.id !in attachmentsRemoving }

    private fun attachmentsHold() = attachmentsAdding > 0 || shownAttachments().any { !it.availability.ready }

    private suspend fun onMain(block: () -> Unit) = suspendCancellableCoroutine<Unit> { done ->
        main.post { try { block() } finally { if (done.isActive) done.resume(Unit) } }
    }

    private suspend fun releaseAskedAttachments() {
        val asked = askedAttachmentTurn ?: return
        if (engine.attachments.value.none { it.turnID == asked }) return
        engine.startAttachmentTurn().join()
        if (engine.attachments.value.any { it.turnID == asked }) askedAttachmentTurn = null
    }

    private suspend fun noteCarried(turnId: String) {
        val carried = engine.attachments.value
        onMain {
            carried.firstOrNull()?.turnID?.let { source ->
                askedAttachmentTurn = source
                turnAttachmentSource[turnId] = source
            }
            val index = turns.indexOfFirst { it.id == turnId }
            if (index >= 0) turns[index] = turns[index].copy(attachments = carried.map(HelperEngineMapping::attachment))
            render()
        }
    }

    private fun queueAttachmentWork(release: Boolean, work: suspend () -> Unit) {
        val previous = attachmentWork
        attachmentWork = launch {
            previous?.join()
            try {
                if (release) releaseAskedAttachments()
                work()
            } finally {
                main.post { render() }
            }
        }
    }

    private fun attachmentName(uri: String): String? = runCatching {
        app.contentResolver.query(Uri.parse(uri), arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getString(0) else null
        }
    }.getOrNull()

    override fun addUris(uris: List<String>) {
        if (uris.isEmpty() || !HelperScreenModel.state.canAttach || working()) return
        attachmentProblem = null
        attachmentsAdding += uris.size
        render()
        queueAttachmentWork(release = true) {
            var left = uris.size
            try {
                for (uri in uris) {
                    val problem = try {
                        engine.addAttachmentURI(uri)
                        null
                    } catch (failure: CancellationException) {
                        throw failure
                    } catch (failure: Exception) {
                        HelperEngineMapping.attachmentProblem(failure, attachmentName(uri))
                    }
                    left -= 1
                    main.post {
                        attachmentsAdding -= 1
                        if (problem != null) attachmentProblem = problem
                        render()
                    }
                }
            } finally {
                val rest = left
                if (rest > 0) main.post { attachmentsAdding -= rest; render() }
            }
        }
    }

    override fun removeAttachment(id: String) {
        if (working()) return
        attachmentProblem = null
        attachmentsRemoving += id
        render()
        queueAttachmentWork(release = false) {
            val problem = try {
                engine.removeAttachment(id)
                null
            } catch (failure: CancellationException) {
                throw failure
            } catch (failure: Exception) {
                HelperEngineMapping.attachmentProblem(failure, null)
            }
            main.post {
                attachmentsRemoving -= id
                if (problem != null) attachmentProblem = problem
                render()
            }
        }
    }

    private fun keyStatus(): HelperKeyStatus = HelperEngineMapping.keyStatus(credentials?.optJSONObject("apiKey"),
        when (engine.keyStatus.value) {
            EngineKeyStatus.MISSING -> HelperKeyStatus.None
            EngineKeyStatus.AVAILABLE -> HelperKeyStatus.Saved("", null)
            EngineKeyStatus.INACCESSIBLE -> HelperKeyStatus.Unreadable
        })

    private fun budgetMode(): HelperBudgetMode {
        val binding = RelayConfigurationStore.primaryPairingID(app) ?: return HelperBudgetMode.OFFLINE
        return when {
            MacControlClient.helperAvailable(binding) -> HelperBudgetMode.SHARED
            MacControlClient.helperStatus() -> HelperBudgetMode.PEER_OUTDATED
            else -> HelperBudgetMode.OFFLINE
        }
    }

    private fun reopensAt(summary: JSONObject?): Long? {
        (engine.phase.value as? HelperPhase.Blocked)?.reopensAtUtcMs?.toLongOrNull()?.let { return it }
        val month = summary?.opt("month") as? String ?: return null
        return runCatching { YearMonth.parse(month).plusMonths(1).atDay(1).atStartOfDay(ZoneOffset.UTC).toInstant().toEpochMilli() }.getOrNull()
    }

    private fun working() = turns.lastOrNull()?.body is HelperTurnBody.Working

    private fun block(settings: HelperSettingsState): HelperBlock? {
        credentials?.let { return if (working()) null else HelperEngineMapping.block(it.opt("blocked") as? String, settings) }
        when (engine.keyStatus.value) {
            EngineKeyStatus.MISSING -> return HelperBlock.CredentialRequired
            EngineKeyStatus.INACCESSIBLE -> return HelperBlock.KeyUnreadable
            EngineKeyStatus.AVAILABLE -> Unit
        }
        if (!working() && settings.monthlyLimit.signum() > 0 && settings.monthLeft.signum() <= 0) {
            return HelperBlock.MonthlyLimit(settings.monthlyLimit, settings.monthResetsAtMillis ?: System.currentTimeMillis())
        }
        return null
    }

    private fun sample(ids: List<String>, efforts: List<HelperEffort>) {
        for (id in ids) for (effort in efforts) {
            val key = "$id:${HelperEngineMapping.token(effort)}"
            val round = samples.start(key) ?: continue
            launch {
                val value = runCatching { engine.sampleCost(id, HelperEngineMapping.estimateOutput(effort)) }.getOrNull()
                val cost = value?.let { HelperEngineMapping.dollars(it.opt("nanoUSD")) }
                main.post { if (samples.finish(round, key, cost)) render() }
            }
        }
    }

    private fun learnQuestionIDs() {
        val rows = engine.usageQuestions.value
        val turn = liveTurn?.let { id -> turns.firstOrNull { it.id == id } }
        val mine = HelperEngineMapping.localQuestions(engine.usage.value, installation)
        for (row in rows) {
            val id = row.opt("questionID") as? String ?: continue
            if (!knownQuestions.add(id)) continue
            if (knownLoaded && turn != null && id in mine) questionTexts[id] = turn.question
        }
        if (rows.isNotEmpty() || installation.isNotEmpty()) knownLoaded = true
    }

    private fun renderLiveTurn(settings: HelperSettingsState) {
        val id = liveTurn ?: return
        val index = turns.indexOfFirst { it.id == id }.takeIf { it >= 0 } ?: return
        val phase = engine.phase.value
        val moved = phaseAtStart?.let { it != phase } ?: false
        if (starting && (phase is HelperPhase.Collecting || phase is HelperPhase.Working || moved)) {
            starting = false
            phaseAtStart = null
        }
        if (starting) {
            setBody(index, HelperTurnBody.Working(startProgress()))
            return
        }
        val working = turns[index].body is HelperTurnBody.Working
        when (phase) {
            HelperPhase.Collecting, HelperPhase.Working -> setBody(index, HelperTurnBody.Working(progress()))
            HelperPhase.Answered -> {
                val answer = engine.answer.value ?: return
                val proposals = engine.proposals.value
                if (liveAnswer !== answer || turnProposals[id]?.map { it.id } != proposals.map { it.id }) {
                    liveAnswer = answer
                    turnProposals[id] = proposals
                    mapAnswer(id, answer, null)
                }
            }
            is HelperPhase.Blocked -> if (working) {
                finish()
                if (phase.error == HelperError.INCOMPLETE || phase.error == HelperError.REFUSED) {
                    val interruption = if (phase.error == HelperError.REFUSED) HelperInterruption.Refused else HelperInterruption.OutputLimit(null)
                    val summary = HelperEngineMapping.partialSummary(engine.partialAnswer.value)
                    mapAnswer(id, JSONObject().put("summary", summary).put("verdict", "unclear"), interruption)
                } else {
                    val retryAt = HelperEngineMapping.millis(engine.failureDetail.value?.opt("retryAtUtcMs"))
                    val spentBefore = if (requestWentOut()) HelperEngineMapping.dollars(engine.spendNanoUSD.value) else null
                    setBody(index, HelperTurnBody.Failed(HelperEngineMapping.failure(phase.error, settings, retryAt, spentBefore)))
                }
            }
            HelperPhase.Ready -> if (working) {
                finish()
                setBody(index, HelperTurnBody.Failed(HelperFailure.Stopped))
            }
        }
    }

    private fun renderRun() {
        val id = runTurn ?: return
        if (starting) return
        val index = turns.indexOfFirst { it.id == id }.takeIf { it >= 0 } ?: return
        val e = engine
        val run = HelperEngineMapping.run(e.currentRunState.value, e.currentRunEndReason.value,
            e.runSteps.value.filter { it.id !in staleSteps }, e.pendingShellApproval.value != null, e.judgeReviewInProgress.value,
            e.pendingRunAllowance.value).let {
            it.copy(undoHere = it.state == HelperRunView.State.CLOSED && liveTurn == null, undo = undoStates[id])
        }
        val value = if (run.isEmpty) null else run
        if (turns[index].run != value) turns[index] = turns[index].copy(run = value)
    }

    private fun moveRun(turnId: String) {
        runTurn?.let { previous ->
            val index = turns.indexOfFirst { it.id == previous }
            if (index >= 0) turns[index] = turns[index].copy(run = turns[index].run?.settled())
        }
        runTurn = turnId
        staleSteps = engine.runSteps.value.map { it.id }.toSet()
        undoStates.remove(turnId)
        val index = turns.indexOfFirst { it.id == turnId }
        if (index >= 0 && turns[index].run != null) turns[index] = turns[index].copy(run = null)
    }

    private fun noticeCard(command: String?, pause: String?) {
        val card = command ?: pause
        if (card == null) {
            if (noticedCard != null) { noticedCard = null; V4HelperNotice.clearCard(app) }
            return
        }
        if (card == noticedCard) return
        noticedCard = card
        if (!HelperScreenModel.inFront) V4HelperNotice.postCard(app, card, command = command != null)
    }

    private fun finish() {
        liveTurn = null
        liveAnswer = null
    }

    private fun setBody(index: Int, body: HelperTurnBody) {
        if (turns[index].body != body) turns[index] = turns[index].copy(body = body)
    }

    private fun startProgress(): HelperProgress {
        questionRoute = HelperScreenModel.state.settings.nextRoute ?: HelperNextRoute.API_KEY
        return HelperProgress(listOf(HelperStep("collect", HelperStepKind.Collecting, HelperStep.State.RUNNING)), BigDecimal.ZERO, questionRoute)
    }

    private var sentCache: Pair<JSONObject, HelperEngineMapping.SentContext>? = null

    private fun sentContext(): HelperEngineMapping.SentContext? {
        val value = engine.preview.value ?: return null
        sentCache?.takeIf { it.first === value }?.let { return it.second }
        return HelperEngineMapping.SentContext(value.optJSONObject("request")).also { sentCache = value to it }
    }

    private fun requestWentOut(): Boolean {
        val e = engine
        return e.reservedNanoUSD.value != "0" || e.spendNanoUSD.value != "0" || e.partialAnswer.value.isNotEmpty() || e.checks.value.isNotEmpty()
    }

    private fun progress(): HelperProgress {
        val e = engine
        val switched = HelperEngineMapping.route(e.retrying.value?.opt("route") as? String)
        if (switched != null) questionRoute = if (switched == HelperRoute.CHATGPT_PLAN) HelperNextRoute.CHATGPT_PLAN else HelperNextRoute.API_KEY
        val repairAsked = e.retrying.value?.optString("reason") == HelperModelRepair.REASON
        val sent = requestWentOut()
        val steps = mutableListOf(HelperStep("collect", HelperStepKind.Collecting, if (sent) HelperStep.State.DONE else HelperStep.State.RUNNING))
        if (sent) {
            val frozen = sentContext()
            if (frozen?.logsSent == true) {
                steps += HelperStep("logs", HelperStepKind.ReadLogs(HelperDevice.PHONE, HelperScreenModel.state.settings.logRange), HelperStep.State.DONE)
            }
            if (frozen?.peerAvailable == true) steps += HelperStep("peer", HelperStepKind.PeerState(HelperDevice.MAC), HelperStep.State.DONE)
            val checks = e.checks.value
            val results = e.readResults.value
            checks.forEachIndexed { index, name ->
                val result = results.getOrNull(index)
                steps += HelperStep("check$index", checkKind(name, result), if (result == null) HelperStep.State.RUNNING else HelperStep.State.DONE)
            }
            if (switched != null) {
                steps += HelperStep("switch", HelperStepKind.Switching(switched), HelperStep.State.RUNNING)
            } else if (e.retrying.value != null && !repairAsked) {
                steps += HelperStep("retry", HelperStepKind.WaitingRetry, HelperStep.State.RUNNING)
            } else if (e.repairing.value) {
                steps += HelperStep("repair", HelperStepKind.Repairing, HelperStep.State.RUNNING)
            } else if (checks.size <= results.size) {
                steps += HelperStep("write", HelperStepKind.Writing, HelperStep.State.RUNNING)
            }
        }
        return HelperProgress(steps, HelperEngineMapping.dollars(e.spendNanoUSD.value), questionRoute)
    }

    private fun checkKind(name: String, result: JSONObject?): HelperStepKind = when (name) {
        "read_events" -> HelperStepKind.ReadingMore
        "get_settings" -> HelperStepKind.Settings
        "peer_status" -> HelperStepKind.PeerState(HelperDevice.MAC)
        else -> HelperStepKind.Check(HelperEngineWords.checkName(result?.optJSONObject("result")?.opt("check") as? String))
    }

    private fun objects(array: JSONArray?): List<JSONObject> = if (array == null) emptyList() else (0 until array.length()).mapNotNull { array.optJSONObject(it) }

    private fun mapAnswer(turnId: String, answer: JSONObject, interruption: HelperInterruption?) {
        answerJobs.remove(turnId)?.cancel()
        val e = engine
        val previewValue = e.preview.value
        previewValue?.let { sentPreviews[turnId] = it }
        val results = e.readResults.value
        val proposals = turnProposals[turnId] ?: emptyList()
        val shared = e.sharedSettings.value?.optJSONObject("defaultModelEffort")?.optJSONObject("value")
        val meta = e.answerMeta.value
        val modelId = meta?.opt("model") as? String ?: e.selectedModel.value ?: shared?.opt("model") as? String ?: HelperEngineMapping.DEFAULT_MODEL
        val requested = HelperEngineMapping.effort(meta?.opt("requestedEffort") as? String ?: e.selectedEffort.value ?: shared?.opt("effort") as? String)
            ?: HelperEffort.MEDIUM
        val sent = meta?.let { HelperEngineMapping.effort(it.opt("sentEffort") as? String) }
        val fallback = if (meta != null && sent != requested) HelperEffortFallback(requested, sent) else null
        val effort = sent ?: requested
        val cost = HelperEngineMapping.dollars(e.spendNanoUSD.value) + HelperEngineMapping.dollars(e.reservedNanoUSD.value)
        val settled = e.costCertainty.value == "settled"
        val paid = HelperEngineMapping.answerRoute(meta)
        val cases = if (interruption == null) HelperEngineMapping.knownCases(e.knownCases.value) else emptyList()
        val links = if (interruption == null) HelperEngineMapping.webLinks(e.answerReferences.value.webSources) else emptyList()
        answerJobs[turnId] = runtime.scope.launch {
            val job = coroutineContext[Job]
            var stop = interruption
            if (stop is HelperInterruption.OutputLimit) {
                val estimate = runCatching { e.longerEstimate() }.getOrNull()
                if (estimate?.optBoolean("available") == true) stop = HelperInterruption.OutputLimit(HelperEngineMapping.dollars(estimate.opt("nanoUSD")))
            }
            val frozen = HelperEngineMapping.SentContext(previewValue?.optJSONObject("request"), results)
            suspend fun show(text: String?): String = if (text.isNullOrEmpty()) "" else runCatching { e.displayText(text) }.getOrDefault(text)
            val causes = objects(answer.optJSONArray("causes")).mapIndexed { index, cause ->
                val evidence = (cause.optJSONArray("evidence") ?: JSONArray()).let { list -> (0 until list.length()).mapNotNull { list.opt(it) as? String } }
                HelperCause("cause$index", show(cause.opt("title") as? String), HelperEngineMapping.likelihood(cause.opt("likelihood") as? String),
                    evidence.mapNotNull { id -> frozen.events[id]?.let { HelperEngineMapping.evidenceLine(it, id) } })
            }
            val steps = objects(answer.optJSONArray("user_steps")).mapIndexed { index, step ->
                HelperUserStep("step$index", show(step.opt("text") as? String), HelperEngineMapping.systemPage(step.opt("system_page") as? String))
            }
            val digest = show(answer.opt("log_digest") as? String)
            val askBack = show(answer.opt("ask_back") as? String)
            val summary = show(answer.opt("summary") as? String)
            val scope = if (frozen.peerUnreachable) UiText.text("Mac과 끊겨서 폰 기록만 보냈어요") else null
            main.post {
                if (answerJobs[turnId] !== job) return@post
                val index = turns.indexOfFirst { it.id == turnId }.takeIf { it >= 0 } ?: return@post
                setBody(index, HelperTurnBody.Answer(HelperAnswer(HelperEngineMapping.verdict(answer.opt("verdict") as? String), summary, scope,
                    causes, steps, if (stop == null && proposals.isNotEmpty()) proposalItems(proposals) else emptyList(), digest.ifEmpty { null }, askBack.ifEmpty { null },
                    stop, HelperEngineMapping.modelName(modelId), effort, cost, settled, fallback,
                    route = paid.route, viaMac = paid.viaMac, fallback = paid.fallback, knownCases = cases, webSources = links)))
                render()
            }
        }
    }

    private fun proposalItems(proposals: List<HelperProposal>,
        journal: Map<String, JSONObject> = engine.journal.value.firstJournalRows("proposalID")
    ): List<HelperProposalItem> = proposals.map { proposal ->
        val action = proposal.change.actionID
        val value = proposal.change.value
        val row = journal[proposal.id]
        HelperProposalItem(proposal.id, HelperActionWords.proposalTitle(action, value), HelperActionWords.device(action),
            HelperActionWords.impact(action, value), HelperActionWords.preview(action, proposal.expected?.values, value),
            HelperEngineMapping.proposalState(row, proposal.id in applying, applyProblems[proposal.id], action, value))
    }

    private fun refreshProposalStates() {
        if (turnProposals.isEmpty()) return
        val journal = engine.journal.value.firstJournalRows("proposalID")
        for ((index, turn) in turns.withIndex()) {
            val proposals = turnProposals[turn.id] ?: continue
            val body = turn.body as? HelperTurnBody.Answer ?: continue
            if (body.answer.interruption != null) continue
            val items = proposalItems(proposals, journal)
            if (body.answer.proposals != items) turns[index] = turn.copy(body = HelperTurnBody.Answer(body.answer.copy(proposals = items)))
        }
    }

    private fun postNotices() {
        val changes = engine.notificationChanges.value
        if (changes.isEmpty()) return
        val journal = engine.journal.value.firstJournalRows("operationID")
        val proposals = buildMap {
            for (batch in turnProposals.values) for (proposal in batch) putIfAbsent(proposal.id, proposal)
        }
        for (receipt in changes) {
            val id = receipt.opt("operationID") as? String ?: continue
            if (!noticed.add(id)) continue
            val row = journal[id]
            val action = receipt.opt("actionID") as? String ?: row?.opt("actionID") as? String
            val after = receipt.optJSONObject("observedAfter") ?: row?.optJSONObject("observedAfter")
            val change = action?.let { HelperActionWords.debugChange(it, after, row?.optJSONObject("effects")) }
            engine.acknowledgeNotification(id)
            if (change == null) continue
            val byMac = (row?.opt("originInstallationID") as? String)?.let { it.isNotEmpty() && it != installation } ?: false
            val reason = (row?.opt("proposalID") as? String)?.let { proposals[it]?.reason }
            val canUndo = receipt.optBoolean("undoAvailable")
            launch {
                val words = reason?.let { text -> runCatching { engine.displayText(text) }.getOrDefault(text) }
                main.post { V4HelperNotice.post(app, HelperDebugChange(id, change.first, change.second, byMac, words, canUndo)) }
            }
        }
    }

    override fun opened(origin: HelperOrigin) {
        this.origin = origin
        if (origin is HelperOrigin.Screen) lastScreen = origin
        val (screen, trigger, error) = invocation(origin)
        engine.excludedContext.value = emptySet()
        opening = engine.open(screen, trigger, error)
        chips = chipsFor(origin, HelperScreenModel.state.settings.logRange, budgetMode() == HelperBudgetMode.SHARED)
        render()
    }

    override fun ask(text: String, purpose: HelperPurpose) {
        if (working() || text.isBlank() || attachmentsHold()) return
        val id = UUID.randomUUID().toString()
        val carried = shownAttachments()
        val release = carried.isEmpty() && engine.attachments.value.isNotEmpty()
        carried.firstOrNull()?.turnID?.let { askedAttachmentTurn = it }
        turns += HelperTurn(id, text, HelperTurnBody.Working(startProgress()), carried.map(HelperEngineMapping::attachment))
        attachmentProblem = null
        preview = null
        liveTurn = id
        liveAnswer = null
        starting = true
        phaseAtStart = null
        render()
        val enginePurpose = HelperEngineMapping.purpose(purpose, hasAnswer())
        turnPurposes[id] = enginePurpose
        val pending = attachmentWork
        begin(id, {
            pending?.join()
            if (release) releaseAskedAttachments()
            noteCarried(id)
            engine.draft.value = text
            engine.purpose.value = enginePurpose
        }) { engine.send() }
    }

    private fun begin(turnId: String, prepare: suspend () -> Unit, start: () -> Any?) {
        moveRun(turnId)
        val ready = opening
        val mine = ++generation
        val previous = questionJob
        phaseAtStart = null
        launch {
            ready?.join()
            val before = engine.phase.value
            prepare()
            val job = start() as? Job
            main.post {
                if (generation != mine) return@post
                val dropped = job != null && job === previous
                if (job != null && !dropped) questionJob = job
                if (!starting) return@post
                val index = turns.indexOfFirst { it.id == turnId }
                if (dropped && index >= 0) {
                    starting = false
                    finish()
                    setBody(index, HelperTurnBody.Failed(HelperFailure.Busy))
                } else {
                    phaseAtStart = before
                }
                render()
            }
            job?.invokeOnCompletion {
                main.post { if (generation == mine && starting) { starting = false; phaseAtStart = null; render() } }
            }
        }
    }

    override fun stop() { engine.stop() }

    override fun newConversation() {
        if (working()) return
        turns.clear()
        turnProposals.clear()
        sentPreviews.clear()
        liveTurn = null
        liveAnswer = null
        runTurn = null
        staleSteps = emptySet()
        undoStates.clear()
        applyProblems.clear()
        preview = null
        askedAttachmentTurn = null
        turnAttachmentSource.clear()
        attachmentProblem = null
        opening = engine.open("phone.helper", "newConversation", null, newConversation = true)
        render()
    }

    override fun removeChip(id: String) {
        chips = chips.filter { it.id != id }
        when (id) {
            "error" -> {
                val (screen, trigger, _) = invocation(origin ?: HelperOrigin.Screen("home", ""))
                opening = engine.open(screen, trigger, null)
            }
            "screen" -> engine.excludedContext.value = engine.excludedContext.value + "invocation"
            "logs" -> engine.excludedContext.value = engine.excludedContext.value + setOf("events", "aggregate", "coverage")
            "peer" -> engine.excludedContext.value = engine.excludedContext.value + "peer"
            else -> engine.excludedContext.value = engine.excludedContext.value + id
        }
        if (preview != null) preparePreview(previewText) else render()
    }

    override fun setApplyMode(mode: HelperApplyChoice) = authorityChange {
        engine.selectMode(when (mode) {
            HelperApplyChoice.PROPOSE_ONLY -> HelperEffectiveMode.SUGGEST_ONLY
            HelperApplyChoice.AUTO_APPLY -> HelperEffectiveMode.AUTO
            HelperApplyChoice.FULL_AUTHORITY -> HelperEffectiveMode.FULL_AUTHORITY
        })
    }

    private fun authorityChange(change: suspend () -> Unit) {
        authorityProblem = false
        launch {
            val failed = try { change(); false } catch (e: CancellationException) { throw e } catch (_: Exception) { true }
            main.post { authorityProblem = failed; render() }
        }
    }

    override fun acknowledgeAuthorityReset() {
        launch {
            runCatching { engine.acknowledgeAuthorityReset() }
            main.post { render() }
        }
    }

    override fun setShellEnabled(on: Boolean) = authorityChange { engine.setShellEnabled(on) }

    override fun setApprovalMode(approval: HelperApproval) = authorityChange {
        engine.setApprovalMode(if (approval == HelperApproval.JUDGE) HelperApprovalMode.JUDGE else HelperApprovalMode.ASK_EACH_TIME)
    }

    override fun setJudge(model: String?, effort: HelperEffort?) = authorityChange {
        engine.setJudge(model, if (model == null) null else effort?.let(HelperEngineMapping::token))
    }

    override fun continueRun(id: String) {
        if (engine.continueRun(id)) render()
    }

    override fun undoQuestion(turnId: String) {
        if (turnId != runTurn || undoStates[turnId] == HelperUndoState.Working) return
        undoStates[turnId] = HelperUndoState.Working
        render()
        launch {
            val result = try { engine.undoQuestionChanges() } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            main.post {
                undoStates[turnId] = result?.let { HelperUndoState.Done(it.revertedCount, it.failedCount) } ?: HelperUndoState.Failed
                render()
            }
        }
    }

    override fun revokeGrant(id: String) = authorityChange { engine.revokeStandingGrant(id) }

    override fun revokeAllGrants() = authorityChange { engine.revokeAllStandingGrants() }

    override fun chooseModel(id: String, account: HelperRoute) {
        val current = engine.sharedSettings.value?.optJSONObject("defaultModelEffort")?.optJSONObject("value")
        val wanted = HelperEngineMapping.effort(current?.opt("effort") as? String) ?: HelperEffort.MEDIUM
        val billing = billingOf(account)
        launch {
            val row = try { engine.models(billing).firstOrNull { it.opt("id") == id } } catch (e: CancellationException) { throw e } catch (_: Exception) { null }
            val efforts = HelperEngineMapping.efforts(row)
            val effort = if (wanted in efforts) wanted else if (HelperEffort.MEDIUM in efforts) HelperEffort.MEDIUM else efforts.firstOrNull() ?: HelperEffort.MEDIUM
            try { engine.chooseModel(id, HelperEngineMapping.token(effort), billing) } catch (e: CancellationException) { throw e } catch (_: Exception) {}
            main.post { render() }
        }
    }

    override fun setMenuShown(id: String, account: HelperRoute, shown: Boolean) {
        val hidden = menuHidden[account].orEmpty().let { if (shown) it - id else it + id }
        menuHidden = menuHidden + (account to hidden)
        saveMenuHidden(app, menuHidden)
        render()
    }

    private fun readRouteRows(catalog: JSONObject?) {
        if (catalog === routeRowsCatalog) return
        routeRowsCatalog = catalog
        launch {
            val rows = HelperRoute.values().associateWith { route ->
                try { engine.models(billingOf(route)) } catch (e: CancellationException) { throw e } catch (_: Exception) { emptyList() }
            }
            main.post {
                val same = rows.all { (route, list) -> list.map(JSONObject::toString) == routeRows[route]?.map(JSONObject::toString) }
                if (!same) { routeRows = rows; render() }
            }
        }
    }

    override fun chooseEffort(effort: HelperEffort) {
        val current = engine.sharedSettings.value?.optJSONObject("defaultModelEffort")?.optJSONObject("value")
        val id = current?.opt("model") as? String ?: return
        edit("defaultModelEffort", JSONObject().put("model", id).put("effort", HelperEngineMapping.token(effort)))
    }

    override fun preparePreview(text: String) {
        previewText = text
        previewLoading = true
        render()
        val ready = opening
        val typedPurpose = HelperEngineMapping.purpose(HelperPurpose.FREE, hasAnswer())
        val pending = attachmentWork
        launch {
            ready?.join()
            pending?.join()
            if (composing().isEmpty() && engine.attachments.value.isNotEmpty()) releaseAskedAttachments()
            val before = engine.preview.value
            engine.draft.value = text
            engine.purpose.value = typedPurpose
            engine.preparePreview().join()
            val after = engine.preview.value
            val mapped = if (after == null || after === before) null
                else HelperEngineMapping.preview(after, sent = false, composing().map(HelperEngineMapping::attachment))
            main.post { preview = mapped; previewLoading = false; render() }
        }
    }

    override fun showSentPreview(turnId: String) {
        preview = HelperEngineMapping.preview(sentPreviews[turnId] ?: engine.preview.value, sent = true,
            turns.firstOrNull { it.id == turnId }?.attachments ?: emptyList())
        render()
    }

    override fun apply(proposalId: String) {
        applying += proposalId
        applyProblems.remove(proposalId)
        render()
        launch {
            val problem = try {
                engine.apply(proposalId); null
            } catch (failure: EngineFailure) {
                HelperEngineMapping.applyProblem(failure.code)
            }
            main.post {
                applying.remove(proposalId)
                if (problem != null) applyProblems[proposalId] = problem
                render()
            }
        }
    }

    override fun undo(operationId: String) = undo(operationId) {}

    private fun undo(operationId: String, done: () -> Unit) {
        launch {
            try {
                runCatching { engine.undo(operationId, engine.reviewUndo(operationId)) }
                main.post { render() }
            } finally {
                done()
            }
        }
    }

    override fun retry(turnId: String) {
        if (working() || attachmentsHold()) return
        val index = turns.indexOfFirst { it.id == turnId }.takeIf { it >= 0 } ?: return
        val held = engine.attachments.value.firstOrNull()?.turnID
        val release = held != null && held == askedAttachmentTurn && held != turnAttachmentSource[turnId]
        turns[index] = turns[index].copy(body = HelperTurnBody.Working(startProgress()))
        attachmentProblem = null
        liveTurn = turnId
        liveAnswer = null
        starting = true
        phaseAtStart = null
        render()
        val question = turns[index].question
        val askedAs = turnPurposes[turnId] ?: "diagnosis"
        val pending = attachmentWork
        begin(turnId, {
            pending?.join()
            if (release) releaseAskedAttachments()
            noteCarried(turnId)
            engine.draft.value = question
            engine.purpose.value = askedAs
        }) { engine.retry() }
    }

    override fun retryLonger(turnId: String) {
        if (working() || shownAttachments().isNotEmpty() || attachmentsAdding > 0) return
        val index = turns.indexOfFirst { it.id == turnId }.takeIf { it >= 0 } ?: return
        turns[index] = turns[index].copy(body = HelperTurnBody.Working(startProgress()))
        liveTurn = turnId
        liveAnswer = null
        starting = true
        phaseAtStart = null
        render()
        val askedAs = turnPurposes[turnId] ?: "diagnosis"
        begin(turnId, { engine.purpose.value = askedAs }) { engine.longerAnswer() }
    }

    override fun openSystemPage(page: HelperSystemPage) {
        val intent = when (page) {
            HelperSystemPage.BATTERY -> Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
            HelperSystemPage.APP_PERMISSIONS, HelperSystemPage.APP_SETTINGS ->
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", app.packageName, null))
        }
        runCatching { app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    override fun saveKey(key: String) {
        val operation = ++keyOperation
        keyWork = HelperKeyWork.CHECKING
        render()
        launch {
            val result = keySaveOutcome { engine.saveKey(key) }
            main.post {
                if (operation == keyOperation) keyWork = HelperEngineMapping.keyWork(result)
                render()
            }
        }
    }

    override fun deleteKey() {
        val operation = ++keyOperation
        keyWork = null
        render()
        launch {
            val deleted = try { engine.deleteKey() } catch (e: CancellationException) { throw e } catch (_: Exception) { false }
            main.post {
                if (operation == keyOperation) keyWork = if (deleted) null else HelperKeyWork.DELETE_FAILED
                render()
            }
        }
    }

    override fun keyPageClosed() {
        if (keyWork == null || keyWork == HelperKeyWork.CHECKING) return
        keyWork = null
        render()
    }

    override fun approveShell(id: String, remember: Boolean) {
        if (engine.approveShell(id, remember)) render()
    }

    override fun declineShell(id: String) {
        if (engine.declineShell(id)) render()
    }

    override fun acceptKeyOffer(offerId: String) {
        val operation = keyOperation
        launch {
            val result = keySaveOutcome { engine.acceptOffer(offerId) }
            main.post {
                keyOfferResult = HelperKeyOfferResult(offerId, HelperEngineMapping.offerOutcome(result))
                val saved = result == HelperKeySaveResult.SAVED_CHECKED || result == HelperKeySaveResult.SAVED_UNCHECKED
                if (saved && operation == keyOperation) keyWork = null
                render()
            }
        }
    }

    override fun declineKeyOffer(offerId: String) {
        launch {
            runCatching { engine.declineOffer(offerId) }
            main.post { render() }
        }
    }

    override fun signInWithChatGPT() {
        if (signInStarting) return
        signInStarting = true
        cancelledSignInHere = false
        signInStartProblem = null
        signOutUnconfirmed = false
        openedSignInURL = null
        staleSignInURL = engine.signInURL.value
        render()
        launch {
            val started = try {
                Result.success(engine.signInWithChatGPT())
            } catch (e: CancellationException) { throw e } catch (e: Exception) { Result.failure(e) }
            main.post {
                signInStarting = false
                started.onSuccess { if (HelperScreenModel.inFront) openSignInPage(it) else openedSignInURL = "" }.onFailure {
                    signInStartProblem = (it as? HelperSignInException)?.let { failure -> HelperEngineMapping.signInProblem(failure.code) }
                        ?: HelperSignInProblem.FAILED
                }
                render()
            }
        }
    }

    override fun cancelSignIn() {
        cancelledSignInHere = true
        launch { engine.cancelSignIn() }
    }

    override fun signOutChatGPT() {
        signInStartProblem = null
        launch {
            val result = try { engine.signOutChatGPT() } catch (e: CancellationException) { throw e } catch (_: Exception) { HelperSignOutResult.UNCONFIRMED }
            main.post { signOutUnconfirmed = result == HelperSignOutResult.UNCONFIRMED; render() }
        }
    }

    private fun openSignInPage(url: String) {
        if (!V4HelperBrowser.open(app, url)) {
            signInStartProblem = HelperSignInProblem.FAILED
            cancelledSignInHere = true
            launch { engine.cancelSignIn() }
            return
        }
        openedSignInURL = url
    }

    private fun followSignInPage() {
        val url = HelperEngineMapping.signInPageToFollow(engine.signIn.value, engine.signInURL.value, openedSignInURL,
            staleSignInURL, signInStarting, HelperScreenModel.inFront) ?: return
        openSignInPage(url)
    }

    private fun noticeKeyOffer(offer: HelperKeyOffer?) {
        if (offer == null) {
            if (noticedOffer != null) { noticedOffer = null; V4HelperNotice.clearKeyOffer(app) }
            return
        }
        if (offer.id == noticedOffer) return
        noticedOffer = offer.id
        if (!HelperScreenModel.inFront) V4HelperNotice.postKeyOffer(app)
    }

    override fun retryPlan() {
        launch {
            runCatching { engine.retryPlan() }
            main.post { render() }
        }
    }
    override fun setUseMacCredentials(on: Boolean) {
        launch {
            runCatching { engine.setUsePeerCredentials(on) }
            main.post { render() }
        }
    }
    override fun setCredentialOrder(route: HelperRoute) = edit("credentialOrder", HelperEngineMapping.routeToken(route))

    override fun setWebSearchEnabled(on: Boolean) {
        launch {
            runCatching { engine.setWebSearchEnabled(on) }
            main.post { render() }
        }
    }
    override fun acknowledgePlanNotice() {
        planNoticeRead = true
        HelperScreenModel.update { it.copy(planNoticePending = false) }
        launch { runCatching { engine.acknowledgePlanNotice() } }
    }

    override fun refreshModels() {
        refreshing = true
        render()
        launch {
            runCatching { engine.refreshModels() }
            main.post { refreshing = false; samples.clear(); render() }
        }
    }

    override fun acceptPrices(id: String) {
        launch {
            runCatching { engine.acceptPrices(id) }
            main.post { samples.clear(); render() }
        }
    }

    override fun setLogRange(range: HelperLogRange) = edit("logWindow", HelperEngineMapping.logToken(range))
    override fun setMonthlyLimit(value: BigDecimal) = edit("monthlyLimit", HelperEngineMapping.nano(value))
    override fun setPerQuestionCap(value: BigDecimal) = edit("perQuestionCap", HelperEngineMapping.nano(value))

    override fun openProvider(page: HelperProviderPage) {
        val address = when (page) {
            HelperProviderPage.USAGE -> "https://platform.openai.com/settings/organization/usage"
            HelperProviderPage.KEYS -> "https://platform.openai.com/settings/organization/api-keys"
            HelperProviderPage.BILLING -> "https://platform.openai.com/settings/organization/billing"
            HelperProviderPage.LIMITS -> "https://platform.openai.com/settings/organization/limits"
            HelperProviderPage.LIMITS_GUIDE -> "https://developers.openai.com/api/docs/guides/spend-limits"
            HelperProviderPage.CHATGPT_USAGE -> "https://chatgpt.com/settings/usage"
        }
        runCatching { app.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(address)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }

    override fun openWebPage(url: String) {
        if (HelperEngineMapping.webHost(url) == null) return
        runCatching {
            app.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url.trim())).addCategory(Intent.CATEGORY_BROWSABLE)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }
    }

    private fun edit(name: String, value: Any) {
        launch {
            runCatching { engine.editSetting(name, value) }
            main.post { render() }
        }
    }

    private fun invocation(origin: HelperOrigin): Triple<String, String, String?> = when (origin) {
        is HelperOrigin.Screen -> Triple("phone.${origin.destination}", "toolbar", null)
        is HelperOrigin.Problem -> Triple("phone.${lastScreen?.destination ?: "app"}", "whyNot", origin.text.take(200))
    }

    private fun chipsFor(origin: HelperOrigin, range: HelperLogRange, peer: Boolean): List<HelperContextChip> {
        val chips = mutableListOf<HelperContextChip>()
        val screen = origin as? HelperOrigin.Screen ?: lastScreen
        if (screen != null && screen.title.isNotEmpty()) {
            chips += HelperContextChip("screen", HelperContextChip.Kind.SCREEN, UiText.format("지금 화면: {0}", screen.title))
        }
        if (origin is HelperOrigin.Problem) chips += HelperContextChip("error", HelperContextChip.Kind.ERROR, UiText.format("오류: {0}", origin.text))
        chips += HelperContextChip("logs", HelperContextChip.Kind.LOGS, HelperWords.logs(HelperDevice.PHONE, range))
        if (peer) chips += HelperContextChip("peer", HelperContextChip.Kind.LOGS, UiText.text("Mac 상태"))
        return chips
    }
}

internal suspend fun keySaveOutcome(save: suspend () -> HelperKeySaveResult): HelperKeySaveResult =
    try { save() }
    catch (e: CancellationException) { currentCoroutineContext().ensureActive(); HelperKeySaveResult.STORE_ERROR }
    catch (_: Exception) { HelperKeySaveResult.STORE_ERROR }

internal class HelperSampleCosts {
    private val costs = HashMap<String, BigDecimal>()
    private val running = HashSet<String>()
    private val failed = HashSet<String>()
    private var round = 0
    private var webSearch: Boolean? = null

    operator fun get(key: String): BigDecimal? = costs[key]

    fun forEffort(suffix: String): Map<String, BigDecimal> = costs.filterKeys { it.endsWith(suffix) }.mapKeys { it.key.removeSuffix(suffix) }

    fun start(key: String): Int? = if (key in costs || key in failed || !running.add(key)) null else round

    fun finish(round: Int, key: String, value: BigDecimal?): Boolean {
        if (round != this.round) return false
        running.remove(key)
        if (value == null) { failed += key; return false }
        costs[key] = value
        return true
    }

    fun clear() {
        round += 1
        costs.clear(); running.clear(); failed.clear()
    }

    fun follow(webSearch: Boolean): Boolean {
        val moved = this.webSearch.let { it != null && it != webSearch }
        this.webSearch = webSearch
        if (moved) clear()
        return moved
    }
}
