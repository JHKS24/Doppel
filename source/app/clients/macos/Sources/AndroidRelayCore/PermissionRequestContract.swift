import Foundation

public enum PermissionRequestContract {
    public static let capability = "permissionRequestsV1"
    public static let action = "permissionRequest"
    public static let maximumLifetimeMilliseconds: Int64 = 60_000
    public static let maximumRecords = 32
    public static let maximumReplaySessions = 32
    public static let maximumRequestsPerSession = 4096
}

public enum PermissionRequestCategory: String, Codable, CaseIterable, Sendable {
    case phoneCalls, phoneContacts, phoneMessages, phoneNotifications, phonePhotos
    case phoneBluetooth, phoneDoNotDisturb, phoneFiles, phoneAccessibility
    case macAccessibility, macScreenRecording
    public var isPhone: Bool {
        switch self {
        case .macAccessibility, .macScreenRecording: false
        default: true
        }
    }
}
public enum PermissionRequestOperation: String, Codable, Sendable { case request, status, cancel, clock }
public enum PermissionRequestStatus: String, Codable, Sendable {
    case pending, awaitingOS, granted, denied, cancelled, expired, unsupported
    public var isPending: Bool { self == .pending || self == .awaitingOS }
}

public struct PermissionRequestInput: Codable, Equatable, Sendable {
    public let requestID: String
    public let category: PermissionRequestCategory
    public let operation: PermissionRequestOperation
    public let expiresAtEpochMilliseconds: Int64
    public init(
        requestID: String, category: PermissionRequestCategory, operation: PermissionRequestOperation = .request,
        expiresAtEpochMilliseconds: Int64
    ) {
        self.requestID = requestID
        self.category = category
        self.operation = operation
        self.expiresAtEpochMilliseconds = expiresAtEpochMilliseconds
    }
    public func validate() throws {
        guard requestID == UUID(uuidString: requestID)?.uuidString.lowercased(),
            expiresAtEpochMilliseconds > 0, expiresAtEpochMilliseconds <= 9_007_199_254_740_991,
            operation != .clock || expiresAtEpochMilliseconds == 1
        else {
            throw MacControlErrorCode.invalidRequest
        }
    }
    private enum CodingKeys: String, CodingKey { case requestID, category, operation, expiresAtEpochMilliseconds }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: PermissionRequestField.self)
        guard
            Set(fields.allKeys.map(\.stringValue))
                == Set(["requestID", "category", "operation", "expiresAtEpochMilliseconds"])
        else {
            throw MacControlErrorCode.invalidRequest
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            requestID: try c.decode(String.self, forKey: .requestID),
            category: try c.decode(PermissionRequestCategory.self, forKey: .category),
            operation: try c.decode(PermissionRequestOperation.self, forKey: .operation),
            expiresAtEpochMilliseconds: try c.decode(Int64.self, forKey: .expiresAtEpochMilliseconds))
        try validate()
    }
    public func withOperation(_ operation: PermissionRequestOperation) -> Self {
        .init(
            requestID: requestID, category: category, operation: operation,
            expiresAtEpochMilliseconds: expiresAtEpochMilliseconds)
    }
    public var clockProbe: Self {
        .init(requestID: requestID, category: category, operation: .clock, expiresAtEpochMilliseconds: 1)
    }
    public var parameters: [String: String] {
        [
            "requestID": requestID, "category": category.rawValue, "operation": operation.rawValue,
            "expiresAtEpochMilliseconds": String(expiresAtEpochMilliseconds),
        ]
    }
    public func productParameters(targetDeviceID: String) -> [String: String] {
        parameters.merging(["targetDeviceID": targetDeviceID]) { _, target in target }
    }
}
private struct PermissionRequestField: CodingKey {
    let stringValue: String
    let intValue: Int? = nil
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

public struct PermissionRequestSnapshot: Codable, Equatable, Sendable {
    public let requestID: String
    public let category: PermissionRequestCategory
    public let expiresAtEpochMilliseconds: Int64
    public let status: PermissionRequestStatus
    public let permissionGranted: Bool
    public let clockEpochMilliseconds: Int64?
    public init(_ input: PermissionRequestInput, status: PermissionRequestStatus, clockEpochMilliseconds: Int64? = nil)
    {
        requestID = input.requestID
        category = input.category
        expiresAtEpochMilliseconds = input.expiresAtEpochMilliseconds
        self.status = status
        permissionGranted = status == .granted
        self.clockEpochMilliseconds = clockEpochMilliseconds
    }
    public func validate() throws {
        try PermissionRequestInput(
            requestID: requestID, category: category,
            expiresAtEpochMilliseconds: expiresAtEpochMilliseconds
        ).validate()
        guard permissionGranted == (status == .granted) else { throw MacControlErrorCode.invalidRequest }
        if let clockEpochMilliseconds {
            guard status == .cancelled, expiresAtEpochMilliseconds == 1,
                (1...9_007_199_254_680_991).contains(clockEpochMilliseconds)
            else { throw MacControlErrorCode.invalidRequest }
        }
    }
    public func matches(_ input: PermissionRequestInput) -> Bool {
        requestID == input.requestID && category == input.category
            && expiresAtEpochMilliseconds == input.expiresAtEpochMilliseconds
    }
}

public struct PermissionRequestClock: Sendable {
    private let peerSample: Int64
    private let receivedAt: Int64
    public let localDeadline: Int64
    public let requestDeadline: Int64
    public init(
        probe: PermissionRequestInput, reply: PermissionRequestSnapshot,
        startedAt: Int64, receivedAt: Int64
    ) throws {
        try probe.validate()
        try reply.validate()
        guard probe.operation == .clock, reply.matches(probe),
            let sample = reply.clockEpochMilliseconds
        else { throw MacControlErrorCode.unsupported }
        let (roundTrip, overflow) = receivedAt.subtractingReportingOverflow(startedAt)
        guard !overflow, startedAt >= 0, roundTrip >= 0,
            roundTrip < PermissionRequestContract.maximumLifetimeMilliseconds,
            startedAt <= Int64.max - PermissionRequestContract.maximumLifetimeMilliseconds
        else { throw MacControlErrorCode.stale }
        peerSample = sample
        self.receivedAt = receivedAt
        localDeadline = startedAt + PermissionRequestContract.maximumLifetimeMilliseconds
        requestDeadline = sample + PermissionRequestContract.maximumLifetimeMilliseconds - roundTrip
    }
    public func commandDeadline(at monotonicNow: Int64, operation: PermissionRequestOperation = .request) throws
        -> Int64
    {
        guard monotonicNow >= receivedAt,
            monotonicNow < localDeadline || operation == .status || operation == .cancel
        else { throw MacControlErrorCode.stale }
        return peerSample + (monotonicNow - receivedAt) + 5_000
    }
}

public struct PermissionRequestOwner: Equatable, Sendable {
    public let pairingID: String
    public let session: String
    public let route: String
    public let deviceID: String
    public init(pairingID: String, session: String, route: String, deviceID: String) {
        self.pairingID = pairingID
        self.session = session
        self.route = route
        self.deviceID = deviceID
    }
}
public struct PermissionRequestRecord: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let owner: PermissionRequestOwner
    public let request: PermissionRequestInput
    public var snapshot: PermissionRequestSnapshot
    public init(
        id: UUID = UUID(), owner: PermissionRequestOwner, request: PermissionRequestInput,
        status: PermissionRequestStatus
    ) {
        self.id = id
        self.owner = owner
        self.request = request
        snapshot = .init(request, status: status)
    }
}
