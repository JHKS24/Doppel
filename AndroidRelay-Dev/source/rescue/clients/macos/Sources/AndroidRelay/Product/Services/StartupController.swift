import AndroidRelayCore
import AppKit
import Combine

@MainActor public final class StartupController: ObservableObject {
    public static let shared = StartupController()
    @Published public private(set) var state = AppLifecycleJournal.State()
    @Published public private(set) var storageFailed = false
    public let backgroundLaunch = AppLaunchContract.isBackground(CommandLine.arguments)
    private let journal: AppLifecycleJournal
    private let launchSupervisor: @MainActor (URL, [String]) async throws -> Void
    public init(
        journal: AppLifecycleJournal = AppLifecycleJournal(),
        launchSupervisor: @escaping @MainActor (URL, [String]) async throws -> Void = { helper, arguments in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.arguments = arguments
            _ = try await NSWorkspace.shared.openApplication(at: helper, configuration: configuration)
        }
    ) {
        self.journal = journal
        self.launchSupervisor = launchSupervisor
    }
    public func begin() {
        do {
            state = try journal.begin()
            storageFailed = false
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
            if enabled { await startSupervisor() }
        } catch { storageFailed = true }
    }
    public func startSupervisor() async {
        guard state.automaticRelaunch, !state.relaunchStopped else { return }
        let helper = AppLaunchContract.loginItemURL(in: Bundle.main.bundleURL)
        let arguments = [AppLaunchContract.superviseArgument, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try await launchSupervisor(helper, arguments)
            state.supervisorFailure = nil
        } catch {
            state.supervisorFailure = .supervisorLaunch
            do { try journal.recordSupervisorFailure(.supervisorLaunch) } catch { storageFailed = true }
        }
    }
}
