import AndroidRelayCore
import Combine
import CryptoKit
import Foundation

private struct CompanionTransferRetryBudget {
    let deadline: TimeInterval
    private var anchor: Int64?
    private var retries = 0
    init(deadline: TimeInterval) { self.deadline = deadline }
    mutating func observe(_ durableOffset: Int64) {
        guard let anchor else {
            self.anchor = durableOffset
            return
        }
        if durableOffset - anchor >= 262_144 {
            self.anchor = durableOffset
            retries = 0
        }
    }
    mutating func permitRetry(now: TimeInterval) -> Bool {
        guard now < deadline, retries < 3 else { return false }
        retries += 1
        return true
    }
}

@MainActor final class CompanionUpdateReconciliationStore {
    enum Outcome: String, Codable {
        case transferring, paused, delivered, committed, completed, rejected, failed, interrupted
    }
    struct Entry: Codable, Equatable {
        let deviceID: String
        let manifest: CompanionUpdateManifest
        var outcome: Outcome
        var stagedPath: String? = nil
        var verificationStopped: Bool? = nil
        var automaticAttempts: Int? = nil
        var lastAutomaticContext: String? = nil
        var automaticRetrySuppressed: Bool? = nil
        var shellInstallCompleted: Bool? = nil
        var lastAutomaticAttempt: Date? = nil
        var lastFailure: String? = nil
        var unsubmittedResource: String? {
            guard outcome == .delivered, verificationStopped != true, let stagedPath, stagedPath.hasPrefix("c7:") else {
                return nil
            }
            return InstallerCleanupJournal.gatewayResource(stagedPath)?.id
        }
    }
    static var defaultURL: URL? {
        InstallerCleanupJournal.defaultURL?.deletingLastPathComponent().appendingPathComponent(
            "companion-update-outcomes-v1.json")
    }
    private let url: URL?
    private var entries: [String: Entry]?
    init(url: URL? = CompanionUpdateReconciliationStore.defaultURL) { self.url = url }
    func entry(for deviceID: String) throws -> Entry? {
        try load()
        return entries?[deviceID]
    }
    func save(_ entry: Entry) throws {
        try load()
        try entry.manifest.validate(recordedInstall: true)
        guard !entry.deviceID.isEmpty, entry.deviceID.utf8.count <= 256 else { throw V2Error.invalid }
        var next = entries ?? [:]
        var entry = entry
        if let previous = next[entry.deviceID], previous.manifest == entry.manifest {
            entry.automaticAttempts = entry.automaticAttempts ?? previous.automaticAttempts
            entry.lastAutomaticContext = entry.lastAutomaticContext ?? previous.lastAutomaticContext
            entry.automaticRetrySuppressed = entry.automaticRetrySuppressed ?? previous.automaticRetrySuppressed
            if entry.outcome == .committed, entry.stagedPath == previous.stagedPath {
                entry.shellInstallCompleted = entry.shellInstallCompleted ?? previous.shellInstallCompleted
            }
            entry.lastAutomaticAttempt = entry.lastAutomaticAttempt ?? previous.lastAutomaticAttempt
            entry.lastFailure = entry.lastFailure ?? previous.lastFailure
        }
        try validateRetry(entry)
        next[entry.deviceID] = entry
        try write(next)
    }
    private func validateRetry(_ entry: Entry) throws {
        if let count = entry.automaticAttempts, !(0...3).contains(count) { throw V2Error.invalid }
        if let context = entry.lastAutomaticContext,
            context.utf8.count != 64 || !context.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        {
            throw V2Error.invalid
        }
    }
    func remove(deviceID: String) throws {
        try load()
        var next = entries ?? [:]
        next.removeValue(forKey: deviceID)
        try write(next)
    }
    private func load() throws {
        guard entries == nil else { return }
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            entries = [:]
            return
        }
        let meta = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard meta.isRegularFile == true, meta.isSymbolicLink != true, (meta.fileSize ?? Int.max) <= 262_144 else {
            throw V2Error.invalid
        }
        let next = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: url))
        guard next.count <= 128 else { throw V2Error.size }
        for (key, entry) in next {
            guard key == entry.deviceID, !key.isEmpty, key.utf8.count <= 256 else { throw V2Error.invalid }
            try entry.manifest.validate(recordedInstall: true)
            try validateRetry(entry)
            if let path = entry.stagedPath, InstallerCleanupJournal.gatewayResource(path) == nil {
                throw V2Error.invalid
            }
        }
        entries = next
    }
    private func write(_ next: [String: Entry]) throws {
        guard next.count <= 128 else { throw V2Error.size }
        if let url {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: url, options: .atomic)
            entries = next
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        entries = next
    }
}

struct CompanionUpdatePhone: Equatable, Sendable {
    enum InstallState: Equatable, Sendable { case pendingConsent, blockedPermission, installing, unknown }
    enum Route: Equatable, Sendable {
        case local(serial: String)
        case internet
        case nativeLAN(routeID: UUID)
    }
    let deviceID: String
    let route: Route
    let appPackage: String?
    let appVersionCode: Int64?
    let appVersionName: String?
    var isMetered: Bool = false
    var automaticUpdates: Bool = false
    var allowMeteredUpdates: Bool = false
    var supportsPackageInstaller: Bool = false
    var updateDeliveryAuthorized: Bool? = nil
    var requestCarriesPermission: Bool = false
    var installState: InstallState? = nil
    var updateResultKeys: Set<String> = []
    var connectionID: String? = nil
    var debuggingOn: Bool = false
    var hasADB: Bool { if case .local = route { true } else { false } }
    var hasUSB: Bool {
        guard case .local(let serial) = route else { return false }
        return !PairedDevice.isPersistentNetworkADBRoute(serial)
    }
    var canTakeOverInstall: Bool { hasADB && (installState == .pendingConsent || installState == .blockedPermission) }
    var waitForPhoneInstaller: Bool { !hasADB && installState != nil && installState != .unknown }
    var replacesPendingConsent: Bool { hasADB && installState == .pendingConsent }
    static let oncePrefix = "companionUpdateOnce:"
    static func allowsVersion(_ version: Int64, keys: Set<String>) -> Bool {
        !keys.contains { $0.hasPrefix(oncePrefix) } || keys.contains(oncePrefix + String(version))
    }
    func rejected(_ manifest: CompanionUpdateManifest, resourceID: String? = nil) -> Bool {
        !replacesPendingConsent && appPackage == manifest.packageName
            && updateResultKeys.contains(
                CompanionUpdateContract.rejectionPolicyKey(for: manifest, resourceID: resourceID))
    }
    func installFailure(resourceID: String?) -> CompanionUpdateError? {
        guard let resourceID else { return nil }
        let prefix = "companionUpdateFailed:" + resourceID + ":"
        if updateResultKeys.contains(prefix + "space") {
            return .installRejected("INSTALL_FAILED_INSUFFICIENT_STORAGE")
        }
        return updateResultKeys.contains(prefix + "unavailable") ? .interrupted : nil
    }
    var needsMeteredConsent: Bool {
        if case .nativeLAN = route { return false }
        if hasUSB { return false }
        return isMetered
    }
}

enum CompanionUpdateBlocker: Error, Equatable, Sendable {
    case phoneHeld
    case updateReceptionDisabled
}

struct CompanionUpdateLease {
    let serial: String
    let adbURL: URL?
    let label: String
    let isCurrent: @MainActor () -> Bool
    let release: @MainActor () async -> Void
    var gateway: GatewayUpdateRoute? = nil
    var installationStatus: (@MainActor () async throws -> ProductStatus)? = nil
}

@MainActor protocol CompanionUpdateEnvironment: AnyObject {
    var mainDeviceID: String? { get }
    var phoneHeld: Bool { get }
    func connectedPhone() -> CompanionUpdatePhone?
    func bundledManifest() throws -> CompanionUpdateManifest
    func verifiedArtifact() async throws -> CompanionUpdateArtifact
    func openRoute(for phone: CompanionUpdatePhone) async throws -> CompanionUpdateLease
}

@MainActor final class CompanionUpdateController: ObservableObject {
    private enum ReconciliationError: Error, Equatable {
        case rejected, adbAvailable, metered, failed(CompanionUpdateError, context: String)
    }
    static var phoneRejectionMessage: String { L10n.render("안드로이드에서 업데이트를 취소했습니다. 다시 시도해 주세요.") }
    enum Phase: Equatable {
        case idle
        case preparing
        case transferring
        case awaitingTransferReconnect
        case waitingForUnmetered
        case installing
        case awaitingReconnect
        case awaitingPhoneConsent
        case blockedInstallPermission
        case unknownOutcome(String)
        case completed(String)
        case upToDate(String)
        case failed(String)

