import AndroidRelayCore
import Foundation

@MainActor final class DeviceSetupController: ObservableObject {
    enum LocalUpdateResult: Equatable {
        enum Failure: Equatable { case unavailable, installation, artifact(CompanionUpdateError) }
        case confirmed(versionCode: Int64)
        case failed(Failure)
    }
    enum Stage: Equatable {
        case prepare, pair, connect, ready
        var step: Int { self == .prepare ? 0 : self == .ready ? 2 : 1 }
        func hasCompletedStep(_ index: Int) -> Bool { index < step || (self == .ready && index == step) }
        func previous(wireless: Bool) -> Self {
            self == .ready ? .connect : self == .connect && wireless ? .pair : .prepare
        }
    }
    @Published var stage: Stage = .prepare { didSet { if stage != .ready { cancelOpening() } } }
    @Published private(set) var openingScreen = false
    @Published private(set) var screenNeed: PhoneControlNeed?
    private var opening: Task<Void, Never>?
    @Published private(set) var busy = false
    @Published var connectedInstallBusy = false
    var installBusy: Bool { busy || connectedInstallBusy }
    @Published private(set) var discovering = false
    @Published private(set) var discoveredPhones: [SetupDiscoveredPhone] = []
    @Published private(set) var message = ""
    @Published private(set) var problem: String?
    @Published private(set) var pairedHost: String?
    @Published private(set) var pairingResult: LocalPairingResult?
    @Published private(set) var localUpdateResult: LocalUpdateResult?
    private let connection: ConnectionController
    private let mobile: MobileDataController
    private let pairings: PairedDeviceStore
    let readiness = SetupReadiness()
    private weak var service: ProductService?
    private let runner: any CommandRunning
    private let connectRunner: any CommandRunning
    private let connectTimeout: Duration
    private let candidateTimeout: Duration
    private let pairingWaits: [Duration]
    private var reconnectingPairingID: String?
    private var localUpdateDeviceID: String?
    func localUpdateResult(for deviceID: String?) -> LocalUpdateResult? {
        guard let deviceID, deviceID == localUpdateDeviceID else { return nil }
        return localUpdateResult
    }
    private let artifactDirectory: () -> URL?
    private let cleanupJournal: InstallerCleanupJournal?

    init(
        connection: ConnectionController, mobile: MobileDataController, pairings: PairedDeviceStore,
        service: ProductService? = nil,
        runner: any CommandRunning = LiveCommandRunner(
            timeout: DeviceSetupLimits.operationTimeout, outputLimit: DeviceSetupLimits.outputBytes),
        connectRunner: any CommandRunning = LiveCommandRunner(
            timeout: DeviceSetupLimits.connectionTimeout, outputLimit: DeviceSetupLimits.outputBytes),
        connectTimeout: Duration = .seconds(8), candidateTimeout: Duration = .seconds(24),
        pairingWaits: [Duration] = [.seconds(1), .seconds(2), .seconds(2)],
        artifactDirectory: @escaping () -> URL? = { CompanionUpdateContract.bundledDirectory() },
        cleanupJournal: InstallerCleanupJournal? = nil
    ) {
        self.cleanupJournal = cleanupJournal
        self.connection = connection
        self.mobile = mobile
        self.pairings = pairings
        self.service = service
        self.runner = runner
        self.connectRunner = connectRunner
        self.connectTimeout = connectTimeout
        self.candidateTimeout = candidateTimeout
        self.pairingWaits = pairingWaits
        self.artifactDirectory = artifactDirectory
    }

    func begin(previouslyConnected: Bool = false) {
        guard !busy else { return }
        reconnectingPairingID = previouslyConnected ? pairings.main?.pairingID : nil
        localUpdateResult = nil
        localUpdateDeviceID = nil
        returnTo(previouslyConnected ? .connect : .prepare)
    }

    func returnTo(_ step: Stage) {
        guard !busy else { return }
        stage = step
        if step == .prepare { reconnectingPairingID = nil }
        pairedHost = nil
        message = ""
        problem = nil
        pairingResult = nil
        readiness.reset()
    }

