import AndroidRelayCore
import AppKit
import Combine
import Foundation
import SwiftUI

@MainActor final class ScreenRecoveryAttempt {
    var task: Task<Void, Never>?
    var id = UUID()
    var userPreparation: (@MainActor () async -> Void)?
    var demand: (isCurrent: @MainActor () -> Bool, recover: @MainActor () async -> Void)?
    func cancel() {
        id = UUID()
        demand = nil
        userPreparation = nil
        task?.cancel()
        task = nil
    }
}

extension ProductRoot {
    static func runScreenRecoveryAttempt(
        _ state: ScreenRecoveryAttempt, retainingDemand: Bool,
        isCurrent: @escaping @MainActor () -> Bool, recover: @escaping @MainActor () async -> Void
    ) async {
        if state.task != nil {
            if retainingDemand, isCurrent() { state.demand = (isCurrent, recover) }
            return
        }
        var operation = (isCurrent: isCurrent, recover: recover)
        while true {
            let id = UUID()
            state.id = id
            let currentOperation = operation
            let task = Task {
                guard state.id == id, !Task.isCancelled else { return }
                if let preparation = state.userPreparation {
                    guard currentOperation.isCurrent() else { return }
                    state.userPreparation = nil
                    await preparation()
                    guard state.id == id, !Task.isCancelled, currentOperation.isCurrent() else { return }
                }
                await currentOperation.recover()
            }
            state.task = task
            await task.value
            guard state.id == id else { return }
            state.task = nil
            let demand = state.demand
            state.demand = nil
            guard let demand, demand.isCurrent() else { return }
            operation = demand
        }
    }

    public func closeScreenSessionsBeforeQuit() async -> Bool {
        await MacFinderController.shared.stopForQuit()
        let release = await closeScreenSessionsForApplicationQuit()
        let allowed = await Self.shouldQuit(
            after: release,
            notify: { text in
                await localStatusNotifications.postStatus(title: ProductName.app, body: text, audible: false)
            },
            confirm: { text in
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = text
                alert.addButton(withTitle: L10n.render("취소")).keyEquivalent = "\u{1b}"
                alert.addButton(withTitle: L10n.render("종료"))
                if UserWindowActivation.allowed() { NSApp.activate(ignoringOtherApps: true) }
                return alert.runModal() == .alertSecondButtonReturn
            })
        guard allowed else { return false }
        await phone.writeDraftsBeforeQuit()
        await ResourceMonitorController.shared.flushBeforeQuit()
        return true
    }

    static func shouldQuit(
        after state: ScreenGuardReleaseActionState, notify: (String) async -> Bool,
        confirm: (String) -> Bool
    ) async -> Bool {
        let release: ScreenGuardReleaseActionState
        switch state {
        case .awaitingRelease(let action), .requested(let action): release = .unconfirmed(action)
        default: release = state
        }
        guard let line = ScreenProtectionPresentation.release(release), line.kind == .problem else { return true }
        if await notify(line.text) { return true }
        return confirm(line.text)
    }

    func closeScreenSessionsForApplicationQuit() async -> ScreenGuardReleaseActionState {
        appWindows.stopAll(reason: .applicationQuit)
        mirror.stop(reason: .applicationQuit)
        let release = await mirror.protection.finishPendingRelease()
        await mirror.finishInputRelease()
        return release
    }

    @discardableResult func wakePhoneScreen() async -> PhoneWakeOutcome? {
        guard !isWakingPhone, service.allows(.screen) else { return nil }
        configureMirrorUI()
        isWakingPhone = true
        defer { isWakingPhone = false }
        if preferences.effectiveDeveloperScreenMode == .wirelessADB {
            guard let device = mirror.developerADBTarget?.deviceID, device == pairings.main?.deviceID else {
                return nil
            }
            lastWakeReleasedCover = false
            return await mirror.wake()
        }
        guard service.activeTransport != .mobileData || !mobileData.isWakingDisplay,
            service.status?.deviceID == pairings.main?.deviceID
        else { return nil }
        let epoch = mainEpoch
        let released = mirror.protection.releaseForWake()
        var wakeOutcome: PhoneWakeOutcome?
        await activity.perform(L10n.render("폰 화면을 켜는 중")) {
            do {
                await self.mirror.protection.waitForReleasePowerBeforeWake()
                guard !Task.isCancelled, self.mainEpoch == epoch, self.service.allows(.screen) else { return }
                let outcome = try await self.service.wakeDisplay()
                guard self.mainEpoch == epoch, self.service.allows(.screen) else { throw ProductError.changedDevice }
                wakeOutcome = outcome
                self.mirror.phoneDidWake()
                self.mirror.protection.offerWakeUndo(release: released, outcome: outcome)
                self.activity.reportPhoneWake(outcome)
            } catch {
                guard self.mainEpoch == epoch else { return }
                let outcome = PhoneWakeOutcome.failed(.classify(error))
                wakeOutcome = outcome
                self.activity.reportPhoneWake(outcome)
            }
        }
        lastWakeReleasedCover = released != nil && released == mirror.protection.confirmedWakeRelease
        return wakeOutcome
    }

