package local.androidrelay.companion.product

import local.androidrelay.companion.sharing.PhotosMimePolicy
import android.content.Context
import android.util.Base64
import local.androidrelay.companion.relay.RelayDeviceIdentity
import local.androidrelay.companion.sharing.OutgoingFileStore
import org.json.JSONObject
import local.androidrelay.companion.protocolv2.*
import local.androidrelay.companion.relay.*

class ProductAPI internal constructor(internal val context: Context, internal val platform: ProductAPIPlatform,
    internal val phoneMedia: ProductPhoneMedia = ProductRuntime.phoneMedia,
    phoneControl: ProductPhoneControl? = null,
    private val primarySelection: ProductPrimaryMacSelection = object : ProductPrimaryMacSelection {
        override fun isPrimary(pairingID: String) = RelayConfigurationStore.primaryPairingID(context) == pairingID
        override fun withPrimary(pairingID: String, commit: () -> Unit) =
            RelayConfigurationStore.withCurrentPairing(context, pairingID, commit)
    },
    private val helperInstallation: () -> String? = {
        local.androidrelay.companion.helper.HelperRuntime.installationIfReady(context)
    },
    private val helperReceive: suspend (local.androidrelay.companion.helper.HelperWireRequest, String, () -> Boolean) -> local.androidrelay.companion.helper.HelperWireReply = { request, pairingID, authorized ->
        local.androidrelay.companion.helper.HelperRuntime.get(context).receive(request, pairingID, authorized)
    },
    private val helperReceiveWithin: suspend (Long, suspend () -> local.androidrelay.companion.helper.HelperWireReply) -> local.androidrelay.companion.helper.HelperWireReply? = { timeoutMs, receive ->
        kotlinx.coroutines.withTimeoutOrNull(timeoutMs) { receive() }
    },
    private val automaticContentAllowed: (ContentReadCost) -> Boolean = { ProductSettings(context).allowsAutomaticContentRead(it) }) {
    internal val phoneControl: ProductPhoneControl by lazy { phoneControl ?: ProductPhoneControl.forContext(context) }
    constructor(context: Context) : this(context, ProductAPIPlatform(context))
    fun request(encoded:String):String = try {
        require(encoded.length<=1_048_576)
        val q=JSONObject(String(Base64.decode(encoded,Base64.URL_SAFE or Base64.NO_WRAP),Charsets.UTF_8))
        request(q).toString()
    }catch(error:Exception){failure(error).toString()}

    fun request(q:JSONObject):JSONObject = try {
        require(q.toString().toByteArray(Charsets.UTF_8).size<=800_000)
        val action=q.getString("action");val p=q.optJSONObject("parameters")?:JSONObject()
        check(action!="helperKeyOffer") {"capability_required"}
        check(!p.has("oneTimeSensitive")) { "capability_required" }
        val remaining=q.getLong("expiry")-System.currentTimeMillis();require(remaining in 0..180_000){"expired"}
        val id=RelayDeviceIdentity.read(context)
        require((action=="status" && q.optString("target").isEmpty()) || q.getString("target")==id){"identity"}
        val result=checkedDispatch(action,p, cost = ContentReadCost.LOCAL)
        require(result.toString().toByteArray(Charsets.UTF_8).size <= 737_000) { "size" }
        JSONObject().put("ok",true).put("data",Base64.encodeToString(result.toString().toByteArray(Charsets.UTF_8),Base64.NO_WRAP))
    }catch(error:Exception){failure(error)}

    fun request(request: V2ProductRequest, channel: RelaySecureChannel, pairingID: String,
                registerRead: RelayProviderReadRegistration? = null, cost: ContentReadCost = ContentReadCost.UNKNOWN, shellAuthority: () -> Boolean = { false },
                mediaOwner: String? = null, mediaAuthority: () -> Boolean = { false }): V2ProductReply = ProductStatusTiming.forAction(request.action) { try {
        val primaryAuthority = { shellAuthority() && primarySelection.isPrimary(pairingID) }
        var recipientAdb: Pair<Boolean, Boolean>? = null
        val primaryTelemetry: (JSONObject) -> Unit = { values ->
            ProductMacRequestPolicy.telemetry(shellAuthority) {
                primarySelection.withPrimary(pairingID) {
                    ProductRuntime.markMacSeen(); ProductRuntime.updateMacStatus(values, pairingID, context)
                }
            }
        }
        fun dispatchChecked(action: String, parameters: JSONObject, reader: (() -> JSONObject)? = null): JSONObject =
            ProductMacRequestPolicy.execute(action, primaryAuthority) {
                if (ProductMacRequestPolicy.serializesPrimaryMutation(action)) {
                    var result: JSONObject? = null
                    check(primarySelection.withPrimary(pairingID) {
                        check(shellAuthority()) { "permission" }
                        result = checkedDispatch(action, parameters, primaryTelemetry, reader, cost, request.parameters["automaticContentRead"] == "true")
                    }) { "permission" }
                    checkNotNull(result)
                } else checkedDispatch(action, parameters, primaryTelemetry, reader, cost, request.parameters["automaticContentRead"] == "true")
            }
        if ("automaticContentRead" in request.parameters) check("contentSyncSettingsV1" in channel.negotiatedCapabilities) { "capability_required" }
        val automatic = AutomaticContentRead.marked(request.action, request.parameters)
        if (automatic && request.action in AutomaticContentRead.downloadActions) check(automaticContentAllowed(cost)) { "disabled" }
        if (request.action in ProductPhoneMedia.actions) check(mediaAuthority() && ProductSettings(context).allows("files")) { "permission" }
        val parameters = JSONObject(request.parameters.filterKeys { it != "automaticContentRead" })
        if (parameters.has("oneTimeSensitive")) {
            check("clipboardResultsV2" in channel.negotiatedCapabilities) { "capability_required" }
            require(parameters.getString("oneTimeSensitive") == "true" && request.action in setOf("clipboardSet", "clipboardImageBegin", "clipboardAck", "clipboardImageAck"))
        }
        val page = if (request.parameters["type"] == "pageRequest") {
            check("pagedLists" in channel.negotiatedCapabilities) { "capability_required" }
            V2PageRequest.fromMap(request.parameters).also {
                require(it.requestID == request.requestID) { "invalid" }
                if (it.domain == V2Domain.MESSAGES) check("messageFieldsV2" in channel.negotiatedCapabilities) { "capability_required" }
                if (it.domain == V2Domain.NOTIFICATIONS) check("notificationFieldsV2" in channel.negotiatedCapabilities) { "capability_required" }
            }
        } else null
        val domain = if (page == null) READ_DOMAINS[request.action] else null
        val observation = domain?.takeUnless { request.action == "callState" }?.let(RelayObservations::begin)
        var callObservation: V2Observation? = null
        val data = if (request.action == local.androidrelay.companion.messages.PhoneNumberIdentity.ACTION) dispatchChecked(request.action, parameters) {
            check(local.androidrelay.companion.messages.PhoneNumberIdentity.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            local.androidrelay.companion.messages.PhoneNumberIdentity.request(context, parameters)
        } else if (request.action == "helperKeyOffer") {
            check(primaryAuthority() && channel.negotiatedCapabilities.contains("helperSyncV1")) { "permission" }
            require(request.parameters.keys == setOf("payload")) { "invalid" }
            val payload=request.parameters.getValue("payload") as? String ?: error("invalid")
            require(payload.toByteArray(Charsets.UTF_8).size in 1..16384) { "size" }
            val code=kotlinx.coroutines.runBlocking {
                local.androidrelay.companion.helper.HelperRuntime.get(context).receiveKeyOffer(payload,pairingID,primaryAuthority)
            }
            check(primaryAuthority()) { "permission" }
            JSONObject().put("code",code)
        } else if (request.action in local.androidrelay.companion.helper.HelperWire.actions) {
            check(primaryAuthority() && channel.negotiatedCapabilities.containsAll(listOf("helperSyncV1", "helperGatewayV2"))) { "permission" }
            require(request.parameters.keys == setOf("payload")) { "invalid" }
            val payload = request.parameters.getValue("payload") as? String ?: error("invalid")
            require(payload.toByteArray(Charsets.UTF_8).size <= 65536) { "size" }
            val helper = local.androidrelay.companion.helper.HelperWireRequest(JSONObject(payload))
            if (helper.value.getInt("minor")==1) check("helperSyncV1Minor1" in channel.negotiatedCapabilities) { "permission" }
            if (helper.value.getInt("minor")==2) check("helperSyncV1Minor2" in channel.negotiatedCapabilities) { "permission" }
            if (helper.value.getInt("minor")==3) check("helperSyncV1Minor3" in channel.negotiatedCapabilities) { "permission" }
            require(request.action == "helper" + helper.value.getString("kind").replaceFirstChar(Char::uppercaseChar)) { "invalid" }
            kotlinx.coroutines.runBlocking {
                receiveHelper(helper,pairingID,primaryAuthority)
            }
        } else if (request.action == MacWallpaper.ACTION) dispatchChecked(request.action, parameters) {
            check(channel.authenticatedPeerHello?.pairingID == pairingID) { "permission" }
            MacWallpaper.receive(context, pairingID, request.parameters, platform.validateWallpaper) { save ->
                primarySelection.withPrimary(pairingID) {
                    check(shellAuthority()) { "permission" }
                    save()
                }
            }
            ProductSignals.changed()
            JSONObject().put("accepted", true)
        } else if (request.action == DoppReminders.ACTION) {
            check(primaryAuthority() && DoppReminders.CAPABILITY in channel.negotiatedCapabilities) { "permission" }
            require(request.parameters.keys == setOf("payload")) { "invalid" }
            val payload = request.parameters.getValue("payload") as? String ?: error("invalid")
            val reply = DoppReminders.receive(context, pairingID, doppReminderPayload(payload))
            check(primaryAuthority()) { "permission" }
            reply
        } else if (request.action == local.androidrelay.companion.bridge.RemoteResumeEndpoint.ACTION) {
            check(shellAuthority() && local.androidrelay.companion.bridge.RemoteResumeEndpoint.CAPABILITY in channel.negotiatedCapabilities) { "permission" }
            require(request.parameters.isEmpty()) { "invalid" }
            val approved = checkNotNull(RelayConfigurationStore.loadPairing(context, pairingID)) { "permission" }
            check(PhoneMacResume.request(context, approved)) { "permission" }
            JSONObject().put("accepted", true)
        } else if (request.action in ProductNotificationRetention.actions) {
            check(ProductSettings(context).connected) { "paused" }
            check(ProductNotificationRetention.CAPABILITY in channel.negotiatedCapabilities && "notificationFieldsV2" in channel.negotiatedCapabilities) { "capability_required" }
            ProductNotificationRetention.execute(context, request.action, request.parameters.filterKeys { it != "automaticContentRead" },
                pairingID, shellAuthority, authorize = {
                check(shellAuthority()) { "permission" }
            }, cost = cost)
        } else if (request.action in ProductLatencyProbe.actions) dispatchChecked(request.action, parameters) {
            check(ProductLatencyProbe.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            ProductLatencyProbe.start(context, request.parameters, request.requestID, authorized = {
                check(shellAuthority() && ProductSettings(context).allows("screen")) { "permission" }
            }, currentAuthority = {
                check(shellAuthority() && ProductSettings(context).allows("screen")) { "permission" }
            })
        } else if (request.action == "phoneFeatureEnable") dispatchChecked(request.action, parameters) {
            val feature = request.parameters["feature"] as? String
            require(feature in ProductSettings.FEATURES && request.parameters == mapOf(
                "feature" to feature, "userInitiated" to "true")) { "invalid" }
            val settings = ProductSettings(context)
            val already = settings.enableFromMac(checkNotNull(feature)) { change ->
                primarySelection.withPrimary(pairingID) {
                    check(shellAuthority()) { "permission" }
                    change()
                }
            }
            JSONObject().put("feature", feature).put("enabled", settings.enabled(feature))
                .put("outcome", if (already) "alreadyEnabled" else "enabled")
        } else if (request.action in local.androidrelay.companion.adb.WirelessAdbRestoreConsent.actions) dispatchChecked(request.action, parameters) {
            val consent = local.androidrelay.companion.adb.WirelessAdbRestoreConsent
            check(consent.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            val allowed = consent.requested(request.action, request.parameters)
            check(primaryAuthority()) { "permission" }
            JSONObject(platform.wirelessAdbRestoreConsent(pairingID, allowed, primaryAuthority))
        } else if (request.action in setOf(local.androidrelay.companion.adb.ConnectionDebugging.ACTION,
                local.androidrelay.companion.adb.ConnectionDebugging.STATE_ACTION)) dispatchChecked(request.action, parameters) {
            check(local.androidrelay.companion.adb.ConnectionDebugging.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            check(primaryAuthority()) { "permission" }
            if (request.action == local.androidrelay.companion.adb.ConnectionDebugging.STATE_ACTION) {
                require(request.parameters.isEmpty()) { "invalid" }
                JSONObject(platform.connectionDebugging(null, local.androidrelay.companion.adb.ConnectionDebugging.Scope.ALL))
            } else {
                val connected = local.androidrelay.companion.adb.ConnectionDebuggingPolicy.connectionIntent(request.parameters)
                val (enabled, scope) = if (connected == null) local.androidrelay.companion.adb.ConnectionDebuggingPolicy.parameters(request.parameters)
                    else connected to local.androidrelay.companion.adb.ConnectionDebugging.Scope.ALL
                var result: Map<String, Any?>? = null
                primarySelection.withPrimary(pairingID) {
                    check(primaryAuthority()) { "permission" }
                    result = if (connected != null) platform.connectionIntent(connected) else platform.connectionDebugging(enabled, scope)
                }.also { check(it) { "permission" } }
                JSONObject(checkNotNull(result))
            }
        } else if (request.action == local.androidrelay.companion.adb.WirelessAdbUserEnable.ACTION) dispatchChecked(request.action, parameters) {
            check(local.androidrelay.companion.adb.WirelessAdbUserEnable.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            val feature = request.parameters["feature"]
            require(feature in setOf("screenCover", "mirroring") &&
                request.parameters == mapOf("feature" to feature, "userInitiated" to "true")) { "invalid" }
            check(primaryAuthority()) { "permission" }
            JSONObject(platform.adbUserEnable(pairingID, request.requestID, primaryAuthority))
        } else if (request.action in ProductPhoneControl.actions) dispatchChecked(request.action, parameters) {
            check(ProductPhoneControl.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            check(shellAuthority()) { "permission" }
            if (request.action == "phoneControlState") phoneControl.state(request.parameters) { ProductSettings(context).allows("screen") }
            else phoneControl.execute(request.parameters, request.requestID, { ProductSettings(context).allows("screen") }) {
                check(shellAuthority() && (!PhoneControlCommand.decode(request.parameters).requiresScreen || ProductSettings(context).allows("screen"))) { "permission" }
            }
        } else if (request.action == "contentSyncSettings") {
            check("contentSyncSettingsV1" in channel.negotiatedCapabilities) { "capability_required" }
            check(ProductSettings(context).connected) { "paused" }
            ProductSettings(context).contentSyncSettings(request.parameters)
        } else if (request.action in ProductPhoneMedia.actions) dispatchChecked(request.action, parameters) {
            check(ProductPhoneMedia.CAPABILITY in channel.negotiatedCapabilities) { "capability_required" }
            try { phoneMedia.execute(this, request.action, parameters, checkNotNull(mediaOwner) { "permission" }, mediaAuthority, registerRead) }
            catch (error: Exception) { if (error.message == "unsupported") error("unsupported_operation") else throw error }
        } else if (request.action == "phoneFilePickerRequest") dispatchChecked(request.action, parameters) {
            require(request.parameters.isEmpty()) { "invalid" }
            val ticket = PhoneFilePickerRequests.receive(request.requestID, pairingID) {
                primarySelection.isPrimary(pairingID) &&
                    ProductSettings(context).allows("files")
            }
            JSONObject().put("ticket", ticket.ticket).put("state", "awaitingPhone")
        } else if (request.action in GatewayUtilities.actions) dispatchChecked(request.action, parameters) {
            check("helperGatewayV2" in channel.negotiatedCapabilities) { "capability_required" }
            GatewayUtilities.execute(context, request.action, request.parameters, shellAuthority,
                RelayConfigurationStore.loadPairing(context, pairingID))
        } else if (request.action in setOf("relaySync", "relayPing")) dispatchChecked(request.action, parameters) {
            primaryTelemetry(parameters)
            JSONObject().put("accepted", true)
        } else if (request.action == "recent" && page == null && "pagedLists" in channel.negotiatedCapabilities) dispatchChecked(request.action, parameters) {
            JSONObject().put("items", org.json.JSONArray()).put("range", parameters.optString("range", "all"))
                .put("access", local.androidrelay.companion.sharing.RecentShareCatalog.access(context, parameters.optString("kind"))).put("hasMore", false).put("nextOffset", 0).put("pagingAvailable", true)
        } else if (page != null) dispatchChecked(request.action, JSONObject(page.query)) {
            platform.page(pairingID, request.action, page, registerRead,
                page.domain == V2Domain.MESSAGES && local.androidrelay.companion.messages.PhoneNumberIdentity.CAPABILITY in channel.negotiatedCapabilities)
        } else if (request.action in setOf("notifications", "notification", "notificationDetail", "notificationAction", "notificationClearAll") &&
            "notificationFieldsV2" in channel.negotiatedCapabilities) dispatchChecked(request.action, parameters) {
            dispatchNotificationsV2(request.action, parameters, "pagedLists" in channel.negotiatedCapabilities, request.requestID, shellAuthority)
        } else if (request.action in setOf("threads", "messages", "sendSMS", "smsReceipt", "sendMMS", "mmsReceipt", "subscriptions", "messageContacts", "mmsLimits") &&
            "messageFieldsV2" in channel.negotiatedCapabilities) dispatchChecked(request.action, parameters) {
            if (request.action == "mmsLimits") check("mmsLimitsV2" in channel.negotiatedCapabilities) { "capability_required" }
            dispatchMessagesV2(request.action, parameters, "pagedLists" in channel.negotiatedCapabilities,
                "mmsLimitsV2" in channel.negotiatedCapabilities, request.requestID, registerRead)
        } else if (request.action == "callSubscriptions") dispatchChecked(request.action, parameters) {
            check("callFieldsV2" in channel.negotiatedCapabilities) { "capability_required" }
            require(request.parameters.isEmpty()) { "invalid" }
            ProductSubscriptions.list(context, includeRevision = true)
        } else if ((request.action in setOf("callState", "callAnswer", "callReject", "callEnd", "callDial") &&
            "callFieldsV2" in channel.negotiatedCapabilities) || request.action == "bluetoothSettings" || request.action == "callContactEditor" ||
            (request.action == "contacts" && "contactsRevisionV2" in channel.negotiatedCapabilities)) dispatchChecked(request.action, parameters) {
            dispatchCallsV2(request, channel) { callObservation = it }
        } else if (request.action == "callState") dispatchChecked(request.action, parameters) {
            val event = platform.callRead().forCapabilities(channel.negotiatedCapabilities)
            callObservation = event.observation; JSONObject(event.payload)
        } else if (request.action == "clipboardSet" && "clipboardResultsV2" in channel.negotiatedCapabilities)
            dispatchChecked(request.action, parameters) { dispatchClipboardV2(request) }
        else if (request.action in setOf("clipboardImageBegin", "clipboardImagePut", "clipboardImageFinish", "clipboardImageCancel")
            && "clipboardResultsV2" in channel.negotiatedCapabilities)
            dispatchChecked(request.action, parameters) { dispatchClipboardImageV2(request.action, parameters) }
        else if (request.action in setOf("clipboardGet", "clipboardAck", "clipboardImageGet", "clipboardImageRead", "clipboardImageAck")
            && "clipboardResultsV2" in channel.negotiatedCapabilities)
            dispatchChecked(request.action, parameters) { dispatchClipboardReadV2(request.action, parameters, RelayPhoneSessions.oneTimeClipboardOwner(channel)) }
        else if (request.action in setOf("status", "watch")) dispatchChecked(request.action, parameters) {
            if (request.action == "watch") ProductStatusTiming.measure(ProductStatusTiming.Phase.WATCH_WAIT) {
                ProductSignals.await(parameters.getString("revision").toLong())
            }
            recipientAdb = if (shellAuthority()) runCatching { platform.phoneAdbState(pairingID) }.getOrDefault(false to false) else false to false
            ProductStatusTiming.measure(ProductStatusTiming.Phase.API_DISPATCH) {
                platform.readStatus(parameters.optBoolean("refreshStatus", request.action == "status"), recipientAdb,
                    includeBluetooth = "bluetoothAudioV2" !in channel.negotiatedCapabilities, recipient = pairingID)
            }
        } else dispatchChecked(request.action, parameters)
        if (request.action in setOf("status", "watch") && "notificationFieldsV2" in channel.negotiatedCapabilities)
            data.put("notificationListenerHealth", local.androidrelay.companion.notifications.NotificationListenerHealth.state.wire)
        if (request.action in setOf("status", "watch")) {
            ProductStatusTiming.measure(ProductStatusTiming.Phase.API_AUGMENT) {
                augmentStatusV2(data, channel, parameters.optString("localAdapterAddress").takeIf { it.isNotEmpty() })
                data.put("internetRelay", ProductInternetRelay.recipient(context, pairingID))
                augmentRecipientShellStatus(data, pairingID, recipientAdb, shellAuthority)
                augmentHelperStatusV2(data, pairingID, shellAuthority)
            }
        }
        if (request.action == "recent" && page == null) data.put("pagingAvailable", "pagedLists" in channel.negotiatedCapabilities)
        if (automatic && request.action in AutomaticContentRead.downloadActions) check(automaticContentAllowed(cost)) { "disabled" }
        if (request.action in AutomaticContentRead.actions)
            checkedDispatch(request.action, page?.let { JSONObject(it.query) } ?: parameters, reader = { data }, cost = cost, automatic = automatic)
        if (page == null || local.androidrelay.companion.messages.PhoneNumberIdentity.CAPABILITY !in channel.negotiatedCapabilities)
            local.androidrelay.companion.messages.PhoneNumberIdentity.augment(context, request.action, data, channel.negotiatedCapabilities)
        val payload = ProductStatusTiming.measure(ProductStatusTiming.Phase.API_ENCODE) { ProductJSON.objectValue(data) }
        val captured = callObservation ?: observation
        val result = if (captured != null && "sequencedSnapshots" in channel.negotiatedCapabilities)
            RelayObservations.snapshot(captured, payload).toMap() else payload
        ProductStatusTiming.measure(ProductStatusTiming.Phase.API_ENCODE) {
            V2ProductReply(requestID = request.requestID, ok = true, result = result).also { V2JSON.encode(it) }
        }
    } catch (error: Exception) {
        if (error is RelayRefusal || error is ProductActionNotExecuted || error is local.androidrelay.companion.notifications.NotificationClearPending) throw error
        V2ProductReply(requestID = request.requestID, ok = false,
            code = v2Failure(error, channel.negotiatedCapabilities.filter {
                request.action == "recent" || it != local.androidrelay.companion.sharing.RecentFolderFailure.CAPABILITY }))
    } }

    private suspend fun receiveHelper(request:local.androidrelay.companion.helper.HelperWireRequest,pairingID:String,authorized:()->Boolean):JSONObject {
        val body=request.value.getJSONObject("body")
        val durableSubmit=request.value.getString("kind")=="apply" && body.optString("operation")=="submitV3"
        val remaining=if(durableSubmit) body.optString("remainingMs").toLongOrNull() else null
        val firstWindow=remaining?.coerceIn(1L,HELPER_RECEIVE_CEILING_MS) ?: HELPER_RECEIVE_CEILING_MS
        helperReceiveWithin(firstWindow) {helperReceive(request,pairingID,authorized)}?.let {return it.value}
        if(!durableSubmit) error("unavailable")
        return (helperReceiveWithin(HELPER_RECEIPT_RECOVERY_MS) {helperReceive(request,pairingID,authorized)} ?: error("unavailable")).value
    }

    private fun checkedDispatch(action: String, p: JSONObject, telemetryUpdate: ((JSONObject) -> Unit)? = null,
        reader: (() -> JSONObject)? = null, cost: ContentReadCost = ContentReadCost.UNKNOWN, automatic: Boolean = false): JSONObject {
        val settings=ProductSettings(context)
        check(!NotificationNetworkPolicy.isNotificationRequest(action) || !NotificationNetworkPolicy.blocks(action, settings.notificationUpdatesPaused, cost, automatic)) {
            "notifications_paused_cellular"
        }
        if(action!="status" && action!="watch")check(settings.connected){"paused"}
        val feature=when(action){"phoneControl"->if (p.optString("command") in setOf("volumeDown", "volumeUp", "volumeMute")) null else "screen";"search","messageContacts","mmsLimits","threads","messages","messageRead","sendSMS","smsReceipt","subscriptions","mmsAttachmentPrepare","mmsAttachmentRead","mmsAttachmentDiscard","mmsOffer","mmsPut","mmsFinish","sendMMS","mmsReceipt"->"messages";"calls","contacts","contactProfile","callSubscriptions","callState","callAnswer","callReject","callEnd","callDial","bluetoothSettings","callContactEditor"->"calls"
            "notifications","notification","notificationClearAll","notificationDetail","notificationAction","media","mediaArtwork","mediaCommand"->"notifications";"clipboardGet","clipboardSet","clipboardAck","clipboardImageGet","clipboardImageRead","clipboardImageAck","clipboardImageBegin","clipboardImagePut","clipboardImageFinish","clipboardImageCancel"->"clipboard"
            "apps","adbUserEnable","latencyProbeStart"->"screen";"photos"->"photos";"phoneFilePickerRequest","files","folderAccess","createFolder","offerInFolder","offer","put","finish","get","phoneMediaOpen","phoneMediaRead","phoneMediaClose"->"files"
            "recent","prepareRecent"->if(p.optString("kind")=="photos")"photos" else "files";"recentThumbnail","recentThumbnails"->"photos";else->null}
        if(feature!=null) {
            val allowed = if(action == "get" && settings.enabled("photos")) {
                runCatching { OutgoingFileStore(context).manifest(p.getString("id")).mimeType.let { PhotosMimePolicy.supports(it) } }.getOrDefault(false)
            } else false
            check(settings.enabled(feature) || allowed){"disabled"}
        }
        if(action in listOf("status","watch") && settings.connected){
            if (telemetryUpdate != null) telemetryUpdate(p) else {
                ProductRuntime.markMacSeen()
                ProductRuntime.updateMacStatus(p)
            }
        }
        return reader?.invoke() ?: dispatch(action,p)
    }

    private fun failure(error:Exception):JSONObject {
        val code=when(error){is local.androidrelay.companion.sharing.RecentFolderFailure->error.code(emptyList()).wire;is SecurityException->"permission";is TransferFailure->error.reason;else->if(error.message=="not_ringing"||error.message=="no_active_call") V2ErrorCode.STALE_CALL.wire else error.message?.takeIf{it in setOf("disabled","paused","notifications_paused_cellular","identity","expired","permission","sim","unsupported","stale_action","size","space","corrupt","busy","emergency_unsupported","call_in_progress","invalid_number","group_reply_unsupported")}?:"unavailable"}
        return JSONObject().put("ok",false).put("error",code).put("data",JSONObject.NULL)
    }

    private fun dispatch(action:String,p:JSONObject):JSONObject = when(action){
        "callState" -> RelayCallStateReader.read(context)
        "status"->ProductStatusTiming.measure(ProductStatusTiming.Phase.API_DISPATCH) { platform.readStatus(p.optBoolean("refreshStatus", true)) }
        "findPhone"->ProductFindPhone.start(context,p.optString("mode","both"))
        "findPhoneStop"->ProductFindPhone.stop(p.optString("mode","both"))
        "dndState"->ProductDnd.status(context)
        "setDnd"->ProductDnd.set(context,p.getString("mode"))
        "watch"->{ProductStatusTiming.measure(ProductStatusTiming.Phase.WATCH_WAIT) { ProductSignals.await(p.getString("revision").toLong()) };
            ProductStatusTiming.measure(ProductStatusTiming.Phase.API_DISPATCH) { platform.readStatus(p.optBoolean("refreshStatus", false)) }}
        "icon","icons","recentThumbnails","recent","prepareRecent","recentThumbnail"->dispatchCatalog(action,p)
        "apps","media","mediaArtwork","mediaCommand"->dispatchMedia(action,p)
        "contacts","contactProfile","calls","callAnswer","callReject","callEnd","callDial"->dispatchCalls(action,p)
        "threads","messages","messageRead","sendSMS","smsReceipt","subscriptions","mmsAttachmentPrepare","mmsAttachmentRead","mmsAttachmentDiscard","mmsOffer","mmsPut","mmsFinish","sendMMS","mmsReceipt"->dispatchMessages(action,p)
        "notifications","notificationDetail","notificationAction","notification","notificationClearAll"->dispatchNotifications(action,p)
        "files","photos","folderAccess","createFolder","offerInFolder","offer","put","finish","transferStatus","cancel","get","ackFile"->dispatchFiles(action,p)
        "clipboardGet","clipboardImageGet","clipboardImageRead","clipboardImageAck","clipboardImageBegin","clipboardImagePut","clipboardImageFinish","clipboardImageCancel","clipboardAck","clipboardSet"->dispatchClipboard(action,p)
        else->error("unsupported")
    }
    internal fun augmentStatusV2(status: JSONObject, channel: RelaySecureChannel, localAdapterAddress: String? = null): JSONObject {
        val capabilities = channel.negotiatedCapabilities.toSet()
        val pairingID = channel.authenticatedPeerHello?.pairingID
        val sessionID = channel.authenticatedSessionID
        val primary = pairingID != null && primarySelection.isPrimary(pairingID)
        status.put("isPrimaryMac", primary)
        if (!primary) status.optJSONObject("featureAccess")?.put("clipboard", false)
        if (primary && pairingID != null && sessionID != null && status.optBoolean("connected")) {
            status.put("macWallpaper", JSONObject().put("sessionID", sessionID).put("canClear", true)
                .put("request", MacWallpaper.requestRevision()).put("sha256", MacWallpaper.hash(context, pairingID)))
        }
        if (local.androidrelay.companion.messages.PhoneNumberIdentity.CAPABILITY in capabilities)
            status.put("phoneNumberIdentityCountryISO", local.androidrelay.companion.messages.PhoneNumberIdentity.country(context))
        val settings = ProductSettings(context)
        if ("contentSyncSettingsV1" in capabilities) status.put("contentSyncPolicy", settings.contentSyncPolicy.json())
        status.put("callSubscriptionsAvailable", "callFieldsV2" in capabilities)
        ProductSubscriptions.addStatusRevision(context, status, capabilities.toList())
        val calls = settings.allows("calls")
        if (calls) appendCallStatusV2(status, capabilities, localAdapterAddress)
        if ("contactsRevisionV2" in capabilities && (calls || settings.allows("messages"))) {
            status.put("contactsRevisionV2", JSONObject(V2ContactsRevision(observation = RelayObservations.begin(V2Domain.CONTACTS),
                revision = ProductSignals.contactsRevision().toString()).toMap()))
        }
        return status
    }
    internal fun augmentHelperStatusV2(status: JSONObject, pairingID: String, live: () -> Boolean): JSONObject {
        if (!live() || !primarySelection.isPrimary(pairingID)) return status
        val installation = runCatching { helperInstallation() }.getOrNull() ?: return status
        if (live() && primarySelection.isPrimary(pairingID)) status.put("helperInstallationID", installation)
        return status
    }
    internal fun augmentRecipientShellStatus(status: JSONObject, pairingID: String,
        observed: Pair<Boolean, Boolean>? = null, live: () -> Boolean): JSONObject {
        val state = observed ?: if (live()) runCatching { platform.phoneAdbState(pairingID) }.getOrDefault(false to false) else false to false
        val approved = state.first && live()
        status.put("phoneAdbPaired", approved).put("phoneAdbReady", approved && state.second)
        status.optJSONObject("featureAccess")?.apply {
            val projection = CompositedCaptureProvider.ready
            put("screenProjection", projection)
            put("screen", approved && state.second || projection)
        }
        if (approved && status.optString("localADBEndpoint").endsWith(":5555"))
            status.put("localADBEndpoint", JSONObject.NULL)
        return status
    }
    companion object {
        private const val HELPER_RECEIVE_CEILING_MS=15_000L
        private const val HELPER_RECEIPT_RECOVERY_MS=5_000L
        val READ_DOMAINS = mapOf("status" to V2Domain.DEVICE, "watch" to V2Domain.DEVICE,
            "callState" to V2Domain.CALLS, "calls" to V2Domain.CALLS, "threads" to V2Domain.MESSAGES,
            "messages" to V2Domain.MESSAGES, "search" to V2Domain.MESSAGES, "messageContacts" to V2Domain.CONTACTS, "notifications" to V2Domain.NOTIFICATIONS, "contacts" to V2Domain.CONTACTS)
        private val sharedFailures = mapOf(
            "content_changed" to V2ErrorCode.SOURCE_CHANGED, "changed" to V2ErrorCode.SOURCE_CHANGED,
            "disabled" to V2ErrorCode.PERMISSION, "paused" to V2ErrorCode.PERMISSION,
            "notifications_paused_cellular" to V2ErrorCode.PERMISSION,
            "not_ringing" to V2ErrorCode.STALE_CALL, "no_active_call" to V2ErrorCode.STALE_CALL,
            "stale_revision" to V2ErrorCode.STALE_ACTION,
            "clipboard_write_failed" to V2ErrorCode.CLIPBOARD_WRITE_UNVERIFIED)
        fun v2Failure(error: Exception, capabilities: Collection<String> = emptyList()): V2ErrorCode = V2RefusalNames.readable(when {
            error is local.androidrelay.companion.relay.RelayActionJournalFailure -> when (error.reason) {
                local.androidrelay.companion.relay.RelayActionJournalFailure.Reason.UPDATE_REQUIRED -> V2ErrorCode.UPDATE_PHONE
                local.androidrelay.companion.relay.RelayActionJournalFailure.Reason.CORRUPT_FORMAT -> V2ErrorCode.CORRUPT
            }
            error is local.androidrelay.companion.sharing.RecentFolderFailure -> error.code(capabilities)
            error is SecurityException -> V2ErrorCode.PERMISSION
            else -> sharedFailures[error.message] ?: V2ErrorCode.entries.firstOrNull { it.wire == error.message && it !in setOf(
                V2ErrorCode.FOLDER_PERMISSION_LOST, V2ErrorCode.FOLDER_MISSING, V2ErrorCode.FOLDER_PROVIDER_ERROR) } ?: V2ErrorCode.UNAVAILABLE
        }, capabilities)
    }
    internal fun ack(id:String,state:String)=JSONObject().put("id",id).put("offset",0).put("state",state)
}

internal fun doppReminderPayload(payload: String): JSONObject {
    require(payload.toByteArray(Charsets.UTF_8).size <= 1_048_576) { "size" }
    return JSONObject(payload)
}
