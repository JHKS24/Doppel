import AndroidRelayCore
import Combine
import Foundation

extension ProductRoot {
    static func observeScreenPermission(
        _ preferences: ProductPreferences,
        refresh: @escaping @MainActor () -> Void
    ) -> AnyCancellable {
        preferences.$policy.map { $0.permits(.screen) }.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { _ in refresh() }
    }

    static func observeControlSurface<Route: Publisher, Phase: Publisher>(
        route: Route, phase: Phase,
        refresh: @escaping @MainActor () -> Void
    ) -> AnyCancellable
    where Route.Output: Equatable, Phase.Output: Equatable, Route.Failure == Never, Phase.Failure == Never {
        route.removeDuplicates().combineLatest(phase.removeDuplicates()).dropFirst()
            .debounce(for: .zero, scheduler: DispatchQueue.main)
            .sink { _ in refresh() }
    }

    func quietStatusRead(_ previous: ProductStatus, _ status: ProductStatus) {
        phoneUtilities.reconcile(status)
        if WindowSight.shared.isInSight { refreshPhoneControlSurface() }
        phone.retryUnfinishedReads(status)
        shellCommands.askDebugging(service)
        Task { await receiveSharedFiles() }
        if previous.revision != status.revision {
            reconcileContentSyncSettings()
            Task { await collections.refreshAutomatically() }
        } else {
            Task { await collections.refreshNotificationsAfterStatusChange(status) }
        }
    }

    func refreshPhoneControlSurface() {
        phoneControl.statusChanged()
        uiControls.controls.device = service.isConnected ? .ready : .offline
        Task { [weak self] in await self?.uiControls.controls.refresh() }
    }
}
