import Foundation

public struct LocalClipboardSessionLease: Sendable {
    public struct Identity: Sendable, Equatable {
        public let entryGeneration: UUID
        public let physicalOwner: UUID
        public let deviceID: String
        public let pairingID: String
        public init(entryGeneration: UUID, physicalOwner: UUID, deviceID: String, pairingID: String) {
            self.entryGeneration = entryGeneration
            self.physicalOwner = physicalOwner
            self.deviceID = deviceID
            self.pairingID = pairingID
        }
    }
    public let identity: Identity
    private let validity = LocalProductLeaseValidity()
    private let current: @Sendable () -> Bool
    private let capturedRequest:
        @Sendable (ProductRequest, TimeInterval, @escaping @Sendable () -> Bool) async throws -> Data
    public init(
        identity: Identity, isCurrent: @escaping @Sendable () -> Bool,
        request: @escaping @Sendable (ProductRequest, TimeInterval, @escaping @Sendable () -> Bool) async throws -> Data
    ) {
        self.identity = identity
        current = isCurrent
        capturedRequest = request
    }
    public func validate() throws {
        guard validity.isValid, current() else { throw ProductError.changedDevice }
    }
    public func revoke() { validity.revoke() }
    public func request(_ request: ProductRequest, timeout: TimeInterval = 30) async throws -> Data {
        guard ["clipboardGet", "clipboardAck"].contains(request.action) else { throw V2Error.invalid }
        try validate()
        try Task.checkCancellation()
        let validity = validity
        let current = current
        let result = try await capturedRequest(request, timeout, { validity.isValid && current() })
        try validate()
        try Task.checkCancellation()
        return result
    }
}

public protocol LocalClipboardSessionLeasing: LocalProductRequestTransport {
    func clipboardLease(adbURL: URL, serial: String) async throws -> LocalClipboardSessionLease
}

internal final class LocalProductLeaseValidity: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true
    var isValid: Bool { lock.withLock { valid } }
    func revoke() { lock.withLock { valid = false } }
}
