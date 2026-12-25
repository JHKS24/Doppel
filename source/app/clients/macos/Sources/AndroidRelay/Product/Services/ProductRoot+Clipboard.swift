import AndroidRelayCore
import AppKit
import Foundation

struct ClipboardReceiveRevisionGate {
    private var completed: String?
    static func key(device: String, epoch: Int, revision: Int64?, offerRevision: Int64? = nil) -> String? {
        revision.map { "\(device)/\(epoch)/\($0)/\(offerRevision.map(String.init) ?? "none")" }
    }
    func needsRead(_ key: String?) -> Bool { key == nil || key != completed }
    mutating func didRead(_ key: String?) { completed = key }
    mutating func reset() { completed = nil }
}

extension ProductRoot {
    func clipboardStore(pairingID: String) -> ClipboardHistoryStore {
        let namespace = pairingID.replacingOccurrences(of: "-", with: "").lowercased()
        if let store = clipboardDeviceStores[namespace] { return store }
        let store = ClipboardHistoryStore(
            deviceNamespace: namespace, limit: preferences.policy.clipboardHistoryLimit,
            payloadLimitBytes: Int64(preferences.clipboardHistoryLimitMiB) * ClipboardHistoryStore.bytesPerMiB)
        store.observeLimitChanges(from: preferences.$policy).store(in: &subscriptions)
        store.observePayloadLimitChanges(from: preferences.$clipboardHistoryLimitMiB).store(in: &subscriptions)
        clipboardDeviceStores[namespace] = store
        return store
    }
    func activateClipboardHistory() {
        if pairings.main == nil { return selectClipboardHistory(unassignedClipboardHistory) }
        guard let main = pairings.main,
            let credentials = try? RelayPairingCredentials(device: main, commitFloor: { _ in })
        else { return }
        selectClipboardHistory(clipboardStore(pairingID: credentials.pairingID))
    }
    private func selectClipboardHistory(_ store: ClipboardHistoryStore) {
        guard store !== clipboardHistory else { return }
        let monitoring = clipboardMonitor != nil
        clipboardMonitor?.cancel()
        clipboardMonitor = nil
        resetClipboardDeviceContext()
        clipboardHistory = store
        if monitoring { startClipboardAutomation() }
    }

