package local.androidrelay.companion.product.v4

import local.androidrelay.companion.UiText
import local.androidrelay.companion.product.ProductSize
import local.androidrelay.companion.helper.HelperAttachmentDescriptor
import local.androidrelay.companion.helper.HelperAttachmentFailure
import local.androidrelay.companion.helper.HelperAttachmentKind
import local.androidrelay.companion.helper.HelperAttachmentRedaction
import local.androidrelay.companion.helper.HelperApprovalMode
import local.androidrelay.companion.helper.HelperError
import local.androidrelay.companion.helper.HelperGrantListItem
import local.androidrelay.companion.helper.HelperJudgeExplanation
import local.androidrelay.companion.helper.HelperKeySaveResult
import local.androidrelay.companion.helper.HelperKnowledgeEntry
import local.androidrelay.companion.helper.HelperLocalAuthority
import local.androidrelay.companion.helper.HelperPendingRunAllowance
import local.androidrelay.companion.helper.HelperRunStep
import local.androidrelay.companion.helper.HelperRunStepState
import local.androidrelay.companion.helper.HelperPendingKeyOffer
import local.androidrelay.companion.helper.HelperPendingShellApproval
import local.androidrelay.companion.helper.HelperShellClass
import local.androidrelay.companion.helper.HelperSignInFailure
import local.androidrelay.companion.helper.HelperSignInPhase
import local.androidrelay.companion.helper.HelperWebSearch
import local.androidrelay.companion.helper.HelperWebSource
import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal
import java.math.RoundingMode
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import local.androidrelay.companion.helper.HelperFailure as EngineFailure

private fun JSONObject?.child(key: String): JSONObject? = this?.optJSONObject(key)
private fun JSONObject?.string(key: String): String? = this?.opt(key) as? String
private fun JSONObject?.present(key: String): Boolean = this != null && has(key) && !isNull(key)
private fun JSONObject?.objects(key: String): List<JSONObject> = this?.optJSONArray(key).objects()
private fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }
private fun JSONArray?.strings(): List<String> = if (this == null) emptyList() else (0 until length()).mapNotNull { opt(it) as? String }
private fun JSONObject?.decimal(key: String): BigDecimal? = (this?.opt(key) as? String)?.toBigDecimalOrNull()

internal object HelperEngineMapping {
    const val DEFAULT_MODEL = "gpt-6.1-sol"

    fun dollars(nano: Any?): BigDecimal {
        val text = when (nano) {
            is String -> nano
            is Int, is Long -> nano.toString()
            else -> return BigDecimal.ZERO
        }
        return text.toBigDecimalOrNull()?.movePointLeft(9) ?: BigDecimal.ZERO
    }

    fun nano(dollars: BigDecimal): String = dollars.max(BigDecimal.ZERO).movePointRight(9).setScale(0, RoundingMode.DOWN).toPlainString()

    fun millis(value: Any?): Long? = when (value) {
        is Int -> value.toLong()
        is Long -> value
        is String -> value.toLongOrNull()
        else -> null
    }?.takeIf { it > 0 }

    fun day(text: String?): Long? = text?.let { runCatching { SimpleDateFormat("yyyy-MM-dd", Locale.US).parse(it)?.time }.getOrNull() }

    fun effort(name: String?): HelperEffort? = HelperEffort.values().firstOrNull { token(it) == name }
    fun token(effort: HelperEffort): String = effort.name.lowercase(Locale.ROOT)

    fun failure(error: HelperError, settings: HelperSettingsState, retryAtMillis: Long?, spentBefore: BigDecimal? = null): HelperFailure = when (error) {
        HelperError.OFFLINE -> HelperFailure.Offline
        HelperError.UNAUTHORIZED -> HelperFailure.KeyRejected
        HelperError.KEY_UNAVAILABLE -> HelperFailure.KeyUnreadable
        HelperError.FORBIDDEN -> HelperFailure.Forbidden
        HelperError.CREDIT_EXHAUSTED -> HelperFailure.CreditExhausted
        HelperError.PROVIDER_LIMIT -> HelperFailure.ProviderLimit
        HelperError.RATE_LIMITED, HelperError.RETRY_LATER -> HelperFailure.RateLimited(retryAtMillis)
        HelperError.SERVER_UNAVAILABLE -> HelperFailure.ProviderError
        HelperError.REDIRECTED -> HelperFailure.Redirected
        HelperError.REQUEST_INVALID -> HelperFailure.RequestInvalid
        HelperError.TOO_LARGE, HelperError.INPUT_LIMIT -> HelperFailure.InputTooLarge
        HelperError.RESPONSE_TOO_LARGE -> HelperFailure.AnswerTooLarge
        HelperError.PRICE_UNKNOWN -> HelperFailure.PriceUnknown
        HelperError.MODEL_UNAVAILABLE -> HelperFailure.ModelUnavailable
        HelperError.UNSUPPORTED_EFFORT -> HelperFailure.UnsupportedEffort
        HelperError.DEADLINE -> HelperFailure.Deadline
        HelperError.BUSY -> HelperFailure.Busy
        HelperError.STORE_ERROR, HelperError.CORRUPT_STORE -> HelperFailure.StoreProblem
        HelperError.CANCELLED -> HelperFailure.Stopped
        HelperError.QUESTION_LIMIT -> spentBefore?.let { HelperFailure.PerQuestionCapReached(settings.perQuestionCap, (settings.perQuestionCap - it).max(BigDecimal.ZERO)) }
            ?: HelperFailure.PerQuestionCap(settings.perQuestionCap)
        HelperError.MONTHLY_LIMIT -> HelperFailure.MonthRemaining(settings.monthLeft)
        HelperError.INVALID, HelperError.PROTOCOL_MISMATCH -> HelperFailure.InvalidAnswer
        HelperError.PROVIDER_DATA_UNREADABLE -> HelperFailure.ReplyUnreadable
        HelperError.UNSUPPORTED -> HelperFailure.Other(UiText.text("Mac과 폰의 앱 버전이 달라 답하지 못했어요. 두 앱을 업데이트해 주세요."))
        HelperError.UNEXPECTED_LOCAL_FAILURE -> HelperFailure.AppProblem
        else -> routeFailure(error.wireCode) ?: HelperFailure.Other(UiText.text("답변을 마치지 못했어요"))
    }

    fun interruption(error: HelperError, detail: JSONObject?): HelperInterruption? = when {
        error == HelperError.INCOMPLETE -> HelperInterruption.CutOff
        error != HelperError.REFUSED -> null
        detail.string("reason") == HelperWebSearch.REJECTION_REASON -> HelperInterruption.WebSearchRejected
        else -> HelperInterruption.Refused
    }

    fun routeFailure(code: String): HelperFailure? = when (code) {
        "credentialRequired", "noKey" -> HelperFailure.CredentialRequired
        "planUsageLimit" -> HelperFailure.PlanUsageLimit
        "planNotEligible" -> HelperFailure.PlanNotEligible
        "planSignInRequired" -> HelperFailure.PlanSignInRequired
        "planScopeMissing" -> HelperFailure.PlanScopeMissing
        "planAuthorizationInvalid" -> HelperFailure.PlanAuthorizationInvalid
        "peerRouteUnavailable" -> HelperFailure.MacRouteUnavailable
        "peerRouteLost" -> HelperFailure.MacRouteLost
        else -> null
    }

    fun route(token: String?): HelperRoute? = when (token) {
        "chatgptPlan", "plan" -> HelperRoute.CHATGPT_PLAN
        "apiKey" -> HelperRoute.API_KEY
        else -> null
    }

    fun routeToken(route: HelperRoute): String = if (route == HelperRoute.CHATGPT_PLAN) "plan" else "apiKey"

    fun nextRoute(token: String?): HelperNextRoute? = when (token) {
        "peer" -> HelperNextRoute.MAC
        else -> when (route(token)) {
            HelperRoute.CHATGPT_PLAN -> HelperNextRoute.CHATGPT_PLAN
            HelperRoute.API_KEY -> HelperNextRoute.API_KEY
            null -> null
        }
    }

