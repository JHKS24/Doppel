import Foundation

public struct RelayControlSession: Sendable {
    public private(set) var ready = false
    public private(set) var peerPresent = false
    public private(set) var lastReceivedAt: TimeInterval?
    public private(set) var heartbeatSeconds: Int64 = 600
    private var offered = false
    private var presenceSequence: Int64 = -1
    private var keepaliveSequence: Int64 = 0
    private var awaitingKeepalive: String?
    private var keepaliveSentAt: TimeInterval?
    private var lastSent: TimeInterval
    private var started: TimeInterval
    public init(now: TimeInterval = V2MonotonicClock.now()) {
        lastSent = now
        started = now
    }
    public mutating func receive(_ data: Data, now: TimeInterval = V2MonotonicClock.now()) throws -> (
        response: Data?, presenceChanged: Bool
    ) {
        let result = try receiveControl(data)
        lastReceivedAt = now
        return result
    }
    private mutating func receiveControl(_ data: Data) throws -> (response: Data?, presenceChanged: Bool) {
        guard data.count <= 1024 else { throw V2Error.size }
        struct Header: Decodable { let type: String }
        switch try JSONDecoder().decode(Header.self, from: data).type {
        case "relayHello":
            let hello = try V2JSON.decode(V2RelayHello.self, from: data)
            guard !ready else { throw V2Error.invalid }
            if !offered {
                offered = true
                heartbeatSeconds = hello.heartbeatSeconds
                presenceSequence = Int64(hello.presenceSequence)!
                peerPresent = hello.peer == .present
                return (try V2JSON.encode(V2RelayPolicy(heartbeatSeconds: heartbeatSeconds)), true)
            }
            guard hello.heartbeatSeconds == heartbeatSeconds else { throw V2Error.invalid }
            ready = true
            if Int64(hello.presenceSequence)! >= presenceSequence {
                presenceSequence = Int64(hello.presenceSequence)!
                peerPresent = hello.peer == .present
            }
            return (nil, true)
        case "relayPresence":
            guard ready else { throw V2Error.handshakeRequired }
            let presence = try V2JSON.decode(V2RelayPresence.self, from: data)
            guard presence.role == .phone else { throw V2Error.invalid }
            let sequence = Int64(presence.sequence)!
            guard sequence > presenceSequence else { return (nil, false) }
            presenceSequence = sequence
            peerPresent = presence.state == .present
            return (nil, true)
        case "relayKeepaliveAck":
            let ack = try V2JSON.decode(V2RelayKeepaliveAck.self, from: data)
            guard ready, ack.sequence == awaitingKeepalive else { throw V2Error.invalid }
            awaitingKeepalive = nil
            keepaliveSentAt = nil
            return (nil, false)
        default: throw V2Error.unsupportedVersion
        }
    }
    public mutating func sent(now: TimeInterval = V2MonotonicClock.now()) { lastSent = now }
    public mutating func tick(now: TimeInterval = V2MonotonicClock.now()) throws -> Data? {
        guard ready else {
            if now - started >= 10 { throw V2Error.handshakeTimeout }
            return nil
        }
        if let keepaliveSentAt, now - keepaliveSentAt >= 15 { throw ConnectionEngineError.waiting }
        guard awaitingKeepalive == nil, now - lastSent >= Double(heartbeatSeconds) else { return nil }
        return try probe(now: now)
    }
    public mutating func probe(now: TimeInterval = V2MonotonicClock.now()) throws -> Data? {
        guard ready, awaitingKeepalive == nil else { return nil }
        keepaliveSequence += 1
        awaitingKeepalive = String(keepaliveSequence)
        lastSent = now
        keepaliveSentAt = now
        return try V2JSON.encode(V2RelayKeepalive(sequence: String(keepaliveSequence)))
    }
}
