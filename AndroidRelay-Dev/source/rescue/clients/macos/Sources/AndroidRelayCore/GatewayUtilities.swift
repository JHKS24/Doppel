import Foundation

public enum GatewayUtility: String, Sendable {
    case filePicker = "gatewayFilePicker", wake = "gatewayWake", dndSettings = "gatewayDndSettings", displayState =
        "gatewayDisplayState", phoneActivity = "gatewayPhoneActivity"
}
public struct GatewayUtilityResult: Codable, Sendable {
    public enum DisplayState: String, Codable, Sendable {
        case on = "ON", off = "OFF", doze = "DOZE", dozeSuspend = "DOZE_SUSPEND", unknown = "UNKNOWN"
    }
    public let requested: Bool
    public let state: DisplayState?
    public let phoneActivity: String?
}

public struct PermissionRequestTransport: Sendable {
    public let owner: PermissionRequestOwner
    public let isLive: @Sendable () async -> Bool
    public let exchange: @Sendable (PermissionRequestInput) async throws -> PermissionRequestSnapshot
    public init(
        owner: PermissionRequestOwner, isLive: @escaping @Sendable () async -> Bool,
        exchange: @escaping @Sendable (PermissionRequestInput) async throws -> PermissionRequestSnapshot
    ) {
        self.owner = owner
        self.isLive = isLive
        self.exchange = exchange
    }
}
