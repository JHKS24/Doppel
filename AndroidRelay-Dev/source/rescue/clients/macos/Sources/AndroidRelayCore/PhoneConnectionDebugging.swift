import Foundation

public enum PhoneConnectionDebugging {
    public static let action = "connectionDebugging"
    public static let stateAction = "connectionDebuggingState"
    public static let capability = "connectionDebuggingV1"
    public enum Scope: String, CaseIterable, Sendable { case all, wireless }
    public static func parameters(enabled: Bool, scope: Scope = .all) -> [String: String] {
        ["enabled": enabled ? "true" : "false", "scope": scope.rawValue, "userInitiated": "true"]
    }
    public struct State: Codable, Equatable, Sendable {
        public let usbEnabled: Bool?
        public let wirelessEnabled: Bool?
        public let settingsPermission: Bool?
        public init(usbEnabled: Bool?, wirelessEnabled: Bool?, settingsPermission: Bool? = nil) {
            self.usbEnabled = usbEnabled
            self.wirelessEnabled = wirelessEnabled
            self.settingsPermission = settingsPermission
        }
        public var anyEnabled: Bool? {
            if usbEnabled == true || wirelessEnabled == true { return true }
            if usbEnabled == false && wirelessEnabled == false { return false }
            return nil
        }
        public func matches(_ enabled: Bool, scope: Scope) -> Bool {
            wirelessEnabled == enabled && (scope == .wireless || usbEnabled == enabled)
        }
        public static func adbOutput(_ output: String) throws -> State {
            let lines = output.split(whereSeparator: \.isWhitespace).map(String.init)
            guard lines.count == 2, lines.allSatisfy({ $0 == "0" || $0 == "1" }) else { throw ProductError.invalidFile }
            return State(usbEnabled: lines[0] == "1", wirelessEnabled: lines[1] == "1")
        }
    }
}
