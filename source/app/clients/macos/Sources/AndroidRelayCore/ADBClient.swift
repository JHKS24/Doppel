import Foundation

public enum ADBClientError: LocalizedError, Sendable {
    case wifiAddressUnavailable
    case invalidTransferMetadata
    case remoteChecksumUnavailable

    public var errorDescription: String? {
        switch self {
        case .wifiAddressUnavailable:
            L10n.render("Android의 Wi-Fi IPv4 주소를 찾지 못했어요. 폰과 Mac을 같은 Wi-Fi에 연결하세요.")
        case .invalidTransferMetadata:
            L10n.render("Android가 보낸 파일 정보가 올바르지 않아요.")
        case .remoteChecksumUnavailable:
            L10n.render("Android에서 전송 파일의 SHA-256을 확인하지 못했어요.")
        }
    }
}

public enum ADBWiFiAddressParser {
    public static func parse(_ output: String) -> String? {
        for token in output.split(whereSeparator: \Character.isWhitespace) {
            let address = token.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            let octets = address.split(separator: ".")
            guard octets.count == 4,
                octets.allSatisfy({ part in
                    guard let value = Int(part) else { return false }
                    return (0...255).contains(value)
                })
            else { continue }
            return address
        }
        return nil
    }
}

public enum SensitiveNotificationAccess: Sendable, Equatable {
    case allowed, notAllowed, notNeeded, unavailable
}

public struct ADBClient: Sendable {
    private let executableURL: URL
    private let runner: any CommandRunning
    private static let firstStatusTimeout: TimeInterval = 10

    public func activateApplication(
        serial: String, packageName: String,
        isCurrent: @Sendable () async -> Bool = { true }
    ) async throws {
        guard AndroidPackageName.isValid(packageName) else {
            throw CompanionBridgeError.commandRejected(L10n.render("앱 열기"))
        }
        let resolved = try await execute([
            "-s", serial, "shell", "cmd", "package", "resolve-activity", "--brief", "--user", "0",
            "-a", "android.intent.action.MAIN", "-c", "android.intent.category.LAUNCHER", "-p", packageName,
        ])
        let components = resolved.standardOutput.split(whereSeparator: \.isNewline).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        .filter { value in
            guard value.hasPrefix(packageName + "/") else { return false }
            let name = value.dropFirst(packageName.count + 1)
            return !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._$".contains($0)) }
        }
        guard components.count == 1 else { throw AndroidApplicationLaunchError.unavailable }
        try Task.checkCancellation()
        guard await isCurrent() else { throw CancellationError() }
        let result: CommandResult
        do {
            result = try await execute([
                "-s", serial, "shell", "am", "start", "-W", "--user", "0", "-n", "'\(components[0])'",
            ])
        } catch CommandRunnerError.commandFailed { throw AndroidApplicationLaunchError.rejected }
        guard !result.combinedOutput.contains("Error:") else { throw AndroidApplicationLaunchError.rejected }
    }

    public init(executableURL: URL, runner: any CommandRunning) {
        self.executableURL = executableURL
        self.runner = runner
    }

    public func devices() async throws -> [AndroidDevice] {
        let result = try await execute(["devices", "-l"])
        return ADBDeviceParser.parse(result.standardOutput)
    }