    fun planSign(token: String?): HelperPlanState.Sign = when (token) {
        "signedIn" -> HelperPlanState.Sign.SIGNED_IN
        "signInRequired" -> HelperPlanState.Sign.SIGN_IN_REQUIRED
        "scopeMissing" -> HelperPlanState.Sign.SCOPE_MISSING
        else -> HelperPlanState.Sign.SIGNED_OUT
    }

    fun keyStatus(apiKey: JSONObject?, fallback: HelperKeyStatus): HelperKeyStatus {
        val key = apiKey ?: return fallback
        return when (key.string("state")) {
            "available" -> HelperKeyStatus.Saved(key.string("suffix") ?: "", millis(key.opt("checkedAtUtcMs")), key.optBoolean("fromMac"))
            "rejected" -> HelperKeyStatus.Rejected
            "unreadable" -> HelperKeyStatus.Unreadable
            "missing" -> HelperKeyStatus.None
            else -> fallback
        }
    }

    fun signInProblem(failure: HelperSignInFailure): HelperSignInProblem = when (failure) {
        HelperSignInFailure.CANCELLED -> HelperSignInProblem.CANCELLED
        HelperSignInFailure.DENIED -> HelperSignInProblem.DENIED
        HelperSignInFailure.TIMED_OUT -> HelperSignInProblem.TIMED_OUT
        HelperSignInFailure.OFFLINE -> HelperSignInProblem.OFFLINE
        HelperSignInFailure.STATE_MISMATCH, HelperSignInFailure.INVALID_GRANT, HelperSignInFailure.INVALID_CLIENT,
        HelperSignInFailure.ID_TOKEN_INVALID, HelperSignInFailure.SERVER_UNAVAILABLE, HelperSignInFailure.STORE_ERROR -> HelperSignInProblem.FAILED
    }

    fun withSignIn(plan: HelperPlanState, phase: HelperSignInPhase, startProblem: HelperSignInProblem?, cancelledHere: Boolean,
                   signOutUnconfirmed: Boolean): HelperPlanState = when (phase) {
        is HelperSignInPhase.Waiting, HelperSignInPhase.Finishing -> plan.copy(sign = HelperPlanState.Sign.SIGNING_IN, problem = null)
        is HelperSignInPhase.Failed -> plan.copy(problem = startProblem
            ?: signInProblem(phase.code).takeUnless { it == HelperSignInProblem.CANCELLED && cancelledHere })
        HelperSignInPhase.Idle -> plan.copy(problem = startProblem)
    }.copy(signOutUnconfirmed = signOutUnconfirmed)

    fun signInPageToFollow(phase: HelperSignInPhase, url: String?, opened: String?, stale: String?, starting: Boolean,
                           inFront: Boolean): String? =
        url.takeIf { phase is HelperSignInPhase.Waiting && opened != null && it != null && it != opened && it != stale && !starting && inFront }

    fun keyWork(result: HelperKeySaveResult): HelperKeyWork? = when (result) {
        HelperKeySaveResult.SAVED_CHECKED, HelperKeySaveResult.SAVED_UNCHECKED -> null
        HelperKeySaveResult.REJECTED -> HelperKeyWork.REJECTED
        HelperKeySaveResult.STORE_ERROR, HelperKeySaveResult.REFUSED -> HelperKeyWork.SAVE_FAILED
    }

    fun offerOutcome(result: HelperKeySaveResult): HelperOfferOutcome = when (result) {
        HelperKeySaveResult.SAVED_CHECKED, HelperKeySaveResult.SAVED_UNCHECKED -> HelperOfferOutcome.SAVED
        HelperKeySaveResult.REJECTED -> HelperOfferOutcome.REJECTED
        HelperKeySaveResult.STORE_ERROR -> HelperOfferOutcome.FAILED
        HelperKeySaveResult.REFUSED -> HelperOfferOutcome.GONE
    }

    fun keyOffer(offer: HelperPendingKeyOffer?): HelperKeyOffer? = offer?.let { HelperKeyOffer(it.id, it.senderName, it.suffix) }

    fun shellApproval(value: HelperPendingShellApproval?): HelperShellApproval? = value?.let {
        HelperShellApproval(
            id = it.id,
            command = it.command,
            executionCommand = it.executionCommand,
            kind = when (it.classification) {
                HelperShellClass.READ -> HelperShellKind.READ
                HelperShellClass.CONNECTIVITY -> HelperShellKind.CONNECTIVITY
                HelperShellClass.MUTATION -> HelperShellKind.MUTATION
                HelperShellClass.UNVERIFIED -> HelperShellKind.UNVERIFIED
            },
            reason = it.maskedReason,
            expected = it.maskedExpected,
            connectionTarget = it.connectionTarget,
            timeoutSeconds = (it.timeoutMs + 999) / 1_000,
            grantEligible = it.grantEligible,
            expiresAtMillis = Long.MAX_VALUE,
            judge = it.explanation?.let(::judgeNote),
            decision = judgeDecision(it.judgeDecision),
            judgeName = judgeName(it.judgeModel, it.judgeEffort),
        )
    }

    fun withCredentials(settings: HelperSettingsState, credentials: JSONObject?, summary: JSONObject?): HelperSettingsState {
        val count = summary?.opt("planQuestionsThisMonth")
        val planQuestions = (count as? Number)?.toInt() ?: (count as? String)?.toIntOrNull() ?: 0
        if (credentials == null) {
            return settings.copy(planQuestions = planQuestions, nextRoute = if (settings.keySaved) HelperNextRoute.API_KEY else null)
        }
        val plan = credentials.child("plan")
        val peer = credentials.child("peer")
        return settings.copy(
            planQuestions = planQuestions,
            credentialOrder = route(credentials.string("order")) ?: HelperRoute.CHATGPT_PLAN,
            plan = settings.plan.copy(sign = planSign(plan.string("state")), email = plan.string("email"),
                paused = plan?.optBoolean("paused") == true, notEligible = plan?.optBoolean("notEligible") == true),
            nextRoute = nextRoute(credentials.string("next")),
            macRoute = HelperMacRoute(enabled = peer?.optBoolean("enabled") == true, connected = peer?.optBoolean("connected") == true,
                accepts = peer?.optBoolean("accepts") == true, macHasKey = peer?.optBoolean("apiKey") == true,
                macHasPlan = peer?.optBoolean("plan") == true),
        )
    }

    fun block(code: String?, settings: HelperSettingsState): HelperBlock? = when (code) {
        "credentialRequired", "noKey" -> HelperBlock.CredentialRequired
        "keyUnavailable" -> HelperBlock.KeyUnreadable
        "monthlyLimit" -> HelperBlock.MonthlyLimit(settings.monthlyLimit, settings.monthResetsAtMillis ?: System.currentTimeMillis())
        "planUsageLimit" -> HelperBlock.PlanUsageLimit
        "planSignInRequired", "planAuthorizationInvalid" -> HelperBlock.PlanSignInRequired
        "planScopeMissing" -> HelperBlock.PlanScopeMissing
        "planNotEligible" -> HelperBlock.PlanNotEligible
        "peerRouteUnavailable" -> HelperBlock.MacAway
        else -> null
    }

    class AnswerRoute(val route: HelperRoute, val viaMac: Boolean, val fallback: HelperFallback?)

    fun answerRoute(meta: JSONObject?): AnswerRoute {
        val used = route(meta.string("route")) ?: HelperRoute.API_KEY
        val from = nextRoute(meta.string("fellBackFrom"))
        val fallback = if (from != null && from != nextRoute(routeToken(used))) HelperFallback(from, used, meta.string("fellBackReason") ?: "") else null
        return AnswerRoute(used, meta?.optBoolean("viaPeer") == true, fallback)
    }

    class AnswerEffort(val sent: HelperEffort?, val fallback: HelperEffortFallback?)

    fun answerEffort(meta: JSONObject?, chosen: HelperEffort, catalog: JSONObject?): AnswerEffort {
        if (meta == null) return AnswerEffort(chosen, null)
        val sent = effort(meta.string("sentEffort"))
        val rejected = if (meta.present("effortRejected")) meta.optBoolean("effortRejected")
            else efforts(catalog.objects("models").firstOrNull { it.string("id") == meta.string("model") }).isNotEmpty()
        val moved = sent != chosen && (sent != null || rejected)
        return AnswerEffort(sent, if (moved) HelperEffortFallback(chosen, sent) else null)
    }

