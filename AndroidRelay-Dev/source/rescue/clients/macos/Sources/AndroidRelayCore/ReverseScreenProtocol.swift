import Foundation

private struct ReverseScreenType: V2Wire {
    let type: String
    func validate() throws { guard type.utf8.count <= 48 else { throw V2Error.invalid } }
}

public enum ReverseScreenOperation: String, Codable, Sendable {
    case start = "macScreenStart", stop = "macScreenStop", quality = "macScreenQuality", input = "macScreenInput"
}
public struct ReverseScreenCommand: V2Wire {
    public let type: String
    public let requestID: String
    public let operation: ReverseScreenOperation
    public let resourceID: String?
    public let parameters: [String: V2JSONValue]
    public func validate() throws {
        guard type == "gatewayOperation", UUID(uuidString: requestID) != nil,
            requestID == requestID.lowercased()
        else { throw V2Error.invalid }
        if let resourceID {
            guard resourceID.count == 32, resourceID.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else {
                throw V2Error.invalid
            }
        }
        switch operation {
        case .start:
            guard resourceID == nil, Set(parameters.keys) == ["viewerID", "maxSize", "maxFps", "bitRate", "viewOnly"],
                case .string(let viewer) = parameters["viewerID"], UUID(uuidString: viewer) != nil,
                viewer == viewer.lowercased(), case .bool = parameters["viewOnly"],
                case .integer(let size) = parameters["maxSize"], (320...2560).contains(size),
                case .integer(let fps) = parameters["maxFps"], (5...60).contains(fps),
                case .integer(let bitRate) = parameters["bitRate"], (100_000...20_000_000).contains(bitRate)
            else { throw V2Error.invalid }
        case .stop: guard resourceID != nil, parameters.isEmpty else { throw V2Error.invalid }
        case .quality:
            guard resourceID != nil, parameters == ["requestKeyFrame": .bool(true)] else { throw V2Error.invalid }
        case .input:
            guard resourceID != nil else { throw V2Error.invalid }
            _ = try inputValue()
        }
    }
    public func inputValue() throws -> ReverseScreenInput {
        let allowed: Set<String> = [
            "generation", "sequence", "action", "x", "y", "button", "down", "keyCode", "modifiers", "dx", "dy", "text",
        ]
        guard Set(parameters.keys).isSubset(of: allowed) else { throw V2Error.invalid }
        if parameters["action"] != .string("text") { guard parameters["text"] == nil else { throw V2Error.invalid } }
        let input = try JSONDecoder().decode(ReverseScreenInput.self, from: JSONEncoder().encode(parameters))
        try input.validate()
        return input
    }
}
public struct ReverseScreenRoute: Sendable {
    public let peerID: String, sessionID: String, routeID: String
    public let send: ReverseScreenHost.Send
    public let live: @Sendable () -> Bool
    public init(
        peerID: String, sessionID: String, routeID: String, send: @escaping ReverseScreenHost.Send,
        live: @escaping @Sendable () -> Bool
    ) {
        self.peerID = peerID
        self.sessionID = sessionID
        self.routeID = routeID
        self.send = send
        self.live = live
    }
}

public enum ReverseScreenHost {
    public static let capability = "reverseScreenV1"
    public static let inputCapability = "reverseScreenInputV1"
    public static let textCapability = "reverseScreenTextV1"
    public typealias Send = @Sendable (Data, V2RecordKind) async throws -> Void
    public typealias Handler = @Sendable (ReverseScreenCommand, ReverseScreenRoute) async throws -> Void
    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var retirement: (@Sendable (String) -> Void)?
    public static func install(handler: @escaping Handler, retired: @escaping @Sendable (String) -> Void) {
        lock.withLock {
            self.handler = handler
            retirement = retired
        }
    }
    public static func retire(route: String) { lock.withLock { retirement }?(route) }
    @discardableResult public static func receive(
        _ record: V2OpenedRecord, peerID: String, sessionID: String,
        route: String, capabilities: Set<String>, live: @escaping @Sendable () -> Bool = { true }, send: @escaping Send
    ) async throws -> Bool {
        guard record.kind == .screenControl else { return false }
        let header = try V2JSON.decode(ReverseScreenType.self, from: record.plaintext)
        guard header.type == "gatewayOperation" else { return false }
        guard capabilities.isSuperset(of: [capability, "helperGatewayV2", IndependentH264.capability]),
            UUID(uuidString: peerID) != nil, sessionID.count == 32,
            sessionID.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
        else { throw V2Error.capabilityRequired }
        guard record.plaintext.count <= 4096 else { throw V2Error.size }
        let command = try V2JSON.decode(ReverseScreenCommand.self, from: record.plaintext)
        if command.operation == .input || command.operation == .start && command.parameters["viewOnly"] == .bool(false)
        {
            guard capabilities.contains(inputCapability) else { throw V2Error.capabilityRequired }
        }
        if command.operation == .input && command.parameters["action"] == .string("text") {
            guard capabilities.contains(textCapability) else { throw V2Error.capabilityRequired }
        }
        guard let handler = lock.withLock({ handler }) else {
            try await send(
                V2JSON.encode(V2GatewayResult(requestID: command.requestID, ok: false, code: .unsupported_operation)),
                .screenControl)
            return true
        }
        guard live() else { throw GatewayError.closed }
        try await handler(command, .init(peerID: peerID, sessionID: sessionID, routeID: route, send: send, live: live))
        return true
    }
}