    public func androidSDKVersion(serial: String) async throws -> Int {
        let result = try await execute(["-s", serial, "shell", "getprop", "ro.build.version.sdk"])
        guard let version = Int(result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)), version > 0
        else {
            throw CompanionBridgeError.invalidPayload(L10n.render("Android 버전"))
        }
        return version
    }

    public func sensitiveNotificationAccess(serial: String) async throws -> SensitiveNotificationAccess {
        guard try await androidSDKVersion(serial: serial) >= 35 else { return .notNeeded }
        return try await appOp("RECEIVE_SENSITIVE_NOTIFICATIONS", serial: serial)
    }

    public func allowRestrictedMessages(serial: String) async throws -> SensitiveNotificationAccess {
        guard try await androidSDKVersion(serial: serial) >= 37 else { return .notNeeded }
        return try await allowAppOp("READ_RESTRICTED_MESSAGES", serial: serial)
    }

    public func allowMessageReads(serial: String) async throws -> SensitiveNotificationAccess {
        try await allowAppOp("WRITE_SMS", serial: serial)
    }

    private func allowAppOp(_ name: String, serial: String) async throws -> SensitiveNotificationAccess {
        var refused = false
        for scope in [[], ["--uid"]] {
            do {
                let result = try await execute(
                    ["-s", serial, "shell", "cmd", "appops", "set", "--user", "0"] + scope
                        + [RelayIdentity.current.companionPackage, name, "allow"])
                refused = refused || !result.combinedOutput.isEmpty
            } catch CommandRunnerError.commandFailed { refused = true }
            if try await appOp(name, serial: serial) == .allowed { return .allowed }
        }
        if refused { throw CompanionBridgeError.commandRejected(name) }
        return .notAllowed
    }

    public func allowSensitiveNotifications(serial: String) async throws -> SensitiveNotificationAccess {
        guard try await androidSDKVersion(serial: serial) >= 35 else { return .notNeeded }
        let result = try await execute([
            "-s", serial, "shell", "cmd", "appops", "set", "--user", "0",
            RelayIdentity.current.companionPackage, "RECEIVE_SENSITIVE_NOTIFICATIONS", "allow",
        ])
        guard result.combinedOutput.isEmpty else {
            throw CompanionBridgeError.commandRejected("RECEIVE_SENSITIVE_NOTIFICATIONS")
        }
        let access = try await appOp("RECEIVE_SENSITIVE_NOTIFICATIONS", serial: serial)
        if access == .allowed { try await reconnectNotificationListener(serial: serial) }
        return access
    }

    public func reconnectNotificationListener(serial: String) async throws {
        let listeners = try await execute([
            "-s", serial, "shell", "settings", "--user", "0", "get", "secure", "enabled_notification_listeners",
        ])
        let output = listeners.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let components = output == "null" ? [] : output.split(separator: ":").map(String.init)
        guard listeners.standardError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            components.allSatisfy({
                $0.range(of: #"^[A-Za-z0-9_.$]+/[A-Za-z0-9_.$]+$"#, options: .regularExpression) != nil
            })
        else {
            throw CompanionBridgeError.invalidPayload("enabled_notification_listeners")
        }
        let component = RelayIdentity.current.companionComponent("notifications.RelayNotificationListenerService")
        let expanded = component.replacingOccurrences(
            of: "/.", with: "/" + RelayIdentity.current.companionPackage + ".")
        if components.contains(component) || components.contains(expanded) {
            let rebound = try await execute([
                "-s", serial, "shell", "cmd", "notification", "allow_listener", component, "0",
            ])
            guard rebound.combinedOutput.isEmpty else {
                throw CompanionBridgeError.commandRejected("allow_listener")
            }
        }
    }

    private func appOp(_ name: String, serial: String) async throws -> SensitiveNotificationAccess {
        let result = try await execute([
            "-s", serial, "shell", "cmd", "appops", "get", "--user", "0",
            RelayIdentity.current.companionPackage, name,
        ])
        let invalid = CompanionBridgeError.invalidPayload(name)
        guard result.standardError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid }
        var modes: [(uid: Bool, value: String)] = []
        for line in result.standardOutput.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line == "No operations." { continue }
            let prefixes = ["Uid mode: \(name): ", "\(name): ", "Default mode: "]
            guard let prefix = prefixes.first(where: { line.hasPrefix($0) }) else { throw invalid }
            let mode = line.dropFirst(prefix.count).split(
                separator: ";", maxSplits: 1, omittingEmptySubsequences: false)[0].trimmingCharacters(in: .whitespaces)
            guard ["allow", "ignore", "deny", "default", "foreground"].contains(mode) else { throw invalid }
            modes.append((line.hasPrefix("Uid mode: "), mode))
        }
        guard let mode = modes.first(where: \.uid) ?? modes.first else { throw invalid }
        return mode.value == "allow" ? .allowed : .notAllowed
    }

    @discardableResult
    public func connect(to endpoint: NetworkEndpoint) async throws -> String {
        try await connectValidated(endpoint.description)
    }

    private func connectValidated(_ destination: String) async throws -> String {
        let result = try await execute(["connect", destination])
        let output = result.combinedOutput
        let failureWords = ["failed", "unable", "refused", "cannot"]
        if failureWords.contains(where: { output.localizedCaseInsensitiveContains($0) }) {
            throw CommandRunnerError.commandFailed(
                executable: "adb connect",
                exitCode: result.exitCode,
                message: output
            )
        }
        return output
    }

    @discardableResult
    public func enableTCPIP(serial: String, port: UInt16 = 5555, allowUnencrypted: Bool = false) async throws -> String
    {
        guard allowUnencrypted else { throw ConnectionEngineError.insecureProvisioning }
        return try await execute(["-s", serial, "tcpip", String(port)]).combinedOutput
    }

    public func discoveredWirelessServices() async -> [ADBDiscoveredService] {
        if let discovery = runner.adbServiceDiscovery { return await discovery.services() }
        let adb = try? await runner.run(executableURL: executableURL, arguments: ["mdns", "services"])
        return ADBDiscoveredService.parse(adb?.standardOutput ?? "")
    }
    public func wirelessTLSService(serial: String) async throws -> String? {
        await discoveredWirelessServices().first(where: { $0.matches(serial: serial) })?.name
    }
    public func connectKnownWireless(
        service: String, deviceID: String,
        discovered: [ADBDiscoveredService]? = nil
    ) async throws -> String {
        let records: [ADBDiscoveredService]
        if let discovered { records = discovered } else { records = await discoveredWirelessServices() }
        let announced = records.filter { $0.name == service && $0.type == "_adb-tls-connect._tcp" }
        let matches = announced.filter(\.supportsConnection)
        guard announced.isEmpty || !matches.isEmpty else { throw ConnectionEngineError.ipv6Only }
        guard !deviceID.isEmpty else { throw ConnectionEngineError.insecureProvisioning }
        for (index, match) in matches.enumerated() {
            do { return try await connectKnownWireless(endpoint: match.endpoint, deviceID: deviceID) } catch {
                try Task.checkCancellation()
                if index == matches.count - 1 { throw error }
            }
        }
        throw ConnectionEngineError.addressNotFound
    }
    public func connectKnownWireless(endpoint: NetworkEndpoint, deviceID: String) async throws -> String {
        guard !deviceID.isEmpty, PairedDevice.isPersistentNetworkADBRoute(endpoint.description) else {
            throw ConnectionEngineError.insecureProvisioning
        }
        _ = try await connect(to: endpoint)
        try Task.checkCancellation()
        let status: ProductStatus = try await product(
            ProductRequest(action: "status", target: deviceID),
            serial: endpoint.description, timeout: Self.firstStatusTimeout)
        guard status.deviceID == deviceID else { throw ProductError.changedDevice }
        return endpoint.description
    }
    public func connectWirelessTLS(endpoint: NetworkEndpoint) async throws -> String {
        guard let service = try await wirelessTLSService(endpoint: endpoint) else {
            throw ConnectionEngineError.addressNotFound
        }
        return try await connectWirelessTLS(service)
    }
    public func wirelessTLSService(endpoint: NetworkEndpoint) async throws -> ADBDiscoveredService? {
        let matches = await discoveredWirelessServices().filter {
            $0.type == "_adb-tls-connect._tcp" && $0.endpoint == endpoint
        }
        guard matches.count <= 1 else {
            throw ConnectionEngineError.insecureProvisioning
        }
        return matches.first
    }
    public func connectWirelessTLS(_ service: ADBDiscoveredService) async throws -> String {
        guard service.type == "_adb-tls-connect._tcp" else { throw ConnectionEngineError.insecureProvisioning }
        guard service.supportsConnection else { throw ConnectionEngineError.ipv6Only }
        try await connect(to: service.endpoint)
        return service.endpoint.description
    }
    public func announcedTLSService(serial: String) async throws -> ADBDiscoveredService? {
        guard !Self.permitsSecretProvisioning(serial: serial), let endpoint = WirelessSetupContract.endpoint(serial)
        else { return nil }
        return try await wirelessTLSService(endpoint: endpoint)
    }

    public func wirelessEndpoint(serial: String, port: UInt16 = 5555) async throws -> NetworkEndpoint {
        let result = try await execute(["-s", serial, "shell", "ip", "-o", "-4", "addr", "show", "wlan0"])
        guard let address = ADBWiFiAddressParser.parse(result.standardOutput) else {
            throw ADBClientError.wifiAddressUnavailable
        }
        return NetworkEndpoint(host: address, port: port)
    }

    public func notificationSnapshot(serial: String) async throws -> AndroidNotificationSnapshotResponse {
        try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/notifications",
            as: AndroidNotificationSnapshotResponse.self,
            feature: L10n.render("알림")
        )
    }

    @discardableResult
    public func dismissNotification(serial: String, notificationID: String) async throws -> String {
        try await bridgeCall(
            serial: serial, method: "dismiss_notification",
            argument: notificationID, commandName: L10n.render("알림 삭제"))
    }

    public func messageThreads(serial: String) async throws -> AndroidMessageThreadResponse {
        try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/message-threads",
            as: AndroidMessageThreadResponse.self,
            feature: L10n.render("메시지 목록")
        )
    }

    public func messages(serial: String, threadID: String) async throws -> AndroidTextMessageResponse {
        guard threadID.allSatisfy(\.isNumber), !threadID.isEmpty else {
            throw CompanionBridgeError.invalidPayload(L10n.render("메시지 대화"))
        }
        return try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/messages/\(threadID)",
            as: AndroidTextMessageResponse.self,
            feature: L10n.render("메시지 대화")
        )
    }

    public func callHistory(serial: String) async throws -> AndroidCallHistoryResponse {
        try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/call-history",
            as: AndroidCallHistoryResponse.self,
            feature: L10n.render("통화 기록")
        )
    }

    public func companionSyncStatus(serial: String) async throws -> CompanionSyncStatus {
        try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/sync-status",
            as: CompanionSyncStatus.self,
            feature: L10n.render("동기화 상태")
        )
    }

    public func clipboardSnapshot(serial: String) async throws -> AndroidClipboardSnapshot {
        try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/clipboard",
            as: AndroidClipboardSnapshot.self,
            feature: L10n.render("클립보드")
        )
    }

    @discardableResult
    public func setClipboard(serial: String, text: String) async throws -> String {
        let bounded = TransferContract.boundedClipboardText(text)
        guard !bounded.isEmpty else { throw CompanionBridgeError.commandRejected(L10n.render("클립보드 전송")) }
        return try await bridgeCall(
            serial: serial,
            method: "set_clipboard",
            argument: bounded,
            commandName: L10n.render("클립보드 전송")
        )
    }

    @discardableResult
    public func requestClipboardCapture(serial: String) async throws -> String {
        let output = try await startCompanion(serial: serial, action: "local.androidrelay.action.CAPTURE_CLIPBOARD")
        guard output.contains("Status: ok") else { throw ProductError.remote("unavailable") }
        return output
    }

    private func startCompanion(serial: String, action: String? = nil) async throws -> String {
        let output = try await execute(
            ["-s", serial, "shell", "am", "start", "-W"] + (action.map { ["-a", $0] } ?? [])
                + ["-n", RelayIdentity.current.companionComponent("MainActivity")]
        ).combinedOutput
        guard !output.contains("Error:") else { throw ProductError.remote("unavailable") }
        return output
    }

    @discardableResult
    public func acknowledgeClipboard(serial: String, revision: Int64) async throws -> String {
        try await bridgeCall(
            serial: serial,
            method: "acknowledge_clipboard",
            argument: String(revision),
            commandName: L10n.render("클립보드 수신 확인")
        )
    }

    public func outboundFiles(serial: String) async throws -> [AndroidOutboundFile] {
        let response: AndroidOutboundFileListResponse = try await readBridgeJSON(
            serial: serial,
            uri: "content://\(RelayIdentity.current.authorityPrefix).bridge/outbound-files",
            as: AndroidOutboundFileListResponse.self,
            feature: L10n.render("파일 목록")
        )
        guard response.files.allSatisfy(\.isValid) else { throw ADBClientError.invalidTransferMetadata }
        return response.files.sorted { $0.offeredAtEpochMilliseconds > $1.offeredAtEpochMilliseconds }
    }

    @discardableResult
    public func requestOutboundFileSelection(serial: String) async throws -> String {
        try await startCompanion(serial: serial, action: "local.androidrelay.action.PICK_OUTBOUND_FILE")
    }

    public func downloadOutboundFile(
        serial: String,
        file: AndroidOutboundFile,
        destinationURL: URL
    ) async throws {
        guard file.isValid else { throw ADBClientError.invalidTransferMetadata }
        throw ConnectionEngineError.phoneUpdateRequired
    }

    @discardableResult
    public func acknowledgeOutboundFile(serial: String, transferID: String) async throws -> String {
        guard TransferContract.isValidTransferID(transferID) else {
            throw ADBClientError.invalidTransferMetadata
        }
        return try await bridgeCall(
            serial: serial,
            method: "acknowledge_outbound_file",
            argument: transferID,
            commandName: L10n.render("파일 수신 확인")
        )
    }

    public func uploadFile(serial: String, localURL: URL) async throws -> AndroidFileUploadReceipt {
        throw ConnectionEngineError.phoneUpdateRequired
    }

    @discardableResult
    public func configureRelay(
        serial: String,
        configuration: RelayConnectionConfiguration
    ) async throws -> String {
        throw ConnectionEngineError.phoneUpdateRequired
    }

    public func provisioningIdentity(serial: String, verifiedTLSService: ADBDiscoveredService? = nil) async throws
        -> String
    {
        try Self.requireSecretTransport(serial: serial, verifiedTLSService: verifiedTLSService)
        let arguments = try await secureHelperArguments(serial: serial, operation: "--provision-info-v2")
        return try await readProvisioningIdentity(arguments: arguments)
    }

    private static func requireSecretTransport(serial: String, verifiedTLSService: ADBDiscoveredService?) throws {
        if permitsSecretProvisioning(serial: serial) { return }
        guard let verifiedTLSService, verifiedTLSService.type == "_adb-tls-connect._tcp",
            verifiedTLSService.instance.hasPrefix("adb-"),
            serial == verifiedTLSService.endpoint.description,
            WirelessSetupContract.endpoint(serial) == verifiedTLSService.endpoint
        else {
            throw ConnectionEngineError.insecureProvisioning
        }
    }

    private struct ProvisioningInfo: Decodable {
        let version: Int
        let deviceID: String
        let multiMac: Bool?
        let localPairing: Bool?
        let localTransport: Bool?
        let fallbackRelayURL: Bool?
    }

    public func supportsMultipleMacs(serial: String) async throws -> Bool {
        let arguments = try await secureHelperArguments(serial: serial, operation: "--provision-info-v2")
        return try await readProvisioningInfo(arguments: arguments).multiMac == true
    }

    public func localBridgeBootstrapOperation(serial: String, pairingID: String) async throws -> String {
        let arguments = try await secureHelperArguments(serial: serial, operation: "--provision-info-v2")
        let info = try await readProvisioningInfo(arguments: arguments)
        guard info.multiMac == true else { return "--secure-v2" }
        return try LocalBridgeProcess.operation(
            pairingID: pairingID,
            carrier: info.localTransport == true ? LocalBridgeProcess.carrier(serial: serial) : nil)
    }

    public func supportsLocalPairing(serial: String) async throws -> Bool {
        let arguments = try await secureHelperArguments(serial: serial, operation: "--provision-info-v2")
        return try await readProvisioningInfo(arguments: arguments).localPairing == true
    }

    private func readProvisioningIdentity(arguments: [String]) async throws -> String {
        try await readProvisioningInfo(arguments: arguments).deviceID
    }

    private func readProvisioningInfo(arguments: [String]) async throws -> ProvisioningInfo {
        let result = try await runner.run(executableURL: executableURL, arguments: arguments)
        guard result.exitCode == 0 else { throw ConnectionEngineError.waiting }
        guard result.standardOutputBytes.count <= 1_024,
            let value = try? JSONDecoder().decode(ProvisioningInfo.self, from: result.standardOutputBytes),
            !value.deviceID.isEmpty, value.deviceID.utf8.count <= 128
        else {
            throw ConnectionEngineError.waiting
        }
        guard value.version == 2 else { throw ConnectionEngineError.phoneUpdateRequired }
        return value
    }

    public func provision(
        serial: String, proposed: PairedDevice,
        verifiedTLSService: ADBDiscoveredService? = nil
    ) async throws -> V2ProvisioningResult {
        try Self.requireSecretTransport(serial: serial, verifiedTLSService: verifiedTLSService)
        guard let deviceID = proposed.deviceID, let pairingID = proposed.pairingID,
            proposed.minimumPeerProtocol == 2
        else { throw ConnectionEngineError.provisioningUnconfirmed }
        if proposed.configuration.localOnly || proposed.configuration.fallbackServerURL != nil {
            let arguments = try await secureHelperArguments(serial: serial, operation: "--provision-info-v2")
            let info = try await readProvisioningInfo(arguments: arguments)
            guard (!proposed.configuration.localOnly || info.localPairing == true),
                (proposed.configuration.fallbackServerURL == nil || info.fallbackRelayURL == true)
            else {
                throw ConnectionEngineError.phoneUpdateRequired
            }
        }
        let credentials = try RelayPairingCredentials(device: proposed, commitFloor: { _ in throw V2Error.invalid })
        let body = try V2Provisioning(
            version: 2, pairingID: pairingID, expectedDeviceID: deviceID,
            channelID: proposed.configuration.channelID, relayURL: proposed.configuration.serverURL.absoluteString,
            bearer: proposed.configuration.authorizationToken, psk: V2Bytes.hex(credentials.psk),
            macID: MacPairingIdentity.identifier(), macName: MacPairingIdentity.name,
            localOnly: proposed.configuration.localOnly ? true : nil,
            fallbackRelayURL: proposed.configuration.fallbackServerURL?.absoluteString)
        let json = try V2JSON.encode(body)
        guard json.count <= 16_384 else { throw V2Error.size }
        let arguments = try await secureHelperArguments(serial: serial, operation: "--provision-v2")
        let result = try await runner.provision(
            executableURL: executableURL, arguments: arguments,
            standardInput: V2Bytes.be(UInt64(json.count), count: 4) + json)
        guard result.exitCode == 0 else { throw ConnectionEngineError.provisioningUnconfirmed }
        let bytes = result.standardOutputBytes
        guard bytes.count >= 4, bytes.count <= 16_388,
            bytes.prefix(4).reduce(0, { ($0 << 8) | Int($1) }) == bytes.count - 4,
            let ack = try? V2JSON.decode(V2ProvisioningResult.self, from: Data(bytes.dropFirst(4))),
            ack.stored, ack.pairingID == pairingID, ack.deviceID == deviceID
        else {
            throw ConnectionEngineError.provisioningUnconfirmed
        }
        return ack
    }

    public static func permitsSecretProvisioning(serial: String) -> Bool {
        RelayIdentity.current.permitsEmulator(serial: serial) || serial.hasSuffix("._adb-tls-connect._tcp")
            || (!serial.contains(":")
                && !serial.contains("._adb") && !serial.hasPrefix("emulator-") && !serial.isEmpty)
    }

    func secureHelperArguments(serial: String, operation: String) async throws -> [String] {
        let result: CommandResult
        do {
            result = try await execute(["-s", serial, "shell", "pm", "path", RelayIdentity.current.companionPackage])
        } catch CommandRunnerError.commandFailed(_, 1, "") { throw ConnectionEngineError.phoneUpdateRequired }
        guard
            let path = result.standardOutput.split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("package:/data/app/") && $0.hasSuffix("/base.apk") })
                .map({ String($0.dropFirst(8)) }),
            path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-=+~".contains($0)) })
        else {
            throw ConnectionEngineError.phoneUpdateRequired
        }
        return [
            "-s", serial, "shell", "-T",
            "CLASSPATH='\(path)' app_process / local.androidrelay.companion.bridge.BridgeShellMain " + operation,
        ]
    }

    @discardableResult
    public func startRelay(serial: String) async throws -> String {
        let result = try await execute([
            "-s", serial, "shell", "content", "call",
            "--uri", "content://\(RelayIdentity.current.authorityPrefix).bridge",
            "--method", "start_relay",
        ])
        guard result.combinedOutput.contains("success=true") else {
            throw CompanionBridgeError.commandRejected(L10n.render("모바일 릴레이 시작"))
        }
        return result.combinedOutput
    }

    @discardableResult
    public func reverseRelayPort(serial: String, port: UInt16) async throws -> String {
        try await execute([
            "-s", serial, "reverse", "tcp:\(port)", "tcp:\(port)",
        ]).combinedOutput
    }

    @discardableResult
    public func openCompanion(serial: String) async throws -> String {
        try await startCompanion(serial: serial)
    }

    public func supportsUHIDKeyboard(serial: String) async throws -> Bool {
        let result = try await execute([
            "-s", serial, "shell", "if [ -e /dev/uhid ]; then echo 1; else echo 0; fi",
        ])
        return result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
    }

    public func wakeDisplay(serial: String) async throws {
        _ = try await execute(["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"])
    }

    @discardableResult
    public func wakeAndPresentKeyguard(serial: String) async throws -> String {
        var results = [try await execute(["-s", serial, "shell", "input", "keyevent", "KEYCODE_WAKEUP"])]
        let state = try await execute(["-s", serial, "shell", "dumpsys", "window"])

        if state.combinedOutput.contains("mDreamingLockscreen=true") {
            results.append(try await execute(["-s", serial, "shell", "input", "keyevent", "KEYCODE_POWER"]))
            try await Task.sleep(for: .milliseconds(250))
            results.append(try await execute(["-s", serial, "shell", "input", "keyevent", "KEYCODE_POWER"]))
        }

        let keyguard = try await execute(["-s", serial, "shell", "wm", "dismiss-keyguard"])
        results.append(keyguard)
        return results.map(\.combinedOutput)
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    public func product<T: Decodable & Sendable>(
        _ request: ProductRequest,
        serial: String,
        as type: T.Type = T.self,
        timeout: TimeInterval? = nil
    ) async throws -> T {
        let transport = runner.localProductTransport ?? LocalBridgePool.shared
        let data = try await transport.product(
            request, adbURL: executableURL, serial: serial,
            timeout: timeout ?? (request.action == "status" ? 3 : 30))
        return try JSONDecoder().decode(ProductReply.self, from: data).decode(type)
    }

    private func bridgeCall(
        serial: String,
        method: String,
        argument: String,
        commandName: String
    ) async throws -> String {
        let receipt: ProductReceipt = try await product(
            ProductRequest(
                action: "legacyBridgeCall",
                parameters: ["method": method, "argument": argument], target: ""), serial: serial)
        guard receipt.state == "complete" else { throw CompanionBridgeError.commandRejected(commandName) }
        return "success=true"
    }

    private func readBridgeJSON<T: Decodable & Sendable>(
        serial: String,
        uri: String,
        as type: T.Type,
        feature: String
    ) async throws -> T {
        try await product(
            ProductRequest(action: "legacyBridgeRead", parameters: ["uri": uri], target: ""), serial: serial)
    }

    private func execute(_ arguments: [String]) async throws -> CommandResult {
        let result = try await runner.run(executableURL: executableURL, arguments: arguments)
        guard result.exitCode == 0 else {
            throw CommandRunnerError.commandFailed(
                executable: executableURL.lastPathComponent,
                exitCode: result.exitCode,
                message: result.combinedOutput
            )
        }
        return result
    }
}