        var label: String? {
            switch self {
            case .idle: nil
            case .preparing: L10n.render("업데이트 파일과 폰을 확인하는 중")
            case .transferring: L10n.render("폰으로 APK를 보내는 중")
            case .awaitingTransferReconnect: L10n.render("연결되면 업데이트 전송을 이어가요.")
            case .waitingForUnmetered: L10n.render("데이터 제한이 없는 연결을 기다리고 있어요.")
            case .installing: L10n.render("폰에 설치하고 있어요. 폰에 확인 창이 떠 있으면 눌러 주세요.")
            case .awaitingReconnect: L10n.render("폰 앱이 다시 연결되기를 기다리는 중")
            case .awaitingPhoneConsent: L10n.render("폰의 업데이트 화면에서 ‘Android 설치 화면으로 이동’을 눌러 설치해 주세요.")
            case .blockedInstallPermission:
                L10n.render("폰에서 \(RelayIdentity.current.name)의 앱 설치 권한을 켠 뒤 업데이트에서 ‘안드로이드 설치 화면으로 이동’을 눌러 주세요.")
            case .unknownOutcome:
                L10n.render("설치 결과를 알 수 없습니다. 폰을 다시 연결해 확인하거나 직접 다시 시도해 주세요.")
            case .completed(let version): L10n.render("폰 앱을 \(version)(으)로 업데이트했어요.")
            case .upToDate: L10n.render("최신 버전이에요")
            case .failed(let message): message
            }
        }

        var isActive: Bool {
            switch self {
            case .preparing, .transferring, .awaitingTransferReconnect, .installing, .awaitingReconnect,
                .awaitingPhoneConsent, .blockedInstallPermission:
                true
            default: false
            }
        }
    }

    var onInstalled: (@MainActor (String) async -> Void)?
    @Published var requiresMeteredConsent = false
    @Published private(set) var phase = Phase.idle {
        didSet {
            switch phase {
            case .upToDate, .completed: blocker = nil
            default: break
            }
            if phase != oldValue {
                switch phase {
                case .awaitingPhoneConsent: ProductDiagnostics.shared.recordCompanionUpdate(.waitingPhoneConsent)
                case .blockedInstallPermission:
                    ProductDiagnostics.shared.recordCompanionUpdate(.waitingInstallPermission)
                default: break
                }
            }
        }
    }
    @Published private(set) var bundled: CompanionUpdateManifest?
    @Published private(set) var bundleProblem: String?
    @Published private(set) var routeLabel: String?
    @Published private(set) var gatewayFailure: GatewayError?
    @Published private(set) var blocker: CompanionUpdateBlocker?
    @Published private(set) var transferredBytes: Int64 = 0
    @Published private(set) var totalBytes: Int64 = 0
    private weak var localSetup: DeviceSetupController?
    func coordinateInstallations(with setup: DeviceSetupController) {
        localSetup = setup
        $task.combineLatest($retryingCleanup).map { $0 != nil || $1 }.removeDuplicates()
            .assign(to: &setup.$connectedInstallBusy)
    }
    var isRunning: Bool { task != nil }
    var installBusy: Bool { localSetup?.installBusy ?? (isRunning || retryingCleanup) }
    enum CancellationAction: Equatable { case unavailable, cancelTransfer, stopAfterInstall, stopWaiting }
    enum CancellationOutcome: Equatable { case none, interruptedBeforeInstall, verificationStopped }
    var cancellationAction: CancellationAction {
        guard task != nil else { return .unavailable }
        return switch phase {
        case .preparing, .transferring, .awaitingTransferReconnect: .cancelTransfer
        case .installing: installSubmissionInFlight ? .stopAfterInstall : .stopWaiting
        case .awaitingReconnect, .awaitingPhoneConsent, .blockedInstallPermission, .unknownOutcome: .stopWaiting
        default: .unavailable
        }
    }
    @Published private(set) var cancellationOutcome = CancellationOutcome.none
    @Published private(set) var pendingCleanupCount = 0
    @Published private(set) var cleanupFailed = false
    @Published private(set) var cleanupFailure: CleanupFailure? {
        didSet { cleanupFailed = cleanupFailure != nil }
    }
    private let cleanupJournal: InstallerCleanupJournal
    @Published private(set) var retryingCleanup = false
    private var cleanupWaiters: [CheckedContinuation<Void, Never>] = []
    private var fencedDevices = Set<String>()
    private var attemptDeviceID: String?
    private let reconciliationStore: CompanionUpdateReconciliationStore
    private var automaticAttempt = false
    private var lastAutomaticDecision: ProductDiagnostics.CompanionUpdateDecision?
    private var meteredApproval = false
    private var awaitsPhonePermission = false
    private var installSubmissionInFlight = false
    private var interruptionCause: Error?
    nonisolated static let debuggingOpens = Duration.seconds(30)
    private var debuggingWait: (connection: String, over: Bool)?
    private var debuggingRecheck: Task<Void, Never>?
    func displayedPhase(for deviceID: String?) -> Phase {
        guard let deviceID, deviceID == attemptDeviceID else { return .idle }
        return phase
    }
    func displayedBlocker(for deviceID: String?) -> CompanionUpdateBlocker? {
        guard let deviceID, deviceID == attemptDeviceID else { return nil }
        return blocker
    }
    static func installTimeout(capabilities: Set<String>) -> Duration {
        capabilities.contains(V2Capabilities.retainedSelfUpdate) ? .seconds(120) : .seconds(10)
    }
    func quiesceForRemoval(deviceID: String) async throws {
        fencedDevices.insert(deviceID)
        if attemptDeviceID == deviceID {
            cancel()
            await task?.value
        }
        if retryingCleanup { await withCheckedContinuation { cleanupWaiters.append($0) } }
    }
    func removeDerivedData(deviceID: String) async throws {
        guard fencedDevices.contains(deviceID), attemptDeviceID != deviceID || task == nil,
            !retryingCleanup
        else { throw V2Error.busy }
        try await cleanupJournal.remove(device: deviceID)
        try reconciliationStore.remove(deviceID: deviceID)
        pendingCleanupCount = try await cleanupJournal.pending().count
        if pendingCleanupCount == 0 { cleanupFailure = nil }
    }
    func resumeAfterPairing(deviceID: String) throws {
        try (gatewayJournal ?? .application).access.resumeAfterPairing(deviceID)
        fencedDevices.remove(deviceID)
    }

    private let environment: any CompanionUpdateEnvironment
    private let runner: any CommandRunning
    private let transferRunner: any CommandRunning
    private let installRunner: any CommandRunning
    private let reconnectPolls: Int
    private let pollInterval: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let gatewayJournal: FileTransferJournal?
    private let retryNow: @Sendable () -> TimeInterval
    private let wallNow: () -> Date
    private var transferRetryBudget: CompanionTransferRetryBudget?
    @Published private var task: Task<Void, Never>?
    private var attempt = UUID()
    @Published private(set) var stopAfterInstall = false

    init(
        environment: any CompanionUpdateEnvironment,
        runner: any CommandRunning = LiveCommandRunner(timeout: ConnectionEnginePolicy.Update.commandTimeout),
        transferRunner: any CommandRunning = LiveCommandRunner(timeout: ConnectionEnginePolicy.Update.transferTimeout),
        installRunner: any CommandRunning = LiveCommandRunner(timeout: ConnectionEnginePolicy.Update.installTimeout),
        reconnectPolls: Int = ConnectionEnginePolicy.Update.reconnectPolls,
        cleanupJournal: InstallerCleanupJournal = InstallerCleanupJournal(),
        pollInterval: Duration = .seconds(ConnectionEnginePolicy.Update.reconnectPollSeconds),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        gatewayJournal: FileTransferJournal? = nil,
        reconciliationStore: CompanionUpdateReconciliationStore = CompanionUpdateReconciliationStore(),
        retryNow: @escaping @Sendable () -> TimeInterval = { V2MonotonicClock.now() },
        wallNow: @escaping () -> Date = { Date() }
    ) {
        self.environment = environment
        self.runner = runner
        self.transferRunner = transferRunner
        self.installRunner = installRunner
        self.reconnectPolls = max(1, reconnectPolls)
        self.cleanupJournal = cleanupJournal
        self.pollInterval = pollInterval
        self.sleep = sleep
        self.gatewayJournal = gatewayJournal
        self.reconciliationStore = reconciliationStore
        self.retryNow = retryNow
        self.wallNow = wallNow
        reloadBundle()
    }

    func reloadBundle() {
        do {
            bundled = try environment.bundledManifest()
            bundleProblem = nil
        } catch {
            bundled = nil
            bundleProblem = message(for: error)
        }
    }

