import AndroidRelayCore
import Foundation

struct RawVideoSizePolicy {
    let steps: [Int]
    private(set) var size: Int
    private var level = 0, high = 0
    private var healthySince: TimeInterval?
    private var lastChange: TimeInterval = -.infinity
    private var previousCongestion: UInt64 = 0
    private var lastSample: TimeInterval?
    init(ceiling: Int, minimumSize: Int = 1024) {
        steps = [ceiling] + [1600, 1280, 1024, 768, 640].filter { $0 < ceiling && $0 >= minimumSize }
        size = ceiling
    }
    mutating func propose(
        _ pressure: RawVideoPressure?, phonePressure: Double, networkCongested: Bool? = nil, at now: TimeInterval
    ) -> Int {
        guard pressure != nil || networkCongested != nil else {
            high = 0
            healthySince = nil
            return size
        }
        if let lastSample, now - lastSample > 2 || now < lastSample {
            high = 0
            healthySince = nil
        }
        lastSample = now
        let congested =
            (pressure?.congestionEvents ?? previousCongestion) != previousCongestion
            || (pressure?.oldestMilliseconds ?? 0) >= 150 || phonePressure >= 100 || networkCongested == true
        previousCongestion = pressure?.congestionEvents ?? previousCongestion
        high = congested ? high + 1 : 0
        let healthy =
            !congested && (pressure?.oldestMilliseconds ?? 0) <= 30 && !(pressure?.waitingForKeyFrame ?? false)
            && phonePressure < 30
        if healthy { healthySince = healthySince ?? now } else { healthySince = nil }
        if high >= 2, now - lastChange >= 1 { return steps[min(level + 1, steps.count - 1)] }
        if let healthySince, now - healthySince >= 12 { return steps[max(0, level - 1)] }
        return size
    }
    mutating func acknowledge(_ value: Int, at now: TimeInterval) {
        guard let next = steps.firstIndex(of: value), next != level else { return }
        level = next
        size = value
        lastChange = now
        high = 0
        healthySince = nil
    }
}

