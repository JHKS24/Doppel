import AndroidRelayCore
import Darwin
import Foundation
import Network

struct ScreenStreamFailureGate: Sendable {
    private(set) var launchReturned = false
    private(set) var failurePublished = false

    mutating func markLaunchReturned() { launchReturned = true }
    mutating func consumeFailureNotification() -> Bool {
        guard launchReturned, !failurePublished else { return false }
        failurePublished = true
        return true
    }
}

@MainActor
final class ScreenStreamSession {
    private func recoveryTimeout(_ cap: TimeInterval) throws -> TimeInterval {
        return cap
    }
    private(set) var admittedAt: TimeInterval?
    struct Launch: Sendable {
        var authority: RendererLocalHandoff? = nil
        var gatewayProfile: String? = nil
        let scid: String
        let port: UInt16
        let googlePhysicalWidth: Int
        let googlePhysicalHeight: Int
        var inputTraceSupported = false
        var videoSuspensionSupported = false
        var videoVisibility: (@MainActor @Sendable (Bool) -> Void)? = nil

        var usesPredecodedVideo: Bool { googlePhysicalWidth > 0 && googlePhysicalHeight > 0 }
        var usesGoogleVideo: Bool { usesPredecodedVideo }

        mutating func negotiateVideoSuspension(capabilities: Set<String>, audioOnly: Bool = false) {
            videoSuspensionSupported =
                !audioOnly
                && ScreenVideoSuspension.supported(
                    capabilities: capabilities,
                    rawVideo: !usesPredecodedVideo)
        }
    }
    private static var nextDiagnosticOrdinal: UInt64 = 0
    private let diagnosticOrdinal: UInt64 = {
        ScreenStreamSession.nextDiagnosticOrdinal &+= 1
        return ScreenStreamSession.nextDiagnosticOrdinal
    }()
    private let diagnosticSession = UUID().uuidString
    private let diagnosticRole: Int
    private var diagnosticStarted = false
    private var diagnosticPath: GatewayPhysicalPath?
    private var diagnosticFPS: Double?
    private var lastAcknowledgedControlAt: TimeInterval?
    private let scid = String(format: "%08x", UInt32.random(in: 1...0x7fff_ffff))
    private var token = ""
    private let client: RelayWebSocketClient?
    private var gateway: GatewayConnection?
    var isGateway: Bool { gateway != nil }
    var ownsLiveGatewayResource: Bool {
        guard !stopped, let gateway, let gatewayResource else { return false }
        return gateway.ownsLiveResource(gatewayResource)
    }
    var guardConnection: GatewayConnection? { gateway }
    func gatewayScreenPath() async -> GatewayPhysicalPath? {
        guard let gateway, let resource = gatewayResource, !stopped, !gatewayAudioOnly,
            gateway.ownsLiveResource(resource)
        else { return nil }
        guard gatewayRealtimeToken == nil else { return nil }
        let path = await gateway.physicalPath()
        guard gatewayResource == resource, !stopped, gateway.ownsLiveResource(resource) else { return nil }
        return path
    }
    private var gatewayResource: String?
    private var gatewayAudioOnly = false
    private var gatewayRealtimeToken: String?
    private var gatewayRealtimeControl = false
    private(set) var viewOnlyProjection = false
    private var gatewayTasks: [Task<Void, Never>] = []
    private var visibilityTail: Task<Void, Never>?
    private var visibilityAcknowledgements: [UUID: Task<Void, Never>] = [:]
    private var videoPaused = false
    var videoIsPaused: Bool { videoPaused }
    private var videoPauseConfirmed: Bool? = false
    private var visibilityRevision: UInt64 = 0
    private var visibilityInFlight = false
    var gatewayQualityNow: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var gatewayQualityDelay: (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    private(set) var gatewayControlIngress: GatewayControlIngress?
    private var gatewayControlProgress = GatewayControlProgress()
    private var gatewayControlRecovery = GatewayControlRecovery()
    private var gatewayControlSending: Data?
    static let inputReleaseLimit: Duration = .milliseconds(200)
    private(set) var inputRelease: Task<Void, Never>?
    private var inputReleases: [Data] {
        guard gatewayResource != nil else { return [] }
        var recovery = gatewayControlRecovery
        recovery.uncertain(gatewayControlSending ?? Data())
        return recovery.releases
    }
    var holdsInput: Bool { !inputReleases.isEmpty }
    private var gatewayConnections: [Int: NWConnection] = [:]
    private var gatewayWaiting: [Int: CheckedContinuation<NWConnection, Error>] = [:]
    private let onVideoStatus: @MainActor (String) -> Void
    private let onFailure: @MainActor () -> Void
    var onTransportFailure: (@MainActor () -> Void)?
    var restoreHelper: (@MainActor () async throws -> Bool)?
    private let phoneVersion: Int64?
    var writeLargeClipboard: (@MainActor (GatewayLargeClipboard) async throws -> Void)?
    var onControlFailure: (@MainActor (Error) -> Void)?
    private(set) var controlFailure: Error?
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var replyBuffer = Data()
    private var ready: CheckedContinuation<UInt16, Error>?
    private var listenerReady: CheckedContinuation<UInt16, Error>?
    private var timer: Task<Void, Never>?
    private var localHandoff: RendererLocalHandoff?
    private var bridges: [RelayADBTunnel] = []
    private var googleReceiver: GoogleScreenReceiver?
    private var rawDisplayAwake: Bool?
    private var rawDisplayVersion: UInt64 = 0
    private var rawCaptureEpoch: UInt64 = 0
    private var initialDisplayState: (@MainActor () async throws -> GatewayUtilityResult.DisplayState?)?
    enum CaptureChange { case capture, visibility }
    var onCaptureStateChange: (@MainActor (CaptureChange) -> Void)?
    var onQualityChange: (@MainActor () -> Void)?
    private var gatewayQuality: MirrorStreamQuality?
    private var gatewayObservation = GatewayVideoObservation()
    private var gatewayVideoBytes: Int64 = 0
    private(set) var gatewayRawVideo: RawVideoBuffer?
    private var rawResetPending = false
    private var rawResetWanted = false
    private var rawSampleBytes: UInt64 = 0
    private var rawBitrate = 0
    private var gatewayAdaptation: GatewayVideoAdaptation?
    private var gatewayVideoPath: GatewayPhysicalPath?
    private var removeGatewayPathObserver: (@Sendable () -> Void)?
    private var gatewayVideoInterval = ProcessInfo.processInfo.systemUptime
    var quality: MirrorStreamQuality? { googleReceiver?.quality ?? gatewayQuality }
    var liveBitrateCap: MirrorLiveBitrateCap? {
        guard !stopped else { return nil }
        if let googleReceiver { return googleReceiver.liveBitrateCap }
        guard ownsLiveGatewayResource, gatewayVideoPath != nil, let adaptation = gatewayAdaptation,
            let carrier = adaptation.carrier
        else { return nil }
        return MirrorLiveBitrateCap(carrier: carrier, megabits: adaptation.capMbps)
    }

    func setLiveBitrateCap(_ megabits: Int, for carrier: MirrorVideoCarrier) async -> Bool {
        guard !stopped else { return false }
        if let googleReceiver { return await googleReceiver.setLiveBitrateCap(megabits, for: carrier) }
        guard liveBitrateCap != nil, let adaptation = gatewayAdaptation,
            adaptation.setBitrateCap(megabits, for: carrier)
        else { return false }
        guard adaptation.carrier == carrier else { return false }
        publishGatewayCap()
        return await applyGatewayBitrateCap(adaptation, megabits: megabits, carrier: carrier)
    }

    private func applyGatewayBitrateCap(
        _ adaptation: GatewayVideoAdaptation, megabits: Int,
        carrier: MirrorVideoCarrier
    ) async -> Bool {
        do {
            guard try await adaptation.sample() else { return false }
            guard !stopped, ownsLiveGatewayResource, adaptation.carrier == carrier,
                adaptation.capMbps == megabits
            else { return false }
            rawBitrate = adaptation.bitrate
            if let cap = liveBitrateCap { gatewayQuality?.useLiveCap(cap) }
            gatewayQuality?.targetBitrate = Double(adaptation.bitrate)
            gatewayQuality?.adaptationFailure = nil
            onQualityChange?()
            return true
        } catch {
            guard !stopped else { return false }
            gatewayQuality?.adaptationFailure = error as? GatewayError ?? .closed
            onQualityChange?()
            return false
        }
    }

    private func publishGatewayCap() {
        gatewayQuality?.liveBitrateCap = liveBitrateCap
        gatewayQuality?.adaptationFailure = nil
        onQualityChange?()
    }

    @discardableResult private func updateGatewayVideoPath(_ path: GatewayPhysicalPath?) -> Bool {
        guard gatewayVideoPath != path else { return false }
        gatewayVideoPath = path
        gatewayAdaptation?.updatePath(path)
        publishGatewayCap()
        return path != nil
    }
    private(set) var failureReason: GoogleScreenFailureReason?
    var allowsFirstFrame: Bool { googleReceiver?.firstFramePolicy.allowsDecodedFrame ?? true }
    var captureEpoch: UInt64 { googleReceiver?.firstFramePolicy.rendererEpoch ?? rawCaptureEpoch }
    var captureState: ScreenFirstFramePolicy.Action {
        googleReceiver?.captureState ?? (rawDisplayAwake == false ? .screenOff : .waiting)
    }
    var displayAwake: Bool? {
        if let googleReceiver { return Self.displayAwake(displayState: googleReceiver.firstFramePolicy.displayState) }
        return rawDisplayAwake
    }
    static func freshRawInteractive(
        _ interactive: Bool?, evidence: ProductReadEvidence?,
        at now: TimeInterval = V2MonotonicClock.now()
    ) -> Bool? {
        guard let evidence, evidence.observation.domain == .device,
            evidence.observation.delivery == .live, evidence.decision == .applyFresh,
            SnapshotFreshness(evidence: evidence).isFresh(at: now)
        else { return nil }
        return interactive
    }
    static func displayAwake(displayState: String?) -> Bool? {
        switch displayState {
        case "on": true
        case "off", "doze", "doze_suspend": false
        default: nil
        }
    }
    var usesPredecodedVideo: Bool { googleReceiver != nil }
    func attachVideoReceiver(_ receiver: GoogleScreenReceiver) {
        receiver.onCaptureStateChange = { [weak self] in self?.onCaptureStateChange?(.capture) }
        receiver.onQualityChange = { [weak self] in self?.onQualityChange?() }
        googleReceiver = receiver
    }
    var reportsRealFrames: Bool { googleReceiver?.firstFramePolicy.realFrames != nil }
    func retryCapture() {
        setVideoPaused(videoPaused)
        googleReceiver?.retryCapture()
    }
    func phoneWakeRequested() {
        if let googleReceiver {
            googleReceiver.phoneWakeRequested()
        } else if rawDisplayAwake == false {
            rawDisplayVersion &+= 1
            rawCaptureEpoch &+= 1
            rawDisplayAwake = nil
            onCaptureStateChange?(.capture)
        }
    }
    func observeRawInteractive(_ interactive: Bool) {
        guard interactive, googleReceiver == nil, gatewayRealtimeToken == nil, isGateway, !gatewayAudioOnly, !stopped
        else { return }
        rawDisplayVersion &+= 1
        let wasOff = rawDisplayAwake == false
        rawDisplayAwake = true
        if wasOff {
            rawCaptureEpoch &+= 1
            onCaptureStateChange?(.capture)
        }
    }
    private var acceptedConnections = 0
    private var acceptTail: Task<Void, Never>?
    private var stopped = false
    private var failureGate = ScreenStreamFailureGate()
    private var remotePort: UInt16 = 0
    private let queue = DispatchQueue(label: "local.androidrelay.raw-streams")

    init(
        client: RelayWebSocketClient, phoneVersion: Int64? = nil, diagnosticRole: Int = 1,
        onVideoStatus: @escaping @MainActor (String) -> Void = { _ in },
        onFailure: @escaping @MainActor () -> Void
    ) {
        self.diagnosticRole = diagnosticRole
        self.phoneVersion = phoneVersion
        self.client = client
        self.onFailure = onFailure
        self.onVideoStatus = onVideoStatus
    }

    init(
        gateway: GatewayConnection, phoneVersion: Int64? = nil, diagnosticRole: Int = 1,
        realtimeClient: RelayWebSocketClient? = nil,
        initialDisplayState: (@MainActor () async throws -> GatewayUtilityResult.DisplayState?)? = nil,
        onFailure: @escaping @MainActor () -> Void
    ) {
        self.diagnosticRole = diagnosticRole
        self.phoneVersion = phoneVersion
        gateway.router.observeSequenceRejections { ProductDiagnostics.shared.recordGatewaySequenceRejection($0) }
        self.gateway = gateway
        self.client = realtimeClient
        self.initialDisplayState = initialDisplayState
        onVideoStatus = { _ in }
        self.onFailure = onFailure
    }

    nonisolated static func gatewayOptions(_ options: ScrcpyOptions, realtime: Bool, liveBitrate: Bool) -> ScrcpyOptions
    {
        var result = options
        result.maxSize = min(options.maxSize, 2560)
        result.maxFPS = min(options.maxFPS, 60)
        result.videoBitRateMbps = min(options.videoBitRateMbps, 20)
        if realtime && !liveBitrate {
            result.gatewayLocalBitRateMbps = nil
        }
        return result
    }

    private func gatewayOptions(_ options: ScrcpyOptions, audioOnly: Bool) -> ScrcpyOptions {
        let realtime =
            !audioOnly && gateway?.supportsRealtimeSignaling == true && (client != nil || options.viewOnlyProjection)
            && gateway?.capabilities.contains(RealtimeScreenSignal.capability) == true
        return Self.gatewayOptions(
            options, realtime: realtime,
            liveBitrate: gateway?.capabilities.contains(GoogleScreenMediaSignal.bitrateCapability) == true)
    }

    func startGateway(
        options: ScrcpyOptions, audioOnly: Bool = false,
        captureMode: AudioCaptureMode = .compatible, localOnly: Bool = false
    ) async throws -> Launch {
        let options = gatewayOptions(options, audioOnly: audioOnly)
        let inbox = try await prepareGateway(options: options, audioOnly: audioOnly, captureMode: captureMode)
        guard gateway != nil, gatewayResource != nil, !stopped else { throw GatewayError.closed }
        if !audioOnly { startDiagnosticSampling() }
        var geometry: GoogleScreenReceiver.Geometry?
        if let token = gatewayRealtimeToken, let gateway, let id = gatewayResource {
            let receiver = GoogleScreenReceiver(
                client: client, realtimeResource: id, viewOnlyProjection: viewOnlyProjection,
                supportsLiveBitrate: gateway.capabilities.contains(GoogleScreenMediaSignal.bitrateCapability),
                signalSender: { try await gateway.signal($0) }
            ) { [weak self] in self?.fail() }
            attachVideoReceiver(receiver)
            if gatewayRealtimeControl {
                let control = GatewayRealtimeControl(router: gateway.router, route: gateway.route, resource: id) {
                    [weak receiver] bytes in
                    guard let receiver else { throw GatewayError.closed }
                    guard await receiver.sendGatewayControl(bytes) else { throw ProductError.notConnected }
                }
                receiver.realtimeGatewayControl = control
                self.gateway = gateway.withRealtimeControl(control)
            }
            geometry = try await receiver.start(
                token: token,
                options: .init(
                    maxSize: options.maxSize,
                    fps: options.maxFPS, bitrate: options.gatewayStartBitRateMbps * 1_000_000,
                    codec: options.videoCodec.rawValue,
                    localBitrateMbps: options.gatewayLocalBitRateMbps ?? options.videoBitRateMbps,
                    internetBitrateMbps: options.gatewayLocalBitRateMbps == nil
                        ? min(8, options.videoBitRateMbps) : options.videoBitRateMbps),
                localOnly: localOnly, phoneVersion: phoneVersion)
            guard !stopped, !Task.isCancelled else { throw CancellationError() }
        }
        let handoff = try RendererLocalHandoff(
            lanes: audioOnly ? [.audio] : (viewOnlyProjection ? [.video] : [.video, .control]),
            accepted: { [weak self] connection, lane in self?.acceptGateway(connection, lane: lane) },
            failed: { [weak self] in self?.fail(gatewayError: GatewayError.closed, stage: .rendererHandoff) })
        localHandoff = handoff
        let port = try await handoff.start()
        if let raw = gatewayRawVideo {
            gatewayTasks.append(
                Task.detached { [weak self] in
                    var stage = ScreenGatewayDiagnosticStage.inbox
                    do {
                        stage = .rendererAttach
                        guard let self else { return }
                        let connection = try await self.gatewayConnection(lane: 0)
                        while !Task.isCancelled {
                            stage = .inbox
                            let packet = try await raw.next()
                            try Task.checkCancellation()
                            stage = .rendererWrite
                            try await Self.write(packet.bytes, to: connection)
                        }
                    } catch {
                        if stage == .inbox, error as? GatewayError == .closed, inbox.hasEnded(0) {
                            stage = .videoEnd
                        }
                        await self?.fail(gatewayError: error, stage: stage)
                    }
                })
        }
        gatewayTasks.append(
            Task { [weak self] in
                var stage = ScreenGatewayDiagnosticStage.inbox
                do {
                    while !Task.isCancelled {
                        stage = .inbox
                        let media = try await inbox.next()
                        guard let self, !stopped else { return }
                        stage = .mediaValidation
                        if gatewayRealtimeToken != nil && media.lane != 2 { throw V2Error.invalid }
                        if media.lane == 0 && !media.end { gatewayVideoBytes += Int64(media.bytes.count) }
                        if media.lane == 0 && !media.end {
                            gatewayObservation.receive(media.bytes)
                            gatewayQuality?.codec = gatewayObservation.codec
                            gatewayQuality?.width = gatewayObservation.width
                            gatewayQuality?.height = gatewayObservation.height
                            onQualityChange?()
                        }
                        if media.end {
                            stage = media.lane == 0 ? .videoEnd : media.lane == 1 ? .audioEnd : .controlEnd
                            throw GatewayError.closed
                        }
                        stage = .rendererAttach
                        let connection = try await gatewayConnection(lane: media.lane)
                        stage = .rendererWrite
                        try await Self.write(media.bytes, to: connection)
                    }
                } catch { self?.fail(gatewayError: error, stage: stage) }
            })
        failureGate.markLaunchReturned()
        var launch = Launch(
            authority: handoff,
            gatewayProfile: audioOnly ? "audio" : (viewOnlyProjection ? "screenViewOnly" : "screen"), scid: scid,
            port: port, googlePhysicalWidth: geometry?.physicalWidth ?? 0,
            googlePhysicalHeight: geometry?.physicalHeight ?? 0,
            inputTraceSupported: gateway?.capabilities.contains(InputCoordinateTrace.capability) == true)
        launch.negotiateVideoSuspension(capabilities: gateway?.capabilities ?? [], audioOnly: audioOnly)
        if launch.videoSuspensionSupported {
            launch.videoVisibility = { [weak self] in self?.setVideoPaused($0) }
        }
        return launch
    }

    func setVideoPaused(_ paused: Bool) {
        guard !stopped, let gateway, let resource = gatewayResource else { return }
        let changed = videoPaused != paused
        guard changed || (!visibilityInFlight && videoPauseConfirmed != paused) else { return }
        videoPaused = paused
        if changed {
            googleReceiver?.setVideoPaused(paused)
            onCaptureStateChange?(.visibility)
        }
        visibilityRevision &+= 1
        let revision = visibilityRevision
        visibilityInFlight = true
        videoPauseConfirmed = nil
        let previous = visibilityTail
        visibilityTail = Task { [weak self] in
            await previous?.value
            guard let self, !stopped, !Task.isCancelled, gatewayResource == resource else { return }
            do {
                let receipt = try await gateway.sendControl(Data([125, paused ? 1 : 0]), resourceID: resource)
                let id = UUID()
                visibilityAcknowledgements[id] = Task { [weak self] in
                    defer { self?.visibilityAcknowledgements.removeValue(forKey: id) }
                    do {
                        _ = try await receipt.acknowledged()
                        guard let self, !stopped, gatewayResource == resource, visibilityRevision == revision else {
                            return
                        }
                        videoPauseConfirmed = paused
                        visibilityInFlight = false
                    } catch {
                        guard let self, !stopped, !Task.isCancelled, gatewayResource == resource else { return }
                        if visibilityRevision == revision { visibilityInFlight = false }
                        ProductDiagnostics.shared.recordScreenGatewayFailure(error, stage: .controlAcknowledgement)
                    }
                }
            } catch {
                if visibilityRevision == revision { visibilityInFlight = false }
                ProductDiagnostics.shared.recordScreenGatewayFailure(error, stage: .controlSend)
            }
        }
    }

    var preparationDiagnostics: ProductDiagnostics = .shared

    func prepareGateway(
        options: ScrcpyOptions, audioOnly: Bool = false,
        captureMode: AudioCaptureMode = .compatible
    ) async throws -> GatewayInbox {
        guard let gateway, !stopped else { throw GatewayError.closed }
        guard gatewayResource == nil else { throw V2Error.busy }
        let options = gatewayOptions(options, audioOnly: audioOnly)
        gatewayAudioOnly = audioOnly
        viewOnlyProjection = !audioOnly && options.viewOnlyProjection
        if viewOnlyProjection {
            guard gateway.supportsRealtimeSignaling,
                gateway.capabilities.contains("compositedCaptureV1"),
                gateway.capabilities.contains(RealtimeScreenSignal.capability)
            else { throw V2Error.capabilityRequired }
        }
        let realtime =
            !audioOnly && gateway.supportsRealtimeSignaling && (client != nil || viewOnlyProjection)
            && gateway.capabilities.contains(RealtimeScreenSignal.capability)
        let startBitrate = (realtime ? options.gatewayStartBitRateMbps : options.gatewayBitRateCeilingMbps) * 1_000_000
        if !audioOnly {
            gatewayQuality = MirrorStreamQuality(
                requestedSize: options.maxSize, requestedFPS: options.maxFPS,
                requestedBitrate: options.videoBitRateMbps * 1_000_000,
                requestedCodec: options.videoCodec == .h265 ? .h265 : .h264,
                admittedBitrate: startBitrate)
        }
        var parameters: [String: V2JSONValue] =
            audioOnly
            ? [
                "captureMode": .string(captureMode == .systemOutput ? "systemOutput" : "device"),
                "sampleRate": .integer(48000), "channels": .integer(2),
            ]
            : [
                "maxSize": .integer(Int64(options.maxSize)), "maxFps": .integer(Int64(options.maxFPS)),
                "bitRate": .integer(Int64(startBitrate)),
                "codec": .string(options.videoCodec.rawValue), "audio": .bool(false), "guard": .bool(false),
            ]
        if realtime {
            let token = V2Bytes.hex(try V2KeySchedule.freshNonce())
            gatewayRealtimeToken = token
            parameters["media"] = .string(GoogleScreenMediaSignal.formatName)
            parameters["captureToken"] = .string(token)
            if viewOnlyProjection {
                parameters["captureBackend"] = .string("projection")
            } else if gateway.capabilities.contains(GatewayRealtimeControl.capability) {
                gatewayRealtimeControl = true
                parameters["control"] = .string(GatewayRealtimeControl.format)
            }
        }
        if !audioOnly, gatewayRealtimeToken == nil, gateway.capabilities.contains("screenAdaptationV1") {
            parameters["bitRate"] = .integer(20_000_000)
        }
        if !audioOnly, gatewayRealtimeToken == nil, let readDisplay = initialDisplayState {
            initialDisplayState = nil
            let version = rawDisplayVersion
            let observed: GatewayUtilityResult.DisplayState?
            do { observed = try await readDisplay() } catch {
                switch error {
                case is CancellationError, ProductError.changedDevice: throw error
                default: observed = nil
                }
            }
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            if rawDisplayVersion == version {
                switch observed {
                case .on: rawDisplayAwake = true
                case .off, .doze, .dozeSuspend: rawDisplayAwake = false
                default: rawDisplayAwake = nil
                }
            }
        }
        if !audioOnly, gatewayRealtimeToken == nil {
            if gateway.capabilities.contains(RawVideoBuffer.resumeCapability) {
                parameters["media"] = .string(RawVideoBuffer.resumeFormat)
            }
            rawBitrate = min(20, options.videoBitRateMbps) * 1_000_000
            gatewayRawVideo = RawVideoBuffer(requestReset: { [weak self] in
                Task { @MainActor in await self?.requestRawReset() }
            })
        }
        let result: V2GatewayResult
        var repaired = false
        while true {
            try Task.checkCancellation()
            guard !stopped else { throw CancellationError() }
            do {
                result = try await gateway.request(
                    audioOnly ? .audioStart : .screenStart, parameters: parameters,
                    timeout: .seconds(audioOnly ? 10 : try recoveryTimeout(10)), rawVideo: gatewayRawVideo)
                break
            } catch {
                if !audioOnly, !stopped, !Task.isCancelled, !(error is CancellationError) {
                    preparationDiagnostics.recordScreenPreparationFailure(error, stage: .gatewayAdmission)
                }
                guard !audioOnly, !stopped, !Task.isCancelled, !repaired,
                    ApprovedUSBScreenBootstrap.isRequired(error), let restoreHelper
                else { throw error }
                do { guard try await restoreHelper() else { throw error } } catch let failure
                    where ScreenOperationFailure.classify(failure).offersConnectionRepair
                { throw error }
                repaired = true
                try await Task.sleep(for: .milliseconds(500))
            }
        }
        guard let id = result.resourceID else { throw V2Error.invalid }
        gatewayResource = id
        admittedAt = ProcessInfo.processInfo.systemUptime
        let path = await gateway.physicalPath()
        guard !stopped, !Task.isCancelled else {
            await stopGatewayResource()?.value
            throw CancellationError()
        }
        let inbox = try gateway.inbox(id)
        if gatewayRawVideo != nil { gatewayRawVideo = inbox.rawVideo }
        if rawResetWanted {
            rawResetWanted = false
            Task { [weak self] in await self?.requestRawReset() }
        }
        if !audioOnly, gatewayRealtimeToken == nil,
            gateway.capabilities.contains("screenAdaptationV1")
        {
            startGatewayQualitySampling(connection: gateway, resource: id, options: options, path: path)
        }
        if gatewayRawVideo != nil { startRawReceiveSampling(inbox: inbox, resource: id) }
        return inbox
    }

    private func publishDiagnosticSample() {
        guard diagnosticStarted, !gatewayAudioOnly else { return }

        gatewayControlProgress.queued = gatewayControlIngress?.queuedFrames ?? 0
        ProductDiagnostics.shared.recordScreenProgress(
            ScreenProgressSample(
                localSession: diagnosticSession, ordinal: diagnosticOrdinal,
                role: diagnosticRole, profile: gatewayRealtimeToken == nil ? 1 : 2, path: diagnosticPath,
                at: Int64(ProcessInfo.processInfo.systemUptime * 1000), closed: stopped,
                control: gatewayControlProgress,
                raw: gatewayRawVideo?.pressure, receivedFPS: diagnosticFPS))
    }
    private func startDiagnosticSampling() {
        guard !diagnosticStarted else { return }
        diagnosticStarted = true
        publishDiagnosticSample()
        gatewayTasks.append(
            Task { [weak self] in
                var rate = ReceivedFrameRate()
                while !Task.isCancelled {
                    guard let self, !stopped else { return }
                    let path = await gateway?.physicalPath()
                    guard !stopped, !Task.isCancelled else { return }
                    diagnosticPath = path
                    if path != nil { setVideoPaused(videoPaused) }
                    if let raw = gatewayRawVideo {
                        diagnosticFPS = rate.sample(
                            frames: Double(raw.pressure.completeFrames), at: ProcessInfo.processInfo.systemUptime)
                    }
                    publishDiagnosticSample()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            })
    }

    private func startRawReceiveSampling(inbox: GatewayInbox, resource: String) {
        let started = ProcessInfo.processInfo.systemUptime
        let firstFrames = Double(gatewayRawVideo?.receivedVideoFrames ?? inbox.receivedVideoFrames)
        gatewayTasks.append(
            Task { [weak self] in
                var rate = ReceivedFrameRate()
                _ = rate.sample(frames: firstFrames, at: started)
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, !stopped, gatewayResource == resource, !Task.isCancelled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    gatewayQuality?.receivedFPS = rate.sample(
                        frames: Double(gatewayRawVideo?.receivedVideoFrames ?? inbox.receivedVideoFrames), at: now)
                    gatewayQuality?.receivedFPSObservedAt = now
                    if let stats = gatewayRawVideo?.pressure {
                        gatewayQuality?.codec =
                            stats.codecID == 0x6832_3634 ? .h264 : stats.codecID == 0x6832_3635 ? .h265 : nil
                        gatewayQuality?.width = stats.width
                        gatewayQuality?.height = stats.height
                    }
                    onQualityChange?()
                }
            })
    }

    func requestCarrierKeyframe() {
        rawResetWanted = true
        Task { [weak self] in await self?.requestRawReset() }
    }
    private func requestRawReset() async {
        guard !stopped else { return }
        guard !rawResetPending else {
            rawResetWanted = true
            return
        }
        guard let resource = gatewayResource, let gateway else {
            rawResetWanted = true
            return
        }
        rawResetPending = true
        rawResetWanted = false
        defer {
            rawResetPending = false
            if rawResetWanted && !stopped { Task { [weak self] in await self?.requestRawReset() } }
        }
        guard gateway.capabilities.contains("screenResolutionV1"), rawBitrate > 0 else { return }
        if let adaptation = gatewayAdaptation {
            updateGatewayVideoPath(await gateway.physicalPath())
            rawBitrate = adaptation.bitrate
        }
        do {
            _ = try await gateway.request(
                .screenQuality, resourceID: resource,
                parameters: ["bitRate": .integer(Int64(rawBitrate)), "requestKeyFrame": .bool(true)])
            gatewayAdaptation?.keyframeRecovery()
        } catch {
            if error as? GatewayError == .rejected(.not_found) {
                fail(gatewayError: error, stage: .controlAcknowledgement)
            }
        }
    }
    private func startGatewayQualitySampling(
        connection: GatewayConnection, resource: String, options: ScrcpyOptions, path: GatewayPhysicalPath?
    ) {
        let budget = IndependentVideoBudget.initial(path: path)
        let adaptation = GatewayVideoAdaptation(
            connection: connection, resource: resource,
            ceiling: 20_000_000,
            minimumBitrate: budget.minimumAdaptiveBitrate, maxSize: options.maxSize,
            bitrateOnly: budget.adaptationBitrateOnly,
            pressure: { [weak self] in self?.gatewayRawVideo?.pressure },
            receivedBytes: { [weak self] in self?.gatewayRawVideo?.pressure.receivedBytes ?? 0 },
            now: gatewayQualityNow,
            followsPhysicalPath: true, initialPath: path,
            localCeiling: (options.gatewayLocalBitRateMbps ?? options.videoBitRateMbps) * 1_000_000,
            internetCeiling: (options.gatewayLocalBitRateMbps == nil
                ? min(8, options.videoBitRateMbps) : options.videoBitRateMbps) * 1_000_000)
        gatewayAdaptation = adaptation
        gatewayVideoPath = path
        publishGatewayCap()
        removeGatewayPathObserver = connection.observePhysicalPath? { [weak self] path in
            Task { @MainActor [weak self] in
                guard let self, !stopped, updateGatewayVideoPath(path), let cap = liveBitrateCap,
                    let adaptation = gatewayAdaptation
                else { return }
                _ = await applyGatewayBitrateCap(adaptation, megabits: cap.megabits, carrier: cap.carrier)
            }
        }
        gatewayVideoInterval = ProcessInfo.processInfo.systemUptime
        gatewayVideoBytes = 0
        gatewayTasks.append(
            Task { [weak self] in
                var delay = Duration.zero
                var retryDelay = Duration.seconds(1)
                var waitingForCarrier = false
                while !Task.isCancelled {
                    do {
                        guard let self else { return }
                        try await gatewayQualityDelay(delay)
                        guard !stopped, !Task.isCancelled, gatewayResource == resource,
                            (try? connection.inbox(resource)) != nil
                        else { return }
                        let currentPath = await connection.physicalPath()
                        updateGatewayVideoPath(currentPath)
                        guard currentPath != nil else {
                            waitingForCarrier = true
                            delay = .milliseconds(100)
                            continue
                        }
                        if waitingForCarrier {
                            waitingForCarrier = false
                            if !adaptation.handoffPending { await requestRawReset() }
                        }
                        guard !stopped, !Task.isCancelled, gatewayResource == resource else { return }
                        guard try await adaptation.sample() else {
                            delay = adaptation.samplingInterval
                            continue
                        }
                        guard !stopped, !Task.isCancelled, gatewayResource == resource else { return }
                        if let stats = gatewayRawVideo?.pressure {
                            gatewayVideoBytes = Int64(clamping: stats.receivedBytes &- rawSampleBytes)
                            rawSampleBytes = stats.receivedBytes
                            gatewayQuality?.codec =
                                stats.codecID == 0x6832_3634 ? .h264 : stats.codecID == 0x6832_3635 ? .h265 : nil
                            gatewayQuality?.width = stats.width
                            gatewayQuality?.height = stats.height
                        }
                        delay = adaptation.samplingInterval
                        retryDelay = .seconds(1)
                        gatewayQuality?.adaptationFailure = nil
                        rawBitrate = adaptation.bitrate
                        if let cap = liveBitrateCap { gatewayQuality?.useLiveCap(cap) }
                        gatewayQuality?.targetBitrate = Double(adaptation.bitrate)
                        gatewayQuality?.gatewayRoundTripMilliseconds = adaptation.roundTripMilliseconds
                        gatewayQuality?.laneBackpressureMilliseconds = adaptation.backpressureMilliseconds
                        let now = ProcessInfo.processInfo.systemUptime
                        let elapsed = now - gatewayVideoInterval
                        if elapsed > 0 {
                            gatewayQuality?.receivedVideoBitsPerSecond = Double(gatewayVideoBytes) * 8 / elapsed
                        }
                        gatewayVideoInterval = now
                        gatewayVideoBytes = 0
                        onQualityChange?()
                    } catch {
                        guard let self, !stopped, !Task.isCancelled, gatewayResource == resource else { return }
                        gatewayQuality?.adaptationFailure = error as? GatewayError ?? .closed
                        onQualityChange?()
                        switch error {
                        case GatewayError.rejected(.not_found):
                            fail(gatewayError: error, stage: .controlAcknowledgement)
                            return
                        case GatewayError.timedOut, GatewayError.rejected(.busy),
                            GatewayError.rejected(.unavailable), V2Error.busy, ProductError.notConnected:
                            guard (try? connection.inbox(resource)) != nil else { return }
                            delay = retryDelay
                            retryDelay = min(retryDelay * 2, .seconds(8))
                        default: return
                        }
                    }
                }
            })
    }

    func control(_ bytes: Data) async throws {
        guard let gateway, let id = gatewayResource, !stopped else { throw GatewayError.closed }
        _ = try await gateway.request(
            .screenControl, resourceID: id, parameters: ["data": .string(bytes.base64EncodedString())])
    }
    func wakeGatewayDisplay() async throws {
        for action: UInt8 in [0, 1] {
            try await control(Data([0, action, 0, 0, 0, 224]) + Data(repeating: 0, count: 8))
        }
        if googleReceiver == nil { phoneWakeRequested() }
    }
    func startGatewayApplication(_ package: String) async throws {
        guard AndroidPackageName.isValid(package), package.utf8.count <= 255 else { throw V2Error.invalid }
        try await control(Data([16, UInt8(package.utf8.count)]) + Data(package.utf8))
    }
    private func acceptGateway(_ connection: NWConnection, lane: RendererLocalHandoff.Lane) {
        guard !stopped else {
            connection.cancel()
            return
        }
        if let googleReceiver, lane == .video {
            googleReceiver.attachVideo(connection, alreadyStarted: true)
            return
        }
        let index = lane == .video ? 0 : (lane == .audio ? 1 : 2)
        gatewayConnections[index] = connection
        gatewayWaiting.removeValue(forKey: index)?.resume(returning: connection)
        guard lane == .control else { return }
        let ingress = GatewayControlIngress()
        gatewayControlIngress = ingress
        publishGatewayControlProgress()
        gatewayTasks.append(
            Task { [weak self] in
                var parser = GatewayControlFrames()
                do {
                    while !Task.isCancelled {
                        let bytes = try await Self.readControl(connection)
                        if bytes.isEmpty {
                            try parser.finish()
                            throw GatewayError.closed
                        }
                        let frames = try parser.append(bytes)
                        try await ingress.offerWhenReady(frames)
                        if let self {
                            self.gatewayControlProgress.received &+= UInt64(frames.count)
                            self.publishGatewayControlProgress()
                        }
                    }
                } catch {
                    ingress.close()
                    self?.fail(controlError: error, gatewayError: error, stage: .controlRead)
                }
            })
        gatewayTasks.append(
            Task { [weak self] in
                do {
                    try await withThrowingTaskGroup(of: Void.self) { acknowledgements in
                        var outstanding = 0
                        defer { acknowledgements.cancelAll() }
                        while !Task.isCancelled {
                            if outstanding >= 64 {
                                _ = try await acknowledgements.next()
                                outstanding -= 1
                            }
                            let frame = try await ingress.next()
                            try Task.checkCancellation()
                            guard let self, !self.stopped, let gateway = self.gateway, let id = self.gatewayResource
                            else {
                                ingress.close()
                                return
                            }
                            try await self.flushGatewayControlRecovery(gateway, resource: id)
                            if frame.isEmpty { continue }
                            if frame.count > 2048 {
                                while outstanding > 0 {
                                    _ = try await acknowledgements.next()
                                    outstanding -= 1
                                }
                                try await self.flushGatewayControlRecovery(gateway, resource: id)
                                var sendingKeys = false
                                do {
                                    let clipboard = try GatewayLargeClipboard(frame)
                                    if clipboard.paste && (self.phoneVersion ?? 0) >= 293 {
                                        let receipt = try await gateway.sendControl(frame, resourceID: id)
                                        _ = try await receipt.acknowledged()
                                        self.controlFailure = nil
                                        continue
                                    }
                                    guard let writeLargeClipboard = self.writeLargeClipboard else {
                                        throw GatewayError.unsupportedProfile
                                    }
                                    try await writeLargeClipboard(clipboard)
                                    guard !self.stopped, self.gatewayResource == id else { throw CancellationError() }
                                    if clipboard.paste {
                                        sendingKeys = true
                                        for key in GatewayLargeClipboard.pasteKeys {
                                            do {
                                                let receipt = try await gateway.sendControl(key, resourceID: id)
                                                self.gatewayControlRecovery.sent(key)
                                                _ = try await receipt.acknowledged()
                                            } catch {
                                                self.gatewayControlRecovery.uncertain(key)
                                                ingress.wakeForRecovery()
                                                throw error
                                            }
                                        }
                                    }
                                    self.controlFailure = nil
                                } catch {
                                    if self.stopped || error is CancellationError {
                                        ingress.close()
                                        return
                                    }
                                    if sendingKeys,
                                        error as? GatewayError == .closed
                                            || error as? GatewayError == .rejected(.not_found)
                                    {
                                        throw error
                                    }
                                    self.controlFailure = error
                                    self.onControlFailure?(error)
                                    ProductDiagnostics.shared.recordScreenGatewayFailure(error, stage: .controlSend)
                                }
                                continue
                            }
                            let started = ProcessInfo.processInfo.systemUptime
                            self.gatewayControlProgress.submitted &+= 1
                            self.gatewayControlProgress.inFlight += 1
                            self.publishGatewayControlProgress()
                            let acknowledgement: GatewayControlAcknowledgement
                            self.gatewayControlSending = frame
                            defer { self.gatewayControlSending = nil }
                            do { acknowledgement = try await gateway.sendControl(frame, resourceID: id) } catch {
                                guard Self.recoverableControlFailure(error), gateway.ownsLiveResource(id) else {
                                    throw error
                                }
                                self.gatewayControlRecovery.uncertain(frame)
                                self.gatewayControlIngress?.wakeForRecovery()
                                self.gatewayControlProgress.inFlight = max(0, self.gatewayControlProgress.inFlight - 1)
                                ProductDiagnostics.shared.recordScreenGatewayFailure(error, stage: .controlSend)
                                continue
                            }
                            self.gatewayControlRecovery.sent(frame)
                            self.gatewayControlProgress.sent &+= 1
                            self.gatewayControlProgress.lastWriteMilliseconds =
                                (ProcessInfo.processInfo.systemUptime - started) * 1_000
                            self.publishGatewayControlProgress()
                            outstanding += 1
                            acknowledgements.addTask { [weak self] in
                                do {
                                    _ = try await acknowledgement.acknowledged()
                                    await self?.acknowledgedGatewayControl(started: started)
                                } catch {
                                    await self?.rejectedGatewayControl(error, frame: frame)
                                }
                            }
                        }
                    }
                } catch {
                    ingress.close()
                    self?.fail(controlError: error, gatewayError: error, stage: .controlSend)
                }
            })
    }
    private static func recoverableControlFailure(_ error: Error) -> Bool {
        switch error {
        case ProductError.notConnected, GatewayError.timedOut, GatewayError.rejected(.busy),
            GatewayError.rejected(.unavailable), GatewayError.rejected(.expired), V2Error.busy:
            return true
        default: return false
        }
    }
    private func flushGatewayControlRecovery(_ gateway: GatewayConnection, resource: String) async throws {
        while let release = gatewayControlRecovery.releases.first {
            try Task.checkCancellation()
            guard !stopped, gatewayResource == resource, gateway.ownsLiveResource(resource) else {
                throw GatewayError.closed
            }
            do {
                let receipt = try await gateway.sendControl(release, resourceID: resource)
                _ = try await receipt.acknowledged()
                gatewayControlRecovery.released(release)
            } catch {
                if error as? GatewayError == .rejected(.expired) {
                    gatewayControlRecovery.released(release)
                    continue
                }
                guard Self.recoverableControlFailure(error), gateway.ownsLiveResource(resource) else { throw error }
                try await gatewayQualityDelay(.milliseconds(500))
            }
        }
    }
    private func rejectedGatewayControl(_ error: Error, frame: Data) {
        gatewayControlProgress.inFlight = max(0, gatewayControlProgress.inFlight - 1)
        publishGatewayControlProgress()
        if Self.recoverableControlFailure(error) {
            gatewayControlRecovery.rejected(frame)
            gatewayControlIngress?.wakeForRecovery()
            ProductDiagnostics.shared.recordScreenGatewayFailure(error, stage: .controlAcknowledgement)
        }
        if error as? GatewayError == .closed || error as? GatewayError == .rejected(.not_found) {
            fail(controlError: error, gatewayError: error, stage: .controlAcknowledgement)
        }
    }
    private func publishGatewayControlProgress() {
        gatewayControlProgress.queued = gatewayControlIngress?.queuedFrames ?? 0
        googleReceiver?.observeGatewayControl(gatewayControlProgress)
    }
    private func acknowledgedGatewayControl(started: TimeInterval) {
        lastAcknowledgedControlAt = ProcessInfo.processInfo.systemUptime
        guard !stopped else { return }
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started) * 1_000
        gatewayControlProgress.acknowledged &+= 1
        gatewayControlProgress.inFlight = max(0, gatewayControlProgress.inFlight - 1)
        gatewayControlProgress.lastAcknowledgementMilliseconds = elapsed
        gatewayControlProgress.maximumAcknowledgementMilliseconds = max(
            gatewayControlProgress.maximumAcknowledgementMilliseconds, elapsed)
        gatewayControlProgress.totalAcknowledgementMilliseconds += elapsed
        publishGatewayControlProgress()
    }
    private func gatewayConnection(lane: Int) async throws -> NWConnection {
        if let connection = gatewayConnections[lane] { return connection }
        guard !stopped, gatewayWaiting[lane] == nil else { throw GatewayError.closed }
        return try await withCheckedThrowingContinuation { gatewayWaiting[lane] = $0 }
    }
    private static func readControl(_ connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 2048) { bytes, _, _, error in
                if let error { done.resume(throwing: error) } else { done.resume(returning: bytes ?? Data()) }
            }
        }
    }
    nonisolated private static func write(_ data: Data, to connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(
                content: data,
                completion: .contentProcessed { error in
                    if let error { done.resume(throwing: error) } else { done.resume() }
                })
        }
    }

    func start(
        adbURL: URL, serial: String, runner: any CommandRunning,
        googleOptions: GoogleScreenReceiver.Options? = nil
    ) async throws -> Launch {
        guard let client, client.secureContext.channel.negotiatedCapabilities.contains("helperGatewayV2") else {
            throw ConnectionEngineError.phoneUpdateRequired
        }
        token = V2Bytes.hex(try V2KeySchedule.freshNonce())
        let phoneHandoff = try ScreenStreamContract.privateHandoff(token: token)
        await ProductDiagnostics.shared.record("screen.streamProcessRequested")
        let result = try await runner.run(
            executableURL: adbURL,
            arguments: ["-s", serial, "shell", "pm", "path", RelayIdentity.current.companionPackage])
        guard
            let path = result.standardOutput.split(whereSeparator: \.isNewline)
                .first(where: { $0.hasPrefix("package:") && $0.hasSuffix("/base.apk") })
        else {
            throw RelayADBTunnelError.remoteRejected(L10n.render("직접 화면 스트림을 준비하지 못했어요."))
        }
        let mediaFormat = googleOptions == nil ? nil : GoogleScreenMediaSignal.formatName
        let command = try ScreenStreamContract.command(
            apkPath: String(path.dropFirst(8)), scid: scid, token: token,
            mediaFormat: mediaFormat)
        try await ADBServerStartupGate.prepare(executableURL: adbURL)
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = adbURL
        process.arguments = ["-s", serial, "shell", "-T", command]
        process.environment = RelayIdentity.current.adbEnvironment(ProcessInfo.processInfo.environment)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        self.process = process
        self.input = input.fileHandleForWriting
        self.output = output.fileHandleForReading
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let bytes = (try? ScreenGuardPipe.readChunk(from: file)) ?? Data()
            Task { @MainActor in self?.received(bytes) }
        }
        process.terminationHandler = { [weak self] _ in Task { @MainActor in self?.fail() } }
        remotePort = try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            timer = Task { [weak self] in
                do { try await Task.sleep(for: MirrorTiming.streamSetup) } catch { return }
                self?.fail()
            }
            Task { [weak self] in
                do {
                    try await BackgroundWork.run { try process.run() }
                    guard let self, !self.stopped else {
                        if process.isRunning {
                            process.terminate()
                            Darwin.kill(process.processIdentifier, SIGKILL)
                        }
                        return
                    }
                    input.fileHandleForReading.closeFile()
                    output.fileHandleForWriting.closeFile()
                    let writer = input.fileHandleForWriting
                    self.queue.async { [weak self] in
                        do { try writer.write(contentsOf: phoneHandoff) } catch { Task { @MainActor in self?.fail() } }
                    }
                } catch { self?.fail() }
            }
        }
        guard !stopped else { throw CancellationError() }
        await ProductDiagnostics.shared.record("screen.rawServerReady")
        var googleGeometry: GoogleScreenReceiver.Geometry?
        if let googleOptions {
            let receiver = GoogleScreenReceiver(
                client: client,
                supportsLiveBitrate: client.secureContext.channel.negotiatedCapabilities.contains(
                    GoogleScreenMediaSignal.bitrateCapability),
                onStatus: onVideoStatus
            ) { [weak self] in self?.fail() }
            attachVideoReceiver(receiver)
            googleGeometry = try await receiver.start(token: token, options: googleOptions, phoneVersion: phoneVersion)
            guard !stopped else { throw CancellationError() }
        }
        let handoff = try RendererLocalHandoff(
            accepted: { [weak self] connection, lane in
                self?.accept(connection, lane: lane)
            }, failed: { [weak self] in self?.fail() })
        localHandoff = handoff
        let port = try await handoff.start()
        guard !stopped else { throw CancellationError() }
        failureGate.markLaunchReturned()
        return Launch(
            authority: handoff, scid: scid, port: port,
            googlePhysicalWidth: googleGeometry?.physicalWidth ?? 0,
            googlePhysicalHeight: googleGeometry?.physicalHeight ?? 0)
    }

    func handle(_ envelope: RelayEnvelope) async {
        guard !stopped else { return }
        if envelope.kind == .screenSignal {
            await googleReceiver?.handle(envelope)
            return
        }
        if envelope.kind == .tunnelStatus,
            let status = try? envelope.decodedPayload(as: RelayTunnelStatusPayload.self),
            bridges.contains(where: { $0.id == status.tunnelID })
        {
            switch status.state {
            case .ready: await ProductDiagnostics.shared.record("screen.rawLaneReady")
            case .failed:
                let reason =
                    ["raw_connect": "Connect", "raw_authenticate": "Authenticate", "raw_stream": "Stream"][
                        status.message ?? ""] ?? "Rejected"
                await ProductDiagnostics.shared.record("screen.rawLaneFailed" + reason)
            case .closed: await ProductDiagnostics.shared.record("screen.rawLaneClosed")
            }
        }
        for bridge in bridges { await bridge.handle(envelope) }
    }

    @discardableResult
    private func stopGatewayResource() -> Task<Void, Never>? {
        guard let gateway, let id = gatewayResource else { return nil }
        let releases = inputReleases
        gatewayResource = nil
        try? gateway.retireConsumer(id)
        let observePath = gatewayRealtimeControl ? nil : gateway.observePhysicalPath
        let release =
            releases.isEmpty
            ? nil
            : Task {
                _ = try? await withOperationDeadline(timeout: Self.inputReleaseLimit) {
                    if let observePath, await gateway.physicalPath() == nil {
                        guard await gateway.logicalSessionAlive?() != false else { return }
                        let (paths, events) = AsyncStream<GatewayPhysicalPath?>.makeStream(
                            bufferingPolicy: .bufferingNewest(1))
                        let remove = observePath { events.yield($0) }
                        defer { remove() }
                        guard await paths.contains(where: { $0 != nil }) else { return }
                    }
                    var receipts: [GatewayControlAcknowledgement] = []
                    for frame in releases {
                        if let receipt = try? await gateway.sendControl(frame, resourceID: id) {
                            receipts.append(receipt)
                        }
                    }
                    for receipt in receipts { _ = try? await receipt.acknowledged() }
                }
            }
        inputRelease = release
        let operation: V2HelperOperation = gatewayAudioOnly ? .audioStop : .screenStop
        return Task {
            await release?.value
            do { _ = try await gateway.request(operation, resourceID: id) } catch {
                ProductDiagnostics.shared.recordFailure(error)
            }
        }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        removeGatewayPathObserver?()
        removeGatewayPathObserver = nil
        gatewayVideoPath = nil
        gatewayQuality?.liveBitrateCap = nil
        gatewayControlProgress.closed = true
        publishDiagnosticSample()
        stopGatewayResource()
        initialDisplayState = nil
        rawDisplayAwake = nil
        timer?.cancel()
        timer = nil
        ready?.resume(throwing: CancellationError())
        ready = nil
        listenerReady?.resume(throwing: CancellationError())
        listenerReady = nil
        localHandoff?.stop()
        localHandoff = nil
        gatewayControlIngress?.close()
        gatewayControlIngress = nil
        gatewayControlProgress.closed = true
        publishGatewayControlProgress()
        gatewayTasks.forEach { $0.cancel() }
        gatewayTasks.removeAll()
        visibilityTail?.cancel()
        visibilityTail = nil
        visibilityAcknowledgements.values.forEach { $0.cancel() }
        visibilityAcknowledgements.removeAll()
        gatewayConnections.values.forEach { $0.cancel() }
        gatewayConnections.removeAll()
        gatewayWaiting.values.forEach { $0.resume(throwing: GatewayError.closed) }
        gatewayWaiting.removeAll()
        acceptTail?.cancel()
        acceptTail = nil
        let receiver = googleReceiver
        googleReceiver = nil
        onQualityChange?()
        output?.readabilityHandler = nil
        try? input?.close()
        input = nil
        try? output?.close()
        output = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        let closing = bridges
        let release = inputRelease
        bridges = []
        Task {
            await release?.value
            for bridge in closing { await bridge.stop() }
            receiver?.stop()
        }
    }

    private func fail(
        controlError: Error? = nil, gatewayError: Error? = nil,
        stage: ScreenGatewayDiagnosticStage? = nil, reason: GoogleScreenFailureReason? = nil
    ) {
        guard !stopped else { return }
        if let gatewayError, let stage, !(gatewayError is CancellationError), !Task.isCancelled {
            preparationDiagnostics.recordScreenGatewayFailure(gatewayError, stage: stage)
        }
        if let controlError {
            ProductDiagnostics.shared.recordFailure(controlError, connectionStage: .gatewayControl)
        }
        let notify = failureGate.consumeFailureNotification()
        failureReason = reason ?? googleReceiver?.failureReason ?? .transport
        onCaptureStateChange?(.capture)
        stop()
        if notify { (onTransportFailure ?? onFailure)() }
    }

    private func received(_ bytes: Data) {
        guard !stopped else { return }
        if bytes.isEmpty {
            fail()
            return
        }
        replyBuffer.append(bytes)
        guard replyBuffer.count < 4096 else {
            fail()
            return
        }
        while let end = replyBuffer.firstIndex(of: 10) {
            let line = Data(replyBuffer.prefix(upTo: end))
            replyBuffer.removeSubrange(...end)
            guard let reply = try? JSONDecoder().decode(Ready.self, from: line),
                (35556...35563).contains(reply.streamPort)
            else { continue }
            timer?.cancel()
            timer = nil
            ready?.resume(returning: reply.streamPort)
            ready = nil
        }
    }

    private func accept(_ connection: NWConnection, lane: RendererLocalHandoff.Lane) {
        guard !stopped, let client else {
            connection.cancel()
            return
        }
        if let googleReceiver, lane == .video {
            googleReceiver.attachVideo(connection, alreadyStarted: true)
            return
        }
        let lane = lane.rawValue
        let googleControl = googleReceiver != nil
        let bridge = RelayADBTunnel(
            remotePort: remotePort, client: client, streamToken: token,
            transportLane: googleControl ? 0 : (lane == 0 ? 3 : 0)
        ) { [weak self] _ in
            if googleControl || lane == 0 { await MainActor.run { self?.fail() } }
        }
        bridges.append(bridge)
        let previous = acceptTail
        acceptTail = Task { [weak self] in
            await previous?.value
            guard let self, !stopped, !Task.isCancelled else {
                connection.cancel()
                return
            }
            await bridge.accept(connection, alreadyStarted: true)
        }
    }

    func refreshCapture() { googleReceiver?.refresh() }

    private struct Ready: Decodable { let streamPort: UInt16 }
}