    func reconcileConnectedPhone() {
        if task != nil {
            do { try checkpoint(attempt, phone: environment.connectedPhone()) } catch ReconciliationError.metered {
                return
            } catch {
                if interruptionCause == nil { interruptionCause = error }
                cancel()
            }
            return
        }
        var decision: ProductDiagnostics.CompanionUpdateDecision? = .skippedNotConnected
        defer {
            if let decision, decision != lastAutomaticDecision {
                ProductDiagnostics.shared.recordCompanionUpdate(decision)
            }
            lastAutomaticDecision = decision
        }
        guard !installBusy, let phone = environment.connectedPhone(),
            phone.deviceID == environment.mainDeviceID, !fencedDevices.contains(phone.deviceID)
        else { return }
        if attemptDeviceID != phone.deviceID {
            phase = .idle
            blocker = nil
            gatewayFailure = nil
            routeLabel = nil
            requiresMeteredConsent = false
            cancellationOutcome = .none
            transferredBytes = 0
            totalBytes = 0
        }
        attemptDeviceID = phone.deviceID
        do {
            decision = .skippedPendingInstall
            if try reconcileInstall(phone) {
                switch phase {
                case .completed, .upToDate: decision = .skippedCurrent
                case .failed: decision = .skippedPhonePolicy
                default: break
                }
                return
            }
            if phone.waitForPhoneInstaller {
                phase = pendingInstallPhase(phone, version: bundled?.versionName ?? "")
                return
            }
            if phone.installState == nil || phone.installState == .unknown,
                [.awaitingPhoneConsent, .blockedInstallPermission, .installing].contains(phase)
            {
                phase = .idle
            }
            decision = .skippedBundleUnavailable
            guard let manifest = bundled else { return }
            try manifest.validate()
            decision = .skippedVersionUnknown
            guard phone.appPackage == manifest.packageName, let installed = phone.appVersionCode, installed > 0 else {
                return
            }
            if installed >= manifest.versionCode {
                decision = .skippedCurrent
                phase = .upToDate(manifest.versionName)
                return
            }
            decision = .skippedPhonePolicy
            if phone.rejected(manifest) {
                try recordRejection(phone, manifest: manifest)
                return
            }
            if let entry = try reconciliationStore.entry(for: phone.deviceID), entry.manifest == manifest,
                entry.unsubmittedResource != nil, entry.automaticAttempts == 0
            {
                start(resumingManual: true)
                return
            }
            guard phone.automaticUpdates else {
                if phase == .waitingForUnmetered { phase = .idle }
                return
            }
            if waitsForDebugging(phone) {
                decision = nil
                return
            }
            start(automatic: true)
            if isRunning {
                decision = nil
            } else if phase == .waitingForUnmetered {
                decision = .skippedMetered
            } else if blocker == nil {
                decision = .skippedPreviousAttempt
            }
        } catch { phase = .failed(message(for: error)) }
    }

    private func waitsForDebugging(_ phone: CompanionUpdatePhone) -> Bool {
        guard phone.debuggingOn, !phone.hasADB else { return false }
        let connection = phone.connectionID ?? phone.deviceID
        if debuggingWait?.connection != connection {
            debuggingWait = (connection, false)
            debuggingRecheck?.cancel()
            debuggingRecheck = Task { [weak self, sleep] in
                do { try await sleep(Self.debuggingOpens) } catch { if Task.isCancelled { return } }
                guard let self, debuggingWait?.connection == connection else { return }
                debuggingWait?.over = true
                reconcileConnectedPhone()
            }
        }
        return debuggingWait?.over == false
    }

    private func reconcileInstall(_ phone: CompanionUpdatePhone, manualRetry: Bool = false) throws -> Bool {
        guard var entry = try reconciliationStore.entry(for: phone.deviceID) else { return false }
        let installed =
            phone.appPackage == entry.manifest.packageName && (phone.appVersionCode ?? 0) >= entry.manifest.versionCode
        let resourceID = entry.stagedPath.flatMap { InstallerCleanupJournal.gatewayResource($0)?.id }
        let failure = phone.installFailure(resourceID: resourceID)
        guard
            !phone.hasADB || installed || failure != nil
                || (entry.outcome == .rejected && !phone.replacesPendingConsent)
        else { return false }
        let deliveredBeforeFailure = entry.outcome == .failed && entry.stagedPath?.hasPrefix("c7:") == true
        guard [.delivered, .committed, .completed, .rejected].contains(entry.outcome) || deliveredBeforeFailure else {
            return false
        }
        if [.completed, .rejected].contains(entry.outcome), bundled != entry.manifest { return false }
        if installed {
            if entry.outcome == .rejected, entry.stagedPath == nil {
                phase = .upToDate(entry.manifest.versionName)
                return true
            }
            let newlyCompleted = entry.outcome != .completed
            if newlyCompleted {
                entry.outcome = .completed
                try reconciliationStore.save(entry)
            }
            phase = .completed(entry.manifest.versionName)
            if newlyCompleted {
                Task {
                    if let path = entry.stagedPath {
                        var ownsCleanup = true
                        if path.hasPrefix("c7:") {
                            do {
                                ownsCleanup = try await cleanupJournal.pending().contains {
                                    $0.device == phone.deviceID && $0.path == path
                                }
                            } catch {
                                ownsCleanup = false
                                cleanupFailure = .storage
                            }
                        }
                        if ownsCleanup { await cleanupAfterReconnect(path, device: phone.deviceID) }
                    }
                    await onInstalled?(phone.deviceID)
                }
            }
        } else if entry.outcome == .completed || deliveredBeforeFailure {
            return false
        } else if let failure {
            if phone.hasUSB, phone.automaticUpdates, !manualRetry, entry.outcome == .committed,
                entry.lastAutomaticContext != automaticContext(phone),
                !phone.rejected(entry.manifest, resourceID: resourceID)
            {
                phase = .failed(message(for: failure))
                return false
            }
            entry.outcome = .failed
            entry.stagedPath = nil
            entry.lastAutomaticContext = automaticContext(phone)
            entry.lastFailure = message(for: failure)
            try reconciliationStore.save(entry)
            phase = .failed(message(for: failure))
            if manualRetry { return false }
        } else if phone.rejected(entry.manifest, resourceID: resourceID) || entry.outcome == .rejected {
            entry.outcome = .rejected
            try reconciliationStore.save(entry)
            if manualRetry { return false }
            gatewayFailure = nil
            phase = .failed(Self.phoneRejectionMessage)
        } else if entry.unsubmittedResource != nil, phone.installState == nil, entry.manifest == bundled {
            return false
        } else if manualRetry && (phone.installState == nil || phone.installState == .unknown) {
            return false
        } else if entry.verificationStopped == true {
            cancellationOutcome = .verificationStopped
            phase = .unknownOutcome(entry.manifest.versionName)
        } else {
            phase = pendingInstallPhase(phone, version: entry.manifest.versionName)
        }
        return true
    }

    private func recordRejection(_ phone: CompanionUpdatePhone, manifest: CompanionUpdateManifest) throws {
        try reconciliationStore.save(.init(deviceID: phone.deviceID, manifest: manifest, outcome: .rejected))
        gatewayFailure = nil
        phase = .failed(Self.phoneRejectionMessage)
    }

    private func pendingInstallPhase(_ phone: CompanionUpdatePhone?, version: String) -> Phase {
        switch phone?.installState {
        case .pendingConsent: .awaitingPhoneConsent
        case .blockedPermission: .blockedInstallPermission
        case .installing: .installing
        default: .unknownOutcome(version)
        }
    }

    func requestedFromPhone(install: Bool, deviceID: String?) throws -> MacControlState {
        guard deviceID == environment.mainDeviceID else { throw CompanionUpdateError.changedDevice }
        let manifest = try environment.bundledManifest()
        if install {
            guard !installBusy else { throw CompanionUpdateError.interrupted }
            awaitsPhonePermission = true
            try checkPhonePolicy()
            let phone = environment.connectedPhone()
            if let phone, phone.requestCarriesPermission, phone.needsMeteredConsent, !phone.allowMeteredUpdates {
                awaitsPhonePermission = false
                requiresMeteredConsent = false
                throw CompanionUpdateError.interrupted
            }
            start(allowMetered: phone?.allowMeteredUpdates == true, requestedByPhone: true)
            if let blocker { throw blocker }
            if requiresMeteredConsent { throw CompanionUpdateError.interrupted }
        }
        return .init(companionUpdateVersion: manifest.versionCode)
    }