@MainActor final class GatewayVideoAdaptation {
    private let connection: GatewayConnection
    private let resource: String
    private let now: () -> TimeInterval
    private(set) var ladder: [Int]
    private var bitrateOnly: Bool
    private var localCeiling: Int
    private var internetCeiling: Int
    private let minimumBitrate: Int
    private let followsPhysicalPath: Bool
    private var localPath: Bool?
    private var usbPath: Bool?
    private var pathEpoch = 0
    private var samplingEpochs = Set<Int>()
    private var resendTarget = false
    private(set) var handoffPending = false
    private let pressure: @MainActor () -> RawVideoPressure?
    private let receiverRecoveries: @MainActor () -> UInt64
    private let receivedBytes: @MainActor () -> UInt64
    private var receivedRate = GatewayReceivedVideoRate()
    private var receivedRateEligibleAt: TimeInterval = -.infinity
    private var sizePolicy: RawVideoSizePolicy?
    private let adaptResolution: Bool
    private(set) var level = 0
    private(set) var congestionReason = "none"
    private(set) var step = "1"
    private(set) var receivedBps: Double?
    private var high = 0
    private var low = 0
    private var healthySince: TimeInterval?
    private var lastSuccessfulSample: TimeInterval?
    private var previousCongestion: UInt64 = 0, previousDrops: UInt64 = 0
    private var previousCompleteFrames: UInt64 = 0
    private var waitingSamples = 0
    private var baselineRTT: Double?
    private var rttWindow: [(time: TimeInterval, milliseconds: Double)] = []
    private var congestedRTTSamples = 0
    private var timeoutLevel: Int?
    private var pendingCap: (ladder: [Int], target: Int)?
    private var lastChange: TimeInterval
    private var measuredPressure = 0.0
    private var measuredRTT = 0.0
    private var criticalRTTSamples = 0
    private var pressuredResponses = 0
    private(set) var controlHealthy = false
    private(set) var videoHeadroom = false
    var samplingInterval: Duration {
        bitrateOnly && !receivedRate.isActive(at: now()) ? .seconds(2) : .milliseconds(500)
    }
    private(set) var bitrate: Int
    private(set) var roundTripMilliseconds: Double?
    private(set) var backpressureMilliseconds: Int64?
    private(set) var responseCompletionMilliseconds: Double?
    private(set) var mainActorResumeMilliseconds: Double?
    private(set) var requestStartedMonotonicTime: TimeInterval?
    private(set) var requestCompletedMonotonicTime: TimeInterval?
    private(set) var callerResumedMonotonicTime: TimeInterval?
    init(
        connection: GatewayConnection, resource: String, ceiling: Int, initialBitrate: Int? = nil,
        minimumBitrate: Int? = nil,
        maxSize: Int = 1920, fixed: Bool = false, bitrateOnly: Bool = false, adaptResolution: Bool = false,
        pressure: @escaping @MainActor () -> RawVideoPressure? = { nil },
        receiverRecoveries: @escaping @MainActor () -> UInt64 = { 0 },
        receivedBytes: @escaping @MainActor () -> UInt64 = { 0 },
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        followsPhysicalPath: Bool = false, initialPath: GatewayPhysicalPath? = nil,
        localCeiling: Int? = nil, internetCeiling: Int? = nil
    ) {
        self.connection = connection
        self.resource = resource
        self.now = now
        self.followsPhysicalPath = followsPhysicalPath && !fixed
        self.localCeiling = min(ceiling, localCeiling ?? ceiling)
        self.internetCeiling = min(ceiling, internetCeiling ?? 8_000_000)
        self.pressure = pressure
        self.bitrateOnly = bitrateOnly
        self.adaptResolution = adaptResolution
        self.receiverRecoveries = receiverRecoveries
        self.receivedBytes = receivedBytes
        sizePolicy =
            !fixed && (!bitrateOnly || adaptResolution) && connection.capabilities.contains("screenResolutionV1")
            ? RawVideoSizePolicy(ceiling: maxSize, minimumSize: adaptResolution ? 640 : 1024) : nil
        let minimum = min(ceiling, max(64_000, minimumBitrate ?? (bitrateOnly ? 1_500_000 : 64_000)))
        self.minimumBitrate = minimum
        if fixed {
            ladder = [ceiling]
        } else if bitrateOnly {
            var levels = [ceiling]
            var target = Double(ceiling)
            while let last = levels.last, last > minimum {
                target *= 0.75
                levels.append(max(minimum, Int((target / 100_000).rounded()) * 100_000))
            }
            ladder = levels
        } else {
            ladder = [100, 75, 50, 25, 12].map { max(minimum, ceiling * $0 / 100) }
                .reduce(into: [Int]()) { levels, value in if levels.last != value { levels.append(value) } }
        }
        if let initialBitrate, !fixed {
            level = ladder.firstIndex { $0 <= initialBitrate } ?? ladder.count - 1
        }
        bitrate = ladder[level]
        lastChange = now()
        updatePath(initialPath)
    }
    @discardableResult func updatePath(_ path: GatewayPhysicalPath?) -> Bool {
        guard followsPhysicalPath, let path else { return false }
        let local = path.isLocalC2
        let usb = path == .localC2
        guard localPath != local || usbPath != usb else { return false }
        pendingCap = nil
        handoffPending = localPath != nil
        localPath = local
        usbPath = usb
        pathEpoch += 1
        bitrateOnly = true
        let ceiling = local ? localCeiling : internetCeiling
        let minimum = min(ceiling, minimumBitrate)
        var levels = [ceiling]
        var target = Double(ceiling)
        while let last = levels.last, last > minimum {
            target *= 0.75
            levels.append(max(minimum, Int((target / 100_000).rounded()) * 100_000))
        }
        if !local { levels = Array(Set(levels + [min(ceiling, 4_500_000)])).sorted(by: >) }
        ladder = levels
        level = local ? 0 : (levels.firstIndex { $0 <= min(ceiling, 4_500_000) } ?? levels.count - 1)
        bitrate = ladder[level]
        high = 0
        low = 0
        healthySince = nil
        lastSuccessfulSample = nil
        waitingSamples = 0
        baselineRTT = nil
        rttWindow.removeAll()
        congestedRTTSamples = 0
        timeoutLevel = nil
        measuredPressure = 0
        measuredRTT = 0
        criticalRTTSamples = 0
        pressuredResponses = 0
        controlHealthy = false
        videoHeadroom = false
        congestionReason = "carrierChanged"
        step = "1"
        receivedBps = nil
        previousCongestion = pressure()?.congestionEvents ?? 0
        previousDrops = pressure()?.droppedFrames ?? 0
        receivedRate.reset(at: now())
        lastChange = now()
        receivedRateEligibleAt = lastChange + 2
        return true
    }
    func videoReceived() {
        guard bitrateOnly else { return }
        receivedRate.videoReceived(at: now())
    }
    var carrier: MirrorVideoCarrier? { localPath.map { $0 ? .local : .internet } }
    var capMbps: Int { (localPath == true ? localCeiling : internetCeiling) / 1_000_000 }