    func closeScreen() async {
        configureMirrorUI()
        guard mirror.wantsScreen || mirror.state.isActive else { return }
        screenGeneration = UUID()
        cancelScreenAttempt()
        if let request = pendingScreenApplication { appWindows.showPresentationState(nil, for: request.package) }
        pendingScreenApplication = nil
        applicationLaunchAttempts.cancelPending()
        mirror.stop()
        if !appWindows.hasRequests { await mobileData.closeScreen() }
    }

    func openScreen() async {
        configureMirrorUI()
        guard !mirror.wantsScreen, !mirror.state.isActive, service.allows(.screen),
            let identity = service.status?.deviceID
        else { return }
        mobileData.resetScreenTransportAttempts()
        mirror.requestOpen(deviceID: identity)
        screenAttemptState.userPreparation = { [weak self] in
            await self?.prepareADBForUserMirrorOpen(deviceID: identity)
        }
        nextScreenAttempt = .distantPast
        await recoverScreens(retainingDemand: true)
    }

    func openApp(packageName: String, displayName: String, activateApplication: Bool = true, recordRecent: Bool = false)
    {
        configureMirrorUI()
        guard AndroidPackageName.isValid(packageName), service.allows(.screen),
            let identity = service.status?.deviceID
        else { return }
        if mirror.preparationFailure != nil {
            mirror.resetPreparationAttempts()
            mobileData.resetScreenTransportAttempts()
        }
        mirror.presentWindow()
        if let previous = pendingScreenApplication { appWindows.showPresentationState(nil, for: previous.package) }
        let attemptID = UUID()
        applicationLaunchAttempts.begin(
            id: attemptID, deviceID: identity, package: packageName, recordRecent: recordRecent)
        appWindows.showPresentationState(.preparing, for: packageName)
        pendingScreenApplication = (attemptID, packageName, identity, activateApplication, false)
        let openingScreen = !mirror.wantsScreen
        if openingScreen {
            mobileData.resetScreenTransportAttempts()
            mirror.requestOpen(deviceID: identity)
            screenAttemptState.userPreparation = { [weak self] in
                await self?.prepareADBForUserMirrorOpen(deviceID: identity)
            }
        }
        nextScreenAttempt = .distantPast
        Task { await recoverScreens(retainingDemand: true) }
    }

    func prepareADBForUserMirrorOpen(deviceID: String) async {
        guard service.status?.phoneAdbReady != true else { return }
        do {
            if service.canPreparePhoneScreenNow {
                await service.preparePhoneScreenNow(deviceID: deviceID)
            } else {
                try await service.requestADBForMirroring(deviceID: deviceID)
            }
        } catch {
        }
    }

    func recoverHelperScreens(reset: Bool) async throws {
        guard !isPhone, preferences.isAuthority, let device = pairings.main?.deviceID,
            mirror.wantsScreen || appWindows.hasRequests(for: device)
        else { throw HelperError.unavailable }
        screenAttemptState.userPreparation = nil
        if reset { mirror.resetPreparationAttempts() }
        await recoverScreens(retainingDemand: true)
    }

    func stillTargets(_ paired: PairedDevice) -> Bool {
        pairings.main?.deviceID == paired.deviceID && pairings.main?.cleanupPending != true
    }

    func recoverScreens(retainingDemand: Bool = false) async {
        configureMirrorUI()
        let retainDemand = retainingDemand || mirror.canRetryTornDownPreparation
        let epoch = mainEpoch
        let generation = screenGeneration
        let intent = mirror.requestID
        let paired = pairings.main
        await Self.runScreenRecoveryAttempt(
            screenAttemptState, retainingDemand: retainDemand,
            isCurrent: { [weak self] in
                guard let self, let paired, self.stillTargets(paired),
                    self.mainEpoch == epoch, self.screenGeneration == generation, self.mirror.requestID == intent,
                    self.preferences.policy.connectionPermitted,
                    self.preferences.policy.permits(.screen),
                    self.mirror.wantsScreen || self.appWindows.hasRequests(for: paired.deviceID ?? "")
                else { return false }
                return self.service.status?.deviceID == paired.deviceID && self.service.allows(.screen)
            },
            recover: { [weak self] in
                guard let self else { return }
                if retainDemand { self.nextScreenAttempt = .distantPast }
                await self.performScreenRecovery()
            })
    }

