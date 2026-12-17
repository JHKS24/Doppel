import AndroidRelayCore
import Combine
import Foundation

extension ProductRoot {
    static func observeAssignedPolicy(
        _ preferences: ProductPreferences,
        reconcile: @escaping @MainActor (ProductPolicy) async -> Void
    ) -> AnyCancellable {
        preferences.$policy.sink { [weak preferences] policy in
            Task { @MainActor in
                guard preferences?.policy == policy else { return }
                await reconcile(policy)
            }
        }
    }

    func saveScreenRestorationIntent() {
        guard !isPhone, !restoringScreenIntent, pairings.isLoaded,
            let scope = ScreenRestorationIntentStore.Scope(device: pairings.main)
        else { return }
        guard cleanupConfigured, !cleanupInitializing else {
            screenIntentSaveDeferred = true
            return
        }
        guard preferences.policy.connectionPermitted, preferences.policy.permits(.screen),
            service.status?.policy["screen"] != false
        else {
            screenRestoration.clear()
            return
        }
        screenRestorationScope = scope
        screenRestoration.save(
            scope: scope, screen: mirror.wantsScreen,
            applications: appWindows.restorationApplications)
    }

    func reconcileScreenRestorationScope(_ device: PairedDevice?) {
        guard !isPhone, pairings.isLoaded else { return }
        let scope = ScreenRestorationIntentStore.Scope(device: device)
        if let previous = screenRestorationScope, previous != scope {
            restoringScreenIntent = true
            mirror.stop(reason: .deviceChanged)
            appWindows.stopAll(reason: .deviceChanged)
            restoringScreenIntent = false
            screenRestoration.clear()
        }
        screenRestorationScope = scope
        _ = screenRestoration.load(scope: scope)
    }

    func restoreScreenIntent() {
        guard !isPhone, pairings.isLoaded, cleanupConfigured else { return }
        defer {
            if screenIntentSaveDeferred {
                screenIntentSaveDeferred = false
                saveScreenRestorationIntent()
            }
        }
        let scope = ScreenRestorationIntentStore.Scope(device: pairings.main)
        guard preferences.policy.connectionPermitted, preferences.policy.permits(.screen) else {
            screenRestoration.clear()
            return
        }
        guard let intent = screenRestoration.load(scope: scope) else { return }
        screenRestorationScope = intent.scope
        restoringScreenIntent = true
        if intent.screen { mirror.requestOpen(deviceID: intent.scope.deviceID, restoring: true) }
        for application in intent.applications { appWindows.restore(application, deviceID: intent.scope.deviceID) }
        restoringScreenIntent = false
        Task {
            await recoverScreens()
            reconcileShellWork()
        }
    }

    func configureScreenRecovery() {
        mobileData.onAuthenticatedScreenRoute = { [weak self] device in
            guard let self, pairings.main?.deviceID == device else { return }
            appWindows.refreshTransientFailures(deviceID: device)
            nextScreenAttempt = .distantPast
            Task { await recoverScreens(retainingDemand: true) }
        }
    }
}
