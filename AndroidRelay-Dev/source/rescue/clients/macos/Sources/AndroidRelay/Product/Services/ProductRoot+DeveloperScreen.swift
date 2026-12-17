import AndroidRelayCore
import Combine
import Foundation

extension ProductRoot {
    func configureDeveloperScreenMode() {
        Publishers.CombineLatest(preferences.$developerScreenMode, preferences.$policy.map(\.developer))
            .map { mode, developer in developer ? mode : .automatic }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in self?.developerScreenModeChanged() }.store(in: &subscriptions)
    }

    private func developerScreenModeChanged() {
        screenGeneration = UUID()
        cancelScreenAttempt()
        nextScreenAttempt = .distantPast
        transportHandoffPending = false
        let transition = developerScreenReleaseBarrier.begin()
        mirror.suspendForRecovery(preservingProtection: false)
        appWindows.stopAll(preservingIntent: true, preservingProtection: false)
        mirror.clearDeveloperADBTarget()
        let generation = screenGeneration
        Task { [weak self] in
            guard let self else { return }
            await mobileData.closeScreen()
            developerScreenReleaseBarrier.resourcesRetired(token: transition)
            let release = await mirror.protection.finishPendingReleaseForOpening()
            let released = developerScreenReleaseBarrier.resolve(token: transition, release: release)
            guard generation == screenGeneration, !Task.isCancelled else { return }
            guard mirror.wantsScreen || appWindows.hasRequests else { return }
            if released {
                await recoverScreens()
            } else {
                nextScreenAttempt = Date().addingTimeInterval(3)
                presentDeveloperScreenReleaseWait()
            }
        }
    }
    func presentDeveloperScreenReleaseWait() {
        guard mirror.wantsScreen || appWindows.hasRequests else { return }
        if preferences.effectiveDeveloperScreenMode == .wirelessADB {
            mirror.waitForDeveloperADB()
            activity.update(L10n.render("무선 디버깅 연결 대기"))
        } else {
            mirror.clearDeveloperADBTarget()
            activity.update(L10n.render("화면 연결을 다시 확인하고 있어요."))
        }
    }
}