    fun askedBy(event: JSONObject): String? = event.string("askedBy") ?: event.string("issuer")

    fun applyProblem(error: HelperError): HelperApplyProblem = when (error) {
        HelperError.CONFLICT -> HelperApplyProblem.CONFLICT
        HelperError.UNAVAILABLE, HelperError.OFFLINE -> HelperApplyProblem.UNAVAILABLE
        HelperError.WRONG_PEER -> HelperApplyProblem.WRONG_PEER
        HelperError.UNSUPPORTED, HelperError.PROTOCOL_MISMATCH -> HelperApplyProblem.UNSUPPORTED
        HelperError.COOLDOWN -> HelperApplyProblem.COOLDOWN
        HelperError.USER_UNDONE -> HelperApplyProblem.USER_UNDONE
        HelperError.AUTO_SLOTS_EXHAUSTED -> HelperApplyProblem.AUTO_SLOTS_EXHAUSTED
        HelperError.NOT_FOUND -> HelperApplyProblem.NOT_FOUND
        HelperError.PENDING_EXTERNAL -> HelperApplyProblem.UNKNOWN
        else -> HelperApplyProblem.FAILED
    }

    fun canRetry(problem: HelperApplyProblem): Boolean = when (problem) {
        HelperApplyProblem.CONFLICT, HelperApplyProblem.UNAVAILABLE, HelperApplyProblem.NOT_NOW, HelperApplyProblem.FAILED, HelperApplyProblem.UNKNOWN,
        HelperApplyProblem.AUTO_SLOTS_EXHAUSTED -> true
        HelperApplyProblem.WRONG_PEER, HelperApplyProblem.UNSUPPORTED, HelperApplyProblem.COOLDOWN, HelperApplyProblem.USER_UNDONE,
        HelperApplyProblem.NOT_FOUND -> false
    }

    class SentContext(request: JSONObject?, readResults: List<JSONObject> = emptyList()) {
        var context: JSONObject? = null
            private set
        var question: String = ""
            private set
        val events = LinkedHashMap<String, JSONObject>()

        init {
            val input = request?.optJSONArray("input") ?: request?.optJSONArray("items")
            val user = input.objects().lastOrNull { it.optString("role") == "user" }
            val parts = user?.optJSONArray("content")
            (parts?.optJSONObject(0)?.opt("text") as? String)?.let { text -> context = runCatching { JSONObject(text) }.getOrNull() }
            if (parts != null && parts.length() > 1) question = parts.optJSONObject(parts.length() - 1)?.opt("text") as? String ?: ""
            for (event in context.objects("events") + context.child("peer").objects("events")) {
                event.string("id")?.let { events[it] = event }
            }
            for (result in readResults) collect(result.opt("result"))
        }

        val peerAvailable: Boolean get() = context.child("peer")?.optBoolean("available") == true

        val logsSent: Boolean get() = listOf("events", "aggregate", "coverage").any { context.present(it) }

        val peerUnreachable: Boolean get() = context.child("peer")?.let { it.optBoolean("available") != true } == true &&
            context.child("state")?.opt("paired") != false

        private fun collect(value: Any?) {
            when (value) {
                is JSONArray -> for (index in 0 until value.length()) {
                    val item = value.opt(index)
                    val id = (item as? JSONObject).string("id")
                    if (id != null && (item as JSONObject).present("code")) events[id] = item else collect(item)
                }
                is JSONObject -> value.keys().forEach { collect(value.opt(it)) }
            }
        }
    }

    fun evidenceLine(event: JSONObject, id: String): HelperEvidenceLine {
        val time = millis(event.opt("firstUtcMs"))?.let { SimpleDateFormat("HH:mm:ss", Locale.US).format(Date(it)) } ?: UiText.text("시각 모름")
        var text = event.string("meaning") ?: UiText.format("코드 {0}", event.opt("code")?.takeIf { it != JSONObject.NULL }?.toString() ?: "")
        val count = event.optInt("count", 0)
        if (count > 1) text += " " + UiText.format("({0}번)", count)
        return HelperEvidenceLine(id, time, HelperMaskedText.parse(text))
    }

    data class SentAttachment(val kind: HelperAttachmentItem.Kind, val name: String?)

    const val TEXT_ATTACHMENT_PREFIX = "Doppel attachment: "

    fun sentAttachments(message: JSONObject): List<SentAttachment> {
        val parts = message.optJSONArray("content") ?: return emptyList()
        return (0 until parts.length()).mapNotNull { index ->
            val part = parts.optJSONObject(index) ?: return@mapNotNull null
            when (part.string("type")) {
                "input_image" -> SentAttachment(HelperAttachmentItem.Kind.IMAGE, part.string("filename"))
                "input_file" -> SentAttachment(HelperAttachmentItem.Kind.FILE, part.string("filename"))
                "input_text" -> part.string("text")?.takeIf { index < parts.length() - 1 && it.startsWith(TEXT_ATTACHMENT_PREFIX) }
                    ?.let { SentAttachment(HelperAttachmentItem.Kind.TEXT, it.removePrefix(TEXT_ATTACHMENT_PREFIX).substringBefore('\n')) }
                else -> null
            }
        }
    }

    const val IMAGE_TOKENS = 3_000
    fun fileTokens(bytes: Int): Int = minOf(bytes / 4, 131_072)

    fun preview(value: JSONObject?, sent: Boolean, attachments: List<HelperAttachmentItem> = emptyList()): HelperPreview? {
        if (value == null) return null
        val request = value.optJSONObject("request") ?: return null
        val frozen = SentContext(request)
        val users = (request.optJSONArray("input") ?: request.optJSONArray("items")).objects().filter { it.optString("role") == "user" }
        val current = users.lastOrNull()?.let(::sentAttachments) ?: emptyList()
        val earlier = users.dropLast(1).flatMap(::sentAttachments)
        val context = frozen.context ?: JSONObject()
        val order = listOf("invocation", "header", "state", "settings", "recentActions", "recentChanges", "events", "aggregate",
            "coverage", "guard", "peer")
        val keys = order.filter { context.present(it) } + context.keys().asSequence().filter { it !in order }.sorted().toList()
        val sections = mutableListOf<HelperPreviewSection>()
        for (key in keys) {
            val part = context.opt(key)
            val title = HelperEngineWords.previewSection(key)
            when (key) {
                "events" -> sections += HelperPreviewSection(key, title, HelperPreviewSection.Body.Lines(
                    (part as? JSONArray).objects().mapIndexed { index, event -> evidenceLine(event, event.string("id") ?: "e$index") }))
                "peer" -> {
                    val rest = (part as? JSONObject)?.let { JSONObject(it.toString()).apply { remove("events") } } ?: part
                    sections += HelperPreviewSection(key, title, HelperPreviewSection.Body.Values(values(rest, "")))
                    val lines = (part as? JSONObject).objects("events").mapIndexed { index, event -> evidenceLine(event, event.string("id") ?: "p$index") }
                    if (lines.isNotEmpty()) {
                        sections += HelperPreviewSection("peerEvents", HelperEngineWords.previewSection("peerEvents"), HelperPreviewSection.Body.Lines(lines))
                    }
                }
                else -> sections += HelperPreviewSection(key, title, HelperPreviewSection.Body.Values(values(part, "")))
            }
        }
        if (attachments.isNotEmpty()) {
            sections += HelperPreviewSection("attachments", HelperEngineWords.previewSection("attachments"),
                HelperPreviewSection.Body.Attachments(attachments))
        } else if (current.isNotEmpty()) {
            sections += HelperPreviewSection("attachments", HelperEngineWords.previewSection("attachments"),
                HelperPreviewSection.Body.Text(HelperMaskedText.plain(current.joinToString(", ") { HelperEngineWords.sentAttachmentName(it) })))
        }
        if (frozen.question.isNotEmpty()) {
            sections += HelperPreviewSection("question", HelperEngineWords.previewSection("question"),
                HelperPreviewSection.Body.Text(HelperMaskedText.parse(frozen.question)))
        }
        val turns = value.optInt("retainedTurns", (users.size - 1).coerceAtLeast(0))
        if (turns > 0) {
            var text = UiText.format("앞선 대화 {0}개를 함께 보내요", turns)
            HelperEngineWords.earlierAttachments(earlier.count { it.kind == HelperAttachmentItem.Kind.IMAGE },
                earlier.count { it.kind != HelperAttachmentItem.Kind.IMAGE })?.let { text += "\n" + it }
            sections += HelperPreviewSection("turns", HelperEngineWords.previewSection("turns"),
                HelperPreviewSection.Body.Text(HelperMaskedText.plain(text)))
        }
        val counts = value.child("maskedCounts")
        val masked = counts?.keys()?.asSequence()?.sorted()?.mapNotNull { key ->
            counts.optInt(key, 0).takeIf { it > 0 }?.let { HelperMaskedCount(HelperEngineWords.maskKind(key), it) }
        }?.toList() ?: emptyList()
        val bytes = request.toString().toByteArray(Charsets.UTF_8).size
        val images = (current + earlier).count { it.kind == HelperAttachmentItem.Kind.IMAGE } * IMAGE_TOKENS
        val files = attachments.filter { it.kind == HelperAttachmentItem.Kind.FILE }.sumOf { fileTokens(it.preparedBytes) }
        return HelperPreview((bytes + 1) / 2 + images + files, dollars(value.opt("maximumNanoUSD")), masked, sections, sent)
    }

