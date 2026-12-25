import Foundation

public struct ConnectionControlsModel: Equatable, Sendable {
    public enum State: Equatable, Sendable { case connected, paused, disconnected, working }
    public enum Action: Equatable, Sendable { case pause, resume, disconnect, connect, liftPhoneHold }

    public let state: State
    public let minutesLeft: Int?

    public init(phase: ConnectionPhase, pausedUntil: Date?, now: Date = Date()) {
        switch phase {
        case .connected: state = .connected
        case .paused: state = .paused
        case .disconnected: state = .disconnected
        case .searching, .connecting, .reconnecting: state = .working
        }
        if phase == .paused, let pausedUntil, pausedUntil > now {
            minutesLeft = max(1, Int((pausedUntil.timeIntervalSince(now) / 60).rounded(.up)))
        } else {
            minutesLeft = nil
        }
    }

    public static func stateLine(phase: ConnectionPhase, pausedUntil: Date?, at date: Date) -> String {
        ConnectionControlsModel(phase: phase, pausedUntil: pausedUntil, now: date).stateText
    }

    public static func timelineDates(showsState: Bool, phase: ConnectionPhase, pausedUntil: Date?, now: Date) -> [Date]
    {
        guard showsState, phase == .paused else { return [] }
        return minuteRefreshSchedule(pausedUntil: pausedUntil, now: now)
    }

    public static func minuteRefreshSchedule(pausedUntil: Date?, now: Date = Date()) -> [Date] {
        guard let pausedUntil, pausedUntil > now else { return [] }
        var dates: [Date] = []
        var cursor = now
        while let next = nextMinuteChange(pausedUntil: pausedUntil, now: cursor), next < pausedUntil, dates.count < 200
        {
            dates.append(next)
            cursor = next
        }
        dates.append(pausedUntil.addingTimeInterval(0.001))
        return dates
    }

    public static func nextMinuteChange(pausedUntil: Date?, now: Date = Date()) -> Date? {
        guard let pausedUntil, pausedUntil > now else { return nil }
        let left = pausedUntil.timeIntervalSince(now)
        let rest = left.truncatingRemainder(dividingBy: 60)
        return now.addingTimeInterval((rest == 0 ? 60 : rest) + 0.001)
    }

    public var stateText: String {
        switch state {
        case .connected: L10n.render("연결됨")
        case .paused:
            minutesLeft.map { L10n.render("잠시 멈춤, \($0)분 남음") } ?? L10n.render("잠시 멈춤|state")
        case .disconnected: L10n.render("연결 끊김")
        case .working: L10n.render("연결 중")
        }
    }

    nonisolated(unsafe) public static var phoneHoldLiftAvailable = false

    public func actions(phoneHoldLift: Bool = ConnectionControlsModel.phoneHoldLiftAvailable) -> [Action] {
        var result: [Action]
        switch state {
        case .connected: result = [.pause, .disconnect]
        case .paused: result = [.resume, .disconnect]
        case .disconnected: result = [.connect]
        case .working: result = [.disconnect]
        }
        if phoneHoldLift { result.append(.liftPhoneHold) }
        return result
    }

    public static func title(_ action: Action) -> String {
        switch action {
        case .pause: L10n.render("1시간 멈춤")
        case .resume: L10n.render("다시 연결")
        case .disconnect: L10n.render("연결 끊기")
        case .connect: L10n.render("연결하기")
        case .liftPhoneHold: L10n.render("다시 연결")
        }
    }
}
