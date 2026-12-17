import Foundation

public enum ReverseScreenInputDisposition: String, Codable, Sendable { case applied, stale, busy, closed, rejected }
public struct ReverseScreenInputResult: Codable, Sendable {
    public let type = "gatewayResult"
    public let requestID: String, resourceID: String
    public let ok: Bool
    public let code: V2ErrorCode?
    public let inputDisposition: ReverseScreenInputDisposition
    public init(requestID: String, resourceID: String, disposition: ReverseScreenInputDisposition) {
        self.requestID = requestID
        self.resourceID = resourceID
        inputDisposition = disposition
        ok = disposition == .applied || disposition == .stale
        code = ok ? nil : disposition == .busy ? .busy : disposition == .rejected ? .invalid : .permission
    }
}

public struct ReverseScreenInput: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case begin, move, down, up, scroll, key, text, cancel, heartbeat }
    public let generation: UInt32, sequence: UInt64
    public let action: Action
    public let x: UInt32?, y: UInt32?, button: UInt8?, down: Bool?, keyCode: UInt16?, modifiers: UInt8?, dx: Int32?,
        dy: Int32?
    public let text: String?
    public init(
        generation: UInt32, sequence: UInt64, action: Action, x: UInt32? = nil, y: UInt32? = nil,
        button: UInt8? = nil, down: Bool? = nil, keyCode: UInt16? = nil, modifiers: UInt8? = nil, dx: Int32? = nil,
        dy: Int32? = nil, text: String? = nil
    ) {
        self.generation = generation
        self.sequence = sequence
        self.action = action
        self.x = x
        self.y = y
        self.button = button
        self.down = down
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.dx = dx
        self.dy = dy
        self.text = text
    }
    public func validate() throws {
        guard generation > 0, sequence < UInt64.max else { throw V2Error.invalid }
        guard action == .text || text == nil else { throw V2Error.invalid }
        let pointer = x != nil && y != nil && x! <= 1_000_000 && y! <= 1_000_000
        switch action {
        case .move, .down, .up:
            guard pointer, down == nil, keyCode == nil, modifiers == nil, dx == nil, dy == nil,
                action == .move ? button == nil : button == 0 || button == 1
            else { throw V2Error.invalid }
        case .scroll:
            guard pointer, let dx, let dy, abs(Int64(dx)) <= 4096, abs(Int64(dy)) <= 4096,
                button == nil, down == nil, keyCode == nil, modifiers == nil
            else { throw V2Error.invalid }
        case .key:
            guard x == nil, y == nil, button == nil, dx == nil, dy == nil, down != nil,
                let keyCode, Self.allowedKeys.contains(keyCode), let modifiers, modifiers <= 15
            else { throw V2Error.invalid }
        case .text:
            guard x == nil, y == nil, button == nil, down == nil, keyCode == nil, modifiers == nil, dx == nil,
                dy == nil,
                let text, Self.textGraphemes(text) != nil
            else { throw V2Error.invalid }
        case .begin, .cancel, .heartbeat:
            guard x == nil, y == nil, button == nil, down == nil, keyCode == nil, modifiers == nil, dx == nil, dy == nil
            else { throw V2Error.invalid }
        }
    }
    public static let allowedKeys: Set<UInt16> = Set(0...51).union([
        53, 96, 97, 98, 99, 100, 101, 103, 109, 111, 118, 120, 122, 123, 124, 125, 126,
    ])
    public static let maxTextUTF16 = 256, maxTextUTF8 = 1024, maxTextGraphemeUTF16 = 20
    public static func textGraphemes(_ text: String) -> [String]? {
        guard !text.isEmpty, text.utf16.count <= maxTextUTF16, text.utf8.count <= maxTextUTF8,
            text.unicodeScalars.allSatisfy({ $0.value >= 0x20 && !(0x7f...0x9f).contains($0.value) })
        else { return nil }
        let graphemes = text.map(String.init)
        guard graphemes.allSatisfy({ $0.utf16.count <= maxTextGraphemeUTF16 }) else { return nil }
        return graphemes
    }
}

public struct ReverseScreenInputBounds: Equatable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
    public var valid: Bool { [x, y, width, height].allSatisfy(\.isFinite) && width >= 2 && height >= 2 }
    public func point(x: UInt32, y: UInt32) -> (Double, Double) {
        (self.x + Double(x) / 1_000_000 * (width - 1), self.y + Double(y) / 1_000_000 * (height - 1))
    }
}
public enum ReverseScreenInputEffect: Equatable, Sendable {
    case move(Double, Double), button(UInt8, Bool, Double, Double), scroll(Int32, Int32, Double, Double)
    case key(UInt16, Bool, UInt8)
    case text(String)
}
public struct ReverseScreenInputOwner: Equatable, Sendable {
    public let peer: String, session: String, route: String, resource: String
    public init(peer: String, session: String, route: String, resource: String) {
        self.peer = peer
        self.session = session
        self.route = route
        self.resource = resource
    }
}
public protocol ReverseScreenInputPlatform: Sendable {
    func available() -> Bool
    func bounds(display: UInt32) -> ReverseScreenInputBounds?
    func acquire(_ owner: ReverseScreenInputOwner, authorized: () -> Bool) -> Bool
    @discardableResult func apply(
        _ effect: ReverseScreenInputEffect, owner: ReverseScreenInputOwner, authorized: () -> Bool
    ) -> Bool
    func release(_ owner: ReverseScreenInputOwner)
}
public struct UnavailableReverseScreenInputPlatform: ReverseScreenInputPlatform {
    public init() {}
    public func available() -> Bool { false }
    public func bounds(display: UInt32) -> ReverseScreenInputBounds? { nil }
    public func acquire(_ owner: ReverseScreenInputOwner, authorized: () -> Bool) -> Bool { false }
    public func apply(_ effect: ReverseScreenInputEffect, owner: ReverseScreenInputOwner, authorized: () -> Bool)
        -> Bool
    { false }
    public func release(_ owner: ReverseScreenInputOwner) {}
}
