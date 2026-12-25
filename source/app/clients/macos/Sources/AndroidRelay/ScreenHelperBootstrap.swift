import AndroidRelayCore
import Foundation

enum MirrorLabAuxiliaryBootstrapError: Error, Equatable {
    case completionTimedOut, readinessRefused
}

final class MirrorLabBootstrapCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private var closed = false
    func observe(_ diagnostic: V2Diagnostic) {
        guard diagnostic.category == .bridge, diagnostic.event == .counter,
            diagnostic.code == 955_000_031, diagnostic.count == 1,
            diagnostic.lastFailureAgeSeconds == 0
        else { return }
        lock.withLock { if !closed { completed = true } }
    }
    func close() {
        lock.withLock {
            closed = true
            completed = false
        }
    }
    func wait(timeout: Duration = .seconds(12), checkOwner: @Sendable () async throws -> Void = {}) async throws {
        let clock = ContinuousClock()
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            try await checkOwner()
            let state = lock.withLock { (completed, closed) }
            if state.1 { throw CancellationError() }
            if state.0 { return }
            guard clock.now < deadline else { throw MirrorLabAuxiliaryBootstrapError.completionTimedOut }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

enum MirrorLabAuxiliaryBootstrap {
    static func prepareUSB(
        pool: any LocalProductRequestTransport, completion: MirrorLabBootstrapCompletion,
        adbURL: URL, serial: String, deviceID: String,
        checkOwner: @Sendable () async throws -> Void
    ) async throws {
        try await checkOwner()
        let initial = try MirrorLabStatusReply.decode(
            await pool.product(
                ProductRequest(action: "status", target: deviceID),
                adbURL: adbURL, serial: serial, timeout: 10), expectedDeviceID: deviceID)
        try await checkOwner()
        let admitted = MirrorShellReadiness(initial)
        guard admitted.approved, admitted.screenEnabled else { throw MirrorLabAuxiliaryBootstrapError.readinessRefused }
    }
}
