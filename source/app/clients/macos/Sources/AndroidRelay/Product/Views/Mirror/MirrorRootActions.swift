import AndroidRelayCore
import Foundation

extension ProductRoot {
    func configureMirrorUI() {
        mirror.deviceNameProvider = { [weak self] in self?.pairings.main?.name }
        (mirror.startupPresenter as? MirrorStartupWindow)?.bind(root: self)
        mirror.refreshPresentation()
        mirror.onWakeRequested = { [weak self] in await self?.wakePhoneScreen() }
        mirror.onScreenReady = { [weak self] in
            self?.keyboardLanguageSync.screenReady()
            guard let self, let id = pendingScreenApplication?.id else { return }
            Task {
                guard pendingScreenApplication?.id == id, case .running = mirror.state else { return }
                await recoverScreens(retainingDemand: true)
            }
        }
        mirror.onFileDropped = { [weak self] url, device in self?.sendMirrorDrop(url, to: device) }
        mirror.onDrawerRequested = { [weak self] in
            guard let self else { return }
            mirror.drawer.toggle(root: self)
        }
    }

    private func sendMirrorDrop(_ url: URL, to device: String) {
        guard service.status?.deviceID == device, recentContent.fileSender.canSend(root: self) else {
            mirror.showControlFeedback(
                service.featureOffReason(.files)?.title(.files) ?? FileTransferIssue.disconnected.message(.send))
            return
        }
        let queue = recentContent.receiveQueue
        recentContent.fileSender.bind(queue)
        guard let id = queue.reserve(direction: .send, name: url.lastPathComponent, deviceID: device) else {
            mirror.showControlFeedback(FileTransferIssue.busy.message(.send))
            return
        }
        if let issue = FileSendAdmission.issue(url) {
            queue.reject(id, issue: issue, name: url.lastPathComponent)
            mirror.showControlFeedback(issue.message(.send))
            return
        }
        queue.resolve(id, sendJob(url, session: FileTransferSession(root: self, target: device, feature: .files)))
        mirror.showControlFeedback(L10n.render("파일 보내는 중"))
        let request = mirror.requestID
        Task { [weak mirror] in
            _ = await queue.result(for: id)
            guard let mirror, mirror.requestID == request, mirror.recoveryIntent.deviceID == device,
                let row = queue.transfers.first(where: { $0.id == id })
            else { return }
            mirror.showControlFeedback(row.detail)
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
        if let device = pairings.main?.deviceID {
            screenAttemptState.userPreparation = { [weak self] in
                await self?.service.preparePhoneScreenNow(deviceID: device)
            }
        }
        Task { await recoverScreens() }
    }

    func performScreenFix(_ fix: PhoneControlNeed.Fix) {
        switch fix {
        case .setUpADB: ShellNavigation.shared.connectPhone(previouslyConnected: true)
        case .enableFeature: preferences.set(.screen, enabled: true)
        case .enablePhoneFeature, .requestMirrorADBEnable:
            guard let device = service.mainDeviceID else { return }
            Task {
                do {
                    if fix == .enablePhoneFeature {
                        try await service.requestPhoneFeatureEnable(.screen, deviceID: device)
                    } else {
                        try await service.requestADBForMirroring(deviceID: device)
                    }
                } catch { return }
                guard service.mainDeviceID == device else { return }
                repairScreenRequest()
            }
        default: repairScreenRequest()
        }
    }

    func phoneScreenPrepared() {
        guard mirror.wantsScreen,
            ScreenNotReadyReason.issue(
                preparation: mirror.preparationFailure,
                path: .current(root: self)) == .unavailable(.shellNotReady)
        else { return }
        repairScreenRequest()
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
            screenAttemptState.userPreparation = { [weak self] in
                await self?.service.preparePhoneScreenNow(deviceID: deviceID)
            }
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
