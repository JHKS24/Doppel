import AndroidRelayCore
import Foundation

@MainActor final class MacHelperProbeSource: HelperProbeSource {
    private let network: () async throws -> HelperProbeSnapshot
    private let adb: () async throws -> HelperProbeSnapshot
    private let screen: () async throws -> HelperProbeSnapshot
    private let endpoint: (String) async throws -> HelperProbeSnapshot

    init(
        network: @escaping () async throws -> HelperProbeSnapshot,
        adb: @escaping () async throws -> HelperProbeSnapshot,
        screen: @escaping () async throws -> HelperProbeSnapshot,
        endpoint: @escaping (String) async throws -> HelperProbeSnapshot
    ) {
        self.network = network
        self.adb = adb
        self.screen = screen
        self.endpoint = endpoint
    }

    convenience init(
        root: ProductRoot, system: MacProbeSystem = .live,
        uptime: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    ) {
        self.init(
            network: { [weak root] in
                _ = try Self.owner(root)
                return try await system.network()
            },
            adb: { [weak root] in
                let root = try Self.owner(root)
                let epoch = root.mainEpoch
                let owner = root.connection.helperADBDeviceSnapshot()
                let server = try await system.adb(owner.executableURL)
                guard epoch == root.mainEpoch else { throw HelperError.wrongPeer }
                return Self.adbSnapshot(owner, server: server)
            },
            screen: { [weak root] in
                let root = try Self.owner(root)
                let epoch = root.mainEpoch
                let sample = try await root.service.helperScreenProgress()
                guard epoch == root.mainEpoch else { throw HelperError.wrongPeer }
                return Self.screenSnapshot(
                    requested: root.mirror.wantsScreen, state: root.mirror.state,
                    firstFrame: root.mirror.helperFirstFrameAdmitted, sample: sample, uptime: uptime())
            },
            endpoint: { [weak root] selector in
                let root = try Self.owner(root)
                let epoch = root.mainEpoch
                let selected = try Self.endpoint(root, selector: selector)
                let result = try await system.tcp(selected)
                guard epoch == root.mainEpoch, selected == (try? Self.endpoint(root, selector: selector)) else {
                    throw HelperError.wrongPeer
                }
                return Self.endpointSnapshot(selected, result: result)
            })
    }

    func collect(_ id: String, arguments: HelperJSON) async throws -> HelperProbeSnapshot {
        try Task.checkCancellation()
        switch id {
        case "mac.network", "mac.adb", "screen.progress":
            guard arguments.object == [:] else { throw HelperError.invalid }
            switch id {
            case "mac.network": return try await network()
            case "mac.adb": return try await adb()
            default: return try await screen()
            }
        case "endpoint.reachability":
            guard let args = arguments.object, Set(args.keys) == ["endpoint"],
                let selector = args["endpoint"]?.string, ["peer", "relay"].contains(selector)
            else { throw HelperError.invalid }
            return try await endpoint(selector)
        default: throw HelperError.unsupported
        }
    }

    private static func owner(_ root: ProductRoot?) throws -> ProductRoot {
        guard let root, !root.isPhone, root.preferences.isAuthority else { throw HelperError.unavailable }
        return root
    }
    private static func endpoint(_ root: ProductRoot, selector: String) throws -> MacProbeEndpoint {
        guard let main = root.pairings.main, let deviceID = main.deviceID else { throw HelperError.unavailable }
        switch selector {
        case "peer":
            guard let peer = root.service.nativeEndpoint, peer.deviceID == deviceID else {
                throw HelperError.unavailable
            }
            return .init(
                host: peer.address.address, port: peer.address.port, route: "nativeLAN",
                peerIdentity: "authenticatedExistingSession")
        case "relay":
            guard
                let selected = try? RelayMacEndpoint(
                    configuration: main.configuration, localOrigin: main.macRelayURL,
                    relayVersion: main.relayProtocolVersion ?? 1)
            else { throw HelperError.unavailable }
            guard var host = selected.url.host, !host.isEmpty,
                let port = UInt16(exactly: selected.url.port ?? (selected.url.scheme == "wss" ? 443 : 80)), port > 0
            else { throw HelperError.unavailable }
            if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
            return .init(
                host: host, port: port, route: selected.isLocal ? "localRelay" : "publicRelay",
                peerIdentity: "notChecked")
        default: throw HelperError.invalid
        }
    }

