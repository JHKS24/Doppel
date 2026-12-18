package local.androidrelay.companion.notifications

import android.app.Notification
import android.graphics.drawable.Icon
import android.media.session.MediaSession
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import local.androidrelay.companion.EphemeralRelayState
import local.androidrelay.companion.NotificationPreview
import local.androidrelay.companion.product.ProductSignals
import local.androidrelay.companion.relay.RelayStartupCoordinator

class RelayNotificationListenerService : NotificationListenerService() {
    private val handler = Handler(Looper.getMainLooper())
    private val callbacks = NotificationCallbackQueue()
    private val pendingRetentionPosts = NotificationPostedRecovery<NotificationRetention.PostedApproval>()
    private val retentionRecoveryQueued = java.util.concurrent.atomic.AtomicBoolean()
    private val inventory = NotificationInventory()
    private val observationDemand = NotificationObservationDemand()
    private fun observationAllowed() = local.androidrelay.companion.product.ProductSettings(this).allows("notifications")
    private val reconcileDemand = Runnable {
        callbacks.execute { current ->
            if (!current() || activeInstance !== this || !observationDemand.update(observationAllowed())) return@execute
            if (observationDemand.enabled) connected(current)
            else {
                stopExactClears(this, "permission")
                inventory.clear(); settling.clear(); NotificationActions.clear()
                EphemeralRelayState.replaceNotifications(emptyList())
            }
        }
    }
    private val settingsChanged: () -> Unit = {
        handler.removeCallbacks(reconcileDemand); handler.post(reconcileDemand); Unit
    }
    override fun onCreate() {
        super.onCreate()
        ProductSignals.addListener(settingsChanged)
    }
    private val appNames = object : android.util.LruCache<String, String>(128) {
        override fun create(packageName: String): String = try {
            val info = packageManager.getApplicationInfo(packageName, 0)
            packageManager.getApplicationLabel(info).toString().take(200)
        } catch (_: Exception) { packageName.substringAfterLast('.') }
    }
    private fun readActiveNotifications(): Array<out StatusBarNotification> {
        local.androidrelay.companion.product.ProductReadMetrics.notificationInventory.incrementAndGet()
        return activeNotifications ?: error("unavailable")
    }

    private fun findNotification(id: String): StatusBarNotification? =
        if (NotificationWireIdentity.opaque(id)) readActiveNotifications().firstOrNull { NotificationWireIdentity.encode(it.key) == id }
        else (getActiveNotifications(arrayOf(id)) ?: error("unavailable")).firstOrNull { it.key == id }

    override fun onListenerConnected() {
        super.onListenerConnected()
        if (local.androidrelay.companion.product.ProductSettings(this).off) { runCatching { requestUnbind() }; return }
        callbacks.execute(::connected)
    }