    func start(
        allowMetered: Bool = false, automatic: Bool = false, resumingManual: Bool = false,
        requestedByPhone: Bool = false
    ) {
        guard !installBusy, !fencedDevices.contains(environment.mainDeviceID ?? "") else { return }
        awaitsPhonePermission = requestedByPhone
        attemptDeviceID = environment.mainDeviceID
        interruptionCause = nil
        cancellationOutcome = .none
        requiresMeteredConsent = false
        gatewayFailure = nil
        blocker = nil
        do {
            if environment.connectedPhone() == nil, let device = attemptDeviceID,
                let previous = try reconciliationStore.entry(for: device),
                [.delivered, .committed].contains(previous.outcome)
            {
                phase = .unknownOutcome(previous.manifest.versionName)
                return
            }
            if let phone = environment.connectedPhone() {
                guard phone.deviceID == environment.mainDeviceID else { throw CompanionUpdateError.changedDevice }
                if try reconcileInstall(phone, manualRetry: !automatic) { return }
                if phone.waitForPhoneInstaller {
                    phase = pendingInstallPhase(phone, version: bundled?.versionName ?? "")
                    return
                }
                if automatic {
                    guard phone.automaticUpdates, let manifest = bundled, phone.appPackage == manifest.packageName,
                        let installed = phone.appVersionCode, installed > 0
                    else { return }
                    try manifest.validate()
                    if installed >= manifest.versionCode {
                        phase = .upToDate(manifest.versionName)
                        return
                    }
                    if phone.rejected(manifest) {
                        try recordRejection(phone, manifest: manifest)
                        return
                    }
                }
            } else if automatic {
                return
            }
            try checkPhonePolicy()
        } catch {
            blocker = error as? CompanionUpdateBlocker
            ProductDiagnostics.shared.recordFailure(error, connectionStage: .companionUpdate)
            phase = .failed(message(for: error))
            return
        }
        let permitsMetered = automatic ? environment.connectedPhone()?.allowMeteredUpdates == true : allowMetered
        if environment.connectedPhone()?.needsMeteredConsent == true && !permitsMetered {
            if automatic {
                phase = .waitingForUnmetered
                requiresMeteredConsent = false
            } else {
                requiresMeteredConsent = true
            }
            return
        }
        if automatic || resumingManual {
            do {
                guard let phone = environment.connectedPhone(), let manifest = bundled else { return }
                guard try reserveAutomaticAttempt(phone, manifest: manifest) else {
                    if phase == .idle, let entry = try reconciliationStore.entry(for: phone.deviceID),
                        entry.manifest == manifest,
                        ![.committed, .completed].contains(entry.outcome), entry.automaticRetrySuppressed != true,
                        let failure = entry.lastFailure
                    {
                        phase = .failed(failure)
                    }
                    return
                }
            } catch {
                phase = .failed(message(for: error))
                return
            }
        }
        automaticAttempt = automatic
        meteredApproval = permitsMetered
        requiresMeteredConsent = false
        let current = UUID()
        attempt = current
        stopAfterInstall = false
        cancellationOutcome = .none
        routeLabel = nil
        gatewayFailure = nil
        transferredBytes = 0
        totalBytes = 0
        transferRetryBudget = CompanionTransferRetryBudget(deadline: retryNow() + 1_800)
        phase = .preparing
        task = Task { [weak self] in
            await self?.run(current, allowMetered: permitsMetered)
            guard let self, self.attempt == current else { return }
            self.task = nil
            if case .completed = self.phase, self.environment.connectedPhone()?.hasADB == true {
                await self.retryPendingCleanup()
            }
            if self.interruptionCause as? ReconciliationError == .metered {
                self.requiresMeteredConsent = !self.automaticAttempt
            }
            if self.phase == .awaitingPhoneConsent || self.phase == .blockedInstallPermission
                || self.interruptionCause as? ReconciliationError == .adbAvailable
            {
                self.reconcileConnectedPhone()
            }
        }
    }

    private func reserveAutomaticAttempt(_ phone: CompanionUpdatePhone, manifest: CompanionUpdateManifest) throws
        -> Bool
    {
        let context = automaticContext(phone)
        let previous = try reconciliationStore.entry(for: phone.deviceID).flatMap { $0.manifest == manifest ? $0 : nil }
        let staged = previous?.unsubmittedResource != nil
        let manual = staged && previous?.automaticAttempts == 0
        if var previous {
            let retryOnUSB =
                phone.hasUSB && previous.outcome == .committed
                && phone.installFailure(
                    resourceID: previous.stagedPath.flatMap { InstallerCleanupJournal.gatewayResource($0)?.id }) != nil
            if retryOnUSB { previous.outcome = .failed }
            if phone.hasADB, previous.stagedPath?.hasPrefix("c7:") == true,
                previous.outcome == .committed || (previous.outcome == .rejected && phone.replacesPendingConsent)
            {
                return true
            }
            guard staged || ![.delivered, .committed, .completed, .rejected].contains(previous.outcome),
                previous.automaticRetrySuppressed != true
            else { return false }
            if !staged, !retryOnUSB, previous.lastAutomaticContext == nil {
                previous.lastAutomaticContext = context
                previous.automaticAttempts = previous.automaticAttempts ?? 1
                if previous.outcome == .interrupted { previous.automaticRetrySuppressed = true }
                try reconciliationStore.save(previous)
                return false
            }
            guard manual || previous.lastAutomaticContext != context else { return false }
            if (previous.automaticAttempts ?? 1) >= 3, let last = previous.lastAutomaticAttempt,
                abs(wallNow().timeIntervalSince(last)) < 86_400
            {
                return false
            }
        }
        try reconciliationStore.save(
            .init(
                deviceID: phone.deviceID, manifest: manifest,
                outcome: staged ? .delivered : .transferring, stagedPath: staged ? previous?.stagedPath : nil,
                automaticAttempts: min(3, (previous?.automaticAttempts ?? 0) + 1), lastAutomaticContext: context,
                lastAutomaticAttempt: wallNow()))
        return true
    }