    fun attachment(value: HelperAttachmentDescriptor): HelperAttachmentItem = HelperAttachmentItem(
        id = value.id,
        name = value.name,
        kind = when (value.kind) {
            HelperAttachmentKind.IMAGE -> HelperAttachmentItem.Kind.IMAGE
            HelperAttachmentKind.TEXT -> HelperAttachmentItem.Kind.TEXT
            HelperAttachmentKind.FILE -> HelperAttachmentItem.Kind.FILE
        },
        sourceBytes = value.sourceBytes,
        preparedBytes = value.preparedBytes,
        pixelWidth = value.pixelWidth,
        pixelHeight = value.pixelHeight,
        thumbnail = value.preview.imageBytes,
        excerpt = value.preview.text,
        masking = when (value.redaction) {
            HelperAttachmentRedaction.APPLIED_TO_TEXT -> HelperAttachmentItem.Masking.MASKED
            HelperAttachmentRedaction.UNAVAILABLE_FOR_IMAGE -> HelperAttachmentItem.Masking.IMAGE_AS_IS
            HelperAttachmentRedaction.UNAVAILABLE_FOR_BINARY_FILE -> HelperAttachmentItem.Masking.FILE_AS_IS
        },
        blocked = value.availability.takeIf { !it.ready }?.let {
            HelperAttachmentItem.Blocked(it.code ?: "attachment_unavailable", UiText.text(it.reason ?: "지금은 사진이나 파일을 넣을 수 없어요"))
        },
    )

    fun attachmentProblem(error: Throwable, name: String?): HelperAttachmentProblem = when {
        error is HelperAttachmentFailure -> HelperAttachmentProblem(name, error.code, UiText.text(error.reason))
        error is EngineFailure && error.code == HelperError.UNAVAILABLE ->
            HelperAttachmentProblem(name, error.code.wireCode, UiText.text("지금은 사진이나 파일을 넣을 수 없어요"))
        else -> HelperAttachmentFailure.STORE.let { HelperAttachmentProblem(name, it.code, UiText.text(it.reason)) }
    }

    fun values(value: Any?, path: String): List<HelperPreviewValue> = when (value) {
        is JSONObject -> value.keys().asSequence().sorted().toList().flatMap { key -> values(value.opt(key), if (path.isEmpty()) key else "$path.$key") }
        is JSONArray -> {
            val items = (0 until value.length()).map { value.opt(it) }
            if (items.all { it !is JSONObject && it !is JSONArray }) {
                listOf(HelperPreviewValue(path, path, HelperMaskedText.parse(items.joinToString(", ") { scalar(it) })))
            } else {
                items.flatMapIndexed { index, item -> values(item, "$path[${index + 1}]") }
            }
        }
        else -> listOf(HelperPreviewValue(path, path.ifEmpty { UiText.text("값") }, HelperMaskedText.parse(scalar(value))))
    }

    fun scalar(value: Any?): String = when (value) {
        null, JSONObject.NULL -> UiText.text("없음")
        is String -> value
        else -> value.toString()
    }

    fun verdict(token: String?): HelperVerdict = when (token) {
        "found" -> HelperVerdict.FOUND
        "likely" -> HelperVerdict.LIKELY
        "not_a_problem" -> HelperVerdict.NOT_A_PROBLEM
        else -> HelperVerdict.UNCLEAR
    }

    fun likelihood(token: String?): HelperLikelihood = when (token) {
        "high" -> HelperLikelihood.HIGH
        "low" -> HelperLikelihood.LOW
        else -> HelperLikelihood.MEDIUM
    }

    fun systemPage(token: String?): HelperSystemPage? = when (token) {
        "battery" -> HelperSystemPage.BATTERY
        "appPermissions" -> HelperSystemPage.APP_PERMISSIONS
        "appSettings" -> HelperSystemPage.APP_SETTINGS
        else -> null
    }

    private fun shellPreparationIssue(receipt: JSONObject?): String? {
        if (receipt.string("errorCode") != "runnerUnavailable") return null
        return when (receipt.string("state")) {
            "expired" -> UiText.text("폰 셸 준비가 늦어 명령을 실행하지 못했어요.")
            "cancelledBeforeStart" -> UiText.text("폰 셸을 준비하지 못해 명령을 실행하지 못했어요.")
            else -> null
        }
    }

    fun answerSummary(answer: JSONObject): String? {
        val run = answer.optJSONObject("run_summary") ?: return answer.opt("summary") as? String
        fun count(bucket: String) = run.optJSONArray(bucket)?.length() ?: 0
        val summary = answer.opt("summary") as? String
        if (run.optString("endReason") == "completed" && count("failed") + count("notVerified") + count("notDone") == 0) return summary
        val issue = run.objects("notDone").firstNotNullOfOrNull(::shellPreparationIssue)
        if (run.optString("endReason") == "askUser") return if (issue == null) summary else listOfNotNull(issue, summary).joinToString("\n\n")
        val counts = UiText.format("실행을 마쳤어요. 완료 {0}건, 실패 {1}건, 확인하지 못한 일 {2}건, 시작하지 못한 일 {3}건이에요.",
            count("done"), count("failed"), count("notVerified"), count("notDone"))
        val report = if (issue == null) counts else "$counts\n$issue"
        return if (run.optString("endReason") == "completed" && !summary.isNullOrEmpty()) "$report\n\n$summary" else report
    }

    fun partialSummary(text: String): String {
        if (text == HelperWebSearch.REJECTION_MESSAGE) return UiText.text(text)
        runCatching { JSONObject(text) }.getOrNull()?.let { whole -> (whole.opt("summary") as? String)?.let { return it } }
        if (!text.startsWith("{")) return text
        val start = Regex("\"summary\"\\s*:\\s*\"").find(text) ?: return ""
        val from = start.range.last + 1
        var end = from
        while (end < text.length && text[end] != '"') {
            val next = end + if (text[end] != '\\') 1 else if (text.getOrNull(end + 1) == 'u') 6 else 2
            if (next > text.length) break
            end = next
        }
        return runCatching { JSONObject("{\"summary\":\"${text.substring(from, end)}\"}").getString("summary") }.getOrDefault("").trimEnd { it.isHighSurrogate() }
    }