    static func adbSnapshot(
        _ owner: HelperADBDeviceSnapshot, server: ADBPassiveObservation,
        resourceURL: URL? = Bundle.main.resourceURL
    ) -> HelperProbeSnapshot {
        var fields: [String: HelperProbeField] = [
            "executableAvailable": .cached(.bool(owner.executableURL != nil)),
            "serverReady": server.ready.map { .read(.bool($0)) } ?? .unreadable("unsupportedServerAddress"),
            "serverOwnership": server.ownership.map { .cached(.string($0)) } ?? .unreadable("ownershipUnavailable"),
            "deviceListStale": .read(.bool(owner.devicesAreStale)),
            "targetVerification": .cached(.string(owner.targetVerification)),
            "selectedDeviceState": owner.device.map { .cached(.string($0.authorization.rawValue)) }
                ?? .unreadable("noSelectedDevice"),
            "selectedTransport": owner.device.map { .cached(.string($0.transport.rawValue)) }
                ?? .unreadable("noSelectedDevice"),
            "deviceListAgeMs": .unreadable("notRecorded"),
        ]
        var known = [String: String]()
        if let executable = owner.executableURL {
            let bundled = [
                resourceURL?.appending(path: "PlatformTools/adb"),
                resourceURL?.appending(path: "../../../../Resources/PlatformTools/adb"),
            ]
            .compactMap { $0?.standardizedFileURL }
            fields["executablePath"] = .cached(.string(executable.path))
            fields["executableSource"] = .cached(
                .string(bundled.contains(executable.standardizedFileURL) ? "bundled" : "external"))
            known[executable.path] = "경로"
        } else {
            fields["executablePath"] = .unreadable("executableUnavailable")
            fields["executableSource"] = .unreadable("executableUnavailable")
        }
        return .init(fields: fields, knownLiterals: known)
    }