    private fun connected(current: () -> Boolean) = connected(current, recoveringPosted = false)
    private fun connected(current: () -> Boolean, recoveringPosted: Boolean) {
        if (recoveringPosted) retentionRecoveryQueued.set(false)
        try { NotificationMetadata.initialize(this); NotificationPrivacySettings(this).also { check(!NotificationPrivacySettings.readFailure) { "notification_privacy_storage" } } }
        catch (_: Exception) {
            NotificationListenerHealth.readFailed()
            RelayStartupCoordinator.restore(this, rebindNotifications = false)
            return
        }
        if (!current()) return
        settling.clear()
        if (!callbacks.publish(current) { activeInstance = this }) return
        NotificationListenerHealth.connected(this)
        observationDemand.update(observationAllowed())
        try {
            observationDemand.collect {
                runCatching { NotificationRetention.preparePostedRecovery(this) }
                val pendingPosts = if (recoveringPosted) pendingRetentionPosts.snapshot() else emptyMap()
                val active = readActiveNotifications().filter { it.packageName != packageName && NotificationMetadata.eligible(it) }
                NotificationMetadata.retain(active.map { it.key }.toSet())
                NotificationActions.retain(active.map { it.key }.toSet())
                val entries = active.map(::entry)
                if (!current()) return@collect
                inventory.replace(entries)
                val waiting = mutableSetOf<String>()
                active.forEach {
                    val pending = pendingPosts[it.key]
                    val approvedPost = pending != null && pending.postTime == it.postTime && NotificationRetention.approvalIsCurrent(this, pending.approval)
                    val accepted = runCatching { NotificationRetention.posted(this, it, preview(it), recovering = !approvedPost,
                        expectedApproval = pending?.approval.takeIf { approvedPost }, retryWhenAvailable = ::recoverRetentionPosts) }.getOrDefault(true)
                    if (!accepted && approvedPost) waiting.add(it.key)
                }
                pendingPosts.filterKeys { it !in waiting }.forEach { (key, value) -> pendingRetentionPosts.complete(key, value) }
            } ?: inventory.clear()
        } catch (_: Exception) { NotificationListenerHealth.readFailed() }
        if (!current()) return
        EphemeralRelayState.replaceNotifications(
            inventory.snapshot().map { it.preview },
        )
        if (!current()) return
        local.androidrelay.companion.product.ProductMediaObserver.start(this)
        ProductSignals.notificationsChanged()
        RelayStartupCoordinator.restore(this, rebindNotifications = false)
    }

    override fun onListenerDisconnected() {
        deactivate()
        super.onListenerDisconnected()
    }

    private fun deactivate() {
        callbacks.invalidate()
        pendingRetentionPosts.clear()
        retentionRecoveryQueued.set(false)
        handler.removeCallbacksAndMessages(null)
        stopExactClears(this, "unavailable")
        if (activeInstance === this) {
            activeInstance = null
            local.androidrelay.companion.product.ProductMediaObserver.stop()
        }
        callbacks.execute {
            if (activeInstance != null && activeInstance !== this) return@execute
            inventory.clear()
            appNames.evictAll()
            settling.clear()
            NotificationActions.clear()
            EphemeralRelayState.replaceNotifications(emptyList())
            ProductSignals.notificationsChanged()
            NotificationListenerHealth.disconnected(this)
            NotificationRetention.listenerClosed()
            if (!local.androidrelay.companion.product.ProductPermissions.hasNotificationAccess(this)) NotificationRetention.suspend(this)
        }
    }

    override fun onDestroy() {
        ProductSignals.removeListener(settingsChanged)
        super.onDestroy()
        deactivate()
        callbacks.close()
    }

    override fun onNotificationPosted(notification: StatusBarNotification?) {
        val value = notification ?: return
        val approval = if (value.packageName != packageName && NotificationMetadata.eligible(value) && observationAllowed())
            NotificationRetention.postedApproval(this, value) else null
        val pending = try { pendingRetentionPosts.record(value.key, value.postTime, approval) }
        catch (_: IllegalStateException) { approval?.let(NotificationRetention::recoveryFailed); null }
        enqueueChange { current ->
            if (posted(value, current) && current()) pendingRetentionPosts.complete(value.key, pending)
        }
    }

    private fun recoverRetentionPosts() {
        if (activeInstance !== this || !retentionRecoveryQueued.compareAndSet(false, true)) return
        enqueueChange { current -> connected(current, recoveringPosted = true) }
    }

    private fun enqueueChange(work: (() -> Boolean) -> Unit) {
        if (callbacks.execute(work)) return
        callbacks.invalidate()
        callbacks.execute { current -> connected(current, recoveringPosted = true) }
    }