    func startClipboardAutomation() {
        guard clipboardMonitor == nil, preferences.policy.permits(.clipboard) else { return }
        let automation = clipboardHistory.automation
        automation.baseline(changeCount: NSPasteboard.relay.changeCount)
        clipboardMonitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let policy = preferences.policy
                let directions = ClipboardDirectionGate(policy: policy)
                let sendEnabled = directions.permits(.macToPhone)
                let receiveEnabled = directions.permits(.phoneToMac)
                let changeCount = NSPasteboard.relay.changeCount
                ClipboardReceiptLedger.shared.observeLocalChange(changeCount: changeCount)
                automation.observe(
                    changeCount: changeCount, epoch: service.identityEpoch,
                    historyEnabled: policy.permits(.clipboard), sendEnabled: sendEnabled, history: clipboardHistory,
                    access: ClipboardRepresentationSelector.access(.relay)
                ) {
                    let content = try await ClipboardRepresentationSelector.read(.relay)
                    guard NSPasteboard.relay.changeCount == changeCount else { throw CancellationError() }
                    return content
                }
                automation.saveHistory(clipboardHistory)
                automation.deliverIfReady(
                    enabled: sendEnabled, connected: service.allows(.clipboard), epoch: service.identityEpoch
                ) {
                    [weak self] content, revision, observedAt in
                    guard let self else { return .failed }
                    return await self.sendAutomaticClipboard(content, revision: revision, observedAt: observedAt)
                } applied: { [weak self] in
                    guard let self, let itemID = automation.appliedHistoryItemID else { return }
                    clipboardHistory.markSentToPhone(id: itemID)
                }
                if receiveEnabled {
                    backgroundClipboard.reconcile(
                        enabled: true, status: service.status,
                        serial: connection.selectedDevice.flatMap { $0.isReady ? $0.serial : nil },
                        adbURL: connection.tool(.adb).executableURL,
                        approvedUSB: connection.adbSnapshot.map {
                            $0.device.transport == .usb && connection.isMainLocalDevice($0.device)
                        } == true)
                }
                let receiveKey = service.status.flatMap {
                    ClipboardReceiveRevisionGate.key(
                        device: $0.deviceID,
                        epoch: service.identityEpoch, revision: $0.clipboardRevision,
                        offerRevision: $0.clipboardImageRevision)
                }
                if receiveEnabled, service.allows(.clipboard), clipboardReceiveRevisionGate.needsRead(receiveKey),
                    .now >= nextAutomaticClipboardReceive
                {
                    automation.receive { [weak self] in
                        guard let self else { return }
                        let device = service.status?.deviceID
                        if !clipboardReceiveWasEnabled || clipboardReceiveBaselineDeviceID != device {
                            if await baselineClipboardFromPhone(), service.status?.deviceID == device,
                                preferences.policy.permitsAutomaticClipboard(.phoneToMac)
                            {
                                clipboardReceiveBaselineDeviceID = device
                                clipboardReceiveWasEnabled = true
                                clipboardReceiveRevisionGate.didRead(receiveKey)
                            }
                        } else {
                            _ = await receiveAutomaticClipboard(
                                revisionChanged: receiveKey != nil,
                                readCompleted: { self.clipboardReceiveRevisionGate.didRead(receiveKey) })
                        }
                        if clipboardReceiveRevisionGate.needsRead(receiveKey) {
                            nextAutomaticClipboardReceive = .now + .seconds(ClipboardTuning.receiveInterval)
                        }
                    }
                }
                if !receiveEnabled || service.status?.policy["clipboard"] == false
                    || service.status?.isPrimaryMac == false
                {
                    clipboardReceiveRevisionGate.reset()
                    clipboardReceiveWasEnabled = false
                    clipboardReceiveBaselineDeviceID = nil
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }

    func didApplyClipboardFromPhone(_ item: ClipboardForegroundCaptureController.Item?) {
        if let item { clipboardHistory.foregroundCapture.didReceive(item) }
        RelayRuntimeMetrics.shared.record("clipboard.textApplied")
        let count = NSPasteboard.relay.changeCount
        ClipboardReceiptLedger.shared.recordExternalChange(changeCount: count)
        clipboardGate.recordExternalChange(changeCount: count)
        pendingAutomaticClipboard = nil
        clipboardHistory.automation.reset(changeCount: count - 1)
        clipboardHistory.automation.observe(
            changeCount: count, epoch: service.identityEpoch,
            historyEnabled: preferences.policy.permits(.clipboard),
            sendEnabled: preferences.policy.permitsAutomaticClipboard(.macToPhone),
            history: clipboardHistory, source: .phone, access: ClipboardRepresentationSelector.access(.relay)
        ) {
            let content = try await ClipboardRepresentationSelector.read(.relay)
            guard NSPasteboard.relay.changeCount == count else { throw CancellationError() }
            return content
        }
    }

    func resetClipboardDeviceContext() {
        sharing?.resumeAutomaticClipboardReads()
        mobileData.resumeAutomaticClipboardReads()
        imageClipboard?.reset()
        clipboardHistory.foregroundCapture.cancel()
        clipboardHistory.manualReceive.reset()
        clipboardHistory.workspaceNotice = ClipboardNoticeState()
        clipboardHistory.automation.reset(changeCount: NSPasteboard.relay.changeCount)
        pendingAutomaticClipboard = nil
        clipboardReceiveBaselineDeviceID = nil
        clipboardReceiveRevisionGate.reset()
        clipboardHistory.clearCurrent()
    }

    func reconcileClipboardPolicy(_ policy: ProductPolicy) {
        let stopped = !policy.permits(.clipboard) && clipboardMonitor != nil
        if !policy.permits(.clipboard) {
            clipboardMonitor?.cancel()
            clipboardMonitor = nil
            if stopped || clipboardHistory.current != nil { clipboardHistory.clearCurrent() }
            if clipboardHistory.manualReceive.isActive { clipboardHistory.manualReceive.reset() }
        }
        let directions = ClipboardDirectionGate(policy: policy)
        let sendEnabled = directions.permits(.macToPhone)
        let receiveEnabled = directions.permits(.phoneToMac)
        guard stopped || sendEnabled != clipboardSendPolicyEnabled || receiveEnabled != clipboardReceivePolicyEnabled
        else { return }
        let receiveChanged = receiveEnabled != clipboardReceivePolicyEnabled
        sharing?.resumeAutomaticClipboardReads()
        mobileData.resumeAutomaticClipboardReads()
        clipboardSendPolicyEnabled = sendEnabled
        clipboardReceivePolicyEnabled = receiveEnabled
        pendingAutomaticClipboard = nil
        if receiveChanged {
            clipboardReceiveBaselineDeviceID = nil
            clipboardReceiveRevisionGate.reset()
        }
        clipboardHistory.automation.reset(changeCount: NSPasteboard.relay.changeCount)
        if !receiveEnabled { backgroundClipboard.reconcile(enabled: false, status: nil, serial: nil, adbURL: nil) }
        if receiveChanged { imageClipboard?.reset() } else { imageClipboard?.resetSending() }
    }

    private func sendAutomaticClipboard(_ content: ClipboardCapturedContent, revision: Int, observedAt: Date) async
        -> ClipboardDeliveryResult
    {
        guard let device = service.status?.deviceID else { return .failed }
        do {
            switch content {
            case .text(let text):
                return try await ClipboardTextDelivery.send(
                    text, revision: Int64(max(0, revision)),
                    observedAt: observedAt, service: service, device: device)
            case .image(let image):
                guard let images = imageClipboard, !images.isSending else { return .failed }
                return await images.deliverImage(
                    read: { image.data }, observedAt: observedAt,
                    isCurrent: {
                        NSPasteboard.relay.changeCount == revision && self.service.status?.deviceID == device
                    })
            case .protected, .empty, .unsupported: return .locallyRefused(.empty)
            }
        } catch {
            return ClipboardDeliveryResult.failure(error)
        }
    }

    private func receiveAutomaticClipboard(revisionChanged: Bool, readCompleted: @escaping @MainActor () -> Void) async
        -> Bool
    {
        switch service.activeTransport {
        case .local: await sharing?.automaticallyReceiveClipboard(readCompleted: readCompleted) ?? false
        case .mobileData:
            await mobileData.automaticallyReceiveClipboard(
                revisionChanged: revisionChanged, readCompleted: readCompleted)
        }
    }
    private func baselineClipboardFromPhone() async -> Bool {
        switch service.activeTransport {
        case .local: await sharing?.baselineClipboardFromPhone() ?? false
        case .mobileData: await mobileData.baselineClipboardFromPhone()
        }
    }
}