    func cancelScreenAttempt() {
        screenAttemptState.cancel()
    }

    private func performScreenRecovery() async {
        guard !Task.isCancelled else { return }
        if let token = developerScreenReleaseBarrier.token {
            guard Date() >= nextScreenAttempt else { return }
            let generation = screenGeneration
            let release = await mirror.protection.finishPendingReleaseForOpening()
            guard !Task.isCancelled, generation == screenGeneration else { return }
            guard developerScreenReleaseBarrier.resolve(token: token, release: release) else {
                nextScreenAttempt = Date().addingTimeInterval(3)
                presentDeveloperScreenReleaseWait()
                return
            }
        }
        if transportHandoffPending {
            transportHandoffPending = false
            await mobileData.closeScreen(notifyPeer: false)
            nextScreenAttempt = .distantPast
        }
        guard preferences.policy.connectionPermitted, preferences.policy.permits(.screen) else {
            pendingScreenApplication = nil
            applicationLaunchAttempts.cancelPending()
            mirror.stop(reason: .transportFailure)
            appWindows.stopAll()
            await mobileData.closeScreen(notifyPeer: false)
            return
        }
        guard mirror.wantsScreen || appWindows.hasRequests else { return }
        func screenAuthorityIsCurrent(_ identity: String) -> Bool {
            return pairings.main?.deviceID == identity && service.allows(.screen)
        }
        guard service.allows(.screen),
            let identity = service.status?.deviceID
        else {
            let retainMirror = NativeLANStatusContinuity.retainScreen(
                permitted: preferences.policy.connectionPermitted && preferences.policy.permits(.screen),
                peerRevoked: service.status?.policy["screen"] == false,
                samePairedIntent: pairings.main.map {
                    mirror.recoveryIntent.canResume(deviceID: $0.deviceID, connected: true, permitted: true)
                } ?? false, ownsLiveResource: mirror.ownsLiveScreenResource)
            let retainApps =
                preferences.policy.connectionPermitted && preferences.policy.permits(.screen)
                && service.status?.policy["screen"] != false
                && ((pairings.main?.deviceID).map { appWindows.retainLiveResources(for: $0) } ?? false)
            if retainMirror || retainApps {
                if !retainMirror { mirror.suspendForRecovery() }
                nextScreenAttempt = Date().addingTimeInterval(1)
                return
            }
            mirror.suspendForRecovery()
            appWindows.stopAll(preservingIntent: true)
            await mobileData.closeScreen(notifyPeer: false)
            return
        }
        let wantsMirror = mirror.recoveryIntent.canResume(deviceID: identity, connected: true, permitted: true)
        guard wantsMirror || appWindows.hasRequests(for: identity) else { return }
        let standaloneADB = preferences.effectiveDeveloperScreenMode == .wirelessADB
        var directADB = !mirror.options.viewOnlyProjection ? connection.localRecoverySnapshot : nil
        guard !standaloneADB || wantsMirror else { return }
        if mirror.blocksAutomaticPreparation, (!appWindows.hasRequests || standaloneADB),
            pendingScreenApplication == nil
        {
            return
        }
        guard Date() >= nextScreenAttempt else { return }
        let generation = screenGeneration
        nextScreenAttempt = Date().addingTimeInterval(0.5)
        if !standaloneADB, !mirror.blocksAutomaticPreparation, let route = directADB,
            await connection.dropsUnresponsiveWirelessRoute(route)
        {
            directADB = connection.localRecoverySnapshot.flatMap { $0.device.transport == .network ? nil : $0 }
        }
        guard !Task.isCancelled, generation == screenGeneration, screenAuthorityIsCurrent(identity) else { return }
        var openingApplication: UUID?
        do {
            if !mirror.blocksAutomaticPreparation {
                if !standaloneADB { mirror.clearDeveloperADBTarget() }
                if standaloneADB {
                    mirror.waitForDeveloperADB()
                    guard let paired = pairings.main, paired.deviceID == identity,
                        let adbURL = connection.tool(.adb).executableURL
                    else { throw DeveloperADBScreenWaiting() }
                    let epoch = mainEpoch
                    do {
                        let target = try await developerADBScreenResolver.prepare(
                            adbURL: adbURL, deviceID: identity,
                            savedSerials: paired.adbSerials, generation: generation
                        ) { [weak self] in
                            guard let self else { return false }
                            return !Task.isCancelled && screenGeneration == generation && mainEpoch == epoch
                                && preferences.effectiveDeveloperScreenMode == .wirelessADB
                                && pairings.main?.deviceID == identity && service.status?.deviceID == identity
                                && service.allows(.screen)
                                && (mirror.wantsScreen || appWindows.hasRequests(for: identity))
                        }
                        mirror.useDeveloperADBTarget(target)
                    } catch is CancellationError { throw CancellationError() } catch {
                        throw DeveloperADBScreenWaiting()
                    }
                } else if let directADB {
                    connection.selectProvenLocalRoute(serial: directADB.device.serial)
                    mirror.clearGatewayTarget()
                } else if service.activeTransport == .local {
                    mirror.useGatewayTarget(
                        deviceID: identity, model: service.status?.name,
                        options: preferences.policy.mobileScreenOptions, internet: false)
                }
            }
            if !standaloneADB, directADB == nil, service.activeTransport == .mobileData {
                if wantsMirror, !mirror.blocksAutomaticPreparation {
                    try await mirror.prepareForRecovery(deviceID: identity) { try await mobileData.prepareScreen() }
                } else {
                    try await mobileData.prepareScreen()
                }
            }
            try Task.checkCancellation()
            guard generation == screenGeneration, screenAuthorityIsCurrent(identity) else { return }
            if wantsMirror, !mirror.blocksAutomaticPreparation {
                await mirror.resumeIfRequested(deviceID: identity)
                try Task.checkCancellation()
                if mirror.state.isActive { await ProductDiagnostics.shared.record("screen.restoreRequested") }
            }
            guard generation == screenGeneration else { return }
            if let request = pendingScreenApplication, request.deviceID == identity {
                if let failure = mirror.preparationFailure {
                    appWindows.showPresentationState(.failed(.preparation(failure)), for: request.package)
                    applicationLaunchAttempts.finish(id: request.id, acknowledged: false)
                    pendingScreenApplication = nil
                    return
                }
                if case .screenOff = mirror.state, !request.wakeRequested {
                    pendingScreenApplication?.wakeRequested = true
                    openingApplication = request.id
                    try await mirror.wakeForApplication { try await service.wakeDisplay() }
                    guard generation == screenGeneration, pendingScreenApplication?.id == request.id else { return }
                    openingApplication = nil
                }
                if case .awaitingFrame = mirror.state {
                    appWindows.showPresentationState(.waitingForFrame, for: request.package)
                }
            }
            if let request = pendingScreenApplication, request.deviceID == identity, case .running = mirror.state {
                openingApplication = request.id
                try await mirror.presentApplication(
                    packageName: request.package, deviceID: identity, activate: request.activate,
                    isCurrent: { [weak self] in self?.pendingScreenApplication?.id == request.id })
                if pendingScreenApplication?.id == request.id {
                    applicationLaunchAttempts.finish(id: request.id, acknowledged: true)
                    pendingScreenApplication = nil
                    appWindows.showPresentationState(nil, for: request.package)
                }
                await ProductDiagnostics.shared.record("screen.appOpenReady")
            }
            guard generation == screenGeneration, screenAuthorityIsCurrent(identity) else { return }
            if !standaloneADB, service.allows(.screen), service.status?.deviceID == identity {
                await appWindows.resumeRequested(deviceID: identity)
            }
        } catch {
            guard !Task.isCancelled, generation == screenGeneration, screenAuthorityIsCurrent(identity) else { return }
            if standaloneADB, error is DeveloperADBScreenWaiting {
                nextScreenAttempt = Date().addingTimeInterval(3)
                mirror.waitForDeveloperADB()
                activity.update(L10n.render("무선 디버깅 연결 대기"))
                return
            }
            if !(error is ScreenStreamWaiting), !(error is CancellationError) {
                appWindows.preparationFailed(error, deviceID: identity)
                if let request = pendingScreenApplication, openingApplication == nil {
                    appWindows.showPresentationState(.failed(.classify(error)), for: request.package)
                    if !mirror.canAutomaticallyPrepare {
                        applicationLaunchAttempts.finish(id: request.id, acknowledged: false)
                        pendingScreenApplication = nil
                    }
                }
            }
            if let openingApplication, pendingScreenApplication?.id == openingApplication,
                !(error is ScreenStreamWaiting), !(error is CancellationError)
            {
                if let request = pendingScreenApplication {
                    appWindows.showPresentationState(.failed(.classify(error)), for: request.package)
                }
                applicationLaunchAttempts.finish(id: openingApplication, acknowledged: false)
                pendingScreenApplication = nil
                activity.report(error)
                await ProductDiagnostics.shared.record("screen.appOpenCommandFailed")
            }
            await ProductDiagnostics.shared.record("screen.recoveryWaiting")
        }
    }
}