    private fun posted(value: StatusBarNotification, current: () -> Boolean): Boolean {
        if (activeInstance !== this || value.packageName == packageName || !observationAllowed()) return true
        val key = value.key
        if (!NotificationMetadata.eligible(value)) {
            removed(value, current); return true
        }
        val next = try { observationDemand.collect { entry(value) } ?: return true }
        catch (_: Exception) { NotificationListenerHealth.readFailed(); return true }
        if (!current() || activeInstance !== this) return true
        NotificationListenerHealth.connected(this)
        advanceExactClears(this)
        val accepted = runCatching { NotificationRetention.posted(this, value, next.preview,
            retryWhenAvailable = ::recoverRetentionPosts) }.getOrDefault(true)
        if (!current() || activeInstance !== this) return accepted
        val immediate = inventory.requiresImmediatePublish(next)
        val token = if (!inventory.contains(key)) settling.hold(key, SystemClock.elapsedRealtime()) else null
        if (!inventory.put(next)) return accepted
        EphemeralRelayState.receiveNotification(next.preview)
        synchronizeSecondaryState()
        if (!immediate) {
            if (!handler.hasCallbacks(progressPublish)) handler.postDelayed(progressPublish, 2_000)
            return accepted
        }
        if (token == null) {
            publishNotificationChange()
            return accepted
        }
        handler.postDelayed({ publishSettled(key, token) }, NotificationSettling.WINDOW_MILLISECONDS)
        return accepted
    }

    private val progressPublish = Runnable { publishNotificationChange() }

    private fun synchronizeSecondaryState() {
        val values = inventory.snapshot()
        val keys = values.map { it.preview.key }.toSet()
        EphemeralRelayState.notificationSnapshot().filter { it.key !in keys }.forEach {
            NotificationActions.forget(it.key); settling.forget(it.key)
        }
        EphemeralRelayState.replaceNotifications(values.map { it.preview })
    }

    private fun publishSettled(key: String, token: Long, attempt: Int = 0) {
        enqueueChange { current -> settle(key, token, attempt, current) }
    }
    private fun settle(key: String, token: Long, attempt: Int, isCurrent: () -> Boolean) {
        if (activeInstance !== this || !observationAllowed() || !observationDemand.enabled || !settling.readyToVerify(key, token, SystemClock.elapsedRealtime())) return
        val current = try { (getActiveNotifications(arrayOf(key)) ?: error("unavailable")).firstOrNull() }
        catch (_: Exception) {
            NotificationListenerHealth.readFailed()
            if (attempt < 3) handler.postDelayed({ publishSettled(key, token, attempt + 1) }, 250L shl attempt)
            return
        }
        if (!isCurrent() || activeInstance !== this) return
        if (current == null) {
            inventory.remove(key)
            EphemeralRelayState.removeNotification(key)
        } else {
            val next = try { entry(current) }
            catch (_: Exception) {
                NotificationListenerHealth.readFailed()
                if (attempt < 3) handler.postDelayed({ publishSettled(key, token, attempt + 1) }, 250L shl attempt)
                return
            }
            if (!isCurrent() || activeInstance !== this) return
            inventory.put(next)
            synchronizeSecondaryState()
        }
        if (!settling.release(key, token)) return
        NotificationListenerHealth.connected(this)
        publishNotificationChange()
    }

    override fun onNotificationRemoved(notification: StatusBarNotification?) {
        notification?.key?.let(pendingRetentionPosts::forget)
        enqueueChange { current -> removed(notification, current) }
    }
    private fun removed(notification: StatusBarNotification?, current: () -> Boolean) {
        if (activeInstance !== this || notification?.packageName == packageName || !observationAllowed() || !observationDemand.enabled) return
        notification?.key?.let {
            inventory.remove(it)
            try { NotificationMetadata.forget(it) }
            catch (_: Exception) { NotificationListenerHealth.readFailed() }
            if (!current() || activeInstance !== this) return
            settling.forget(it)
            NotificationActions.forget(it)
            EphemeralRelayState.removeNotification(it)
            advanceExactClears(this)
            publishNotificationChange()
        }
    }

    private fun publishNotificationChange() {
        if (activeInstance !== this) return
        if (!local.androidrelay.companion.product.ProductSettings(this).notificationUpdatesPaused) {
            ProductSignals.notificationsChanged()
        }
    }

