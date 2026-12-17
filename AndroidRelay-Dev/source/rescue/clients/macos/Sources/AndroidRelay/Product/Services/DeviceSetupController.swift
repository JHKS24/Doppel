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
        var previous: Self { self == .ready ? .connect : self == .connect ? .pair : .prepare }
    }
    @Published var stage: Stage = .prepare
    @Published private(set) var busy = false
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
    private var reconnectingPairingID: String?
    private var localUpdateDeviceID: String?
    private let artifactDirectory: () -> URL?

    init(
        connection: ConnectionController, mobile: MobileDataController, pairings: PairedDeviceStore,
        service: ProductService? = nil,
        runner: any CommandRunning = LiveCommandRunner(
            timeout: DeviceSetupLimits.operationTimeout, outputLimit: DeviceSetupLimits.outputBytes),
        connectRunner: any CommandRunning = LiveCommandRunner(
            timeout: DeviceSetupLimits.connectionTimeout, outputLimit: DeviceSetupLimits.outputBytes),
        connectTimeout: Duration = .seconds(8), candidateTimeout: Duration = .seconds(24),
        artifactDirectory: @escaping () -> URL? = { CompanionUpdateContract.bundledDirectory() }
    ) {
        self.connection = connection
        self.mobile = mobile
        self.pairings = pairings
        self.service = service
        self.runner = runner
        self.connectRunner = connectRunner
        self.connectTimeout = connectTimeout
        self.candidateTimeout = candidateTimeout
        self.artifactDirectory = artifactDirectory
    }

    func begin(previouslyConnected: Bool = false) {
        guard !busy else { return }
        reconnectingPairingID = previouslyConnected ? pairings.main?.pairingID : nil
        stage = previouslyConnected ? .connect : .prepare
        pairedHost = nil
        message = ""
        problem = nil
        pairingResult = nil
        localUpdateResult = nil
        localUpdateDeviceID = nil
        readiness.reset()
    }

    func goBack() {
        guard !busy else { return }
        stage = stage.previous
        problem = nil
        message = ""
    }

    func discover() async {
        guard !discovering, !busy, let adb = connection.tool(.adb).executableURL else { return }
        discovering = true
        defer { discovering = false }
        let services = await ADBClient(executableURL: adb, runner: runner).discoveredWirelessServices()
        guard !Task.isCancelled else { return }
        var names: [String: String] = [:]
        for device in connection.devices {
            if let endpoint = WirelessSetupContract.endpoint(device.serial) {
                names[endpoint.host] = device.displayName
            }
        }
        discoveredPhones = SetupDiscoveredPhone.parse(
            services.map(\.listing).joined(separator: "\n"), knownNames: names)
    }

    func pair(address: String, code: String) async {
        guard !busy, let endpoint = WirelessSetupContract.endpoint(address),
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
        defer { busy = false }
        do {
            let result = try await runner.run(
                executableURL: adb, arguments: ["pair", endpoint.description], standardInput: input)
            guard result.exitCode == 0, result.combinedOutput.contains("Successfully paired to") else {
                throw SetupError.pairing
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
            message = L10n.render("무선 디버깅의 기본 화면에 표시된 IP 주소 및 포트를 입력하세요.")
        } catch { problem = safeMessage(error) }
    }

    var allowsRoutedConnectionAddress: Bool {
        guard let reconnectingPairingID, let paired = pairings.main else { return false }
        return paired.pairingID == reconnectingPairingID && paired.minimumPeerProtocol == 2
            && paired.deviceID != nil && paired.deviceID == connection.currentMainDeviceID
    }

    func connect(address: String) async {
        let endpoint =
            allowsRoutedConnectionAddress
            ? WirelessSetupContract.explicitEndpoint(address) : WirelessSetupContract.endpoint(address)
        guard !busy, let endpoint,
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
        defer { busy = false }
        do {
            let route = try await connectWithinDeadline(endpoint, adb: adb)
            try await finish(serial: route.serial, adb: adb, reconnected: route.paired)
        } catch { problem = safeMessage(error) }
    }

    func useUSB(serial: String) async {
        guard !busy else { return }
        guard let snapshot = connection.pairingSnapshot(serial: serial),
            RelayIdentity.current.allowsSetupTransport(snapshot.device.transport)
        else {
            problem = safeMessage(SetupError.connection)
            return
        }
        busy = true
        problem = nil
        pairingResult = nil
        defer { busy = false }
        do { try await finish(serial: serial, adb: snapshot.executableURL) } catch { problem = safeMessage(error) }
    }

    @discardableResult func updateCompanion(serial: String) async -> LocalUpdateResult {
        guard !busy, let snapshot = connection.pairingSnapshot(serial: serial),
            PairedDevice.isPersistentADBRoute(serial)
        else { return .failed(.unavailable) }
        busy = true
        problem = nil
        localUpdateResult = nil
        localUpdateDeviceID =
            pairings.value.devices.first { $0.adbSerials.contains(serial) }?.deviceID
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
            problem = safeMessage(error)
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
            result = await mobile.pairLocalConnection(serial: serial)
        }
        pairingResult = result
        guard result.didStart else { throw SetupError.startup }
        guard let device = result.savedDeviceID, pairings.main?.deviceID == device,
            pairings.main?.adbSerials.contains(serial) == true
        else { throw ProductError.changedDevice }
        await waitForReadiness(device: device)
    }

    func retryReadiness() async {
        guard !busy, let result = pairingResult, result.didStart, let device = result.savedDeviceID,
            pairings.main?.deviceID == device
        else { return }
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
        guard version != nil || installed.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SetupError.install
        }
        if version == nil || version! < artifact.manifest.versionCode {
            message = L10n.render("폰 앱 설치 중, 기존 데이터 유지")
            let path = CompanionUpdateContract.remoteAPKPath(transferID: UUID())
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
                else { throw CompanionUpdateError.artifactHashMismatch }
                let result = try await runner.run(
                    executableURL: adb,
                    arguments: CompanionUpdateContract.installArguments(serial: serial, remotePath: path))
                guard CompanionUpdateContract.installOutcome(result) == .success else { throw SetupError.install }
            } catch {
                _ = try? await runner.run(
                    executableURL: adb,
                    arguments: CompanionUpdateContract.removeArguments(serial: serial, remotePath: path))
                throw error
            }
            _ = try? await runner.run(
                executableURL: adb, arguments: CompanionUpdateContract.removeArguments(serial: serial, remotePath: path)
            )
            let confirmed = try await runner.run(
                executableURL: adb,
                arguments: CompanionUpdateContract.installedVersionArguments(serial: serial))
            guard confirmed.exitCode == 0,
                CompanionUpdateContract.parseInstalledVersionCode(confirmed.standardOutput)
                    == artifact.manifest.versionCode
            else {
                throw SetupError.install
            }
            if let paired = pairings.main, paired.adbSerials.contains(serial), let deviceID = paired.deviceID {
                Task { [weak mobile] in _ = try? await mobile?.restoreScreenHelper(deviceID: deviceID) }
            }
            return artifact.manifest.versionCode
        }
        return version!
    }

    private func safeMessage(_ error: Error) -> String {
        if case SetupError.startup = error { return mobile.message }
        if let error = error as? SetupError { return error.localizedDescription }
        if error is ConnectionEngineError { return error.localizedDescription }
        if error is CompanionUpdateError { return error.localizedDescription }
        return L10n.render("연결을 완료하지 못했어요. 폰의 현재 주소를 확인하고 다시 시도해 주세요.")
    }
}

private enum DeviceSetupLimits {
    static let operationTimeout = 60.0
    static let connectionTimeout = 8.0
    static let outputBytes = 65_536
    static let candidateAttempts = 3
}

private enum SetupError: LocalizedError {
    case pairing, connection, install, startup, savedDevices
    var errorDescription: String? {
        switch self {
        case .pairing: L10n.render("인증하지 못했어요. 폰에서 새 페어링 창을 열고 표시된 주소와 코드를 입력하세요.")
        case .connection: L10n.render("연결하지 못했어요. 무선 디버깅 기본 화면의 IP 주소와 포트를 확인하세요.")
        case .install: L10n.render("폰 앱을 설치하지 못했어요. 폰의 설치 허용 안내를 확인해 주세요.")
        case .startup: nil
        case .savedDevices: L10n.render("설정에서 저장된 기기 목록을 먼저 불러오세요.")
        }
    }
}
