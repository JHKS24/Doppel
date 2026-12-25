import AndroidRelayCore
import Foundation

final class MacScreenMediaLane: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false, closing = false, terminalScheduled = false
    private var sequence: UInt64 = 0
    private let resource: String
    private let send: ReverseScreenHost.Send
    private let live: @Sendable () -> Bool
    private let permitted: @Sendable () async -> Bool
    private let ready: @Sendable () -> Void, failed: @Sendable () -> Void
    init(
        resource: String, send: @escaping ReverseScreenHost.Send, live: @escaping @Sendable () -> Bool,
        permitted: @escaping @Sendable () async -> Bool,
        ready: @escaping @Sendable () -> Void, failed: @escaping @Sendable () -> Void
    ) {
        self.resource = resource
        self.send = send
        self.live = live
        self.permitted = permitted
        self.ready = ready
        self.failed = failed
    }
    var mayEncode: Bool { lock.withLock { !closing && !busy } }
    func offer(_ records: [Data]) -> Bool {
        let admitted = lock.withLock { () -> Bool in
            guard !closing, !busy, !records.isEmpty, records.count <= 130,
                records.allSatisfy({ (1...32768).contains($0.count) }),
                records.reduce(0, { $0 + $1.count }) <= IndependentH264.maximumFrame + 65536
            else { return false }
            busy = true
            return true
        }
        guard admitted else { return false }
        Task { [self] in
            do {
                if !(await permitted()) { close() }
                for record in records {
                    guard live(), !lock.withLock({ closing }) else {
                        close()
                        break
                    }
                    try await send(
                        GatewayMedia(resourceID: resource, lane: 0, sequence: sequence, end: false, bytes: record)
                            .encoded(), .screenData)
                    sequence += 1
                }
                let terminal = lock.withLock { () -> Bool in
                    busy = false
                    if closing && !terminalScheduled {
                        terminalScheduled = true
                        return true
                    }
                    return false
                }
                if terminal { try await sendEnd() } else if mayEncode { ready() }
            } catch {
                lock.withLock {
                    closing = true
                    busy = false
                    terminalScheduled = true
                }
                failed()
            }
        }
        return true
    }
    func close(sendEnd: Bool = true) {
        let terminal = lock.withLock { () -> Bool in
            closing = true
            if !sendEnd {
                terminalScheduled = true
                return false
            }
            guard !busy, !terminalScheduled else { return false }
            terminalScheduled = true
            return true
        }
        if terminal { Task { [self] in try? await self.sendEnd() } }
    }
    private func sendEnd() async throws {
        guard live() else { return }
        try await send(
            GatewayMedia(resourceID: resource, lane: 0, sequence: sequence, end: true, bytes: Data()).encoded(),
            .screenData)
    }
}