    static func screenSnapshot(
        requested: Bool, state: MirroringState, firstFrame: Bool,
        sample: ScreenProgressSample?, uptime: Int64
    ) -> HelperProbeSnapshot {
        let stateName: String
        switch state {
        case .idle: stateName = "idle"
        case .preparing: stateName = "preparing"
        case .awaitingFrame: stateName = "awaitingFrame"
        case .running: stateName = "running"
        case .screenOff: stateName = "screenOff"
        case .problem: stateName = "problem"
        case .stopping: stateName = "stopping"
        }
        var fields: [String: HelperProbeField] = [
            "requested": .read(.bool(requested)), "preparationState": .read(.string(stateName)),
            "firstFrameAdmitted": .read(.bool(firstFrame)), "frameIntervalMs": .unreadable("notRecorded"),
        ]
        let sampleFields = [
            "sampleClosed", "sampleFresh", "waitingForKeyFrame", "profile", "selectedPath", "sampleAgeMs",
            "completeFrames", "receivedFPSMilli", "lastFrameAgeMs", "controlReceived", "controlSubmitted",
            "controlSent",
            "controlAcknowledged", "controlQueued", "controlInFlight", "acknowledgementMeanMicros", "encodedQueueAgeMs",
            "encodedQueueBytes",
        ]
        guard let sample else {
            for name in sampleFields { fields[name] = .unreadable("noSample") }
            return .init(fields: fields)
        }
        guard uptime >= sample.sampledAtSystemUptimeMilliseconds, sample.sampledAtSystemUptimeMilliseconds >= 0 else {
            for name in sampleFields { fields[name] = .unreadable("clockMismatch") }
            return .init(fields: fields)
        }
        let age = uptime - sample.sampledAtSystemUptimeMilliseconds
        func cached(_ value: HelperJSON) -> HelperProbeField { .cached(value, ageMs: age) }
        func count(_ value: UInt64?) -> HelperProbeField {
            guard let value, let number = Int64(exactly: value) else { return .unreadable("sampleUnavailable") }
            return cached(.int(number))
        }
        func scaled(_ value: Double?, by factor: Double) -> HelperProbeField {
            guard let value, value.isFinite, value >= 0, let number = Int64(exactly: (value * factor).rounded()) else {
                return .unreadable("sampleUnavailable")
            }
            return cached(.int(number))
        }
        fields["sampleClosed"] = cached(.bool(sample.closed))
        fields["sampleFresh"] = .read(.bool(!sample.closed && uptime < sample.freshUntilSystemUptimeMilliseconds))
        fields["sampleAgeMs"] = .read(.int(age))
        fields["profile"] =
            [0: "pending", 1: "raw", 2: "google"][sample.profile].map { cached(.string($0)) }
            ?? .unreadable("unknownSampleValue")
        fields["selectedPath"] =
            [0: "unknown", 1: "directUDP", 2: "relayedUDP", 3: "publicRelay", 4: "localRelay", 5: "localC2"][
                sample.c7PhysicalPath
            ].map { cached(.string($0)) } ?? .unreadable("unknownSampleValue")
        fields["completeFrames"] = count(sample.completeFrames)
        fields["receivedFPSMilli"] = scaled(sample.receivedFPS, by: 1000)
        if let at = sample.lastCompleteFrameSystemUptimeMilliseconds, at >= 0, uptime >= at {
            fields["lastFrameAgeMs"] = cached(.int(uptime - at))
        } else {
            fields["lastFrameAgeMs"] = .unreadable("sampleUnavailable")
        }
        fields["controlReceived"] = count(sample.control.received)
        fields["controlSubmitted"] = count(sample.control.submitted)
        fields["controlSent"] = count(sample.control.sent)
        fields["controlAcknowledged"] = count(sample.control.acknowledged)
        fields["controlQueued"] = cached(.int(Int64(sample.control.queued)))
        fields["controlInFlight"] = cached(.int(Int64(sample.control.inFlight)))
        fields["acknowledgementMeanMicros"] = scaled(sample.acknowledgementMeanMilliseconds, by: 1000)
        fields["encodedQueueAgeMs"] =
            sample.macEncodedQueueOldestMilliseconds.map { cached(.int(Int64($0))) } ?? .unreadable("sampleUnavailable")
        fields["encodedQueueBytes"] =
            sample.macEncodedQueueBytes.map { cached(.int(Int64($0))) } ?? .unreadable("sampleUnavailable")
        fields["waitingForKeyFrame"] =
            sample.waitingForKeyFrame.map { cached(.bool($0)) } ?? .unreadable("sampleUnavailable")
        return .init(fields: fields)
    }

    static func endpointSnapshot(_ endpoint: MacProbeEndpoint, result: MacProbeTCPResult) -> HelperProbeSnapshot {
        .init(fields: [
            "sent": .unreadable("icmpNotMeasured"), "received": .unreadable("icmpNotMeasured"),
            "lossPercent": .unreadable("icmpNotMeasured"), "roundTripMs": .unreadable("icmpNotMeasured"),
            "tcpConnected": .read(.bool(result.connected)),
            "tcpConnectMs": result.connectMilliseconds.map { .read(.int($0)) }
                ?? .unreadable(result.reason ?? "connectionFailed"),
            "selectedRoute": .read(.string(endpoint.route)),
            "peerIdentity": endpoint.peerIdentity == "authenticatedExistingSession"
                ? .cached(.string(endpoint.peerIdentity)) : .read(.string("notChecked")),
        ])
    }
}
