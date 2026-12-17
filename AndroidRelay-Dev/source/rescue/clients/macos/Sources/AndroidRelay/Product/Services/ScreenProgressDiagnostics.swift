import AndroidRelayCore
import Foundation

struct ScreenProgressSample: Codable, Sendable {
    let localSession: String
    let ordinal: UInt64
    let role: Int
    let profile: Int
    let c7PhysicalPath: Int
    let sampledAtSystemUptimeMilliseconds: Int64
    let freshUntilSystemUptimeMilliseconds: Int64
    let closed: Bool
    let control: GatewayControlProgress
    let acknowledgementMeanMilliseconds: Double?
    let completeFrames: UInt64?
    let receivedFPS: Double?
    let lastCompleteFrameSystemUptimeMilliseconds: Int64?
    let macEncodedQueueOldestMilliseconds: Int?
    let macEncodedQueueBytes: Int?
    let droppedFrames: UInt64?
    let staleFrames: UInt64?
    let waitingForKeyFrame: Bool?
    init(
        localSession: String, ordinal: UInt64, role: Int, profile: Int, path: GatewayPhysicalPath?, at: Int64,
        closed: Bool, control: GatewayControlProgress, raw: RawVideoPressure?, receivedFPS: Double?
    ) {
        self.localSession = localSession
        self.ordinal = ordinal
        self.role = role
        self.profile = profile
        switch path {
        case .directUDP: c7PhysicalPath = 1
        case .relayedUDP: c7PhysicalPath = 2
        case .publicRelay: c7PhysicalPath = 3
        case .localRelay: c7PhysicalPath = 4
        case .localC2, .localNetworkC2: c7PhysicalPath = 5
        case nil: c7PhysicalPath = 0
        }
        sampledAtSystemUptimeMilliseconds = at
        freshUntilSystemUptimeMilliseconds = closed ? at : at + 3000
        self.closed = closed
        self.control = control
        acknowledgementMeanMilliseconds =
            control.acknowledged > 0 ? control.totalAcknowledgementMilliseconds / Double(control.acknowledged) : nil
        completeFrames = raw?.completeFrames
        self.receivedFPS = receivedFPS
        lastCompleteFrameSystemUptimeMilliseconds = raw?.lastCompleteFrameSystemUptimeMilliseconds
        macEncodedQueueOldestMilliseconds = raw?.oldestMilliseconds
        macEncodedQueueBytes = raw?.queuedBytes
        droppedFrames = raw?.droppedFrames
        waitingForKeyFrame = raw?.waitingForKeyFrame
        staleFrames = raw?.staleFrames
    }
}
struct ScreenProgressExport: Codable {
    var version = 1
    var main: ScreenProgressSample?
    var applications: [ScreenProgressSample] = []
    var lastClosedApplication: ScreenProgressSample?
    var omittedApplicationSamples = 0
    var sequenceRejection: GatewaySequenceRejection?
    var sequenceRejectedAtSystemUptimeMilliseconds: Int64?
}
struct ScreenProgressState {
    private var main: ScreenProgressSample?
    private var applications: [String: ScreenProgressSample] = [:]
    private var lastClosedApplication: ScreenProgressSample?
    private var rejection: GatewaySequenceRejection?
    private var rejectedAt: Int64?
    mutating func record(_ value: ScreenProgressSample) {
        if value.role == 1 {
            if let main, main.ordinal > value.ordinal || (main.ordinal == value.ordinal && main.closed) { return }
            main = value
        } else if value.closed {
            applications.removeValue(forKey: value.localSession)
            lastClosedApplication = value
        } else {
            applications[value.localSession] = value
        }
    }
    mutating func reject(_ value: GatewaySequenceRejection, at: Int64) {
        rejection = value
        rejectedAt = at
    }
    func export() throws -> Data {
        var result = ScreenProgressExport(
            main: main, lastClosedApplication: lastClosedApplication, sequenceRejection: rejection,
            sequenceRejectedAtSystemUptimeMilliseconds: rejectedAt)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for sample in applications.values.sorted(by: { $0.ordinal < $1.ordinal }) {
            result.applications.append(sample)
            if try encoder.encode(result).count > 64000 {
                result.applications.removeLast()
                result.omittedApplicationSamples += 1
            }
        }
        return try encoder.encode(result)
    }
}
