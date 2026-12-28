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
import local.androidrelay.companion.product.ProductMedia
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
    private fun readFailed() {
        inventory.invalidate()
        NotificationListenerHealth.readFailed()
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
            if (!current()) return
            NotificationListenerHealth.readFailed()
            requestUnbind()
            RelayStartupCoordinator.restore(this, rebindNotifications = false)
            return
        }
        if (!current()) return
        settling.clear()
        inventory.invalidate()
        if (!callbacks.publish(current) { owner.set(this) }) return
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
                active.forEachIndexed { index, it ->
                    val pending = pendingPosts[it.key]
                    val approvedPost = pending != null && pending.postTime == it.postTime && NotificationRetention.approvalIsCurrent(this, pending.approval)
                    val accepted = runCatching { NotificationRetention.posted(this, entries[index], recovering = !approvedPost,
                        expectedApproval = pending?.approval.takeIf { approvedPost }, retryWhenAvailable = ::recoverRetentionPosts) }.getOrDefault(true)
                    if (!accepted && approvedPost) waiting.add(it.key)
                }
                pendingPosts.filterKeys { it !in waiting }.forEach { (key, value) -> pendingRetentionPosts.complete(key, value) }
            } ?: inventory.clear()
        } catch (_: Exception) { readFailed() }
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
        progress.reset()
        owner.compareAndSet(this, null)
        callbacks.execute {
            stopExactClears(this, "unavailable")
            inventory.clear()
            NotificationPostingApp.invalidate(null)
            if (activeInstance != null && activeInstance !== this) return@execute
            local.androidrelay.companion.product.ProductMediaObserver.stop()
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
        catch (_: Exception) { readFailed(); return true }
        if (!current() || activeInstance !== this) return true
        NotificationListenerHealth.connected(this)
        advanceExactClears(this)
        val accepted = runCatching { NotificationRetention.posted(this, next,
            retryWhenAvailable = ::recoverRetentionPosts) }.getOrDefault(true)
        if (!current() || activeInstance !== this) return accepted
        val immediate = inventory.requiresImmediatePublish(next)
        val token = if (!inventory.contains(key)) settling.hold(key, SystemClock.elapsedRealtime()) else null
        val media = if (next.preview.hasMediaSession) next.preview.appPackage else inventory.mediaPackage(key)
        val changed = inventory.put(next)
        if (media != null) ProductMedia.notificationArtworkChanged(this, media,
            mayShowCover = !next.preview.hasMediaSession || value.notification.getLargeIcon() != null)
        if (!changed) return accepted
        synchronizeSecondaryState(key)
        if (!immediate) {
            progress.changed()
            return accepted
        }
        if (token == null) {
            publishNotificationChange()
            return accepted
        }
        handler.postDelayed({ publishSettled(key, token) }, NotificationSettling.WINDOW_MILLISECONDS)
        return accepted
    }

    private val progress = NotificationProgress({ delay, publish -> handler.postDelayed(publish, delay) }, ::publishNotificationChange)

    private fun synchronizeSecondaryState(posted: String? = null) {
        val removed = EphemeralRelayState.replaceNotifications(inventory.snapshot().map { it.preview }, posted)
        for (key in removed) {
            NotificationActions.forget(key); settling.forget(key)
        }
    }

    private fun removeEntry(key: String) {
        val media = inventory.mediaPackage(key)
        inventory.remove(key)
        if (media != null) ProductMedia.notificationArtworkChanged(this, media, mayShowCover = true)
    }

    private fun publishSettled(key: String, token: Long, attempt: Int = 0) {
        enqueueChange { current -> settle(key, token, attempt, current) }
    }
    private fun settle(key: String, token: Long, attempt: Int, isCurrent: () -> Boolean) {
        if (activeInstance !== this || !observationAllowed() || !observationDemand.enabled || !settling.readyToVerify(key, token, SystemClock.elapsedRealtime())) return
        var verified = true
        val next = try {
            val current = (getActiveNotifications(arrayOf(key)) ?: error("unavailable")).firstOrNull()
            current?.takeIf { it.packageName != packageName && NotificationMetadata.eligible(it) }?.let(::entry)
        } catch (_: Exception) {
            readFailed()
            if (attempt < 3) {
                handler.postDelayed({ publishSettled(key, token, attempt + 1) }, 250L shl attempt)
                return
            }
            verified = false
            null
        }
        if (!isCurrent() || activeInstance !== this) return
        if (next == null) {
            removeEntry(key)
            NotificationActions.forget(key)
            EphemeralRelayState.removeNotification(key)
        } else inventory.put(next)
        val released = settling.release(key, token)
        synchronizeSecondaryState()
        if (!released) return
        if (verified) NotificationListenerHealth.connected(this)
        publishNotificationChange()
    }

    override fun onNotificationRemoved(notification: StatusBarNotification?) {
        notification?.key?.let(pendingRetentionPosts::forget)
        enqueueChange { current -> removed(notification, current) }
    }
    private fun removed(notification: StatusBarNotification?, current: () -> Boolean) {
        if (activeInstance !== this || notification?.packageName == packageName || !observationAllowed() || !observationDemand.enabled) return
        notification?.key?.let {
            removeEntry(it)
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
        if (local.androidrelay.companion.product.NotificationNetworkPolicy.announces(
                local.androidrelay.companion.product.ProductSettings(this).notificationUpdatesPaused,
                local.androidrelay.companion.relay.RelayPhoneSessions::hasNearbyMac)) {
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

    private fun preview(value: StatusBarNotification, info: android.content.pm.ApplicationInfo?): NotificationPreview {
        val extras = value.notification.extras
        val sourceProfile = NotificationSourceProfile.read(this, value)
        val profile = sourceProfile.id.takeIf { sourceProfile.isCurrent == false }
        val app = NotificationPostingApp.resolve(this, value.packageName, profile) { info }
        val body = NotificationMetadata.text(extras.getCharSequence(Notification.EXTRA_TEXT), 4096)
        val name = NotificationPostingApp.name(value.packageName, app?.name,
            extras.getCharSequence("android.substName") ?: info?.nonLocalizedLabel)
        val title = NotificationMetadata.text(extras.getCharSequence(Notification.EXTRA_TITLE), 512)
        val fields = NotificationMetadata.fields(value)
        return NotificationPreview(
            key = value.key,
            sourceProfileID = sourceProfile.id, sourceIsCurrentProfile = sourceProfile.isCurrent, sourceProfileKind = sourceProfile.kind,
            appPackage = value.packageName,
            appName = name,
            category = value.notification.category,
            hasMessages = extras.containsKey(Notification.EXTRA_MESSAGES),
            appPart = app?.part,
            hasMediaSession = extras.containsKey(Notification.EXTRA_MEDIA_SESSION),
            title = NotificationPostingApp.sender(value.packageName, title, name),
            body = body,
            hiddenByAndroid = NotificationMetadata.hiddenByAndroid(body),
            postedAtEpochMilliseconds = value.postTime,
            isClearable = value.isClearable,
            canDismiss = NotificationDismissalPolicy.canDismiss(Build.VERSION.SDK_INT, value.notification.flags),
            canDismissAll = false,
            hasExpandedContent = NotificationDetails.hasExpandedContent(value.notification),
            isOngoing = value.isOngoing,
            usesChronometer = extras.getBoolean(Notification.EXTRA_SHOW_CHRONOMETER, false),
            fieldsV2 = fields,
            ownReply = NotificationDetails.ownReply(value.notification),
            incomingRevision = NotificationMetadata.incomingRevision(value.key, fields.logicalRevision),
            groupAlertBehavior = when (value.notification.groupAlertBehavior) {
                Notification.GROUP_ALERT_SUMMARY -> "summary"; Notification.GROUP_ALERT_CHILDREN -> "children"; else -> "all"
            },
        )
    }

    @Suppress("DEPRECATION")
    private fun entry(value: StatusBarNotification): NotificationInventory.Entry {
        val app = value.notification.extras.getParcelable<android.content.pm.ApplicationInfo>("android.appInfo")
            ?.takeIf { it.packageName == value.packageName }
        val notification = value.notification
        val preview = preview(value, app)
        val progress = notification.category != Notification.CATEGORY_MESSAGE && !preview.hasMessages &&
            (notification.category == Notification.CATEGORY_PROGRESS || notification.extras.getInt(Notification.EXTRA_PROGRESS_MAX) > 0 ||
                notification.extras.getBoolean(Notification.EXTRA_PROGRESS_INDETERMINATE))
        val targets = if (progress) mutableListOf<NotificationActions.Target>() else null
        return NotificationInventory.Entry(preview, dismissalItem(value), NotificationActions.describe(value, targets).toString(), progress, targets).apply {
            iconOrigin = NotificationInventory.IconOrigin(value.user, app)
        }
    }

    companion object {
        private val owner = java.util.concurrent.atomic.AtomicReference<RelayNotificationListenerService>()
        private val activeInstance get() = owner.get()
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

        internal fun iconOrigin(packageName: String, profile: String?) =
            activeInstance?.inventory?.iconOrigin(packageName, profile)

        internal fun webIcon(pkg: String, profile: String?): Pair<Long, android.graphics.drawable.Drawable>? {
            val service = activeInstance ?: return null
            val entry = service.inventory.snapshot().firstOrNull {
                val n = it.preview
                n.appPackage == pkg && (if (profile == null) n.sourceIsCurrentProfile == true else n.sourceProfileID == profile)
            } ?: return null
            val value = try {
                service.getActiveNotifications(arrayOf(entry.preview.key))?.firstOrNull()
            } catch (_: SecurityException) { null } ?: return null
            val image = NotificationPostingApp.postedIcon(service, value.notification) ?: return null
            val icon = if (entry.preview.sourceIsCurrentProfile == true) image else service.packageManager.getUserBadgedIcon(image, value.user)
            return value.postTime to icon
        }

        internal fun holdsWholeList(): Boolean = activeInstance?.inventory?.whole == true &&
            NotificationListenerHealth.state == NotificationListenerHealth.State.CONNECTED

        fun freeze(): List<Pair<NotificationPreview, org.json.JSONArray>> {
            val service = activeInstance ?: error("permission")
            if (holdsWholeList()) {
                advanceExactClears(service)
                val held = checkNotNull(snapshot()) { "permission" }
                if (held.second) return held.first
            }
            val verifiedHolds = settling.verifiableTokens(SystemClock.elapsedRealtime())
            val entries = service.callbacks.read {
                check(activeInstance === service) { "permission" }
                service.inventory.invalidate()
                val active = service.readActiveNotifications().filter { it.packageName != service.packageName && NotificationMetadata.eligible(it) }
                check(active.size <= 10_000) { "size" }
                val entries = active.map(service::entry)
                check(activeInstance === service) { "permission" }
                if (service.observationDemand.enabled) {
                    service.inventory.replace(entries)
                    if (service.inventory.whole) service.synchronizeSecondaryState()
                }
                entries
            }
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
            val expire = Runnable {
                synchronized(this) {
                    if (exactClears.remove(request.requestID, work)) work.completion.completeExceptionally(IllegalStateException("unavailable"))
                }
            }
            service.handler.postDelayed(expire, NotificationOperationJournal.RETENTION_MS)
            work.completion.whenComplete { _, _ -> service.handler.removeCallbacks(expire) }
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
            val waiting = exactClears.values.filter { it.service === service }
            if (waiting.isEmpty()) return
            fun read() = service.readActiveNotifications().filter { it.packageName != service.packageName && NotificationMetadata.eligible(it) }
            fun rows(active: List<StatusBarNotification>, single: Boolean): List<NotificationExactClear.Current> {
                val bulk = if (single) null else NotificationDismissals.keysForAll(active.map(service::dismissalItem)).toSet()
                return active.map { value ->
                    val fields = NotificationMetadata.fields(value)
                    NotificationExactClear.Current(NotificationWireIdentity.encode(value.key), fields.logicalRevision,
                        bulk?.contains(value.key) ?: service.dismissalItem(value).canDismiss, fields.groupKey, fields.groupSummary)
                }
            }
            val active by lazy(LazyThreadSafetyMode.NONE) { read() }
            val single by lazy(LazyThreadSafetyMode.NONE) { rows(active, true) }
            val batch by lazy(LazyThreadSafetyMode.NONE) { rows(active, false) }
            for (work in waiting) {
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
                    operation.advance(read = { fresh ->
                        if (fresh) rows(read(), work.single) else if (work.single) single else batch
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
                    check(mayContinue()) { "permission" }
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

        internal fun snapshot(): Pair<List<Pair<NotificationPreview, org.json.JSONArray>>, Boolean>? {
            val service = activeInstance ?: return null
            NotificationSensitiveAccess.prepareRead(service)
            val (entries, whole) = synchronized(service.inventory) { service.inventory.snapshot() to holdsWholeList() }
            val values = entries.filterNot { settling.withholds(it.preview.key) }
                .map { it.preview to org.json.JSONArray(it.actions) }
            return (values to whole).takeIf { activeInstance === service }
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
                !expected.summary || service.readActiveNotifications().none { it.key != key && it.groupKey == first.groupKey }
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
            val keys = service.inventory.mediaKeys(packageName)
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
        fun detail(id: String, fieldsV2: Boolean = false, allowSensitiveContent: Boolean = false, revision: String = "", me: String = ""): org.json.JSONObject {
            val service = activeInstance ?: error("permission")
            NotificationSensitiveAccess.prepareRead(service)
            val value = service.findNotification(id) ?: error("stale_action")
            check(revision.isEmpty() || NotificationMetadata.fields(value).logicalRevision == revision) { "stale_action" }
            val generation = NotificationPrivacySettings.generation
            val result = NotificationDetails.read(service, value, fieldsV2, allowSensitiveContent, me)
            check(generation == NotificationPrivacySettings.generation) { "source_changed" }
            check(activeInstance === service) { "permission" }
            return result
        }
    }
}
