import AndroidRelayCore
import Foundation

extension ProductRoot {
    func configureMirrorUI() {
        mirror.deviceNameProvider = { [weak self] in self?.pairings.main?.name }
        (mirror.startupPresenter as? MirrorStartupWindow)?.bind(root: self)
        mirror.refreshPresentation()
        mirror.onWakeRequested = { [weak self] in await self?.wakePhoneScreen() }
        mirror.onDrawerRequested = { [weak self] in
            guard let self else { return }
            mirror.drawer.toggle(root: self)
        }
    }

    func retryScreenRequest() {
        configureMirrorUI()
        guard mirror.wantsScreen else { return }
        if mirror.preparationFailure?.offersConnectionRepair == true {
            repairScreenRequest()
            return
        }
        if case .problem(let processID) = mirror.state, processID > 0 {
            mirror.retryCapture()
            return
        }
        mirror.suspendForRecovery(preservingProtection: mirror.protection.beginHandoff())
        nextScreenAttempt = .distantPast
        Task { await recoverScreens() }
    }

    func repairScreenRequest() {
        guard mirror.wantsScreen, let deviceID = pairings.main?.deviceID else { return }
        let request = mirror.requestID
        screenGeneration = UUID()
        let generation = screenGeneration
        cancelScreenAttempt()
        mirror.prepareConnectionRepair()
        let attempt = UUID()
        screenAttemptID = attempt
        screenAttempt = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, screenGeneration == generation,
                screenAttemptID == attempt, mirror.requestID == request,
                mirror.wantsScreen, pairings.main?.deviceID == deviceID
            else { return }
            await mobileData.closeScreen()
            guard !Task.isCancelled, screenGeneration == generation,
                screenAttemptID == attempt, mirror.requestID == request,
                mirror.wantsScreen, pairings.main?.deviceID == deviceID
            else {
                if screenAttemptID == attempt { screenAttempt = nil }
                return
            }
            mobileData.resetScreenTransportAttempts()
            nextScreenAttempt = .distantPast
            screenAttempt = nil
            await recoverScreens()
        }
    }

    func useRelayForScreen() {
        configureMirrorUI()
        mobileData.useRelayForCurrentNetwork()
    }

    func retryScreenPath() {
        configureMirrorUI()
        mobileData.retryDirectScreenPath()
    }
}