    func openPhoneScreen(
        on device: @escaping @MainActor () -> String?,
        turnOn: @escaping @MainActor () async -> PhoneControlNeed?, opened: @escaping @MainActor () -> Void
    ) {
        guard !openingScreen else { return }
        let target = device()
        openingScreen = true
        opening = Task {
            let need = await turnOn()
            guard !Task.isCancelled else { return }
            openingScreen = false
            guard device() == target else { return }
            screenNeed = need
            if need == nil { opened() }
        }
    }

    func cancelOpening() {
        opening?.cancel()
        opening = nil
        openingScreen = false
        screenNeed = nil
    }

    func discover(quietly: Bool = false) async {
        guard !discovering, !busy, let adb = connection.tool(.adb).executableURL else { return }
        if !quietly { discovering = true }
        defer { if !quietly { discovering = false } }
        let services = await ADBClient(executableURL: adb, runner: runner).discoveredWirelessServices()
        guard !Task.isCancelled else { return }
        var names = Dictionary(
            services.compactMap { service in service.phoneName.map { (service.endpoint.host, $0) } },
            uniquingKeysWith: { first, _ in first })
        for device in connection.devices {
            if let endpoint = WirelessSetupContract.endpoint(device.serial) {
                names[endpoint.host] = device.displayName
            }
        }
        let found = SetupDiscoveredPhone.parse(services.map(\.listing).joined(separator: "\n"), knownNames: names)
        if discoveredPhones != found { discoveredPhones = found }
    }

    func pair(address: String, code: String) async {
        guard !installBusy else { return }
        guard let endpoint = WirelessSetupContract.endpoint(address),
            let input = WirelessSetupContract.codeInput(code)
        else {
            problem = L10n.render("페어링 창의 IP 주소:포트와 6자리 숫자를 입력하세요.")
            return
        }
        guard let adb = connection.tool(.adb).executableURL else {
            problem = L10n.render("연결 도구를 찾지 못했어요. 앱을 다시 설치해 주세요.")
            return
        }
        busy = true
        problem = nil
        message = L10n.render("폰 인증 중")
        pairingResult = nil
        readiness.reset()
        defer { busy = false }
        do {
            let result = try await pairReachingPhone(endpoint, adb: adb, input: input)
            guard result.exitCode == 0, result.combinedOutput.contains("Successfully paired to") else {
                throw WirelessSetupContract.pairingNeverReached(result.combinedOutput)
                    ? SetupError.unreachable : SetupError.pairing
            }
            reconnectingPairingID = nil
            pairedHost = endpoint.host
            stage = .connect
            message = L10n.render("인증 완료, 연결 주소 확인 중")
            let route = try? await withOperationDeadline(timeout: candidateTimeout) { [self] in
                let discovery = await ADBClient(executableURL: adb, runner: connectRunner).discoveredWirelessServices()
                for candidate in WirelessSetupContract.connectionCandidates(
                    discovery.map(\.listing).joined(separator: "\n"), pairedHost: endpoint.host
                ).prefix(DeviceSetupLimits.candidateAttempts) {
                    try Task.checkCancellation()
                    if let route = try? await connectWithinDeadline(candidate, adb: adb) { return route }
                }
                return nil as (serial: String, paired: PairedDevice?)?
            }
            try Task.checkCancellation()
            if let route {
                try await finish(serial: route.serial, adb: adb, reconnected: route.paired)
                return
            }
            message = L10n.render("자동으로 이어지지 않았어요. 폰을 선택하고 앱 설치 및 연결을 눌러 주세요.")
        } catch { failed(safeMessage(error)) }
    }

    private func pairReachingPhone(_ endpoint: NetworkEndpoint, adb: URL, input: Data) async throws -> CommandResult {
        for wait in pairingWaits {
            let result = try await runner.run(
                executableURL: adb, arguments: ["pair", endpoint.description], standardInput: input)
            guard WirelessSetupContract.pairingNeverReached(result.combinedOutput) else { return result }
            try await Task.sleep(for: wait)
        }
        return try await runner.run(
            executableURL: adb, arguments: ["pair", endpoint.description], standardInput: input)
    }