    fun knownCases(entries: List<HelperKnowledgeEntry>): List<HelperKnownCase> =
        entries.distinctBy { it.id }.mapNotNull { entry ->
            if (HelperWords.caseTitle(entry.id) == null) return@mapNotNull null
            fun lines(key: String): List<String> = when (val value = entry.content.opt(key)) {
                is String -> listOf(value)
                is JSONArray -> value.strings()
                else -> emptyList()
            }.map { it.trim() }.filter { it.isNotEmpty() }
            val parts = listOf(HelperKnownCase.Part.SYMPTOMS to "symptoms", HelperKnownCase.Part.CAUSE to "cause",
                HelperKnownCase.Part.FIXES to "fixes", HelperKnownCase.Part.HISTORY to "history")
            HelperKnownCase(entry.id, parts.map { (part, key) -> HelperKnownCase.Section(part, lines(key)) }
                .filter { it.lines.isNotEmpty() })
        }

    fun webLinks(sources: List<HelperWebSource>): List<HelperWebLink> = sources.mapNotNull { source ->
        val url = source.url.trim()
        val host = webHost(url) ?: return@mapNotNull null
        HelperWebLink(url, source.title.trim().ifEmpty { host }, host)
    }.distinctBy { it.url }

    private val webAddress = Regex("^https?://(?:[^/?#\\s]*@)?(\\[[^\\]/?#\\s]+\\]|[^/?#:@\\s]+)", RegexOption.IGNORE_CASE)

    fun webHost(url: String): String? = webAddress.find(url.trim())?.groupValues?.get(1)?.lowercase(Locale.ROOT)
        ?.removePrefix("www.")?.takeIf { it.isNotEmpty() }

    fun modelName(id: String): String {
        val parts = id.split("-")
        if (parts.firstOrNull()?.lowercase(Locale.ROOT) != "gpt" || parts.size < 2) return id
        val rest = parts.drop(2).map { part -> part.replaceFirstChar { it.uppercaseChar() } }
        return (listOf("GPT-" + parts[1]) + rest).joinToString(" ")
    }

    fun shortModelName(id: String): String = modelName(id).removePrefix("GPT-")

    fun estimateOutput(effort: HelperEffort): Long = when (effort) {
        HelperEffort.LOW -> 3_500
        HelperEffort.MEDIUM -> 7_000
        HelperEffort.HIGH -> 14_000
        HelperEffort.XHIGH -> 21_000
        HelperEffort.MAX -> 28_000
    }

    fun models(catalog: JSONObject?, costs: Map<String, BigDecimal>): List<HelperModelOption> {
        val featured = catalog?.optJSONArray("featured").strings().toSet()
        return catalog.objects("models").mapIndexedNotNull { index, model ->
            val id = model.string("id") ?: return@mapIndexedNotNull null
            if (!model.optBoolean("available")) return@mapIndexedNotNull null
            val routes = model.optJSONArray("routes")?.let { it.strings().toSet() } ?: setOf("apiKey")
            val onPlan = "chatgptPlan" in routes
            val onKey = "apiKey" in routes
            val price = model.child("price")
            val previous = !onPlan && featured.isNotEmpty() && id !in featured
            index to HelperModelOption(id = id, name = model.string("displayName") ?: modelName(id), shortName = shortModelName(id),
                costPerQuestion = if (onKey) costs[id] else null,
                previous = previous,
                inputPerMillion = price.decimal("input"), outputPerMillion = price.decimal("output"),
                badge = if (id == DEFAULT_MODEL && !previous) HelperModelOption.Badge.RECOMMENDED else null,
                shutdownAtMillis = day(model.string("shutdownDate")), successorName = null,
                planOnly = onPlan && !onKey, onPlan = onPlan)
        }.sortedWith(compareBy<Pair<Int, HelperModelOption>> { it.second.previous }.thenBy { it.second.id != DEFAULT_MODEL }
            .thenBy { !it.second.onPlan }.thenBy { it.first })
            .map { it.second }
    }

    fun purpose(purpose: HelperPurpose, answered: Boolean): String = when (purpose) {
        HelperPurpose.WHY_NOT -> "diagnosis"
        HelperPurpose.TIDY_LOGS -> "digest"
        HelperPurpose.CHECK_SETTINGS -> "settings"
        HelperPurpose.FREE -> if (answered) "followup" else "diagnosis"
    }

    fun efforts(model: JSONObject?): List<HelperEffort> {
        val listed = model?.optJSONArray("efforts").strings().toSet()
        return HelperEffort.values().filter { token(it) in listed }
    }

    private fun catalogAccount(route: HelperRoute) = if (route == HelperRoute.CHATGPT_PLAN) "chatgptPlan" else "apiKey"

    fun unoffered(catalog: JSONObject?): Map<HelperRoute, List<HelperUnofferedModel>> = HelperRoute.values().associateWith { route ->
        catalog?.optJSONObject("notOffered").objects(catalogAccount(route)).mapNotNull { row ->
            val id = row.string("id") ?: return@mapNotNull null
            val reason = when (row.string("reason")) {
                "notOpenForKey" -> HelperUnofferedModel.Reason.NOT_OPEN_FOR_KEY
                "priceUnknown" -> HelperUnofferedModel.Reason.PRICE_UNKNOWN
                "docsUnreadable" -> HelperUnofferedModel.Reason.DOCS_UNREADABLE
                else -> return@mapNotNull null
            }
            val limits = row.optJSONArray("unknownLimits").strings().mapNotNull {
                when (it) {
                    "context" -> HelperUnofferedModel.Limit.CONTEXT
                    "maxInput" -> HelperUnofferedModel.Limit.MAX_INPUT
                    "maxOutput" -> HelperUnofferedModel.Limit.MAX_OUTPUT
                    else -> null
                }
            }
            HelperUnofferedModel(id, modelName(id), reason, limits)
        }
    }

    fun effortSource(catalog: JSONObject?, account: HelperRoute?, id: String?): HelperEffortSource {
        if (account == null || id == null) return HelperEffortSource.PAGE
        return when (catalog?.optJSONObject("metadata")?.optJSONObject(catalogAccount(account))?.optJSONObject(id).string("effortSource")) {
            "guide" -> HelperEffortSource.GUIDE
            "none" -> HelperEffortSource.NONE
            else -> HelperEffortSource.PAGE
        }
    }

    fun priceChanges(catalog: JSONObject?): List<HelperPriceChange> {
        val bases = catalog.objects("pendingBases").mapNotNull { row -> row.string("id")?.let { it to row } }.toMap()
        return catalog.objects("pending").mapNotNull { new ->
            val id = new.string("id") ?: return@mapNotNull null
            val old = bases[id] ?: return@mapNotNull null
            val lines = listOf(HelperPriceChange.Kind.INPUT to "input", HelperPriceChange.Kind.CACHED_INPUT to "cached",
                HelperPriceChange.Kind.OUTPUT to "output").mapNotNull { (kind, key) ->
                val before = old.child("price").decimal(key) ?: return@mapNotNull null
                val after = new.child("price").decimal(key) ?: return@mapNotNull null
                if (before.compareTo(after) == 0) null else HelperPriceChange.Line(kind, before, after)
            }
            HelperPriceChange(id, modelName(id), lines)
        }
    }

    fun logRange(token: String?): HelperLogRange = when (token) {
        "2h" -> HelperLogRange.TWO_HOURS
        "today" -> HelperLogRange.TODAY
        else -> HelperLogRange.THIRTY_MINUTES
    }

    fun logToken(range: HelperLogRange): String = when (range) {
        HelperLogRange.THIRTY_MINUTES -> "30m"
        HelperLogRange.TWO_HOURS -> "2h"
        HelperLogRange.TODAY -> "today"
    }

    fun budgetMode(token: String?): HelperBudgetMode? = when (token) {
        "shared" -> HelperBudgetMode.SHARED
        "offline" -> HelperBudgetMode.OFFLINE
        "peerOutdated" -> HelperBudgetMode.PEER_OUTDATED
        else -> null
    }

