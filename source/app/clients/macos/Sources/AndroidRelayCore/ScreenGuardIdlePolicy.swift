import Foundation

public struct ScreenGuardActivity: Sendable, Equatable {
    public let lastActivityMilliseconds: Int64
    public let awake: Bool

    public init(lastActivityMilliseconds: Int64, awake: Bool) {
        self.lastActivityMilliseconds = lastActivityMilliseconds
        self.awake = awake
    }

    public static func parse(_ output: String) -> Self? {
        var awake: Bool?
        var inDefaultGroup = false
        var ordinary: Int64?
        var noChangeLights: Int64?
        for line in output.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespaces)
            if awake == nil, text.hasPrefix("mWakefulness=") {
                switch text.dropFirst("mWakefulness=".count) {
                case "Awake", "1": awake = true
                case "Asleep", "Dozing", "Dreaming", "0", "2", "3": awake = false
                default: return nil
                }
            }
            if text.hasPrefix("displayGroupId=") || text.hasPrefix("groupId:") {
                inDefaultGroup = text == "displayGroupId=0" || text == "groupId: 0"
                continue
            }
            guard inDefaultGroup else { continue }
            if text.hasPrefix("lastUserActivityTime=") {
                ordinary = timestamp(text, prefix: "lastUserActivityTime=")
            } else if text.hasPrefix("lastUserActivityTimeNoChangeLights=") {
                noChangeLights = timestamp(text, prefix: "lastUserActivityTimeNoChangeLights=")
            }
        }
        guard let awake, let ordinary, let noChangeLights, ordinary >= 0, noChangeLights >= 0 else { return nil }
        return Self(lastActivityMilliseconds: max(ordinary, noChangeLights), awake: awake)
    }

    private static func timestamp(_ line: String, prefix: String) -> Int64? {
        line.dropFirst(prefix.count).split(separator: " ").first.flatMap { Int64($0) }
    }
}

public struct ScreenGuardIdlePolicy: Sendable {
    private var lastActivity: Int64?
    private var idleSince: TimeInterval?
    private var sampledAt: TimeInterval?
    public init() {}
    public mutating func reset() {
        lastActivity = nil
        idleSince = nil
        sampledAt = nil
    }

    public mutating func shouldProtect(activity: ScreenGuardActivity?, now: TimeInterval, timeout: TimeInterval) -> Bool
    {
        guard timeout > 0, now.isFinite else {
            reset()
            return false
        }
        if let previous = sampledAt, now < previous || now - previous > 30 { reset() }
        guard let activity else { return false }
        guard activity.awake else {
            reset()
            return false
        }
        if lastActivity != activity.lastActivityMilliseconds {
            lastActivity = activity.lastActivityMilliseconds
            idleSince = now
        }
        sampledAt = now
        guard let idleSince, now - idleSince >= timeout else { return false }
        reset()
        return true
    }
}
