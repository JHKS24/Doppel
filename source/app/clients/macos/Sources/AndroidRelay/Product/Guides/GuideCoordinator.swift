import AppKit
import Combine
import Foundation
import Network

@MainActor protocol GuideSource: AnyObject {
    var guideID: String { get }
    var model: GuideOverlayModel { get }
    var attention: GuideAttention { get }
    var autoShowEligible: Bool { get }
    var offersSuppression: Bool { get }
    var routeSetUp: Bool { get }
    var remoteChecksAllowed: Bool { get set }
    var onStatusChange: () -> Void { get set }
    func refresh() async
}

@MainActor protocol GuideNetworkObserving: AnyObject {
    var isUp: Bool { get }
    func start(_ changed: @escaping @MainActor () -> Void)
}

@MainActor final class GuideNetworkMonitor: GuideNetworkObserving {
    private let monitor = NWPathMonitor()
    private var changed: @MainActor () -> Void = {}
    private(set) var isUp = false

    func start(_ changed: @escaping @MainActor () -> Void) {
        self.changed = changed
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.isUp != up else { return }
                self.isUp = up
                self.changed()
            }
        }
        monitor.start(queue: DispatchQueue(label: "local.androidrelay.guide-network"))
    }

    deinit { monitor.cancel() }
}

@MainActor final class GuideCoordinator {
    struct Intervals: Equatable {
        var active: Duration = .seconds(5)
        var confirming: Duration = .seconds(30)
        var idle: Duration = .seconds(300)
    }

    let source: any GuideSource
    let preferences: GuidePreferences
    let didClose = PassthroughSubject<Void, Never>()
    private(set) var presentation = GuidePresentation() {
        didSet { if oldValue.isVisible && !presentation.isVisible { didClose.send() } }
    }
    private(set) var filter = GuideAttentionFilter()
    private let presenter: any GuideOverlayPresenting
    private let network: any GuideNetworkObserving
    private let intervals: Intervals
    private let openSettings: () -> Void
    private var poll: Task<Void, Never>?
    private var pollInterval: Duration?
    private var subscriptions: Set<AnyCancellable> = []
    private var lastChecked = Date.distantPast
    private let now: () -> TimeInterval

    init(
        source: any GuideSource, preferences: GuidePreferences, presenter: any GuideOverlayPresenting,
        network: any GuideNetworkObserving = GuideNetworkMonitor(), intervals: Intervals = Intervals(),
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        openSettings: @escaping () -> Void = { SettingsNavigator.open(.guides) }
    ) {
        self.source = source
        self.preferences = preferences
        self.presenter = presenter
        self.network = network
        self.intervals = intervals
        self.openSettings = openSettings
        self.now = now
        source.onStatusChange = { [weak self] in self?.checked() }
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        preferences.objectWillChange
            .sink { [weak self] _ in Task { @MainActor in self?.evaluate() } }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.repeatsChecks, Date().timeIntervalSince(self.lastChecked) > 60 else { return }
                    await self.refreshIfAllowed()
                }
            }.store(in: &subscriptions)
        network.start { [weak self] in
            guard let self, self.repeatsChecks else { return }
            if !self.network.isUp {
                self.filter.record(self.source.attention, networkUp: false, at: self.now())
                self.evaluate()
                return
            }
            Task { await self.refreshIfAllowed() }
        }
        evaluate()
        Task { await refreshIfAllowed() }
    }

    func openManually() {
        let alreadyChecking = source.remoteChecksAllowed
        presentation.openManually()
        apply(activate: true)
        if alreadyChecking { Task { await source.refresh() } }
    }

    func close() {
        guard presentation.isVisible else { return }
        presentation.close(problem: source.attention.problem)
        apply(activate: false)
    }

    func evaluate() {
        let allowed = preferences.allows(source.guideID) && source.autoShowEligible
        presentation.evaluate(needed: filter.isNeeded, problem: source.attention.problem, allowed: allowed)
        apply(activate: false)
    }

    private var checksAllowed: Bool {
        presentation.isVisible || (preferences.allows(source.guideID) && presentation.allowsAutomaticChecks)
    }

    private var repeatsChecks: Bool { presentation.isVisible || (checksAllowed && source.routeSetUp) }
    var checksRepeatedly: Bool { poll != nil }

    func refreshIfAllowed() async {
        guard checksAllowed else { return }
        await source.refresh()
    }

    private func syncRemoteChecks() {
        let remote = presentation.isVisible || (checksAllowed && source.autoShowEligible)
        guard remote != source.remoteChecksAllowed else { return }
        source.remoteChecksAllowed = remote
        if remote { Task { await refreshIfAllowed() } }
    }

    private func checked() {
        lastChecked = Date()
        filter.record(source.attention, networkUp: network.isUp, at: now())
        evaluate()
    }

    private func apply(activate: Bool) {
        if presentation.isVisible {
            let id = source.guideID
            presenter.show(
                source.model, activate: activate,
                actions: GuideOverlayActions(
                    later: { [weak self] in
                        self?.presentation.later()
                        self?.apply(activate: false)
                    },
                    suppress: source.offersSuppression
                        ? { [weak self] in
                            self?.presentation.suppress()
                            self?.preferences.suppress(id)
                            self?.apply(activate: false)
                        } : nil,
                    close: { [weak self] in self?.close() },
                    openSettings: { [weak self] in self?.openSettings() }))
        } else {
            presenter.hide()
        }
        syncRemoteChecks()
        schedule()
    }

    var currentInterval: Duration {
        if presentation.isVisible, !source.model.isComplete, source.model.currentStep != nil { return intervals.active }
        if filter.isConfirming { return intervals.confirming }
        return intervals.idle
    }

    private func schedule() {
        guard repeatsChecks else {
            poll?.cancel()
            poll = nil
            pollInterval = nil
            return
        }
        let interval = currentInterval
        guard poll == nil || pollInterval != interval else { return }
        poll?.cancel()
        pollInterval = interval
        poll = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await refreshIfAllowed()
            }
        }
    }
}