    fun settings(shared: JSONObject?, summary: JSONObject?, entries: List<JSONObject>, reopensAtMillis: Long?, catalog: JSONObject?,
                 key: HelperKeyStatus, refreshing: Boolean, localInstallation: String, fallbackMode: HelperBudgetMode): HelperSettingsState {
        val month = summary.string("month")
        val stale = catalog?.optJSONArray("staleModels").strings().toSet()
        val asked = HashSet<String>()
        val askedHere = HashSet<String>()
        for (row in entries) {
            val event = row.child("event") ?: continue
            if (!event.present("reservedNanoUSD") || event.string("month") != month) continue
            val question = event.string("questionID") ?: continue
            asked += question
            if (askedBy(event) == localInstallation) askedHere += question
        }
        return HelperSettingsState(
            key = key,
            applyMode = if (shared.child("applyMode").string("value") == "auto") HelperApplyChoice.AUTO_APPLY else HelperApplyChoice.PROPOSE_ONLY,
            logRange = logRange(shared.child("logWindow").string("value")),
            monthlyLimit = dollars(shared.child("monthlyLimit")?.opt("value")),
            perQuestionCap = dollars(shared.child("perQuestionCap")?.opt("value")),
            monthSpent = dollars(summary?.opt("chargedNanoUSD")),
            monthPending = dollars(summary?.opt("reservedNanoUSD")),
            monthQuestions = asked.size,
            monthQuestionsOnMac = asked.size - askedHere.size,
            monthResetsAtMillis = reopensAtMillis,
            budgetMode = budgetMode(summary.string("budgetMode")) ?: fallbackMode,
            catalogFetchedAtMillis = catalog.objects("entries").filter { it.string("id") in stale }.mapNotNull { millis(it.opt("fetchedAtUtcMs")) }.minOrNull()
                ?: millis(catalog?.opt("fetchedAtUtcMs")),
            catalogFailed = catalog.present("error"),
            catalogRefreshing = refreshing,
            monthRemaining = if (summary.present("budgetRemainingNanoUSD")) dollars(summary?.opt("budgetRemainingNanoUSD")) else null,
        )
    }

    fun localQuestions(entries: List<JSONObject>, localInstallation: String): Set<String> {
        val ids = HashSet<String>()
        for (row in entries) {
            val event = row.child("event") ?: continue
            if (!event.present("reservedNanoUSD") || askedBy(event) != localInstallation) continue
            event.string("questionID")?.let { ids += it }
        }
        return ids
    }

    fun authority(value: HelperLocalAuthority?): HelperAuthorityState = value?.let {
        HelperAuthorityState(loaded = true, fullAuthority = it.fullAuthority, shellEnabled = it.shellEnabled,
            approval = if (it.approvalMode == HelperApprovalMode.JUDGE) HelperApproval.JUDGE else HelperApproval.ASK_EACH_TIME,
            judgeModelId = it.judgeModel, judgeEffort = effort(it.judgeEffort), resetNoticePending = it.resetNoticePending)
    } ?: HelperAuthorityState()

    fun judgeChoices(catalog: JSONObject?, planRows: List<JSONObject> = emptyList(),
        options: List<HelperModelOption> = models(catalog, emptyMap())): List<HelperJudgeChoice> {
        val rows = catalog.objects("models").associateBy { it.string("id") }
        val plan = planRows.associateBy { it.string("id") }
        return options.map { option ->
            val row = rows[option.id]
            val onPlan = plan[option.id].takeIf { option.onPlan }
            val offered = if (onPlan == null) efforts(row) else if (option.planOnly) efforts(onPlan)
                else (efforts(onPlan) + efforts(row)).distinct().sorted()
            HelperJudgeChoice(option.id, option.name, offered,
                effort(onPlan.string("defaultEffort")) ?: effort(row.string("defaultEffort")))
        }
    }

    fun judgeEffort(choice: HelperJudgeChoice, keeping: HelperEffort?): HelperEffort? = when {
        keeping != null && keeping in choice.efforts -> keeping
        choice.defaultEffort != null && choice.defaultEffort in choice.efforts -> choice.defaultEffort
        HelperEffort.MEDIUM in choice.efforts -> HelperEffort.MEDIUM
        else -> choice.efforts.firstOrNull()
    }

    fun grants(items: List<HelperGrantListItem>): List<HelperGrantRow> = items.filter { it.grant.revokedAtUtcMs == null }.map {
        HelperGrantRow(id = it.grant.grantID, label = it.grant.redactedLabel, device = UiText.text(it.display.redactedDeviceLabel),
            target = it.display.redactedTargetLabel, createdAtMillis = it.grant.createdAtUtcMs.takeIf { ms -> ms > 0 },
            usable = it.matchesCurrentPolicies)
    }

    fun judgeName(model: String?, effort: String?): String? {
        model ?: return null
        val level = effort(effort) ?: return modelName(model)
        return modelName(model) + ", " + HelperWords.inSentence(HelperWords.effort(level))
    }

    fun judgeNote(value: HelperJudgeExplanation): HelperJudgeNote = HelperJudgeNote(what = value.what, reads = value.reads,
        changes = value.changes, undo = value.undo, connects = value.connects,
        risk = when (value.risk.toString().lowercase(Locale.ROOT)) {
            "low" -> HelperJudgeNote.Risk.LOW
            "medium" -> HelperJudgeNote.Risk.MEDIUM
            "critical" -> HelperJudgeNote.Risk.CRITICAL
            else -> HelperJudgeNote.Risk.HIGH
        }, why = value.why)

    fun judgeDecision(value: Any?): HelperJudgeDecision? = when (value?.toString()?.lowercase(Locale.ROOT)) {
        "allow" -> HelperJudgeDecision.ALLOW
        "ask" -> HelperJudgeDecision.ASK
        "refuse" -> HelperJudgeDecision.REFUSE
        else -> null
    }

    fun shellKind(value: String?): HelperShellKind? = when (value) {
        "read" -> HelperShellKind.READ
        "connectivity" -> HelperShellKind.CONNECTIVITY
        "mutation" -> HelperShellKind.MUTATION
        "unverified" -> HelperShellKind.UNVERIFIED
        else -> null
    }

    fun pause(value: HelperPendingRunAllowance?): HelperPauseCard? = value?.let {
        val kind = when (it.kind.toString().lowercase(Locale.ROOT)) {
            "request" -> HelperPauseCard.Kind.REQUEST
            "shell" -> HelperPauseCard.Kind.COMMAND
            else -> HelperPauseCard.Kind.CHANGE
        }
        HelperPauseCard(id = it.id, kind = kind, used = it.used.toLong(), reserved = it.reserved.toLong(), allowance = it.allowance.toLong(),
            nextAllowance = it.nextAllowance.toLong(), spent = dollars(it.spentNanoUSD), held = dollars(it.reservedNanoUSD))
    }

    fun runSteps(steps: List<HelperRunStep>): List<HelperRunStepRow> = steps.mapNotNull { step ->
        val kind = when (step.kind) {
            "mutation" -> HelperRunStepRow.Kind.CHANGE
            "shell" -> HelperRunStepRow.Kind.COMMAND
            "restore" -> HelperRunStepRow.Kind.RESTORE
            else -> return@mapNotNull null
        }
        val state = when (step.state) {
            HelperRunStepState.WAITING_APPROVAL, HelperRunStepState.WAITING_ALLOWANCE -> return@mapNotNull null
            HelperRunStepState.REFUSED -> HelperRunStepRow.State.REFUSED
            HelperRunStepState.EXPIRED -> HelperRunStepRow.State.EXPIRED
            HelperRunStepState.PREPARED -> HelperRunStepRow.State.PREPARED
            HelperRunStepState.CANCELLED_BEFORE_START -> HelperRunStepRow.State.CANCELLED_BEFORE_START
            HelperRunStepState.RUNNING -> HelperRunStepRow.State.RUNNING
            HelperRunStepState.TIMED_OUT -> HelperRunStepRow.State.TIMED_OUT
            HelperRunStepState.CLEANING -> HelperRunStepRow.State.CLEANING
            HelperRunStepState.FINISHED -> HelperRunStepRow.State.FINISHED
            HelperRunStepState.UNKNOWN -> HelperRunStepRow.State.UNKNOWN
            HelperRunStepState.FAILED -> HelperRunStepRow.State.FAILED
        }
        val action = step.receipt.string("actionID")
        val title = when (kind) {
            HelperRunStepRow.Kind.CHANGE -> action?.let(HelperActionWords::title) ?: step.label ?: UiText.text("설정 바꾸기")
            HelperRunStepRow.Kind.COMMAND -> shellPreparationIssue(step.receipt) ?: step.label ?: UiText.text("명령")
            HelperRunStepRow.Kind.RESTORE -> action?.let { UiText.format("{0} 되돌리기", HelperActionWords.title(it)) }
                ?: step.label ?: UiText.text("되돌리기")
        }
        val approver = when (step.approvedBy) {
            "owner" -> HelperRunStepRow.Approver.OWNER
            "standingGrant" -> HelperRunStepRow.Approver.STANDING_GRANT
            "judge" -> HelperRunStepRow.Approver.JUDGE
            else -> null
        }
        HelperRunStepRow(id = step.id, kind = kind, state = state, title = title, commandKind = shellKind(step.classification),
            approver = approver, judge = step.explanation?.let(::judgeNote),
            undoAvailable = kind == HelperRunStepRow.Kind.CHANGE && step.undoAvailable)
    }

