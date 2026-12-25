import AndroidRelayCore
import AppKit
import Combine

@MainActor final class ShellWorkScheduler {
    private var recovery: Task<Void, Never>?
    private var recoveryGeneration = UUID()
    private var recoveryNeeded = false
    private var idle: Task<Void, Never>?
    private var idleGeneration = UUID()
    private var idleEligible = false
    private let recoveryDelay: Duration
    private let idleDelay: Duration
    private let recover: @MainActor () async -> Bool
    private let retire: @MainActor () async -> Void
    init(
        recoveryDelay: Duration = .seconds(2), idleDelay: Duration = .seconds(120),
        recover: @escaping @MainActor () async -> Bool, retire: @escaping @MainActor () async -> Void
    ) {
        self.recoveryDelay = recoveryDelay
        self.idleDelay = idleDelay
        self.recover = recover
        self.retire = retire
    }
    var hasScheduledRecovery: Bool { recovery != nil }
    func reconcile(recoveryNeeded: Bool, idleEligible nextIdle: Bool) {
        let newDemand = recoveryNeeded && !self.recoveryNeeded
        self.recoveryNeeded = recoveryNeeded
        if !recoveryNeeded {
            recoveryGeneration = UUID()
            recovery?.cancel()
            recovery = nil
        } else if recovery == nil && newDemand {
            let token = UUID()
            recoveryGeneration = token
            recovery = Task { [weak self] in
                guard let self else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: recoveryDelay) } catch { return }
                    let more = await recover()
                    guard !Task.isCancelled, token == recoveryGeneration else { return }
                    if !more {
                        recovery = nil
                        return
                    }
                }
            }
        }
        guard idleEligible != nextIdle else { return }
        idleEligible = nextIdle
        idleGeneration = UUID()
        idle?.cancel()
        idle = nil
        if nextIdle {
            let token = idleGeneration
            idle = Task { [weak self] in
                guard let self else { return }
                await retire()
                do { try await Task.sleep(for: idleDelay) } catch { return }
                guard token == idleGeneration else { return }
                await retire()
                if token == idleGeneration { idle = nil }
            }
        }
    }
    func stop() {
        recoveryGeneration = UUID()
        idleGeneration = UUID()
        recovery?.cancel()
        idle?.cancel()
        recovery = nil
        idle = nil
        recoveryNeeded = false
        idleEligible = false
    }
}

extension ProductRoot {
    func installShellActivityObservers() {
        let names: [Notification.Name] = [
            NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
            NSApplication.didHideNotification, NSApplication.didUnhideNotification,
            NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
            .NSProcessInfoPowerStateDidChange,
        ]
        for name in names {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in
                Task { @MainActor in
                    await Task.yield()
                    self?.reconcileShellWork()
                }
            }.store(in: &subscriptions)
        }
        for publisher in [
            mirror.objectWillChange.eraseToAnyPublisher(), appWindows.objectWillChange.eraseToAnyPublisher(),
            audio.objectWillChange.eraseToAnyPublisher(), companionUpdate.objectWillChange.eraseToAnyPublisher(),
            mobileData.uiPublication.changes.eraseToAnyPublisher(),
        ] {
            publisher.sink { [weak self] _ in
                Task { @MainActor in
                    await Task.yield()
                    self?.reconcileShellWork()
                }
            }.store(in: &subscriptions)
        }
        reconcileShellWork()
    }
    var needsShellRecovery: Bool {
        guard preferences.policy.connectionPermitted,
            preferences.policy.permits(.screen), screenAttempt == nil
        else { return false }
        guard service.screenRoute != nil, service.allows(.screen) else { return false }
        if service.activeTransport == .mobileData { return false }
        return developerScreenReleaseBarrier.token != nil
            || (mirror.wantsScreen && !mirror.state.isActive && mirror.canAutomaticallyPrepare)
            || appWindows.hasPendingRecovery
    }
    func reconcileShellWork() {
        var activity = RelayResourceActivity(
            macActive: NSApp.isActive && NSApp.windows.contains { $0.isVisible && !$0.isStatusItem },
            mirrorOpen: mirror.wantsScreen || appWindows.hasRequests,
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        activity.mirrorVisible = mirror.visibleVideoActivity != nil
        let wasActive = RelayResourceContext.shared.activity.macActive
        if RelayResourceContext.shared.update(activity) {
            Task { [weak self] in
                guard let self else { return }
                await mobileData.resourceActivityChanged()
                if activity.macActive && !wasActive { await service.refreshPresentation() }
                reconcilePreviewCache(service.status)
            }
        }
        reconcileAudio()
        let idleEligible =
            !activity.macActive && !activity.mirrorOpen && service.status?.isInteractive == false
            && mobileData.state.isConnected && !mobileData.isBusy && !audio.isRequested
            && !companionUpdate.isRunning && !phone.callState.hasLiveCall
        if !idleEligible { mobileData.resetPeerIdlePeriod() }
        shellWork.reconcile(recoveryNeeded: needsShellRecovery, idleEligible: idleEligible)
    }
}
