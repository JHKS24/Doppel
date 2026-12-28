import AndroidRelayCore
import AppKit
import Combine

@MainActor public final class StartupController: ObservableObject {
    public static let shared = StartupController()
    @Published public private(set) var state = AppLifecycleJournal.State()
    @Published public private(set) var storageFailed = false
    public let backgroundLaunch = AppLaunchContract.isBackground(CommandLine.arguments)
    private let journal: AppLifecycleJournal
    public typealias SupervisorLaunch =
        @MainActor (URL, [String], @escaping @MainActor @Sendable (Bool) -> Void) -> Void
    private let launchSupervisor: SupervisorLaunch
    public init(
        journal: AppLifecycleJournal = AppLifecycleJournal(),
        launchSupervisor: @escaping SupervisorLaunch = { helper, arguments, complete in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.arguments = arguments
            NSWorkspace.shared.openApplication(at: helper, configuration: configuration) { @Sendable app, _ in
                let opened = app != nil
                Task { @MainActor in complete(opened) }
            }
        }
    ) {
        self.journal = journal
        self.launchSupervisor = launchSupervisor
    }
    public func begin() {
        do {
            state = try journal.begin()
            storageFailed = false
            startSupervisor()
        } catch { storageFailed = true }
    }
    public func finish() {
        guard let id = state.runID else { return }
        do { try journal.finish(runID: id) } catch { storageFailed = true }
    }
    public func acknowledge() {
        do {
            try journal.acknowledge()
            state = try journal.read()
        } catch { storageFailed = true }
    }
    public func setAutomaticRelaunch(_ enabled: Bool) async {
        do {
            try journal.setAutomaticRelaunch(enabled)
            state = try journal.read()
            storageFailed = false
            startSupervisor()
        } catch { storageFailed = true }
    }
    private func startSupervisor() {
        guard state.automaticRelaunch, !state.relaunchStopped else { return }
        let helper = AppLaunchContract.loginItemURL(in: Bundle.main.bundleURL)
        let arguments = [AppLaunchContract.superviseArgument, String(ProcessInfo.processInfo.processIdentifier)]
        launchSupervisor(helper, arguments) { [weak self] opened in
            let failure: AppLifecycleJournal.SupervisorFailure? = opened ? nil : .supervisorLaunch
            guard let self, failure != self.state.supervisorFailure else { return }
            self.state.supervisorFailure = failure
            do { try self.journal.recordSupervisorFailure(failure) } catch { self.storageFailed = true }
        }
    }
}
