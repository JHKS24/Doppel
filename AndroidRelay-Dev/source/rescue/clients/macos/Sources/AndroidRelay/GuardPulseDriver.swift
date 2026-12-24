import AndroidRelayCore
import Foundation

final class GuardPulseDriver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "local.androidrelay.guard.pulse", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private var activity: NSObjectProtocol?
    init(
        input: MirrorCommandWriter, failed: @escaping @Sendable () -> Void,
        delayed: @escaping @Sendable () -> Void
    ) {
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Android screen protection lease")
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        var sequence: Int64 = 0
        var last = ProcessInfo.processInfo.systemUptime
        timer.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(100))
        timer.setEventHandler {
            let now = ProcessInfo.processInfo.systemUptime
            RelayRuntimeMetrics.shared.record("screen.guard.pulseSeconds", maximum: now - last)
            if now - last > 3 { delayed() }
            last = now
            sequence += 1
            do { try input.submit(Data("PULSE \(sequence)\n".utf8)) } catch { failed() }
        }
        timer.resume()
    }
    func stop() {
        timer.cancel()
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }
    deinit { stop() }
}