    var allowsRoutedConnectionAddress: Bool {
        guard let reconnectingPairingID, let paired = pairings.main else { return false }
        return paired.pairingID == reconnectingPairingID && paired.minimumPeerProtocol == 2
            && paired.deviceID != nil && paired.deviceID == connection.currentMainDeviceID
    }

    func connect(address: String) async {
        let endpoint = WirelessSetupContract.endpoint(address)
        guard !installBusy else { return }
        guard let endpoint,
            pairedHost == nil || pairedHost == endpoint.host
        else {
            problem = L10n.render("인증한 폰의 연결 주소를 입력해 주세요.")
            return
        }
        guard let adb = connection.tool(.adb).executableURL else {
            problem = L10n.render("연결 도구를 찾지 못했어요. 앱을 다시 설치해 주세요.")
            return
        }
        busy = true
        problem = nil
        pairingResult = nil
        readiness.reset()
        defer { busy = false }
        do {
            let route = try await connectWithinDeadline(endpoint, adb: adb)
            try await finish(serial: route.serial, adb: adb, reconnected: route.paired)
        } catch { failed(safeMessage(error)) }
    }

    func useUSB(serial: String) async {
        guard !installBusy else { return }
        guard let snapshot = connection.pairingSnapshot(serial: serial),
            RelayIdentity.current.allowsSetupTransport(snapshot.device.transport)
        else {
            problem = safeMessage(SetupError.usb)
            return
        }
        busy = true
        problem = nil
        pairingResult = nil
        readiness.reset()
        defer { busy = false }
        do { try await finish(serial: serial, adb: snapshot.executableURL) } catch {
            failed(safeMessage(error, otherwise: SetupError.usb.localizedDescription))
        }
    }

    private func failed(_ reason: String) {
        message = ""
        problem = Task.isCancelled ? nil : reason
    }

    @discardableResult func updateCompanion(serial: String) async -> LocalUpdateResult {
        guard !installBusy, let snapshot = connection.pairingSnapshot(serial: serial),
            PairedDevice.isPersistentADBRoute(serial)
        else { return .failed(.unavailable) }
        busy = true
        problem = nil
        localUpdateResult = nil
        localUpdateDeviceID =
            pairings.value.devices.first { $0.matches(serial: serial) }?.deviceID
            ?? (connection.localRecoverySnapshot?.device.serial == serial ? connection.currentMainDeviceID : nil)
        defer { busy = false }
        do {
            let version = try await installCompanion(serial: serial, adb: snapshot.executableURL)
            let result = LocalUpdateResult.confirmed(versionCode: version)
            localUpdateResult = result
            message = ""
            await service?.refresh(force: true)
            observeConnection(service?.status)
            return result
        } catch {
            let result = LocalUpdateResult.failed(
                (error as? CompanionUpdateError).map(LocalUpdateResult.Failure.artifact) ?? .installation)
            localUpdateResult = result
            failed(safeMessage(error))
            return result
        }
    }

    func observeConnection(_ status: ProductStatus?) {
        guard case .confirmed = localUpdateResult, let device = localUpdateDeviceID,
            status?.deviceID == device, status?.connected == true
        else { return }
        localUpdateResult = nil
        localUpdateDeviceID = nil
    }

    private func connectWithinDeadline(_ endpoint: NetworkEndpoint, adb: URL) async throws -> (
        serial: String, paired: PairedDevice?
    ) {
        try await withOperationDeadline(timeout: connectTimeout) { [self] in
            try await connectTransport(endpoint, adb: adb)
        }
    }

