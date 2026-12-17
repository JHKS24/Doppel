import AndroidRelayCore
import Combine
import Foundation

extension ProductRoot {
    var contentDownloadDecision: ContentDownloadPolicy.Decision {
        var effective = preferences.policy
        if let phonePolicy = service.status?.contentSyncPolicy {
            effective.automaticContentSync = effective.automaticContentSync && phonePolicy.automaticContentSync
            effective.allowCellularContentSync =
                effective.allowCellularContentSync && phonePolicy.allowCellularContentSync
            effective.allowMeteredContentSync = effective.allowMeteredContentSync && phonePolicy.allowMeteredContentSync
        }
        return ContentDownloadPolicy.decision(
            policy: effective, connected: service.isConnected,
            internet: service.activeTransport == .mobileData, phoneNetwork: service.status?.networkKind,
            phoneMetered: service.status?.isMetered, macExpensive: service.isExpensiveNetwork)
    }
    var permitsAutomaticContentDownloads: Bool { contentDownloadDecision == .allowed }

    func configureOfflineContent() {
        service.automaticContentDownloadsAllowed = { [weak self] in self?.permitsAutomaticContentDownloads == true }
        phone.permitsAutomaticContentDownloads = { [weak self] in self?.permitsAutomaticContentDownloads == true }
        recentContent.permitsAutomaticContentDownloads = { [weak self] in self?.permitsAutomaticContentDownloads == true
        }
        mobileData.automaticContentDownloadsAllowed = { [weak self] in self?.permitsAutomaticContentDownloads == true }
        phone.onOfflineContentChanged = { [weak self] device, snapshot in
            self?.persistOfflineContent(device: device, phone: snapshot)
        }
        recentContent.onOfflineContentChanged = { [weak self] device, snapshot in
            self?.persistOfflineContent(device: device, recent: snapshot)
        }
        preferences.$policy.dropFirst().sink { [weak self] _ in
            Task { self?.reconcileOfflineContent() }
        }.store(in: &subscriptions)
        service.$status.sink { [weak self] _ in Task { self?.reconcileOfflineContent() } }.store(in: &subscriptions)
        service.$isExpensiveNetwork.removeDuplicates().sink { [weak self] _ in
            Task { self?.reconcileOfflineContent() }
        }.store(in: &subscriptions)
        pairings.$value.sink { [weak self] _ in Task { await self?.restoreOfflineContent() } }.store(in: &subscriptions)
    }
    func invalidateOfflineContentContext() {
        contentSyncSettings.observe(device: nil, context: nil, policy: nil, observationKey: "")
        offlineContentRecovery.invalidate()
        offlineContentEpoch = UUID()
        offlineContentHydratedDevice = nil
        offlineContentSyncKey = nil
        pendingOfflineWrites.removeAll()
        offlineContentSyncTask?.cancel()
        offlineContentSyncTask = nil
        isUpdatingOfflineContent = false
        offlineContentManualPending = false
        offlineContentRetryAfter = .distantPast
        offlineCatalogUpdateAt = .distantPast
    }
    func restoreOfflineContent() async {
        guard !isPhone, let paired = pairings.main, paired.cleanupPending != true,
            let device = paired.deviceID, offlineContentHydratedDevice != device
        else { return }
        let epoch = offlineContentEpoch
        let current: @MainActor @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return epoch == self.offlineContentEpoch && self.pairings.main?.deviceID == device
                && self.pairings.main?.cleanupPending != true
        }
        var restoredSnapshot = false
        await offlineContentRecovery.restore(
            device: device, epoch: epoch, current: current,
            load: { [weak self] in
                guard let self else { throw CancellationError() }
                await self.offlineContentWriteTask?.value
                guard current(), !Task.isCancelled else { throw CancellationError() }
                return try await self.offlineContentStore.load(device: device)
            },
            publish: { [weak self] snapshot in
                guard let self else { return }
                if let snapshot {
                    restoredSnapshot = true
                    await self.phone.restoreOfflineContent(snapshot.phone, device: device)
                    guard current(), !Task.isCancelled else { return }
                    self.recentContent.restoreOfflineContent(snapshot.recent, device: device)
                    self.lastOfflineUpdate = snapshot.updatedAt
                    self.phone.reconcileVisibility(self.service.status)
                }
                guard current(), !Task.isCancelled else { return }
                self.offlineContentHydratedDevice = device
                self.phone.emitOfflineContent(.init(histories: self.phone.completedOfflineHistories()), device: device)
            }, failed: { [weak self] in self?.offlineContentStatus = L10n.render("저장한 콘텐츠를 읽지 못했어요.") })
        if current() {
            if restoredSnapshot { reconcileOfflineContent() } else { scheduleOfflineContentWake() }
        }
    }
    private func scheduleOfflineContentWake() {
        guard !isPhone, let paired = pairings.main, paired.cleanupPending != true, let device = paired.deviceID else {
            offlineContentRecovery.schedule(at: nil, action: {})
            return
        }
        let epoch = offlineContentEpoch
        var deadline = offlineContentRecovery.restorationRetry(device: device, epoch: epoch)
        if !isUpdatingOfflineContent, !offlineContentRecovery.hasScheduledAutomaticUpdate,
            permitsAutomaticContentDownloads, service.status?.deviceID == device
        {
            let automatic = offlineContentRecovery.nextAutomaticWake(
                retryAfter: offlineContentRetryAfter,
                catalogUpdatedAt: offlineCatalogUpdateAt, retryPending: offlineContentSyncKey == nil)
            deadline = deadline.map { min($0, automatic) } ?? automatic
        }
        offlineContentRecovery.schedule(at: deadline) { [weak self] in
            guard let self, epoch == self.offlineContentEpoch, self.pairings.main?.deviceID == device,
                self.pairings.main?.cleanupPending != true, !Task.isCancelled
            else { return }
            await self.restoreOfflineContent()
            guard epoch == self.offlineContentEpoch, self.pairings.main?.deviceID == device,
                self.pairings.main?.cleanupPending != true, !Task.isCancelled
            else { return }
            if self.service.status?.deviceID == device,
                self.offlineContentRecovery.automaticWakeIsDue(
                    permitted: self.permitsAutomaticContentDownloads,
                    updating: self.isUpdatingOfflineContent, retryPending: self.offlineContentSyncKey == nil,
                    retryAfter: self.offlineContentRetryAfter, catalogUpdatedAt: self.offlineCatalogUpdateAt)
            {
                self.reconcileOfflineContent()
            }
        }
    }
    func persistOfflineContent(
        device: String, phone: OfflinePhoneContent? = nil, recent: [String: OfflineRecentContent]? = nil
    ) {
        guard pairings.main?.deviceID == device, pairings.main?.cleanupPending != true else { return }
        var phone = phone
        if offlineContentHydratedDevice != device, phone?.threads?.isEmpty != true {
            phone?.historiesAreAuthoritative = false
        }
        pendingOfflineWrites.append((device, .init(phone: phone, recent: recent)))
        guard offlineContentWriteTask == nil else { return }
        offlineContentWriteTask = Task { [weak self] in
            guard let self else { return }
            defer { offlineContentWriteTask = nil }
            while !pendingOfflineWrites.isEmpty {
                let epoch = offlineContentEpoch
                let pending = pendingOfflineWrites
                pendingOfflineWrites = []
                guard let device = pairings.main?.deviceID, pairings.main?.cleanupPending != true else { continue }
                let changes = pending.compactMap { $0.device == device ? $0.change : nil }
                guard !changes.isEmpty else { continue }
                do {
                    let date = try await offlineContentStore.merge(device: device, changes: changes)
                    if epoch == offlineContentEpoch {
                        lastOfflineUpdate = date
                        offlineContentStorageFailed = false
                    }
                } catch {
                    if epoch == offlineContentEpoch {
                        offlineContentStorageFailed = true
                        offlineContentStatus = L10n.render("콘텐츠를 저장하지 못했어요.")
                    }
                }
            }
        }
    }
    func reconcileOfflineContent() {
        guard !isPhone else { return }
        defer { scheduleOfflineContentWake() }
        reconcileContentSyncSettings()
        let p = preferences.policy
        let status = service.status
        recentContent.reconcileOfflinePermissions(
            photos: p.permits(.photos) && status?.policy["photos"] != false,
            files: p.permits(.files) && status?.policy["files"] != false)
        let allowed = permitsAutomaticContentDownloads
        if allowed != offlineContentPolicyWasAllowed {
            offlineContentPolicyWasAllowed = allowed
            Task { await mobileData.resourceActivityChanged() }
            if allowed { recentContent.connectivityReturned() }
        }
        guard !isUpdatingOfflineContent else {
            if !allowed { offlineContentSyncTask?.cancel() }
            return
        }
        switch contentDownloadDecision {
        case .allowed: offlineContentStatus = L10n.render("자동 업데이트 켜짐")
        case .disabled: offlineContentStatus = L10n.render("자동 업데이트 꺼짐")
        case .disconnected: offlineContentStatus = L10n.render("연결되면 업데이트")
        case .cellular: offlineContentStatus = L10n.render("폰 데이터에서 자동 업데이트 대기")
        case .metered: offlineContentStatus = L10n.render("데이터 제한 네트워크에서 자동 업데이트 대기")
        case .unknown: offlineContentStatus = L10n.render("네트워크 확인 중")
        }
        guard allowed, let status, pairings.main?.deviceID == status.deviceID else {
            offlineContentSyncKey = nil
            return
        }
        let key =
            "\(status.deviceID)|\(status.subscriptionsSourceEpoch ?? "")|\(status.messageRevision ?? -1)|\(status.callRevision ?? -1)|\(status.contactsRevisionV2?.revision ?? "")|\(Int(offlineContentRecovery.now().timeIntervalSince1970 / 300))"
        guard !offlineContentRecovery.hasScheduledAutomaticUpdate,
            offlineContentRecovery.automaticUpdateIsDue(
                key: key, previousKey: offlineContentSyncKey,
                retryAfter: offlineContentRetryAfter, catalogUpdatedAt: offlineCatalogUpdateAt)
        else { return }
        offlineContentSyncKey = key
        let epoch = offlineContentEpoch
        let scheduled = offlineContentRecovery.beginAutomaticUpdate()
        offlineContentSyncTask = Task { [weak self] in
            guard let self else { return }
            await self.updateOfflineContent(userInitiated: false)
            guard epoch == self.offlineContentEpoch, self.offlineContentRecovery.finishAutomaticUpdate(scheduled) else {
                return
            }
            self.offlineContentSyncTask = nil
            self.scheduleOfflineContentWake()
        }
    }
    func updateOfflineContentNow() async { await updateOfflineContent(userInitiated: true) }
    private func updateOfflineContent(userInitiated: Bool) async {
        if isUpdatingOfflineContent {
            offlineContentManualPending = offlineContentManualPending || userInitiated
            return
        }
        guard service.isConnected, userInitiated || permitsAutomaticContentDownloads else { return }
        let epoch = offlineContentEpoch
        isUpdatingOfflineContent = true
        offlineContentStatus = L10n.render("콘텐츠 업데이트 중")
        await ContentDownloadExecution.$userInitiated.withValue(userInitiated) {
            await AutomaticReadExecution.$prefetch.withValue(!userInitiated) {
                let messagesAllowed = service.allows(.messages)
                let callsAllowed = service.allows(.calls)
                async let messages: Void =
                    messagesAllowed ? phone.refreshMessages(includeHistory: false, force: userInitiated) : ()
                async let calls: Void = callsAllowed ? phone.refreshCalls(force: userInitiated) : ()
                async let contacts: Void =
                    (callsAllowed || messagesAllowed) ? phone.refreshContacts(force: userInitiated) : ()
                if userInitiated || offlineContentRecovery.now().timeIntervalSince(offlineCatalogUpdateAt) >= 300 {
                    for kind in [ProductRecentKind.photos, .files] {
                        guard epoch == offlineContentEpoch, !Task.isCancelled else { return }
                        guard service.allows(kind == .photos ? .photos : .files),
                            offlineContentRecovery.catalogIsDue(kind.rawValue, userInitiated: userInitiated)
                        else { continue }
                        await recentContent.refresh(kind, keepingLoaded: true)
                        if epoch == offlineContentEpoch, !Task.isCancelled, recentContent.loadErrors[kind] == nil {
                            offlineContentRecovery.catalogSucceeded(kind.rawValue)
                        }
                        if kind == .photos { await recentContent.warmAfterConnection() }
                    }
                    if !Task.isCancelled, recentContent.loadErrors.isEmpty {
                        offlineCatalogUpdateAt = offlineContentRecovery.now()
                    }
                }
                await messages
                await calls
                await contacts
            }
        }
        guard epoch == offlineContentEpoch else { return }
        await offlineContentWriteTask?.value
        guard epoch == offlineContentEpoch else { return }
        isUpdatingOfflineContent = false
        let failed =
            (service.allows(.messages) && phone.threadsLoadState == .failed)
            || (service.allows(.calls) && phone.callsLoadState == .failed)
            || phone.contactsLoadState == .failed
            || !recentContent.loadErrors.isEmpty || offlineContentStorageFailed
        if failed || Task.isCancelled {
            offlineContentSyncKey = nil
            offlineContentRetryAfter = offlineContentRecovery.now().addingTimeInterval(30)
            offlineContentStatus = Task.isCancelled ? L10n.render("자동 업데이트 대기") : L10n.render("일부 콘텐츠를 업데이트하지 못했어요.")
        } else {
            offlineContentStatus = L10n.render("저장된 콘텐츠 사용 가능")
        }
        scheduleOfflineContentWake()
        if offlineContentManualPending {
            offlineContentManualPending = false
            Task { [weak self] in await self?.updateOfflineContentNow() }
        }
    }
}
