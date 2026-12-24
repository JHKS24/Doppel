import Foundation

public struct MacTrackpadInput: Codable, Equatable, Sendable {
    public enum Operation: String, Codable, Sendable { case begin, heartbeat, move, scroll, button, click, cancel, end }
    public enum Button: String, Codable, Sendable { case left, right }
    public enum Phase: String, Codable, Sendable { case begin, change, end }
    public let token: String
    public let operation: Operation
    public let dx: Double?
    public let dy: Double?
    public let button: Button?
    public let down: Bool?
    public let phase: Phase?
    public init(
        token: String, operation: Operation, dx: Double? = nil, dy: Double? = nil, button: Button? = nil,
        down: Bool? = nil, phase: Phase? = nil
    ) {
        self.token = token
        self.operation = operation
        self.dx = dx
        self.dy = dy
        self.button = button
        self.down = down
        self.phase = phase
    }
    public func validate() throws {
        guard UUID(uuidString: token) != nil else { throw MacControlErrorCode.invalidRequest }
        switch operation {
        case .move, .scroll:
            guard let dx, let dy, dx.isFinite, dy.isFinite, abs(dx) <= 4096, abs(dy) <= 4096,
                button == nil, down == nil, (operation == .scroll ? phase != nil : phase == nil),
                phase != .end || (dx == 0 && dy == 0)
            else { throw MacControlErrorCode.invalidRequest }
        case .button:
            guard button != nil, down != nil, dx == nil, dy == nil, phase == nil else {
                throw MacControlErrorCode.invalidRequest
            }
        case .click:
            guard button != nil, down == nil, dx == nil, dy == nil, phase == nil else {
                throw MacControlErrorCode.invalidRequest
            }
        default:
            guard dx == nil, dy == nil, button == nil, down == nil, phase == nil else {
                throw MacControlErrorCode.invalidRequest
            }
        }
    }
    private enum CodingKeys: String, CodingKey { case token, operation, dx, dy, button, down, phase }
    private struct Field: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Field.self)
        guard
            fields.allKeys.allSatisfy({
                ["token", "operation", "dx", "dy", "button", "down", "phase"].contains($0.stringValue)
            })
        else { throw MacControlErrorCode.invalidRequest }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(String.self, forKey: .token)
        operation = try c.decode(Operation.self, forKey: .operation)
        dx = try c.decodeIfPresent(Double.self, forKey: .dx)
        dy = try c.decodeIfPresent(Double.self, forKey: .dy)
        button = try c.decodeIfPresent(Button.self, forKey: .button)
        down = try c.decodeIfPresent(Bool.self, forKey: .down)
        phase = try c.decodeIfPresent(Phase.self, forKey: .phase)
        try validate()
    }
}

public final class MacControlRouteLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true
    public init() {}
    public var isOpen: Bool { lock.withLock { open } }
    public func close() { lock.withLock { open = false } }
}

public struct MacTrackpadOwner: Hashable, Sendable {
    public let principal: String
    public let session: String
    public let route: String
    public let token: String
    public init(principal: String, session: String, route: String, token: String) {
        self.principal = principal
        self.session = session
        self.route = route
        self.token = token
    }
}