    @discardableResult func setBitrateCap(_ megabits: Int, for carrier: MirrorVideoCarrier) -> Bool {
        guard (2...20).contains(megabits), followsPhysicalPath else { return false }
        let ceiling = megabits * 1_000_000
        let raising = ceiling > (carrier == .local ? localCeiling : internetCeiling)
        if carrier == .local { localCeiling = ceiling } else { internetCeiling = ceiling }
        guard self.carrier == carrier else { return true }
        let targetBitrate = raising ? ceiling : min(pendingCap?.target ?? bitrate, ceiling)
        let minimum = min(ceiling, minimumBitrate)
        var levels = [ceiling]
        var target = Double(ceiling)
        while let last = levels.last, last > minimum {
            target *= 0.75
            levels.append(max(minimum, Int((target / 100_000).rounded()) * 100_000))
        }
        if carrier == .internet { levels.append(min(ceiling, 4_500_000)) }
        pendingCap = (Array(Set(levels + [targetBitrate])).sorted(by: >), targetBitrate)
        receivedRate.reset(at: now())
        receivedBps = nil
        videoHeadroom = false
        receivedRateEligibleAt = now() + 2
        high = 0
        low = 0
        healthySince = nil
        lastSuccessfulSample = nil
        if raising { lastChange = now() }
        pathEpoch += 1
        return true
    }
    func keyframeRecovery() {
        handoffPending = false
        guard bitrateOnly else { return }
        receivedRate.reset(at: now())
        receivedBps = nil
        videoHeadroom = false
        low = 0
        healthySince = nil
    }
    private func refreshRTTBaseline(at time: TimeInterval, milliseconds: Double? = nil) {
        rttWindow.removeAll { time - $0.time > 30 || time < $0.time }
        if let milliseconds { rttWindow.append((time, milliseconds)) }
        baselineRTT = rttWindow.map(\.milliseconds).min()
        if rttWindow.isEmpty { congestedRTTSamples = 0 }
    }
    private func rttCongestionReason(_ milliseconds: Double) -> String? {
        if milliseconds >= 500 { return "roundTripMs" }
        if milliseconds >= max(250, (baselineRTT ?? milliseconds) * 2) { return "roundTripBaseline" }
        return nil
    }
    @discardableResult func sample() async throws -> Bool {
        let epoch = pathEpoch
        guard samplingEpochs.insert(epoch).inserted else { return false }
        defer { samplingEpochs.remove(epoch) }
        var succeeded = false
        defer {
            if !succeeded && epoch == pathEpoch {
                low = 0
                healthySince = nil
                lastSuccessfulSample = nil
                criticalRTTSamples = 0
                congestedRTTSamples = 0
                pressuredResponses = 0
                controlHealthy = false
                videoHeadroom = false
            }
        }
        let sampledAt = now()
        let raw = pressure()
        if let lastSuccessfulSample, sampledAt < lastSuccessfulSample || sampledAt - lastSuccessfulSample > 5 {
            healthySince = nil
            low = 0
        }
        if bitrateOnly { refreshRTTBaseline(at: sampledAt) }
        let recoveries = bitrateOnly ? receiverRecoveries() : 0
        if bitrateOnly {
            if let raw {
                if raw.completeFrames > previousCompleteFrames { receivedRate.videoReceived(at: sampledAt) }
                previousCompleteFrames = raw.completeFrames
            }
            receivedBps = receivedRate.sample(bytes: receivedBytes(), at: sampledAt)
            videoHeadroom = receivedRate.hasProgress
        }
        var reasons: [String] = []
        if measuredPressure >= 100 { reasons.append("backpressureMs") }
        if let reason = rttCongestionReason(measuredRTT) { reasons.append(reason) }
        var receiveCongested = false
        var receiverLoss = recoveries > 0
        if bitrateOnly {
            if let raw {
                var receiveReasons: [String] = []
                receiverLoss =
                    receiverLoss || raw.congestionEvents > previousCongestion || raw.droppedFrames > previousDrops
                if raw.congestionEvents > previousCongestion { receiveReasons.append("congestionEvents") }
                if raw.oldestMilliseconds >= 150 { receiveReasons.append("oldestMilliseconds") }
                if raw.waitingForKeyFrame { receiveReasons.append("waitingForKeyFrame") }
                if raw.droppedFrames > previousDrops { receiveReasons.append("droppedFrames") }
                waitingSamples = raw.waitingForKeyFrame ? waitingSamples + 1 : 0
                receiveCongested = !receiveReasons.isEmpty
                reasons += receiveReasons
            } else {
                waitingSamples = 0
            }
        }
        if recoveries > 0 {
            reasons.append("receiverRecovery")
            receiveCongested = true
        }
        let rawHealthy =
            !receiveCongested && (raw?.oldestMilliseconds ?? 0) <= 30 && !(raw?.waitingForKeyFrame ?? false)
        let congested = !reasons.isEmpty
        let clear =
            !congested && measuredPressure < 30 && measuredRTT < max(180, (baselineRTT ?? measuredRTT) * 1.35)
            && (!bitrateOnly || rawHealthy)
        high = congested ? high + 1 : 0
        if !clear {
            low = 0
            healthySince = nil
        }
        let pressureCorroborated = pressuredResponses >= 2 || receiverLoss
        let pressureReady = measuredPressure >= 100 && (measuredPressure < 500 || pressureCorroborated)
        let severe =
            bitrateOnly
            && ((measuredPressure >= 300 && pressureReady) || measuredRTT >= 1000 || waitingSamples > 1
                || recoveries >= 3)
        let critical =
            bitrateOnly
            && ((measuredPressure >= 500 && pressureCorroborated) || criticalRTTSamples >= 2 || recoveries >= 5)
        let overshooting =
            bitrateOnly && congested && sampledAt >= receivedRateEligibleAt
            && receivedBps.map { $0 > Double(bitrate) * 1.25 } == true
        if overshooting { reasons.append("receivedBps") }
        let recoveryReady =
            healthySince.map { sampledAt - $0 >= (bitrateOnly ? 10 : 12) } == true
            && sampledAt - lastChange >= (bitrateOnly ? 8 : 12)
        var next = level
        let reductionReady =
            bitrateOnly
            ? pressureReady || receiveCongested || critical || congestedRTTSamples >= 2
            : high >= 2
        let timeoutReady = timeoutLevel != nil && sampledAt - lastChange >= 1
        if timeoutReady, let timeoutLevel {
            next = max(level, timeoutLevel)
            reasons = ["screenQualityTimeout"]
        } else if congested && reductionReady && sampledAt - lastChange >= 1 {
            next =
                critical ? ladder.count - 1 : min(level + (severe ? 2 : 1) + (overshooting ? 1 : 0), ladder.count - 1)
        } else if timeoutLevel == nil && recoveryReady {
            next = max(0, level - 1)
        }
        let proposedSize =
            usbPath == true && handoffPending
            ? sizePolicy?.steps.first
            : sizePolicy?.propose(
                raw, phonePressure: measuredPressure,
                networkCongested: adaptResolution ? congested : nil, at: sampledAt)
        let capChange = pendingCap
        if resendTarget { next = level }
        if let capChange {
            let target =
                timeoutReady && timeoutLevel != nil
                ? min(capChange.target, ladder[timeoutLevel!]) : capChange.target
            next = capChange.ladder.firstIndex { $0 <= target } ?? capChange.ladder.count - 1
        }
        let requestedBitrate = (capChange?.ladder ?? ladder)[next]
        let recoverySample = handoffPending
        var parameters: [String: V2JSONValue] = ["bitRate": .integer(Int64(requestedBitrate))]
        if handoffPending && connection.capabilities.contains("screenResolutionV1") {
            parameters["requestKeyFrame"] = .bool(true)
        }
        if let proposedSize { parameters["maxSize"] = .integer(Int64(proposedSize)) }
        let policyStarted = now()
        let started = ProcessInfo.processInfo.systemUptime
        let timing = GatewayResponseTiming()
        let reply: V2GatewayResult
        do {
            reply = try await connection.request(
                .screenQuality, resourceID: resource,
                parameters: parameters, timeout: .seconds(3), timing: timing)
        } catch {
            if epoch != pathEpoch && !Task.isCancelled { return false }
            if bitrateOnly, !(handoffPending && localPath == true), error as? GatewayError == .timedOut {
                timeoutLevel = min(level + 1, ladder.count - 1)
            }
            throw error
        }
        let resumed = ProcessInfo.processInfo.systemUptime
        try Task.checkCancellation()
        guard epoch == pathEpoch else {
            resendTarget = true
            return false
        }
        guard reply.bitRate == Int64(requestedBitrate), let pressure = reply.backpressureMs else {
            throw V2Error.invalid
        }
        if let proposedSize {
            guard reply.admittedMaxSize == Int64(proposedSize) else { throw V2Error.invalid }
            sizePolicy?.acknowledge(proposedSize, at: now())
        }
        let completed = timing.completionMonotonicTime
        let response = completed.map { max(0, ($0 - started) * 1000) }
        let rtt = max(0, (now() - policyStarted) * 1000)
        if bitrateOnly {
            refreshRTTBaseline(at: now(), milliseconds: rtt)
            congestedRTTSamples = rttCongestionReason(rtt) == nil ? 0 : min(2, congestedRTTSamples + 1)
        } else {
            baselineRTT = min(baselineRTT ?? rtt, rtt)
        }
        measuredRTT = rtt
        measuredPressure = recoverySample ? 0 : Double(pressure)
        pressuredResponses = !recoverySample && pressure >= 100 ? min(2, pressuredResponses + 1) : 0
        criticalRTTSamples = (response ?? rtt) >= 1500 ? min(2, criticalRTTSamples + 1) : 0
        roundTripMilliseconds = rtt
        backpressureMilliseconds = pressure
        responseCompletionMilliseconds = response
        mainActorResumeMilliseconds = completed.map { max(0, (resumed - $0) * 1000) }
        requestStartedMonotonicTime = started
        requestCompletedMonotonicTime = completed
        callerResumedMonotonicTime = resumed
        if bitrateOnly, let raw {
            previousCongestion = raw.congestionEvents
            previousDrops = raw.droppedFrames
        }
        let previousBitrate = bitrate
        if let capChange {
            ladder = capChange.ladder
            pendingCap = nil
        }
        bitrate = requestedBitrate
        resendTarget = false
        handoffPending = false
        timeoutLevel = nil
        if next != level || capChange != nil || previousBitrate != requestedBitrate {
            if capChange == nil, next > level {
                congestionReason = reasons.joined(separator: ",")
                step =
                    next == ladder.count - 1
                    ? "floor" : timeoutReady ? "1" : (severe ? "2" : "1") + (overshooting ? "+overshoot" : "")
            }
            lastChange = now()
            high = 0
            low = 0
            healthySince = nil
            level = next
            receivedRateEligibleAt = lastChange + 2
        }
        if bitrateOnly {
            controlHealthy =
                measuredPressure < 30 && measuredRTT < 500
                && measuredRTT < max(180, (baselineRTT ?? measuredRTT) * 1.35) && rawHealthy
            let responseClear = controlHealthy
            low = responseClear ? low + 1 : 0
            healthySince = responseClear ? (healthySince ?? now()) : nil
        } else {
            let responseClear = measuredPressure < 30 && measuredRTT < max(180, (baselineRTT ?? measuredRTT) * 1.35)
            healthySince = responseClear ? (healthySince ?? now()) : nil
        }
        lastSuccessfulSample = now()
        succeeded = true
        return true
    }
}

