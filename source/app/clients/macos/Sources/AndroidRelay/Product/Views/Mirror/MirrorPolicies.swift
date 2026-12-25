import AndroidRelayCore
import Foundation

enum MirrorTiming {
    static let firstFrameSeconds = 20
    static let streamSetup: Duration = .seconds(15)
    static let receiverSetup: Duration = .seconds(18)
    static let receiverStats: Duration = .seconds(2)
    static let diagnosticFlush: Duration = .seconds(1)
    static let captureWatchdog: Duration = .milliseconds(250)
    static let iceRecovery: Duration = .seconds(2)
    static let controlDrainSeconds: TimeInterval = 3
    static let controlDrainPoll: Duration = .milliseconds(2)
    static let rendererReceipt: Duration = .milliseconds(4_500)
    static let rendererReceiptPoll: Duration = .milliseconds(50)
    static let closeReceiptDrain: Duration = .seconds(1)
    static let wakeUndo: Duration = .seconds(5)
    static let liveNoticeMilliseconds = 5_000
    static let protectionWindowSetup: Duration = .seconds(20)
    static let guardLeaseSeconds: TimeInterval = 12
    static let guardLease: Duration = .seconds(guardLeaseSeconds)
    static let nativeGuardSampleMilliseconds = 100
    static let nativeGuardTextureMilliseconds = 80
    static let releaseReceipt: Duration = .milliseconds(6_300)
    static let releaseBeforeRetrySeconds: TimeInterval = 6.5
    static let helperStopGrace: Duration = .seconds(1)
    static let protectionIdle: Duration = .seconds(10)
    static let ownerReadinessPoll: Duration = .milliseconds(100)
    static let displayRearm: Duration = .milliseconds(600)
    static let environmentRearm: Duration = .milliseconds(2_500)
    static let protectionHealth: Duration = .seconds(2)
    static let handoffReadinessPoll: Duration = .milliseconds(200)
    static let protectionRenewalSeconds: TimeInterval = 55 * 60
    static let protectionRetrySeconds: [TimeInterval] = [5, 15, 60]
    static let phoneCommandSeconds: TimeInterval = 4
}

struct MirrorFirstFrameBudget {
    private(set) var remaining: TimeInterval = TimeInterval(MirrorTiming.firstFrameSeconds)
    private(set) var deadline: TimeInterval?

    mutating func resume(at now: TimeInterval) -> TimeInterval {
        if let deadline { return max(0, deadline - now) }
        deadline = now + remaining
        return remaining
    }

    mutating func pause(at now: TimeInterval) {
        if let deadline { remaining = max(0, deadline - now) }
        deadline = nil
    }
}

struct MirrorCaptureSnapshot: Equatable {
    let state: ScreenFirstFramePolicy.Action
    let allowsDecodedFrame: Bool
    let reportsRealFrames: Bool

    init(state: ScreenFirstFramePolicy.Action, policy: ScreenFirstFramePolicy) {
        self.state = state
        allowsDecodedFrame = policy.allowsDecodedFrame
        reportsRealFrames = policy.realFrames != nil
    }

    static func needsWatchdog(_ policy: ScreenFirstFramePolicy, state: ScreenFirstFramePolicy.Action) -> Bool {
        state == .waiting && policy.realFrames == 0 && policy.displayState == "on"
    }
}

struct MirrorPresentationInput: Equatable {
    var name: String?
    var model: String?
    var presentation: MirrorPresentationState
    var covering: Bool
    var canCover: Bool
    var canUndo: Bool
    var detail: String
    var waitForFrame: Bool
    var language: AppLanguage = L10n.language
    var status = MirrorEngineStatus()
    var controls = MirrorControlsPresentation()
}

struct MirrorPresentationCache {
    private var input: MirrorPresentationInput?
    private var payload: MirrorUIPayload?

    mutating func resolve(_ value: MirrorPresentationInput) -> MirrorUIPayload {
        if input == value, let payload { return payload }
        var next = MirrorUIPayload.make(
            name: value.name, model: value.model,
            presentation: value.presentation, covering: value.covering, canCover: value.canCover,
            canUndo: value.canUndo, detail: value.detail, status: value.status)
        next.waitForFrame = value.waitForFrame
        next.controls = value.controls
        input = value
        payload = next
        return next
    }
}
