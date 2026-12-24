import Foundation

public enum PhoneConnectionDebugging {
    public static let action = "connectionDebugging"
    public static let stateAction = "connectionDebuggingState"
    public static let capability = "connectionDebuggingV1"
    public static let appInUse = "appInUse"
    public enum Scope: String, CaseIterable, Sendable { case all, wireless, usb, connection }
    public static func parameters(enabled: Bool, scope: Scope = .all) -> [String: String] {
        ["enabled": enabled ? "true" : "false", "scope": scope.rawValue, "userInitiated": "true"]
    }
    public struct State: Codable, Equatable, Sendable {
        public let usbEnabled: Bool?
        public let wirelessEnabled: Bool?
        public let settingsPermission: Bool?
        public let blocked: String?
        public let usbAlone: Bool?
        public init(
            usbEnabled: Bool?, wirelessEnabled: Bool?, settingsPermission: Bool? = nil, blocked: String? = nil,
            usbAlone: Bool? = nil
        ) {
            self.usbEnabled = usbEnabled
            self.wirelessEnabled = wirelessEnabled
            self.settingsPermission = settingsPermission
            self.blocked = blocked
            self.usbAlone = usbAlone
        }
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                usbEnabled: try values.decodeIfPresent(Bool.self, forKey: .usbEnabled),
                wirelessEnabled: try values.decodeIfPresent(Bool.self, forKey: .wirelessEnabled),
                settingsPermission: try values.decodeIfPresent(Bool.self, forKey: .settingsPermission),
                blocked: try values.decodeIfPresent(String.self, forKey: .blocked),
                usbAlone: try values.decodeIfPresent(Bool.self, forKey: .usbAlone) ?? false)
        }
        public var pausedForApp: Bool { blocked == PhoneConnectionDebugging.appInUse }
        public var refusal: String? {
            if settingsPermission == false { return L10n.render("디버깅 설정을 바꾸지 못했어요. 폰 앱에서 설정 권한을 확인해 주세요.") }
            if blocked == "developerOptionsOff" { return L10n.render("디버깅 설정을 바꾸지 못했어요. 폰의 개발자 옵션이 켜져 있는지 확인해 주세요.") }
            return nil
        }
        public var anyEnabled: Bool? {
            if usbEnabled == true || wirelessEnabled == true { return true }
            if usbEnabled == false && wirelessEnabled == false { return false }
            return nil
        }
        public func matches(_ enabled: Bool, scope: Scope) -> Bool {
            switch scope {
            case .usb: usbEnabled == enabled
            case .wireless: wirelessEnabled == enabled
            case .all, .connection: usbEnabled == enabled && wirelessEnabled == enabled
            }
        }
        public static func adbOutput(_ output: String) throws -> State {
            let lines = output.split(whereSeparator: \.isWhitespace).map(String.init)
            guard lines.count == 2, lines.allSatisfy({ $0 == "0" || $0 == "1" }) else { throw ProductError.invalidFile }
            return State(usbEnabled: lines[0] == "1", wirelessEnabled: lines[1] == "1")
        }
    }
}