    private fun dismissalItem(value: StatusBarNotification) = NotificationDismissals.Item(
        key = value.key,
        canDismiss = NotificationDismissalPolicy.canDismiss(Build.VERSION.SDK_INT, value.notification.flags),
        isMedia = value.notification.extras.containsKey(Notification.EXTRA_MEDIA_SESSION) ||
            value.notification.category == Notification.CATEGORY_TRANSPORT,
        groupKey = value.groupKey,
        isGroupSummary = value.notification.flags and Notification.FLAG_GROUP_SUMMARY != 0,
        usesChronometer = value.notification.extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER, false),
    )

    private fun preview(value: StatusBarNotification): NotificationPreview {
        val extras = value.notification.extras
        val appName = appNames.get(value.packageName)
        val sourceProfile = NotificationSourceProfile.read(this, value)
        val body = NotificationMetadata.text(extras.getCharSequence(Notification.EXTRA_TEXT), 4096)
        return NotificationPreview(
            key = value.key,
            sourceProfileID = sourceProfile.id, sourceIsCurrentProfile = sourceProfile.isCurrent,
            appPackage = value.packageName,
            appName = appName,
            title = NotificationMetadata.text(extras.getCharSequence(Notification.EXTRA_TITLE), 512),
            body = body,
            hiddenByAndroid = NotificationMetadata.hiddenByAndroid(body),
            postedAtEpochMilliseconds = value.postTime,
            isClearable = value.isClearable,
            canDismiss = NotificationDismissalPolicy.canDismiss(Build.VERSION.SDK_INT, value.notification.flags),
            canDismissAll = false,
            hasExpandedContent = NotificationDetails.hasExpandedContent(value.notification),
            isOngoing = value.isOngoing,
            usesChronometer = extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER, false),
            fieldsV2 = NotificationMetadata.fields(value),
            groupAlertBehavior = when (value.notification.groupAlertBehavior) {
                Notification.GROUP_ALERT_SUMMARY -> "summary"; Notification.GROUP_ALERT_CHILDREN -> "children"; else -> "all"
            },
        )
    }

    private fun entry(value: StatusBarNotification) = NotificationInventory.Entry(
        preview(value), dismissalItem(value), NotificationActions.describe(value).toString())

    companion object {
        @Volatile
        private var activeInstance: RelayNotificationListenerService? = null
        private val settling = NotificationSettling()
        private data class ExactClearWork(val service: RelayNotificationListenerService, val single: Boolean,
            val binding: String, val journal: NotificationOperationJournal, val operation: NotificationExactClearOperation,
            val authorized: () -> Boolean, val completion: java.util.concurrent.CompletableFuture<org.json.JSONObject> = java.util.concurrent.CompletableFuture())
        private val exactClears = linkedMapOf<String, ExactClearWork>()

        fun unbindWhileOff() { activeInstance?.let { runCatching { it.requestUnbind() } } }

        fun rebindForTrust(context: android.content.Context) {
            if (local.androidrelay.companion.product.ProductSettings(context).off) return
            activeInstance?.let { runCatching { it.requestUnbind() } }
        }

        fun invalidateAppName(packageName: String?) {
            val cache = activeInstance?.appNames ?: return
            if (packageName == null) cache.evictAll() else cache.remove(packageName)
        }

        fun freeze(): List<Pair<NotificationPreview, org.json.JSONArray>> {
            val service = activeInstance ?: error("permission")
            val verifiedHolds = settling.verifiableTokens(SystemClock.elapsedRealtime())
            val active = service.readActiveNotifications().filter { it.packageName != service.packageName && NotificationMetadata.eligible(it) }
            check(active.size <= 10_000) { "size" }
            NotificationActions.retain(active.map { it.key }.toSet())
            val entries = active.map(service::entry)
            val bulk = NotificationDismissals.keysForAll(entries.map { it.dismissal }).toSet()
            check(activeInstance === service) { "permission" }
            verifiedHolds.forEach { (key, token) -> settling.release(key, token) }
            NotificationListenerHealth.connected(service)
            advanceExactClears(service)
            return entries.filterNot { settling.withholds(it.preview.key) }.map {
                it.preview.copy(canDismissAll = it.preview.key in bulk) to org.json.JSONArray(it.actions)
            }.sortedByDescending { it.first.postedAtEpochMilliseconds }
        }

        @Synchronized fun clearExact(request: local.androidrelay.companion.protocolv2.V2ClearAllRequest, single: Boolean = false,
            authorized: () -> Boolean = { true }): org.json.JSONObject {
            require(!single || request.items.size == 1)
            val service = activeInstance ?: error("permission")
            val prefs = service.getSharedPreferences("notification-exact-clear.v2", MODE_PRIVATE)
            val progress = service.getSharedPreferences("notification-exact-clear-progress.v2", MODE_PRIVATE)
            val journal = NotificationOperationJournal.forPreferences(prefs, progress)
            val binding = local.androidrelay.companion.relay.RelayObservations.publisher.sourceEpoch +
                (if (single) "\u0000single\u0000" else "\u0000") + request.toMap().toString()
            exactClears[request.requestID]?.let {
                check(it.binding == binding) { "stale_action" }
                advanceExactClears(service)
                if (it.completion.isDone) return completedExactResult(it)
                throw NotificationClearPending(it.completion)
            }
            val initial = NotificationExactClearOperation(request).checkpoint()
            val saved = journal.execute(request.requestID, binding, initial) { initial }
            if (!saved.optBoolean("pending")) return saved
            val work = ExactClearWork(service, single, binding, journal, NotificationExactClearOperation(request, saved), authorized)
            exactClears[request.requestID] = work
            advanceExactClears(service)
            if (work.completion.isDone) return completedExactResult(work)
            throw NotificationClearPending(work.completion)
        }

        private fun completedExactResult(work: ExactClearWork): org.json.JSONObject = try { work.completion.join() }
            catch (error: java.util.concurrent.CompletionException) { throw (error.cause ?: error) }

        @Synchronized private fun stopExactClears(service: RelayNotificationListenerService, reason: String) {
            exactClears.values.filter { it.service === service }.forEach {
                exactClears.remove(it.operation.request.requestID)
                it.completion.completeExceptionally(IllegalStateException(reason))
            }
        }

        @Synchronized private fun advanceExactClears(service: RelayNotificationListenerService) {
            for (work in exactClears.values.filter { it.service === service }) {
                val operation = work.operation
                fun mayContinue() = activeInstance === service && work.authorized() &&
                    service.observationAllowed() && !Thread.currentThread().isInterrupted
                if (!mayContinue()) {
                    exactClears.remove(operation.request.requestID)
                    work.completion.completeExceptionally(IllegalStateException("permission"))
                    continue
                }
                fun persist() = work.journal.updatePending(operation.request.requestID, work.binding, operation.checkpoint())
                try {
                    operation.advance(read = {
                        val active = service.readActiveNotifications().filter { it.packageName != service.packageName && NotificationMetadata.eligible(it) }
                        val bulk = NotificationDismissals.keysForAll(active.map(service::dismissalItem)).toSet()
                        active.map { value ->
                            val fields = NotificationMetadata.fields(value)
                            NotificationExactClear.Current(NotificationWireIdentity.encode(value.key), fields.logicalRevision,
                                if (work.single) service.dismissalItem(value).canDismiss else value.key in bulk,
                                fields.groupKey, fields.groupSummary)
                        }
                    }, mayContinue = ::mayContinue, persist = ::persist, cancel = { expected, beforeCancel ->
                    var sourceKey: String? = null
                    var sourceGroup: String? = null
                    NotificationExactClear.requestCurrent(expected, readTarget = {
                        val fresh = service.findNotification(expected.id)
                        fresh?.takeIf { mayContinue() }?.let {
                            sourceKey = it.key
                            sourceGroup = it.groupKey
                            val fields = NotificationMetadata.fields(it)
                            val item = service.dismissalItem(it)
                            NotificationExactClear.Current(NotificationWireIdentity.encode(it.key), fields.logicalRevision,
                                it.packageName != service.packageName && NotificationMetadata.eligible(it) &&
                                    (if (work.single) item.canDismiss else it.key in NotificationDismissals.keysForAll(listOf(item))), fields.groupKey, fields.groupSummary)
                        }
                    }, mayContinue = ::mayContinue, groupPermits = {
                        !expected.summary || run {
                            val active = service.readActiveNotifications().map(service::dismissalItem)
                            expected.id in NotificationDismissals.keysForAll(active).map(NotificationWireIdentity::encode) && active.none {
                                it.groupKey == sourceGroup && NotificationWireIdentity.encode(it.key) != expected.id
                            }
                        }
                    }, beforeCancel = beforeCancel, cancelAndConfirm = { id ->
                        service.cancelNotification(checkNotNull(sourceKey))
                        service.findNotification(id) == null
                    })
                    })
                    persist()
                    if (operation.complete) {
                        exactClears.remove(operation.request.requestID)
                        work.completion.complete(operation.snapshot())
                    }
                } catch (error: Exception) {
                    exactClears.remove(operation.request.requestID)
                    work.completion.completeExceptionally(error)
                }
            }
        }

        fun dismiss(key: String): Boolean {
            val service = activeInstance ?: return false
            val current = service.findNotification(key) ?: return true
            check(current.packageName != service.packageName && NotificationMetadata.eligible(current)) { "permission" }
            check(NotificationDismissalPolicy.canDismiss(Build.VERSION.SDK_INT, current.notification.flags)) { "unsupported" }
            service.cancelNotification(current.key)
            ProductSignals.changed()
            return true
        }

        fun dismissAll(requestID: String): Int {
            require(java.util.UUID.fromString(requestID).toString().equals(requestID, true))
            val service = activeInstance ?: error("permission")
            return NotificationDismissals.requestAll(
                requestID = requestID,
                active = { service.readActiveNotifications()
                    .filter { it.packageName != service.packageName && NotificationMetadata.eligible(it) }
                    .map(service::dismissalItem) },
                reserve = { id, count ->
                    val store = service.getSharedPreferences("notification-dismiss-receipts.v1", MODE_PRIVATE)
                    if (store.contains(id)) false else {
                        val edit = store.edit()
                        if (store.all.size >= 256) store.all.keys.take(64).forEach { edit.remove(it) }
                        check(edit.putInt(id, count).commit()) { "unavailable" }
                        true
                    }
                },
                cancel = { keys -> service.cancelNotifications(keys.toTypedArray()) }
            ).also { ProductSignals.changed() }
        }

        fun snapshot(): List<Pair<NotificationPreview, org.json.JSONArray>>? {
            val service = activeInstance ?: return null
            NotificationSensitiveAccess.prepareRead(service)
            val values = service.inventory.snapshot()
                .filterNot { settling.withholds(it.preview.key) }
                .map { it.preview to org.json.JSONArray(it.actions) }
            return values.takeIf { activeInstance === service }
        }

        fun isConnected(): Boolean = activeInstance != null

        internal fun cancelRetained(key: String, revision: String, profile: String, permitted: () -> Boolean): String {
            val service = activeInstance ?: return "failed"
            val deadline = SystemClock.elapsedRealtime() + 2000
            fun current() = activeInstance === service && SystemClock.elapsedRealtime() < deadline && permitted() && !Thread.currentThread().isInterrupted
            if (!current()) return "failed"
            val first = (service.getActiveNotifications(arrayOf(key)) ?: error("unavailable")).firstOrNull { it.key == key } ?: return "alreadyAbsent"
            val fields = NotificationMetadata.fields(first)
            if (fields.logicalRevision != revision || NotificationSourceProfile.read(service, first).id != profile) return "stale"
            val expected = NotificationExactClear.Current(key, revision,
                NotificationMetadata.eligible(first) && NotificationDismissalPolicy.canDismiss(Build.VERSION.SDK_INT, first.notification.flags),
                fields.groupKey, fields.groupSummary)
            val result = NotificationExactClear.cancelCurrent(expected, readTarget = {
                (service.getActiveNotifications(arrayOf(key)) ?: error("unavailable")).firstOrNull { it.key == key }?.let {
                    val next = NotificationMetadata.fields(it)
                    NotificationExactClear.Current(it.key, next.logicalRevision,
                        NotificationSourceProfile.read(service, it).id == profile && NotificationMetadata.eligible(it) &&
                            NotificationDismissalPolicy.canDismiss(Build.VERSION.SDK_INT, it.notification.flags), next.groupKey, next.groupSummary)
                }
            }, mayContinue = ::current, groupPermits = {
                !expected.summary || service.readActiveNotifications().none { it.key != key && it.groupKey == expected.group }
            }, cancelAndConfirm = { id ->
                service.cancelNotification(id)
                var absent = false
                repeat(5) {
                    if (current()) {
                        val active = service.getActiveNotifications(arrayOf(id)) ?: error("unavailable")
                        if (active.none { it.key == id }) absent = true
                        if (!absent) Thread.sleep(10)
                    }
                }
                absent
            })
            return when (result) {
                local.androidrelay.companion.protocolv2.V2ClearOutcome.DISMISSED -> "suppressed"
                local.androidrelay.companion.protocolv2.V2ClearOutcome.ALREADY_ABSENT -> "alreadyAbsent"
                local.androidrelay.companion.protocolv2.V2ClearOutcome.STALE -> "stale"
                local.androidrelay.companion.protocolv2.V2ClearOutcome.NOT_CLEARABLE -> "notClearable"
                else -> "failed"
            }
        }

        fun mediaArtwork(packageName: String, token: MediaSession.Token): Icon? {
            val service = activeInstance ?: return null
            val keys = service.inventory.snapshot().filter { it.preview.appPackage == packageName }
                .map { it.preview.key }.toTypedArray()
            if (keys.isEmpty()) return null
            return service.getActiveNotifications(keys).orEmpty().asSequence()
                .sortedByDescending { it.postTime }
                .firstOrNull {
                    val extras = it.notification.extras
                    val owner = if (Build.VERSION.SDK_INT >= 33)
                        extras.getParcelable(Notification.EXTRA_MEDIA_SESSION, MediaSession.Token::class.java)
                    else @Suppress("DEPRECATION") extras.getParcelable<MediaSession.Token>(Notification.EXTRA_MEDIA_SESSION)
                    owner == token
                }?.notification?.getLargeIcon()
        }

        fun actions(key: String): org.json.JSONArray {
            val value = activeInstance?.inventory?.snapshot()?.firstOrNull { NotificationWireIdentity.encode(it.preview.key) == key }
            return value?.let { org.json.JSONArray(it.actions) } ?: org.json.JSONArray()
        }
        fun performAction(parameters: org.json.JSONObject, fieldsV2: Boolean = false): org.json.JSONObject {
            val service = activeInstance ?: error("permission")
            return NotificationActions.perform(service, parameters, fieldsV2,
                lookup = { service.findNotification(parameters.getString("id")) },
                afterOpen = { opened ->
                    val current = (service.getActiveNotifications(arrayOf(opened.key)) ?: error("unavailable")).firstOrNull { it.key == opened.key }
                    if (current != null && NotificationActions.sameOpenAction(opened, current) &&
                        NotificationDismissalPolicy.shouldCancelAfterOpen(Build.VERSION.SDK_INT, current.notification.flags)) {
                        service.cancelNotification(current.key)
                    }
                }).also { ProductSignals.changed() }
        }
        fun detail(id: String, fieldsV2: Boolean = false, allowSensitiveContent: Boolean = false): org.json.JSONObject {
            val service = activeInstance ?: error("permission")
            NotificationSensitiveAccess.prepareRead(service)
            val value = service.findNotification(id) ?: error("stale_action")
            val generation = NotificationPrivacySettings.generation
            val result = NotificationDetails.read(service, value, fieldsV2, allowSensitiveContent)
            check(generation == NotificationPrivacySettings.generation) { "source_changed" }
            check(activeInstance === service) { "permission" }
            return result
        }
    }
}