    private func automaticContext(_ phone: CompanionUpdatePhone) -> String {
        let fields = [
            phone.connectionID ?? "", String(describing: phone.route),
            String(phone.needsMeteredConsent), String(phone.automaticUpdates), String(phone.allowMeteredUpdates),
            String(phone.supportsPackageInstaller), String(describing: phone.updateDeliveryAuthorized),
        ]
        return SHA256.hash(data: Data(fields.joined(separator: "\u{0}").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    func cancel() {
        guard let task else { return }
        if phase == .installing && installSubmissionInFlight {
            stopAfterInstall = true
        } else {
            task.cancel()
        }
    }

    private func run(_ current: UUID, allowMetered: Bool) async {
        var lease: CompanionUpdateLease?
        var remotePath: String?
        var remoteDevice: String?
        var deliveredPath: String?
        var installStarted = false
        var submissionResourceID: String?
        var targetManifest: CompanionUpdateManifest?
        var gatewayUpload: (device: String, key: String, hash: String, size: Int64)?
        do {
            let artifact = try await environment.verifiedArtifact()
            try checkpoint(current)
            let manifest = artifact.manifest
            try manifest.validate()
            targetManifest = manifest
            bundled = manifest
            bundleProblem = nil
            guard var candidatePhone = environment.connectedPhone() else { throw CompanionUpdateError.notConnected }
            guard candidatePhone.deviceID == attemptDeviceID, candidatePhone.deviceID == environment.mainDeviceID else {
                throw CompanionUpdateError.changedDevice
            }
            guard CompanionUpdatePhone.allowsVersion(manifest.versionCode, keys: candidatePhone.updateResultKeys) else {
                throw CompanionUpdateBlocker.updateReceptionDisabled
            }
            if try reconcileInstall(candidatePhone, manualRetry: !automaticAttempt) { return }
            if candidatePhone.waitForPhoneInstaller {
                phase = pendingInstallPhase(candidatePhone, version: manifest.versionName)
                return
            }
            if let package = candidatePhone.appPackage, package != manifest.packageName {
                throw CompanionUpdateError.unexpectedPackage
            }
            if let installed = candidatePhone.appVersionCode,
                try !needsInstall(installed: installed, manifest: manifest)
            {
                return
            }

            if candidatePhone.needsMeteredConsent && !allowMetered { throw ReconciliationError.metered }
            let previous = try reconciliationStore.entry(for: candidatePhone.deviceID)
            let staged = previous?.manifest == manifest ? previous?.unsubmittedResource : nil
            if let staged {
                deliveredPath = "c7:" + staged
            } else {
                try reconciliationStore.save(
                    .init(
                        deviceID: candidatePhone.deviceID, manifest: manifest, outcome: .transferring,
                        automaticAttempts: automaticAttempt ? nil : 0,
                        automaticRetrySuppressed: automaticAttempt ? nil : false))
            }
            var route: CompanionUpdateLease
            do { route = try await environment.openRoute(for: candidatePhone) } catch {
                try checkpoint(current, phone: candidatePhone)
                guard Self.canResumeTransfer(error), let budget = transferRetryBudget else { throw error }
                phase = .awaitingTransferReconnect
                let recovered = try await waitForTransferRoute(
                    deviceID: candidatePhone.deviceID, manifest: manifest,
                    attempt: current, allowMetered: allowMetered, deadline: budget.deadline)
                candidatePhone = recovered.0
                route = recovered.1
            }
            lease = route
            try checkpoint(current, phone: candidatePhone, lease: route)
            routeLabel = route.label

            gatewayTransfer: if var gateway = route.gateway, route.adbURL == nil,
                candidatePhone.supportsPackageInstaller
                    || (candidatePhone.appVersionCode ?? 0) >= CompanionUpdateContract.primaryUserGatewayVersion
            {
                let phone = candidatePhone
                ProductDiagnostics.shared.recordCompanionUpdate(.startedGateway)
                totalBytes = manifest.byteCount
                let uploader = GatewayCompanionUpdate(journal: gatewayJournal ?? .application)
                gatewayUpload = (
                    phone.deviceID,
                    (gatewayJournal ?? .application).key(
                        device: phone.deviceID,
                        source: artifact.apkURL.standardizedFileURL.path + "|companionUpdate"), manifest.sha256,
                    manifest.byteCount
                )
                let id: String
                while true {
                    if let staged {
                        id = staged
                        break
                    }
                    guard let transferRetryBudget, retryNow() < transferRetryBudget.deadline else {
                        throw BulkTransferError.paused
                    }
                    phase = .transferring
                    do {
                        let supportsCleanup = gateway.connection.capabilities.contains("updateCleanupV1")
                        id = try await uploader.stage(
                            artifact, deviceID: phone.deviceID, route: gateway,
                            offered: { [cleanupJournal] id in
                                if supportsCleanup {
                                    try await cleanupJournal.add(device: phone.deviceID, path: "c7:" + id)
                                }
                            },
                            progress: { [weak self] bytes, total in
                                try await self?.transferProgress(bytes, total: total, attempt: current)
                            })
                        break
                    } catch {
                        try checkpoint(current, phone: phone)
                        ProductDiagnostics.shared.recordFailure(error, connectionStage: .companionTransfer)
                        guard Self.canResumeTransfer(error),
                            self.transferRetryBudget?.permitRetry(now: retryNow()) == true
                        else { throw error }
                        phase = .awaitingTransferReconnect
                        await route.release()
                        lease = nil
                        let resumed = try await waitForTransferRoute(
                            deviceID: phone.deviceID, manifest: manifest,
                            attempt: current, allowMetered: allowMetered, deadline: transferRetryBudget.deadline)
                        route = resumed.1
                        lease = route
                        routeLabel = route.label
                        try checkpoint(current, phone: resumed.0, lease: route)
                        if let installed = resumed.0.appVersionCode,
                            try !needsInstall(installed: installed, manifest: manifest)
                        {
                            await route.release()
                            lease = nil
                            return
                        }
                        if route.adbURL != nil {
                            candidatePhone = resumed.0
                            if candidatePhone.installState == .installing {
                                phase = .installing
                                await route.release()
                                return
                            }
                            break gatewayTransfer
                        }
                        guard let next = route.gateway,
                            resumed.0.supportsPackageInstaller
                                || (resumed.0.appVersionCode ?? 0) >= CompanionUpdateContract.primaryUserGatewayVersion
                        else { throw CompanionUpdateError.primaryUserInstallerRequired }
                        gateway = next
                    }
                }
                ProductDiagnostics.shared.recordCompanionUpdate(.pushed)
                deliveredPath = "c7:" + id
                try reconciliationStore.save(
                    .init(
                        deviceID: phone.deviceID, manifest: manifest,
                        outcome: .delivered, stagedPath: deliveredPath))
                if gateway.connection.capabilities.contains("updateCleanupV1") {
                    remotePath = "c7:" + id
                    remoteDevice = phone.deviceID
                    pendingCleanupCount = try await cleanupJournal.pending().count
                }
                try checkpoint(current, phone: phone, lease: route)
                if let live = environment.connectedPhone(), live.appPackage == manifest.packageName,
                    (live.appVersionCode ?? 0) >= manifest.versionCode
                {
                    await route.release()
                    lease = nil
                    _ = try reconcileInstall(live)
                    return
                }
                if let live = environment.connectedPhone(), let state = live.installState, state != .unknown {
                    phase = pendingInstallPhase(live, version: manifest.versionName)
                    await route.release()
                    lease = nil
                    return
                }
                installStarted = true
                submissionResourceID = id
                try reconciliationStore.save(
                    .init(deviceID: phone.deviceID, manifest: manifest, outcome: .committed, stagedPath: "c7:" + id))
                installSubmissionInFlight = true
                phase = .installing
                do {
                    defer { installSubmissionInFlight = false }
                    _ = try await gateway.connection.request(
                        .companionUpdate, resourceID: id,
                        parameters: [
                            "packageName": .string(manifest.packageName), "versionCode": .integer(manifest.versionCode),
                            "sha256": .string(manifest.sha256),
                        ],
                        timeout: Self.installTimeout(capabilities: gateway.connection.capabilities))
                } catch let GatewayError.rejected(code) {
                    installStarted = false
                    if code == .corrupt || code == .not_found { deliveredPath = nil }
                    throw GatewayError.rejected(code)
                } catch {
                }
                await route.release()
                lease = nil
                if stopAfterInstall { throw CancellationError() }
                phase = .awaitingReconnect
                do {
                    try await waitForUpdatedPhone(
                        deviceID: phone.deviceID, manifest: manifest, attempt: current, resourceID: id)
                } catch ReconciliationError.adbAvailable {
                    phase = .preparing
                    await run(current, allowMetered: allowMetered)
                    return
                }
                await onInstalled?(phone.deviceID)
                if let remotePath { await cleanupAfterReconnect(remotePath, device: phone.deviceID) }
                try reconciliationStore.save(.init(deviceID: phone.deviceID, manifest: manifest, outcome: .completed))
                phase = .completed(manifest.versionName)
                return
            }
            let phone = candidatePhone
            if route.gateway != nil, route.adbURL == nil { throw CompanionUpdateError.primaryUserInstallerRequired }
            guard let adbURL = route.adbURL else { throw CompanionUpdateError.notConnected }
            ProductDiagnostics.shared.recordCompanionUpdate(.startedADB)

            let listed = try await runner.run(
                executableURL: adbURL,
                arguments: CompanionUpdateContract.installedVersionArguments(serial: route.serial))
            try checkpoint(current, phone: phone, lease: route)
            guard listed.exitCode == 0,
                let installed = CompanionUpdateContract.parseInstalledVersionCode(listed.standardOutput)
            else { throw CompanionUpdateError.installedVersionUnknown }
            guard try needsInstall(installed: installed, manifest: manifest) else {
                await route.release()
                lease = nil
                return
            }

            phase = .transferring
            let path = CompanionUpdateContract.remoteAPKPath(transferID: UUID())
            try await cleanupJournal.add(device: phone.deviceID, path: path)
            pendingCleanupCount = try await cleanupJournal.pending().count
            remotePath = path
            remoteDevice = phone.deviceID
            let pushed: CommandResult
            do {
                pushed = try await transferRunner.run(
                    executableURL: adbURL,
                    arguments: CompanionUpdateContract.pushArguments(
                        serial: route.serial, localAPK: artifact.apkURL, remotePath: path))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try checkpoint(current, phone: phone, lease: route)
                throw CompanionUpdateError.transferFailed
            }
            try checkpoint(current, phone: phone, lease: route)
            guard pushed.exitCode == 0 else { throw CompanionUpdateError.transferFailed }
            ProductDiagnostics.shared.recordCompanionUpdate(.pushed)

            let hashed: CommandResult
            do {
                hashed = try await runner.run(
                    executableURL: adbURL,
                    arguments: CompanionUpdateContract.remoteHashArguments(serial: route.serial, remotePath: path))
            } catch {
                try checkpoint(current, phone: phone, lease: route)
                throw CompanionUpdateError.transferFailed
            }
            try checkpoint(current, phone: phone, lease: route)
            guard hashed.exitCode == 0,
                CompanionUpdateContract.parseRemoteSHA256(hashed.standardOutput, remotePath: path) == manifest.sha256
            else { throw CompanionUpdateError.remoteHashMismatch }

            let identity: ProductStatus
            if let installationStatus = route.installationStatus {
                identity = try await installationStatus()
            } else {
                identity = try await ADBClient(executableURL: adbURL, runner: runner)
                    .product(ProductRequest(action: "status", target: phone.deviceID), serial: route.serial)
            }
            try checkpoint(current, phone: phone, lease: route)
            guard identity.deviceID == phone.deviceID else { throw CompanionUpdateError.changedDevice }
            guard identity.connected else {
                if identity.pausedUntil > Int64(Date().timeIntervalSince1970 * 1_000) {
                    throw CompanionUpdateBlocker.phoneHeld
                }
                throw CompanionUpdateError.notConnected
            }
            if identity.policy["companionUpdatesEnabled"] == false
                || !CompanionUpdatePhone.allowsVersion(
                    manifest.versionCode, keys: Set(identity.policy.filter(\.value).keys))
            {
                throw CompanionUpdateBlocker.updateReceptionDisabled
            }
            if let installed = identity.appVersionCode, try !needsInstall(installed: installed, manifest: manifest) {
                await removeRemote(path, device: phone.deviceID, lease: route)
                await route.release()
                lease = nil
                return
            }

            installStarted = true
            deliveredPath = nil
            submissionResourceID = InstallerCleanupJournal.gatewayResource(path)?.id
            try reconciliationStore.save(
                .init(deviceID: phone.deviceID, manifest: manifest, outcome: .committed, stagedPath: path))
            installSubmissionInFlight = true
            phase = .installing
            let install = try CompanionUpdateContract.installArguments(serial: route.serial, remotePath: path)
            let installRunner = installRunner
            let outcome = await Task { () -> CompanionInstallOutcome in
                guard let result = try? await installRunner.run(executableURL: adbURL, arguments: install) else {
                    return .indeterminate
                }
                return CompanionUpdateContract.installOutcome(result)
            }.value
            installSubmissionInFlight = false
            if case .rejected(let code) = outcome {
                installStarted = false
                throw CompanionUpdateError.installRejected(code)
            }
            if outcome == .success {
                try reconciliationStore.save(
                    .init(
                        deviceID: phone.deviceID, manifest: manifest, outcome: .committed,
                        stagedPath: path, shellInstallCompleted: true))
            }
            await removeRemote(path, device: phone.deviceID, lease: route)
            remotePath = nil
            await route.release()
            lease = nil
            if stopAfterInstall { throw CancellationError() }
            phase = .awaitingReconnect
            try await waitForUpdatedPhone(
                deviceID: phone.deviceID, manifest: manifest, attempt: current, resourceID: submissionResourceID)
            await onInstalled?(phone.deviceID)
            await cleanupAfterReconnect(path, device: phone.deviceID)
            try reconciliationStore.save(.init(deviceID: phone.deviceID, manifest: manifest, outcome: .completed))
            phase = .completed(manifest.versionName)
        } catch {
            let cause = interruptionCause ?? error
            let failureContext: String?
            if case ReconciliationError.failed(_, let context) = cause {
                installStarted = false
                deliveredPath = nil
                if automaticAttempt, let phone = environment.connectedPhone(), phone.hasUSB, phone.automaticUpdates,
                    phone.deviceID == attemptDeviceID, phone.installFailure(resourceID: submissionResourceID) != nil
                {
                    failureContext = nil
                    interruptionCause = ReconciliationError.adbAvailable
                } else {
                    failureContext = context
                }
            } else {
                failureContext = nil
            }
            let unsubmitted = !installStarted && deliveredPath != nil && submissionResourceID == nil
            let error: Error =
                if case PhoneHoldError.held = cause {
                    CompanionUpdateBlocker.phoneHeld
                } else { cause }
            ProductDiagnostics.shared.recordFailure(error, connectionStage: .companionUpdate)
            var preservedTransfer = false
            if !installStarted, !Task.isCancelled, !(error is CancellationError),
                Self.canPreserveTransfer(error), let upload = gatewayUpload
            {
                do {
                    if let saved = try (gatewayJournal ?? .application).load(upload.key),
                        saved.device == upload.device, saved.sha256 == upload.hash, saved.size == upload.size,
                        saved.purpose == .companionUpdate, [.paused, .checking].contains(saved.phase)
                    {
                        preservedTransfer = try await cleanupJournal.retainForResume(
                            device: upload.device,
                            path: "c7:" + saved.id.replacingOccurrences(of: "-", with: ""),
                            until: saved.updated.addingTimeInterval(86_400))
                    }
                } catch {
                    preservedTransfer = true
                    cleanupFailure = .storage
                }
            }
            guard current == attempt else { return }
            blocker = error as? CompanionUpdateBlocker
            let live = environment.connectedPhone().flatMap { $0.deviceID == attemptDeviceID ? $0 : nil }
            let routeRefused = Self.refusedOverRoute(error, phone: live)
            gatewayFailure = routeRefused ? nil : error as? GatewayError
            let terminalRejection =
                error as? ReconciliationError == .rejected
                || (installStarted
                    && targetManifest.map { live?.rejected($0, resourceID: submissionResourceID) == true } == true)
            if let manifest = targetManifest ?? bundled, let device = attemptDeviceID {
                do {
                    try reconciliationStore.save(
                        .init(
                            deviceID: device, manifest: manifest,
                            outcome: terminalRejection
                                ? .rejected
                                : installStarted
                                    ? .committed
                                    : unsubmitted
                                        ? .delivered
                                        : preservedTransfer
                                            ? .paused
                                            : error is CancellationError
                                                || error as? CompanionUpdateError == .interrupted
                                                ? .interrupted : .failed,
                            stagedPath: installStarted
                                ? remotePath ?? deliveredPath ?? reconciliationStore.entry(for: device)?.stagedPath
                                : deliveredPath,
                            verificationStopped: installStarted && error is CancellationError ? true : nil,
                            lastAutomaticContext: failureContext,
                            automaticRetrySuppressed: !installStarted && error is CancellationError
                                && interruptionCause == nil ? true : nil,
                            lastFailure: error is CancellationError || error as? ReconciliationError == .metered
                                ? nil
                                : routeRefused ? Self.routeRefusalMessage : message(for: error)))
                } catch {
                    await lease?.release()
                    phase = .failed(L10n.render("업데이트 정보를 저장하지 못했습니다. 다시 연결한 뒤 시도해 주세요."))
                    return
                }
            }
            if !preservedTransfer, let remotePath, let remoteDevice, let lease {
                await removeRemote(remotePath, device: remoteDevice, lease: lease)
            }
            if !preservedTransfer, let lease, lease.gateway != nil, let phone = environment.connectedPhone(),
                phone.deviceID == environment.mainDeviceID
            {
                do {
                    let pending = try await cleanupJournal.pending()
                    for entry in pending where entry.device == phone.deviceID {
                        await removeRemote(entry.path, device: entry.device, lease: lease)
                    }
                } catch { cleanupFailure = .storage }
            }
            do { pendingCleanupCount = try await cleanupJournal.pending().count } catch { cleanupFailure = .storage }
            if let lease { await lease.release() }
            if error as? ReconciliationError == .metered {
                interruptionCause = error
                phase = automaticAttempt ? .waitingForUnmetered : .idle
                return
            }
            if installStarted && error is CancellationError { cancellationOutcome = .verificationStopped }
            if terminalRejection {
                gatewayFailure = nil
                phase = .failed(Self.phoneRejectionMessage)
                return
            }
            let phoneIsAsking =
                unsubmitted && !(error is CancellationError)
                && [.pendingConsent, .blockedPermission, .installing].contains(live?.installState)
            if installStarted || phoneIsAsking {
                if error is CancellationError {
                    cancellationOutcome = .verificationStopped
                    phase = .unknownOutcome(targetManifest?.versionName ?? "")
                    return
                }
                phase = pendingInstallPhase(live, version: targetManifest?.versionName ?? "")
                return
            }
            if error is CancellationError {
                cancellationOutcome = .interruptedBeforeInstall
                phase = .failed(message(for: CompanionUpdateError.interrupted))
            } else {
                phase = .failed(routeRefused ? Self.routeRefusalMessage : message(for: error))
            }
        }
    }

    static func refusedOverRoute(_ error: Error, phone: CompanionUpdatePhone?) -> Bool {
        guard let phone, phone.updateDeliveryAuthorized == true, phone.route == .internet else { return false }
        switch error {
        case GatewayError.rejected(.permission), BulkTransferError.remote(.permission): return true
        default: return false
        }
    }
    static var routeRefusalMessage: String {
        L10n.render("업데이트 받기는 켜져 있지만 폰이 이 연결로는 파일을 받지 않았어요. 같은 Wi-Fi나 USB로 다시 시도하거나 폰에서 ‘모바일 데이터로 업데이트 허용’을 켜 주세요.")
    }

    private func transferProgress(_ bytes: Int64, total: Int64, attempt current: UUID) throws {
        try checkpoint(current)
        guard total == totalBytes, (0...total).contains(bytes) else { return }
        transferredBytes = bytes
        transferRetryBudget?.observe(bytes)
    }

    private static func canPreserveTransfer(_ error: Error) -> Bool {
        if case CompanionUpdateError.notConnected = error { return true }
        if case ReconciliationError.metered = error { return true }
        return canResumeTransfer(error)
    }

    private static func canResumeTransfer(_ error: Error) -> Bool {
        switch error {
        case BulkTransferError.paused, BulkTransferError.timedOut, BulkTransferError.checking,
            BulkTransferError.remote(.busy), BulkTransferError.remote(.unavailable),
            RelayWebSocketError.notConnected, RelayWebSocketError.peerUnavailable,
            V2Error.closed, V2Error.handshakeRequired, V2Error.busy,
            GatewayError.closed, GatewayError.timedOut, GatewayError.directUnavailable,
            MobileDataError.notConnected, ProductError.notConnected, CompanionUpdateError.notConnected,
            NativeLANBridgeError.closed, NativeLANBridgeError.connectDeadline, NativeLANBridgeError.handshakeDeadline:
            return true
        default: return false
        }
    }

    private func waitForTransferRoute(
        deviceID: String, manifest: CompanionUpdateManifest,
        attempt current: UUID, allowMetered: Bool, deadline: TimeInterval
    ) async throws
        -> (CompanionUpdatePhone, CompanionUpdateLease)
    {
        for _ in 0..<reconnectPolls {
            guard retryNow() < deadline else { throw BulkTransferError.paused }
            try await sleep(pollInterval)
            try checkpoint(current)
            guard retryNow() < deadline else { throw BulkTransferError.paused }
            guard environment.mainDeviceID == deviceID else { throw CompanionUpdateError.changedDevice }
            guard let phone = environment.connectedPhone() else { continue }
            guard phone.deviceID == deviceID else { throw CompanionUpdateError.changedDevice }
            if let package = phone.appPackage, package != manifest.packageName {
                throw CompanionUpdateError.unexpectedPackage
            }
            guard !phone.needsMeteredConsent || allowMetered else { throw ReconciliationError.metered }
            do { return (phone, try await environment.openRoute(for: phone)) } catch {
                if !Self.canResumeTransfer(error) { throw error }
            }
        }
        throw CompanionUpdateError.notConnected
    }

    private func needsInstall(installed: Int64, manifest: CompanionUpdateManifest) throws -> Bool {
        switch CompanionUpdateContract.plan(installedVersionCode: installed, bundledVersionCode: manifest.versionCode) {
        case .install: return true
        case .alreadyCurrent:
            phase = .upToDate(manifest.versionName)
            return false
        case .downgrade:
            if automaticAttempt {
                phase = .upToDate(manifest.versionName)
                return false
            }
            throw CompanionUpdateError.downgrade(installed: installed, bundled: manifest.versionCode)
        }
    }

    private func checkpoint(
        _ current: UUID, phone: CompanionUpdatePhone? = nil,
        lease: CompanionUpdateLease? = nil
    ) throws {
        try Task.checkCancellation()
        guard current == attempt else { throw CancellationError() }
        if let id = attemptDeviceID, fencedDevices.contains(id) { throw CancellationError() }
        guard environment.mainDeviceID == attemptDeviceID else { throw CompanionUpdateError.changedDevice }
        let checkingInstallation = cancellationAction == .stopWaiting || cancellationAction == .stopAfterInstall
        if !checkingInstallation { try checkPhonePolicy() }
        if let live = environment.connectedPhone() {
            guard live.deviceID == attemptDeviceID else { throw CompanionUpdateError.changedDevice }
            if !checkingInstallation && automaticAttempt && !live.automaticUpdates {
                throw CompanionUpdateError.interrupted
            }
            if automaticAttempt {
                guard live.appPackage == bundled?.packageName else { throw CompanionUpdateError.unexpectedPackage }
                guard let version = live.appVersionCode, version > 0 else {
                    throw CompanionUpdateError.installedVersionUnknown
                }
            }
            if !checkingInstallation && live.needsMeteredConsent
                && !(automaticAttempt ? live.allowMeteredUpdates : meteredApproval)
            {
                throw ReconciliationError.metered
            }
        }
        if let phone, environment.mainDeviceID != phone.deviceID { throw CompanionUpdateError.changedDevice }
        if let lease, !lease.isCurrent() { throw CompanionUpdateError.changedDevice }
    }

    private func checkPhonePolicy() throws {
        if environment.phoneHeld { throw CompanionUpdateBlocker.phoneHeld }
        guard let phone = environment.connectedPhone() else { return }
        if let version = bundled?.versionCode,
            !CompanionUpdatePhone.allowsVersion(version, keys: phone.updateResultKeys)
        {
            throw CompanionUpdateBlocker.updateReceptionDisabled
        }
        if phone.updateDeliveryAuthorized != false {
            awaitsPhonePermission = false
            return
        }
        guard awaitsPhonePermission, phone.requestCarriesPermission else {
            throw CompanionUpdateBlocker.updateReceptionDisabled
        }
    }

    private func waitForUpdatedPhone(
        deviceID: String, manifest: CompanionUpdateManifest, attempt current: UUID,
        resourceID: String? = nil
    ) async throws {
        var poll = 0
        while poll < reconnectPolls {
            try checkpoint(current)
            guard environment.mainDeviceID == deviceID else { throw CompanionUpdateError.changedDevice }
            if let phone = environment.connectedPhone(), phone.deviceID == deviceID,
                (phone.appVersionCode ?? 0) >= manifest.versionCode
            {
                guard phone.appPackage == manifest.packageName else { throw CompanionUpdateError.verificationFailed }
                return
            }
            if let phone = environment.connectedPhone(), phone.deviceID == deviceID {
                if (!phone.hasADB || resourceID != nil), phone.rejected(manifest, resourceID: resourceID) {
                    throw ReconciliationError.rejected
                }
                if phone.canTakeOverInstall,
                    try reconciliationStore.entry(for: deviceID)?.stagedPath?.hasPrefix("c7:") == true
                {
                    throw ReconciliationError.adbAvailable
                }
                if let failure = phone.installFailure(resourceID: resourceID) {
                    throw ReconciliationError.failed(failure, context: automaticContext(phone))
                }
            }
            if let phone = environment.connectedPhone(), phone.deviceID == deviceID, phone.installState != nil {
                phase = pendingInstallPhase(phone, version: manifest.versionName)
                if phone.installState != .unknown { poll = 0 } else { poll += 1 }
            } else {
                poll += 1
            }
            if poll < reconnectPolls { try await sleep(pollInterval) }
        }
        throw CompanionUpdateError.reconnectTimedOut
    }

    private func cleanupAfterReconnect(_ path: String, device: String) async {
        guard let phone = environment.connectedPhone() else {
            cleanupFailure = .phoneUnreachable
            return
        }
        guard phone.deviceID == device else {
            cleanupFailure = .deviceChanged
            return
        }
        do {
            let lease = try await environment.openRoute(for: phone)
            await removeRemote(path, device: device, lease: lease)
            await lease.release()
        } catch { cleanupFailure = .classify(error) }
    }

    private func removeRemote(_ path: String, device: String, lease: CompanionUpdateLease) async {
        guard !fencedDevices.contains(device), lease.isCurrent() else {
            cleanupFailure = .deviceChanged
            return
        }
        do {
            if let pending = try reconciliationStore.entry(for: device),
                [.delivered, .committed].contains(pending.outcome)
                    || pending.outcome == .failed && pending.stagedPath?.hasPrefix("c7:") == true,
                pending.stagedPath == nil || pending.stagedPath == path,
                path.hasPrefix("c7:") || pending.shellInstallCompleted != true
            {
                guard let live = environment.connectedPhone(), live.deviceID == device,
                    environment.mainDeviceID == device,
                    live.appPackage == pending.manifest.packageName,
                    (live.appVersionCode ?? 0) >= pending.manifest.versionCode
                else { return }
            }
            if let gateway = lease.gateway, lease.adbURL == nil || path.hasPrefix("c7:"),
                let resource = InstallerCleanupJournal.gatewayResource(path)
            {
                _ = try await Task {
                    try await gateway.connection.request(
                        .updateCleanup, resourceID: resource.id,
                        parameters: ["scope": .string(resource.scope)])
                }.value
            } else if let adbURL = lease.adbURL {
                guard !path.hasPrefix("c7:") else { throw CleanupFailure.capabilityRequired }
                let arguments = try CompanionUpdateContract.removeArguments(serial: lease.serial, remotePath: path)
                let runner = runner
                let result = try await Task { try await runner.run(executableURL: adbURL, arguments: arguments) }.value
                guard result.exitCode == 0 else { throw CleanupFailure.commandRejected(result.exitCode) }
            } else {
                throw CleanupFailure.phoneUnreachable
            }
            guard !fencedDevices.contains(device), lease.isCurrent(), environment.mainDeviceID == device else {
                throw CleanupFailure.deviceChanged
            }
            do { try await cleanupJournal.removed(device: device, path: path) } catch {
                cleanupFailure = .storage
                return
            }
        } catch { cleanupFailure = .classify(error) }
        do {
            pendingCleanupCount = try await cleanupJournal.pending().count
            if pendingCleanupCount == 0 { cleanupFailure = nil }
        } catch { cleanupFailure = .storage }
    }

    func retryPendingCleanup() async {
        guard !installBusy else { return }
        retryingCleanup = true
        cleanupFailure = nil
        defer {
            retryingCleanup = false
            let waiters = cleanupWaiters
            cleanupWaiters.removeAll()
            waiters.forEach { $0.resume() }
        }
        do {
            let pending: [InstallerCleanupJournal.Entry]
            do { pending = try await cleanupJournal.pending() } catch {
                cleanupFailure = .storage
                return
            }
            pendingCleanupCount = pending.count
            guard !pending.isEmpty else { return }
            guard let phone = environment.connectedPhone() else {
                cleanupFailure = .phoneUnreachable
                return
            }
            guard !fencedDevices.contains(phone.deviceID), pending.contains(where: { $0.device == phone.deviceID })
            else {
                cleanupFailure = .deviceChanged
                return
            }
            let lease = try await environment.openRoute(for: phone)
            for entry in pending where entry.device == phone.deviceID {
                guard !fencedDevices.contains(phone.deviceID), lease.isCurrent(),
                    environment.mainDeviceID == phone.deviceID
                else {
                    cleanupFailure = .deviceChanged
                    break
                }
                await removeRemote(entry.path, device: phone.deviceID, lease: lease)
            }
            await lease.release()
        } catch { cleanupFailure = .classify(error) }
    }

    private func message(for error: Error) -> String {
        Self.failureMessage(for: error)
    }

    static func failureMessage(for error: Error) -> String {
        if let issue = PhoneRequestIssue(error) { return issue.message }
        switch error {
        case CompanionUpdateBlocker.phoneHeld: return ProductError.remote("paused").localizedDescription
        case CompanionUpdateBlocker.updateReceptionDisabled:
            return ProductError.remote("permission").localizedDescription
        case let known as CompanionUpdateError: return known.localizedDescription
        case let known as ProductError: return known.localizedDescription
        case let known as RelayADBTunnelError: return known.localizedDescription
        case let known as GatewayError: return CompanionUpdateStatusPresentation.failure(known)
        case ReconciliationError.failed(let failure, _): return failure.localizedDescription
        case BulkTransferError.remote(.space):
            return CompanionUpdateError.installRejected("INSTALL_FAILED_INSUFFICIENT_STORAGE").localizedDescription
        case BulkTransferError.remote(.corrupt): return CompanionUpdateError.remoteHashMismatch.localizedDescription
        case BulkTransferError.remote(let code): return CompanionUpdateStatusPresentation.failure(.rejected(code))
        case BulkTransferError.invalidAcknowledgement, V2Error.invalid, V2Error.size:
            return ProductTransferProgressError.invalidReceipt.localizedDescription
        case BulkTransferError.sourceChanged:
            return L10n.render("업데이트 파일이 바뀌어 전송을 멈췄어요. 다시 시도해 주세요.")
        case BulkTransferError.timedOut:
            return L10n.render("폰이 제때 응답하지 않아 업데이트하지 못했어요. 다시 시도해 주세요.")
        case BulkTransferError.paused, BulkTransferError.checking, BulkTransferError.cancellationPending:
            return L10n.render("업데이트 전송이 멈췄어요. 다시 시도하면 전송 상태를 확인해요.")
        case BulkTransferError.cancelled, is CancellationError:
            return CompanionUpdateError.interrupted.localizedDescription
        case RelayWebSocketError.notConnected, MobileDataError.notConnected, V2Error.closed:
            return CompanionUpdateError.notConnected.localizedDescription
        case V2Error.authentication, V2Error.replay, V2Error.downgradeRefused:
            return ConnectionEngineError.authentication.localizedDescription
        default: return L10n.render("업데이트를 완료하지 못했어요. 다시 시도해 주세요.")
        }
    }
}

@MainActor final class ProductCompanionUpdateEnvironment: CompanionUpdateEnvironment {
    private weak var service: ProductService?
    private weak var mobileData: MobileDataController?
    private weak var connection: ConnectionController?
    private let runner: any CommandRunning
    private let directory: () -> URL?

    init(
        service: ProductService, mobileData: MobileDataController?, connection: ConnectionController,
        runner: any CommandRunning = LiveCommandRunner(timeout: ConnectionEnginePolicy.Update.identityTimeout),
        directory: @escaping () -> URL? = { CompanionUpdateContract.bundledDirectory() }
    ) {
        self.service = service
        self.mobileData = mobileData
        self.connection = connection
        self.runner = runner
        self.directory = directory
    }

    var mainDeviceID: String? { service?.mainDeviceID }
    var phoneHeld: Bool { service?.phoneHeld == true }

    func connectedPhone() -> CompanionUpdatePhone? {
        guard let service, service.isConnected, let status = service.status,
            let main = service.mainDeviceID, status.deviceID == main
        else { return nil }
        let adb = connection?.companionUpdateSnapshot
        let route: CompanionUpdatePhone.Route
        if let adb {
            route = .local(serial: adb.device.serial)
        } else {
            switch (service.activeTransport, service.screenRoute) {
            case (.mobileData, .internet?): route = .internet
            case (.local, .nativeLAN(let id)?): route = .nativeLAN(routeID: id)
            case (.local, .local(let serial)?): route = .local(serial: serial)
            default: return nil
            }
        }
        return CompanionUpdatePhone(
            deviceID: status.deviceID, route: route, appPackage: status.appPackage,
            appVersionCode: status.appVersionCode, appVersionName: status.appVersionName,
            isMetered: adb == nil && (status.isMetered == true || service.isExpensiveNetwork),
            automaticUpdates: adb != nil || (status.connected && status.policy["automaticCompanionUpdates"] == true),
            allowMeteredUpdates: status.policy["allowMeteredCompanionUpdates"] == true,
            supportsPackageInstaller: status.policy["companionPackageInstallerAvailable"] == true,
            updateDeliveryAuthorized: status.policy["companionUpdatesEnabled"],
            requestCarriesPermission: status.policy["companionUpdateRequestPermits"] == true,
            installState: Self.installState(policy: status.policy),
            updateResultKeys: Set(
                status.policy.filter {
                    $0.value
                        && ($0.key.hasPrefix(CompanionUpdateContract.rejectionPolicyPrefix)
                            || $0.key.hasPrefix("companionUpdateFailed:")
                            || $0.key.hasPrefix(CompanionUpdatePhone.oncePrefix))
                }.map(\.key)), connectionID: service.session?.owner.uuidString,
            debuggingOn: status.wirelessDebuggingEnabled == true || status.usbDebuggingEnabled == true)
    }

    static func installState(policy: [String: Bool]) -> CompanionUpdatePhone.InstallState? {
        if policy["companionUpdateBlockedPermission"] == true { return .blockedPermission }
        if policy["companionUpdatePendingConsent"] == true { return .pendingConsent }
        if policy["companionUpdateInstalling"] == true { return .installing }
        if policy["companionUpdateUnknown"] == true { return .unknown }
        return nil
    }

    func bundledManifest() throws -> CompanionUpdateManifest {
        guard let directory = directory() else { throw CompanionUpdateError.artifactMissing }
        return try CompanionUpdateArtifact.readManifest(in: directory)
    }

    func verifiedArtifact() async throws -> CompanionUpdateArtifact {
        guard let directory = directory() else { throw CompanionUpdateError.artifactMissing }
        return try await Task.detached(priority: .userInitiated) {
            try CompanionUpdateArtifact.verify(in: directory)
        }.value
    }

    func openRoute(for phone: CompanionUpdatePhone) async throws -> CompanionUpdateLease {
        guard let service, let connection, service.mainDeviceID == phone.deviceID else {
            throw CompanionUpdateError.changedDevice
        }
        switch phone.route {
        case .nativeLAN(let id):
            guard service.screenRoute == .nativeLAN(routeID: id), let endpoint = service.nativeEndpoint,
                endpoint.routeID == id, endpoint.deviceID == phone.deviceID
            else { throw CompanionUpdateError.notConnected }
            let gateway = GatewayUpdateRoute(
                connection: try await endpoint.session.gatewayConnection(),
                bulk: { transfer in try await endpoint.session.bulkConnection(transferID: transfer) })
            return CompanionUpdateLease(
                serial: "", adbURL: nil,
                label: service.onPhoneHotspot ? MirrorLinkPath.hotspot.label : L10n.render("같은 Wi-Fi"),
                isCurrent: { [weak service] in service?.nativeEndpoint?.routeID == id && service?.isConnected == true },
                release: {}, gateway: gateway)
        case .internet:
            guard service.activeTransport == .mobileData, let mobileData else {
                throw CompanionUpdateError.changedDevice
            }
            return try await mobileData.prepareCompanionUpdateRoute(deviceID: phone.deviceID)
        case .local(let serial):
            guard let adbURL = connection.tool(.adb).executableURL,
                let device = connection.devices.first(where: {
                    $0.serial == serial && $0.isReady && ($0.transport == .usb || connection.isMainLocalDevice($0))
                })
            else { throw CompanionUpdateError.notConnected }
            let client = ADBClient(executableURL: adbURL, runner: runner)
            let identity: String
            let installationStatus: (@MainActor () async throws -> ProductStatus)?
            if device.transport == .usb {
                identity = try await client.provisioningIdentity(serial: serial)
                installationStatus = {
                    guard try await client.provisioningIdentity(serial: serial) == phone.deviceID else {
                        throw CompanionUpdateError.changedDevice
                    }
                    return try await service.request("status", target: phone.deviceID)
                }
            } else {
                let status: ProductStatus = try await client.product(
                    ProductRequest(action: "status", target: phone.deviceID), serial: serial)
                identity = status.deviceID
                installationStatus = nil
            }
            try Task.checkCancellation()
            guard identity == phone.deviceID, service.mainDeviceID == phone.deviceID
            else { throw CompanionUpdateError.changedDevice }
            let gateway = service.session.flatMap { session in
                (try? session.gatewayConnection()).map {
                    GatewayUpdateRoute(connection: $0, bulk: { try session.bulkConnection($0) })
                }
            }
            return CompanionUpdateLease(
                serial: serial, adbURL: adbURL,
                label: device.transport == .usb
                    ? "USB" : service.onPhoneHotspot ? MirrorLinkPath.hotspot.label : L10n.render("같은 Wi-Fi"),
                isCurrent: { [weak service, weak connection] in
                    guard let service, let connection else { return false }
                    return service.mainDeviceID == phone.deviceID
                        && connection.devices.contains {
                            $0.serial == serial && $0.isReady
                                && (device.transport == .usb || connection.isMainLocalDevice($0))
                        }
                },
                release: {}, gateway: gateway, installationStatus: installationStatus)
        }
    }
}
