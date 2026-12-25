import Foundation

public enum MirrorPresentTrace {
    public static let environmentKey = "ANDROID_RELAY_PRESENT_TRACE"

    public struct Counts: Equatable, Sendable {
        public var submitted = 0, confirmed = 0, unconfirmed = 0
        public init(submitted: Int = 0, confirmed: Int = 0, unconfirmed: Int = 0) {
            self.submitted = submitted
            self.confirmed = confirmed
            self.unconfirmed = unconfirmed
        }
        public var fields: [String: String] {
            [
                "presentSubmitted": String(submitted), "presentConfirmed": String(confirmed),
                "presentUnconfirmed": String(unconfirmed),
            ]
        }
    }

    public static func enabled(_ environment: [String: String]) -> Bool { environment[environmentKey] == "1" }

    static func pass(from inherited: [String: String], to environment: inout [String: String]) {
        environment.removeValue(forKey: environmentKey)
        if inherited[environmentKey] == "1" { environment[environmentKey] = "1" }
    }
}
