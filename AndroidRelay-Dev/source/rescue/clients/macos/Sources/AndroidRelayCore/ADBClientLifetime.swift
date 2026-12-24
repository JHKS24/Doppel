import AppKit
import Darwin
import Foundation

final class ADBClientLifetime: @unchecked Sendable {
    static let shared = ADBClientLifetime(center: .default)
    private let lock = NSLock()
    private var clients: [UUID: @Sendable () -> Void] = [:]
    private var receipts: [UUID: URL] = [:]
    private var ending = false
    private var observation: NSObjectProtocol?
    private let center: NotificationCenter
    init(center: NotificationCenter) {
        self.center = center
        observation = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) {
            [weak self] _ in self?.stop()
        }
    }
    deinit { if let observation { center.removeObserver(observation) } }
    @discardableResult func insert(stop: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        let ended = lock.withLock {
            if ending { return true }
            clients[id] = stop
            return false
        }
        if ended { stop() }
        return id
    }
    func remove(_ id: UUID?) {
        guard let id else { return }
        let receipt = lock.withLock {
            clients[id] = nil
            return receipts.removeValue(forKey: id)
        }
        if let receipt { ADBClientReceipt.release(receipt) }
    }
    var count: Int { lock.withLock { clients.count } }
    func stop() {
        let pending = lock.withLock {
            ending = true
            let all = Array(clients.values)
            clients.removeAll()
            return all
        }
        for stop in pending { stop() }
    }
    func insert(_ process: Process) -> UUID {
        let receipt = ADBClientReceipt.record(process)
        let id = insert { if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGTERM) } }
        lock.withLock { receipts[id] = receipt }
        return id
    }
    func insert(pid: Int32, executableURL: URL, stop: @escaping @Sendable () -> Void) -> UUID {
        let receipt = ADBClientReceipt.record(pid: pid, executableURL: executableURL)
        let id = insert(stop: stop)
        lock.withLock { receipts[id] = receipt }
        return id
    }
}