    fun runState(value: String?): HelperRunView.State? = when (value) {
        "running" -> HelperRunView.State.RUNNING
        "waitingApproval" -> HelperRunView.State.WAITING_APPROVAL
        "waitingAllowance" -> HelperRunView.State.WAITING_ALLOWANCE
        "waitingLonger" -> HelperRunView.State.WAITING_LONGER
        "closing" -> HelperRunView.State.CLOSING
        "closed" -> HelperRunView.State.CLOSED
        else -> null
    }

    fun run(state: String?, endReason: String?, steps: List<HelperRunStep>, commandWaiting: Boolean, reviewing: Boolean,
            pause: HelperPendingRunAllowance?): HelperRunView = HelperRunView(
        state = runState(state) ?: if (commandWaiting) HelperRunView.State.WAITING_APPROVAL else HelperRunView.State.RUNNING,
        endReason = endReason, steps = runSteps(steps), judgeReviewing = reviewing && !commandWaiting, commandWaiting = commandWaiting,
        pause = pause(pause))

    fun usageParts(row: JSONObject): List<HelperUsagePart> {
        val byPurpose = row.child("usageByPurpose") ?: return emptyList()
        return listOf("helper" to HelperUsagePart.Purpose.HELPER, "judge" to HelperUsagePart.Purpose.JUDGE).mapNotNull { (key, purpose) ->
            val part = byPurpose.child(key) ?: return@mapNotNull null
            val attempts = part.optInt("attempts", 0)
            if (purpose == HelperUsagePart.Purpose.JUDGE && attempts == 0) return@mapNotNull null
            val usage = part.child("usage")
            HelperUsagePart(purpose = purpose, attempts = attempts,
                cost = dollars(part.opt("chargedNanoUSD")) + dollars(part.opt("reservedNanoUSD")), settled = part.optBoolean("usageKnown"),
                inputTokens = usage?.optInt("input", 0) ?: 0, cachedTokens = usage?.optInt("cached", 0) ?: 0,
                outputTokens = usage?.optInt("output", 0) ?: 0)
        }
    }

    fun usageRows(questions: List<JSONObject>, entries: List<JSONObject>, localInstallation: String, localDevice: HelperDevice,
                  texts: Map<String, String>): List<HelperUsageRow> {
        val issuers = HashMap<String, String?>()
        val purposes = HashMap<String, String?>()
        val billings = HashMap<String, HelperRoute>()
        for (row in entries) {
            val event = row.child("event") ?: continue
            if (!event.present("reservedNanoUSD")) continue
            val question = event.string("questionID") ?: continue
            if (!issuers.containsKey(question)) issuers[question] = askedBy(event)
            if (!purposes.containsKey(question)) purposes[question] = event.string("purpose")
            route(event.string("billing"))?.let { billings[question] = it }
        }
        val other = if (localDevice == HelperDevice.MAC) HelperDevice.PHONE else HelperDevice.MAC
        return questions.mapNotNull { row ->
            val id = row.string("questionID") ?: return@mapNotNull null
            val at = millis(row.opt("admittedAtUtcMs")) ?: return@mapNotNull null
            val usage = row.child("usage")
            HelperUsageRow(id = id, atMillis = at, question = texts[id] ?: HelperEngineWords.usagePurpose(purposes[id]),
                device = if (issuers[id] == localInstallation) localDevice else other,
                modelShortName = shortModelName(row.string("model") ?: ""),
                effort = effort(row.string("effort")),
                cost = dollars(row.opt("chargedNanoUSD")) + dollars(row.opt("reservedNanoUSD")),
                settled = row.optBoolean("usageKnown"),
                inputTokens = usage?.optInt("input", 0) ?: 0, cachedTokens = usage?.optInt("cached", 0) ?: 0,
                outputTokens = usage?.optInt("output", 0) ?: 0, billing = billings[id] ?: HelperRoute.API_KEY, parts = usageParts(row))
        }
    }

    fun journalRows(rows: List<JSONObject>, localInstallation: String, localDevice: HelperDevice,
                    undos: Map<String, HelperOperationUndo> = emptyMap()): List<HelperJournalRow> {
        val other = if (localDevice == HelperDevice.MAC) HelperDevice.PHONE else HelperDevice.MAC
        return rows.mapNotNull { row ->
            val id = row.string("operationID") ?: return@mapNotNull null
            val action = row.string("actionID") ?: return@mapNotNull null
            val at = millis(row.opt("acceptedAtUtcMs")) ?: return@mapNotNull null
            val mode = row.string("mode") ?: "manual"
            val after = if (row.present("observedAfter")) row.child("observedAfter")?.opt("values") else row.child("intendedAfter")?.opt("values")
            HelperJournalRow(id = id, atMillis = at, title = HelperActionWords.title(action),
                change = HelperActionWords.change(action, row.child("before")?.opt("values"), after),
                device = if (row.string("targetInstallationID") == localInstallation) localDevice else other,
                origin = if (row.string("originInstallationID") == localInstallation) localDevice else other,
                automatic = mode == "auto" || mode == "autoUndo",
                canUndo = undoAvailable(row), note = HelperEngineWords.journalNote(row), undo = undos[id].takeUnless { row.present("undoneBy") })
        }
    }

    fun undoAvailable(row: JSONObject): Boolean =
        !row.present("undoneBy") && row.present("before") && (row.present("observedAfter") || row.child("receipt")?.optBoolean("undoAvailable") == true) &&
            row.string("state") in setOf("applied", "unknown") && row.string("mode") !in setOf("undo", "autoUndo")

    fun askBack(answer: JSONObject): String {
        val question = answer.string("ask_back")?.takeIf { it != answer.string("summary") }
        val choices = answer.child("ask_user")?.optJSONArray("choices")
        return (listOf(question) + (0 until (choices?.length() ?: 0)).map { choices?.opt(it) as? String }).filterNotNull().joinToString("\n")
    }

    fun verification(token: String?): HelperVerification? = when (token) {
        "pending" -> HelperVerification.CHECKING
        "passed" -> HelperVerification.RESOLVED
        "timedOut" -> HelperVerification.NOT_YET
        else -> null
    }