    private func connectTransport(_ endpoint: NetworkEndpoint, adb: URL) async throws -> (
        serial: String, paired: PairedDevice?
    ) {
        message = L10n.render("폰에 연결 중")
        if let reconnectingPairingID, let paired = pairings.main, reconnectingPairingID == paired.pairingID,
            paired.minimumPeerProtocol == 2, paired.deviceID == connection.currentMainDeviceID
        {
            return (try await connection.connectPairedEndpoint(endpoint, connectRunner: connectRunner), paired)
        }
        let client = ADBClient(executableURL: adb, runner: connectRunner)
        let serial = try await client.connectWirelessTLS(endpoint: endpoint)
        try Task.checkCancellation()
        await connection.refresh()
        try Task.checkCancellation()
        guard connection.pairingSnapshot(serial: serial) != nil else { throw SetupError.connection }
        return (serial, nil)
    }

    private func finish(serial: String, adb: URL, reconnected: PairedDevice? = nil) async throws {
        guard pairings.isLoaded, pairings.problem == nil else { throw SetupError.savedDevices }
        let result: LocalPairingResult
        if let reconnected, let device = reconnected.deviceID {
            guard pairings.main?.pairingID == reconnected.pairingID, pairings.main?.deviceID == device else {
                throw ProductError.changedDevice
            }
            try await pairings.update { try $0.rememberWirelessRoute(serial, deviceID: device) }
            connection.updateMainRoutes(serials: pairings.main?.adbSerials ?? [], deviceID: device)
            await service?.refresh(force: true)
            result = .started(deviceID: device)
        } else {
            _ = try await installCompanion(serial: serial, adb: adb)
            message = L10n.render("연결 저장 중")
            await connection.refresh()
            try Task.checkCancellation()
            result = await Task { await mobile.pairLocalConnection(serial: serial) }.value
        }
        pairingResult = result
        guard result.didStart else { throw SetupError.startup }
        guard let device = result.savedDeviceID, pairings.main?.deviceID == device,
            pairings.main?.adbSerials.contains(serial) == true
        else { throw ProductError.changedDevice }
        await waitForReadiness(device: device)
    }

    func retryReadiness() async {
        guard !busy, let result = pairingResult, result.didStart, let device = result.savedDeviceID else { return }
        busy = true
        problem = nil
        defer { busy = false }
        await waitForReadiness(device: device)
    }

    private func waitForReadiness(device: String) async {
        stage = .connect
        let ready = await readiness.wait(
            device: device, currentDevice: { [weak pairings] in pairings?.main?.deviceID },
            read: { [weak service] in
                guard let service else { throw ProductError.notConnected }
                return try await service.request("status", as: ProductStatus.self)
            })
        if ready {
            stage = .ready
            message = L10n.render("연결 완료, 폰 앱에서 사용할 기능의 권한을 허용하세요.")
        }
    }