struct GatewayVideoObservation {
    private var initial = Data()
    private var header = Data()
    private var remaining = 0
    private var invalid = false
    private(set) var codec: MirrorStreamQuality.Codec?
    private(set) var width: Int?
    private(set) var height: Int?
    mutating func receive(_ bytes: Data) {
        guard !invalid else { return }
        var offset = 0
        func integer(_ data: Data, _ at: Int) -> Int { data[at..<(at + 4)].reduce(0) { ($0 << 8) | Int($1) } }
        if initial.count < 69 {
            let count = min(bytes.count, 69 - initial.count)
            initial.append(bytes.prefix(count))
            offset += count
            guard initial.count == 69 else { return }
            switch integer(initial, 65) {
            case 0x6832_3634: codec = .h264
            case 0x6832_3635: codec = .h265
            default:
                invalid = true
                return
            }
        }
        while offset < bytes.count {
            if remaining > 0 {
                let count = min(remaining, bytes.count - offset)
                remaining -= count
                offset += count
                continue
            }
            let count = min(12 - header.count, bytes.count - offset)
            header.append(bytes[offset..<(offset + count)])
            offset += count
            guard header.count == 12 else { return }
            if header[0] & 0x80 != 0 {
                let w = integer(header, 4)
                let h = integer(header, 8)
                guard (1...16384).contains(w), (1...16384).contains(h) else {
                    invalid = true
                    width = nil
                    height = nil
                    return
                }
                width = w
                height = h
            } else {
                remaining = integer(header, 8)
                guard remaining <= 16 * 1024 * 1024 else {
                    invalid = true
                    return
                }
            }
            header.removeAll(keepingCapacity: true)
        }
    }
}