    fun proposalState(row: JSONObject?, applying: Boolean, problem: HelperApplyProblem?, action: String, value: Any?,
                      now: Long = System.currentTimeMillis(), undos: Map<String, HelperOperationUndo> = emptyMap()): HelperProposalItem.State {
        if (row != null) {
            val automatic = row.string("mode") in setOf("auto", "autoUndo")
            when (row.string("state")) {
                "accepted", "prepared", "applying" -> return HelperProposalItem.State.Applying
                "applied", "noOp" -> {
                    val at = millis(row.opt("appliedAtUtcMs")) ?: millis(row.opt("resultAtUtcMs")) ?: millis(row.opt("acceptedAtUtcMs")) ?: now
                    if (row.present("undoneBy")) return HelperProposalItem.State.Undone(millis(row.opt("resultAtUtcMs")) ?: at)
                    val outcome = HelperActionWords.outcome(action, value, row, automatic) ?: return HelperProposalItem.State.Failed(
                        if (row.string("state") == "noOp") HelperApplyProblem.NOT_NOW else HelperApplyProblem.FAILED)
                    val result = HelperAppliedResult(operationId = row.string("operationID") ?: "",
                        title = outcome.first, atMillis = at, detail = outcome.second, canUndo = undoAvailable(row),
                        verification = verification(row.string("verification")), undo = undos[row.string("operationID")])
                    return if (automatic) HelperProposalItem.State.AutoApplied(result) else HelperProposalItem.State.Applied(result)
                }
                "reverted" -> return HelperProposalItem.State.Undone(millis(row.opt("resultAtUtcMs")) ?: now)
                "conflict" -> return HelperProposalItem.State.Failed(HelperApplyProblem.CONFLICT)
                "unknown" -> return HelperProposalItem.State.Failed(HelperApplyProblem.UNKNOWN)
                "failed" -> {
                    val mapped = row.string("errorCode")?.let { HelperError.fromWire(it) }
                        ?.let { if (it == HelperError.UNAVAILABLE) HelperApplyProblem.NOT_NOW else applyProblem(it) } ?: HelperApplyProblem.FAILED
                    return if (canRetry(mapped)) HelperProposalItem.State.Failed(mapped) else HelperProposalItem.State.NotAllowed(mapped)
                }
            }
        }
        if (applying) return HelperProposalItem.State.Applying
        if (problem != null) return if (canRetry(problem)) HelperProposalItem.State.Failed(problem) else HelperProposalItem.State.NotAllowed(problem)
        return HelperProposalItem.State.Ready
    }
}

internal object HelperEngineWords {
    fun previewSection(key: String): String = when (key) {
        "invocation" -> UiText.text("지금 화면")
        "header" -> UiText.text("앱과 기기")
        "state" -> UiText.text("연결 상태")
        "settings" -> UiText.text("설정")
        "recentActions" -> UiText.text("최근에 누른 것")
        "recentChanges" -> UiText.text("Dopp이 바꾼 것")
        "events" -> UiText.text("기록")
        "aggregate" -> UiText.text("기록 요약")
        "coverage" -> UiText.text("기록 범위")
        "guard" -> UiText.text("화면 가리기 기록")
        "peer" -> UiText.text("Mac 상태")
        "peerEvents" -> UiText.text("Mac 기록")
        "question" -> UiText.text("질문")
        "turns" -> UiText.text("앞선 대화")
        "attachments" -> UiText.text("함께 보내는 사진과 파일")
        else -> key
    }

    fun attachmentKind(kind: HelperAttachmentItem.Kind): String = when (kind) {
        HelperAttachmentItem.Kind.IMAGE -> UiText.text("사진", "attachment")
        HelperAttachmentItem.Kind.TEXT -> UiText.text("텍스트 파일")
        HelperAttachmentItem.Kind.FILE -> UiText.text("파일", "attachment")
    }

    fun bytes(count: Int): String = ProductSize.text(count.toLong())

    fun pixels(item: HelperAttachmentItem): String? {
        val width = item.pixelWidth ?: return null
        val height = item.pixelHeight ?: return null
        return "$width×$height"
    }

    fun attachmentSizes(item: HelperAttachmentItem): String {
        val source = bytes(item.sourceBytes)
        val prepared = bytes(item.preparedBytes)
        return if (source == prepared) source else UiText.format("원본 {0}, 보낼 크기 {1}", source, prepared)
    }

    fun attachmentMasking(item: HelperAttachmentItem): String = when (item.masking) {
        HelperAttachmentItem.Masking.MASKED -> UiText.text("질문처럼 개인 정보를 가려서 보내요")
        HelperAttachmentItem.Masking.IMAGE_AS_IS -> UiText.text("사진 속 내용은 가리지 못해요")
        HelperAttachmentItem.Masking.FILE_AS_IS -> UiText.text("파일 속 내용은 가리지 못해요")
    }

    fun attachmentDescription(item: HelperAttachmentItem): String =
        (listOf(item.name, listOfNotNull(attachmentKind(item.kind), pixels(item), attachmentSizes(item)).joinToString(", "),
            attachmentMasking(item)) + listOfNotNull(item.blocked?.reason)).joinToString(". ")

    fun attachmentProblem(problem: HelperAttachmentProblem): String =
        problem.name?.let { UiText.format("{0}: {1}", it, problem.reason) } ?: problem.reason

    fun sentAttachmentName(attachment: HelperEngineMapping.SentAttachment): String = attachment.name ?: attachmentKind(attachment.kind)

    fun earlierAttachments(photos: Int, files: Int): String? = when {
        photos == 0 && files == 0 -> null
        files == 0 -> UiText.format("앞선 질문의 사진 {0}장도 함께 보내요", photos)
        photos == 0 -> UiText.format("앞선 질문의 파일 {0}개도 함께 보내요", files)
        else -> UiText.format("앞선 질문의 사진 {0}장과 파일 {1}개도 함께 보내요", photos, files)
    }

    fun maskKind(kind: String): String = when (kind) {
        "전화" -> UiText.text("전화번호")
        "이메일" -> UiText.text("이메일")
        "공인IP", "IP" -> UiText.text("IP 주소")
        "BT" -> UiText.text("Bluetooth 주소")
        "~/", "경로" -> UiText.text("폴더 경로")
        "앱" -> UiText.text("앱 이름")
        "기기" -> UiText.text("기기 ID")
        "폰" -> UiText.text("폰 이름")
        "Wi-Fi" -> UiText.text("Wi-Fi 이름")
        "창" -> UiText.text("창 이름")
        "비밀값 지움" -> UiText.text("비밀값")
        else -> kind
    }

    fun usagePurpose(purpose: String?): String = when (purpose) {
        "digest" -> UiText.text("기록 요약")
        "settings" -> UiText.text("설정 점검")
        "followup" -> UiText.text("이어 묻기")
        else -> UiText.text("원인 찾기")
    }

    fun checkName(id: String?): String = when (id) {
        "adb_state" -> UiText.text("ADB 상태")
        "bonjour" -> UiText.text("같은 Wi-Fi의 폰")
        "relay_reachability" -> UiText.text("릴레이 서버 연결")
        "phone_status" -> UiText.text("폰 상태")
        "shell_readiness" -> UiText.text("폰 셸 준비")
        "debugging_state" -> UiText.text("디버깅 상태")
        "relay_state" -> UiText.text("릴레이 상태")
        "mac_controls" -> UiText.text("Mac 조작 연결")
        else -> UiText.text("기기 상태")
    }

    fun journalNote(row: JSONObject): String? {
        if (row.present("undoneBy")) {
            return if (row.child("rollback").string("state") == "undone") UiText.text("연결이 끊겨서 되돌림") else UiText.text("되돌림")
        }
        if (row.string("state") in setOf("applied", "reverted")) when (row.string("mode")) {
            "autoUndo" -> return UiText.text("연결이 끊겨서 되돌림")
            "undo" -> return UiText.text("되돌림")
        }
        when (row.string("state")) {
            "conflict" -> return UiText.text("값이 바뀌어 적용하지 않음")
            "failed" -> return UiText.text("적용하지 못함")
            "unknown" -> return UiText.text("적용됐는지 확인하지 못함")
            "noOp" -> return UiText.text(if (row.string("completion") == "partial") "적용하지 못함" else "이미 같은 값")
            "accepted", "prepared", "applying" -> return UiText.text("적용 중")
        }
        return if (!row.present("before")) UiText.text("되돌릴 것 없음") else null
    }

    fun toward(value: String): String =
        if (batchim(value, exceptRieul = true)) UiText.format("{0}으로", value) else UiText.format("{0}로", value)

    fun objectOf(name: String): String =
        if (batchim(name, exceptRieul = false)) UiText.format("{0}을", name) else UiText.format("{0}를", name)

    private fun batchim(text: String, exceptRieul: Boolean): Boolean {
        val last = text.trimEnd(')', ']', ' ').lastOrNull() ?: return false
        val code = last.code
        if (code !in 0xAC00..0xD7A3) return false
        val final = (code - 0xAC00) % 28
        return final != 0 && !(exceptRieul && final == 8)
    }
}