    private func installCompanion(serial: String, adb: URL) async throws -> Int64 {
        guard let directory = artifactDirectory() else { throw CompanionUpdateError.artifactMissing }
        let artifact = try await Task.detached(priority: .userInitiated) {
            try CompanionUpdateArtifact.verify(in: directory)
        }.value
        let installed = try await runner.run(
            executableURL: adb, arguments: CompanionUpdateContract.installedVersionArguments(serial: serial))
        guard installed.exitCode == 0 else { throw SetupError.install }
        let version = CompanionUpdateContract.parseInstalledVersionCode(installed.standardOutput)
        guard version != nil || !CompanionUpdateContract.listsCompanion(installed.standardOutput) else {
            throw SetupError.install
        }
        if version == nil || version! < artifact.manifest.versionCode {
            message = L10n.render("폰 앱 설치 중, 기존 데이터 유지")
            let path = CompanionUpdateContract.remoteAPKPath(transferID: UUID())
            let owner = pairings.value.devices.first { $0.matches(serial: serial) }?.deviceID
            if let owner { try? await cleanupJournal?.add(device: owner, path: path) }
            do {
                let push: CommandResult
                do {
                    push = try await runner.run(
                        executableURL: adb,
                        arguments: CompanionUpdateContract.pushArguments(
                            serial: serial, localAPK: artifact.apkURL, remotePath: path))
                } catch is CancellationError { throw CancellationError() } catch {
                    throw CompanionUpdateError.transferFailed
                }
                guard push.exitCode == 0 else { throw CompanionUpdateError.transferFailed }
                let hash = try await runner.run(
                    executableURL: adb,
                    arguments: CompanionUpdateContract.remoteHashArguments(serial: serial, remotePath: path))
                guard hash.exitCode == 0,
                    CompanionUpdateContract.parseRemoteSHA256(hash.standardOutput, remotePath: path)
                        == artifact.manifest.sha256
                else { throw CompanionUpdateError.remoteHashMismatch }
                let result = try await runner.run(
                    executableURL: adb,
                    arguments: CompanionUpdateContract.installArguments(serial: serial, remotePath: path))
                switch CompanionUpdateContract.installOutcome(result) {
                case .success: break
                case .rejected(let code): throw CompanionUpdateError.installRejected(code)
                case .indeterminate: throw SetupError.install
                }
            } catch {
                await removeAPK(path, serial: serial, adb: adb, owner: owner)
                throw error
            }
            await removeAPK(path, serial: serial, adb: adb, owner: owner)
            let confirmed = try await runner.run(
                executableURL: adb,
                arguments: CompanionUpdateContract.installedVersionArguments(serial: serial))
            guard confirmed.exitCode == 0,
                CompanionUpdateContract.parseInstalledVersionCode(confirmed.standardOutput)
                    == artifact.manifest.versionCode
            else {
                throw SetupError.install
            }
            if let paired = pairings.main, paired.matches(serial: serial), let deviceID = paired.deviceID {
                Task { [weak mobile] in _ = try? await mobile?.restoreScreenHelper(deviceID: deviceID) }
            }
        }
        await service?.companionVersionConfirmed(serial: serial)
        return max(version ?? 0, artifact.manifest.versionCode)
    }

    private func removeAPK(_ path: String, serial: String, adb: URL, owner: String?) async {
        guard let arguments = try? CompanionUpdateContract.removeArguments(serial: serial, remotePath: path),
            let removed = try? await runner.run(executableURL: adb, arguments: arguments), removed.exitCode == 0,
            let owner
        else { return }
        try? await cleanupJournal?.removed(device: owner, path: path)
    }

    private func safeMessage(
        _ error: Error,
        otherwise: String = L10n.render("연결을 완료하지 못했어요. 폰의 현재 주소를 확인하고 다시 시도해 주세요.")
    ) -> String {
        if case SetupError.startup = error { return mobile.message }
        if let error = error as? SetupError { return error.localizedDescription }
        if error is ConnectionEngineError { return error.localizedDescription }
        if error is CompanionUpdateError { return error.localizedDescription }
        return otherwise
    }
}

private enum DeviceSetupLimits {
    static let operationTimeout = 60.0
    static let connectionTimeout = 8.0
    static let outputBytes = 65_536
    static let candidateAttempts = 3
}

private enum SetupError: LocalizedError {
    case pairing, unreachable, connection, usb, install, startup, savedDevices
    var errorDescription: String? {
        switch self {
        case .pairing: L10n.render("인증하지 못했어요. 폰에서 새 페어링 창을 열고 표시된 주소와 코드를 입력하세요.")
        case .unreachable:
            L10n.render(
                "폰에 닿지 못했어요. 폰에 페어링 창이 열려 있는지 확인해 주세요. Mac의 시스템 설정 > 개인정보 보호 및 보안 > 로컬 네트워크에서 \(ProductName.app)도 켜져 있어야 해요."
            )
        case .connection: L10n.render("연결하지 못했어요. 무선 디버깅 기본 화면의 IP 주소와 포트를 확인하세요.")
        case .usb: L10n.render("USB로 연결하지 못했어요. 케이블과 폰의 USB 디버깅 허용을 확인해 주세요.")
        case .install: L10n.render("폰 앱을 설치하지 못했어요. 폰의 설치 허용 안내를 확인해 주세요.")
        case .startup: nil
        case .savedDevices: L10n.render("설정에서 저장된 기기 목록을 먼저 불러오세요.")
        }
    }
}
